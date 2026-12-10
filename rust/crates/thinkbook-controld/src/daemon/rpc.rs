use super::*;
use crate::{smu::Completion, socket::error_response};

struct Request {
    peer: u64,
    id: IpcId,
    method: IPCMethod,
}

pub(super) struct PendingRpc {
    request: Request,
    effect: Effect,
}

enum Effect {
    Readback,
    TestBoost {
        previous: CpuTuningConfig,
    },
    Commit {
        next: DaemonConfig,
        rollback: Option<Rollback>,
        clear_hold: bool,
        confirm_trial: bool,
    },
    Trial {
        next: DaemonConfig,
        candidate: CpuTuningConfig,
        previous: CpuTuningConfig,
    },
}

impl Effect {
    fn rollback(&self) -> Option<Rollback> {
        match self {
            Self::Commit { rollback, .. } => *rollback,
            Self::Trial {
                candidate,
                previous,
                ..
            } => Some(Rollback {
                tuning: *previous,
                clear_trial_journal: true,
                force_verified_co: candidate.ccd_offsets().is_some(),
            }),
            Self::TestBoost { previous } => Some(normal_rollback(*previous)),
            Self::Readback => None,
        }
    }
}

struct ResponseDetails {
    gpu: Option<Vec<GpuProcessUsage>>,
    readback: Option<CpuTuningReadback>,
}

impl ResponseDetails {
    const EMPTY: Self = Self {
        gpu: None,
        readback: None,
    };
}

impl ControlDaemon {
    pub(super) fn dispatch_request(
        &mut self,
        incoming: ClientRequest,
    ) -> Option<(u64, IpcResponse)> {
        let ClientRequest { peer, request } = incoming;
        let Some(method) = IPCMethod::ALL
            .into_iter()
            .find(|method| method.as_str() == request.method)
        else {
            return Some((
                peer,
                error_response(Some(request.id), -32601, "Method not found"),
            ));
        };
        if request.jsonrpc != "2.0" {
            return Some((
                peer,
                error_response(Some(request.id), -32600, "Invalid Request"),
            ));
        }
        let context = Request {
            peer,
            id: request.id,
            method,
        };
        self.service();
        match self.perform(&context, request.params.unwrap_or_default()) {
            Ok(None) => None,
            Ok(Some(details)) => Some((peer, self.response(context, Ok(details)))),
            Err(error) => Some((peer, self.response(context, Err(error)))),
        }
    }

    fn response(&self, request: Request, result: Result<ResponseDetails, IpcError>) -> IpcResponse {
        use IPCMethod::*;
        match result {
            Ok(details) => IpcResponse {
                jsonrpc: "2.0".into(),
                id: Some(request.id),
                error: None,
                result: Some(IpcAcknowledgement {
                    status: self.status(),
                    profiles: matches!(
                        request.method,
                        GetStatus
                            | SaveCustomProfile
                            | DeleteCustomProfile
                            | UpdateProfileCurve
                            | SetCooperativeConfig
                            | ApplyCpuTuning
                            | ConfirmTrialMode
                            | CancelTrialMode
                            | SetBiosCoTakeover
                            | ApplyAutoCoRecommendation
                            | ResetCpuCoZero
                            | SetCpuBoostLimit
                    )
                    .then(|| self.config.profiles()),
                    config: matches!(
                        request.method,
                        GetStatus | ExportDiagnostics | SetCooperativeConfig
                    )
                    .then(|| self.config.clone()),
                    gpu_processes: details.gpu,
                    cpu_tuning_readback: details.readback,
                    subscribed: (request.method == SubscribeTelemetry).then_some(true),
                }),
            },
            Err(mut error) => {
                if request.method == ClearFaultLatch {
                    error.data = Some(Box::new(self.status()));
                }
                IpcResponse {
                    jsonrpc: "2.0".into(),
                    id: Some(request.id),
                    result: None,
                    error: Some(error),
                }
            }
        }
    }

    fn perform(
        &mut self,
        request: &Request,
        params: IpcParameters,
    ) -> Result<Option<ResponseDetails>, IpcError> {
        use IPCMethod::*;
        if self.stopping {
            return Err(unavailable("The daemon is stopping"));
        }
        match request.method {
            GetStatus | SubscribeTelemetry | ExportDiagnostics => {
                return Ok(Some(ResponseDetails::EMPTY));
            }
            GetGpuProcesses => {
                return Ok(Some(ResponseDetails {
                    gpu: Some(self.gpu.processes()),
                    readback: None,
                }));
            }
            _ if self.options.observe || self.options.read_only => {
                return Err(unavailable("Daemon is in observe-only mode"));
            }
            _ if self.sleeping => return Err(unavailable("System is entering sleep")),
            _ => {}
        }
        let now = self.clock.now();
        match request.method {
            GetStatus | SubscribeTelemetry | ExportDiagnostics | GetGpuProcesses => {
                unreachable!("read RPCs handled above")
            }
            GetCpuTuningReadback => {
                if self.probe.busy() || self.rollback.is_some() {
                    return Err(unavailable("CPU tuning recovery or probe is in progress"));
                }
                return self.defer(request, Effect::Readback, SmuOperation::Readback);
            }
            SetCooperativeConfig => {
                self.require_config_idle()?;
                let mut next = self.config.clone();
                let coop = params
                    .cooperative
                    .ok_or_else(|| invalid("Cooperative configuration is required"))?
                    .clamped();
                next.cooperative = coop;
                self.persist(next)?;
                self.latest.cooperative.enabled = coop.enabled;
                self.latest.cooperative.policy = coop.policy;
                if !coop.enabled {
                    self.latest.cooperative.regime = tb_protocol::CooperativeRegime::Disabled;
                } else if self.latest.cooperative.regime == tb_protocol::CooperativeRegime::Disabled
                {
                    self.latest.cooperative.regime = tb_protocol::CooperativeRegime::Idle;
                }
            }
            ClearFaultLatch => {
                if !self.healthy_ec(now) || !self.thermal.clear_fault_latch(true) {
                    return Err(unavailable(
                        "EC temperature and fan tachometer readings must be healthy",
                    ));
                }
            }
            SetProfile | ReleaseAutoEc => {
                if request.method == ReleaseAutoEc || params.profile_id.as_deref() == Some("auto") {
                    self.select_auto()?;
                } else {
                    let profile = self.find_profile(
                        params
                            .profile_id
                            .as_deref()
                            .ok_or_else(|| invalid("Unknown profile"))?,
                    )?;
                    let mut next = self.config.clone();
                    next.active_profile_id = profile.id;
                    return self.change_profile(request, next);
                }
            }
            SaveCustomProfile => {
                let mut profile = params
                    .profile
                    .ok_or_else(|| invalid("A custom profile is required"))?;
                if builtin(&profile.id) || !profile.is_valid_managed_profile() {
                    return Err(invalid("Invalid custom profile or reserved ID"));
                }
                if let Some(tuning) = &mut profile.cpu_tuning {
                    *tuning = tuning.clamped();
                    tuning.bios_co_takeover = self.config.bios_co_takeover;
                    self.check_custom_tuning(&profile.id, *tuning)?;
                }
                let mut next = self.config.clone();
                next.store(profile);
                return self.change_profile(request, next);
            }
            DeleteCustomProfile => {
                let id = params
                    .profile_id
                    .ok_or_else(|| invalid("Unknown custom profile"))?;
                let mut next = self.config.clone();
                let previous = next.custom_profiles.len();
                next.custom_profiles.retain(|profile| profile.id != id);
                if previous == next.custom_profiles.len() {
                    return Err(invalid("Unknown custom profile"));
                }
                if next.active_profile_id == id {
                    next.active_profile_id = ScenarioProfile::smart().id;
                }
                return self.change_profile(request, next);
            }
            UpdateProfileCurve => {
                let mut profile = self.find_profile(
                    params
                        .profile_id
                        .as_deref()
                        .unwrap_or(&self.config.active_profile_id),
                )?;
                if profile.is_factory_auto()
                    || (params.cpu_curve.is_none()
                        && params.gpu_curve.is_none()
                        && params.smoothing.is_none())
                {
                    return Err(invalid(
                        "A managed profile and curve or smoothing update are required",
                    ));
                }
                if let Some(curve) = params.cpu_curve {
                    profile.cpu_curve = curve;
                }
                if let Some(curve) = params.gpu_curve {
                    profile.gpu_curve = curve;
                }
                if let Some(smoothing) = params.smoothing {
                    profile.smoothing = smoothing;
                }
                if !profile.is_valid_managed_profile() {
                    return Err(invalid("Invalid curve or smoothing settings"));
                }
                let mut next = self.config.clone();
                next.store(profile);
                return self.change_profile(request, next);
            }
            SetManualFan => {
                let limits = self.require_fan_control(now)?;
                let rpm = FanRPM::new(
                    params
                        .fan1_rpm
                        .ok_or_else(|| invalid("Both fan targets are required"))?,
                    params
                        .fan2_rpm
                        .ok_or_else(|| invalid("Both fan targets are required"))?,
                );
                if !(limits.minimum.fan1..=limits.maximum.fan1).contains(&rpm.fan1)
                    || !(limits.minimum.fan2..=limits.maximum.fan2).contains(&rpm.fan2)
                {
                    return Err(invalid("Manual RPM must be within both live fan ranges"));
                }
                let seconds = duration(params.seconds)?;
                self.thermal.cancel_turbo_blast();
                self.thermal
                    .set_manual_fan(rpm, seconds, now, self.clock.wall());
            }
            ClearManualFan => self.thermal.clear_manual_fan(),
            TriggerTurboBlast => {
                self.require_fan_control(now)?;
                self.thermal.trigger_turbo_blast(
                    duration(params.seconds)?.unwrap_or(TurboBlastState::DEFAULT_DURATION),
                    now,
                    self.clock.wall(),
                );
            }
            CancelTurboBlast => self.thermal.cancel_turbo_blast(),
            ApplyCpuTuning => {
                let mut tuning = params
                    .cpu_tuning
                    .ok_or_else(|| invalid("CPU tuning is required"))?
                    .clamped();
                let previous = self.require_tuning_idle()?;
                tuning.boost_limit_mhz = previous.boost_limit_mhz;
                tuning.bios_co_takeover = self.config.bios_co_takeover;
                if tuning.bios_co_takeover {
                    tuning.use_all_core_co(previous.co_all());
                    tuning.set_ccd_offsets(previous.ccd_offsets());
                }
                return self.apply_tuning(request, tuning, previous, None);
            }
            SetCpuBoostLimit | TestCpuBoostLimit => {
                if params
                    .profile_id
                    .as_ref()
                    .is_some_and(|id| *id != self.config.active_profile_id)
                {
                    return Err(unavailable(
                        "The active profile changed before the Fmax request",
                    ));
                }
                let mhz = if request.method == SetCpuBoostLimit
                    && params.enabled == Some(false)
                    && params.boost_limit_mhz.is_none()
                {
                    None
                } else {
                    Some(
                        params
                            .boost_limit_mhz
                            .filter(|mhz| {
                                params.enabled != Some(false)
                                    && CpuTuningConfig::BOOST_LIMIT_RANGE.contains(mhz)
                            })
                            .ok_or_else(|| invalid("Fmax must be in 4000...5450 MHz"))?,
                    )
                };
                let previous = self.require_tuning_idle()?;
                let mut candidate = previous;
                candidate.boost_limit_mhz = mhz;
                let next = self.config_with_tuning(candidate);
                if request.method == TestCpuBoostLimit {
                    if mhz == previous.boost_limit_mhz {
                        return Err(invalid("Choose a different limit to test an Fmax change"));
                    }
                    return self.defer(
                        request,
                        Effect::TestBoost { previous },
                        SmuOperation::TestBoost {
                            requested: mhz,
                            previous: previous.boost_limit_mhz,
                        },
                    );
                }
                return self.defer(
                    request,
                    Effect::Commit {
                        next,
                        rollback: Some(normal_rollback(previous)),
                        clear_hold: false,
                        confirm_trial: false,
                    },
                    SmuOperation::Boost(mhz),
                );
            }
            ConfirmTrialMode => {
                let trial = self
                    .smu
                    .trial()
                    .cloned()
                    .ok_or_else(|| unavailable("No active CPU tuning trial"))?;
                if trial.profile_id != self.config.active_profile_id
                    || self.operation.is_some()
                    || self.rollback.is_some()
                {
                    return Err(unavailable("No confirmable CPU tuning trial"));
                }
                if self.smu.inhibited()
                    || trial.candidate.ccd_offsets().is_some() && !self.safe_probe_ec()
                {
                    self.cancel_trial("Fan, sensor, or SMU availability interrupted the trial.");
                    return Err(unavailable("CPU tuning trial can no longer be confirmed"));
                }
                let next = self
                    .trial_config
                    .clone()
                    .unwrap_or_else(|| self.config_with_tuning(trial.candidate));
                let final_tuning = next.active_profile().cpu_tuning.unwrap_or(trial.candidate);
                if final_tuning == trial.candidate
                    && final_tuning.boost_limit_mhz == trial.previous.boost_limit_mhz
                {
                    self.confirm_trial_config(next, !final_tuning.bios_co_takeover)?;
                } else {
                    return self.defer(
                        request,
                        Effect::Commit {
                            next,
                            rollback: Some(trial_rollback(&trial)),
                            clear_hold: !final_tuning.bios_co_takeover,
                            confirm_trial: true,
                        },
                        SmuOperation::tuning(final_tuning, true, false),
                    );
                }
            }
            CancelTrialMode => self.cancel_trial("The CPU tuning trial was cancelled."),
            SetBiosCoTakeover => {
                let enabled = params
                    .enabled
                    .ok_or_else(|| invalid("enabled is required"))?;
                let mut next = self.config.clone();
                next.bios_co_takeover = enabled;
                // BIOS ownership applies across profiles, including factory EC mode.
                return self.change_profile(request, next);
            }
            StartAutoCoProbe => {
                let previous = self.require_tuning_idle()?;
                let mode = params
                    .mode
                    .ok_or_else(|| invalid("Probe mode is required"))?;
                self.require_fan_control(now)?;
                if !self.safe_probe_ec() {
                    return Err(unavailable(
                        "Auto-CO requires live fan control and cool EC sensors",
                    ));
                }
                if previous.ccd_offsets().is_some()
                    && self.smu.applied.and_then(|t| t.ccd_offsets()) != previous.ccd_offsets()
                {
                    return Err(unavailable(
                        "Per-CCD Auto-CO requires confirmed offsets on the active profile",
                    ));
                }
                self.smu.ready(now)?;
                let sweep = if mode.sweeps_all_profiles() {
                    self.config
                        .profiles()
                        .into_iter()
                        .filter(|profile| {
                            matches!(profile.id.as_str(), "eco" | "office" | "smart" | "beast")
                        })
                        .collect()
                } else {
                    vec![self.config.active_profile()]
                };
                let per_ccd = previous.ccd_offsets().is_some()
                    || mode == AutoCoProbeMode::Deep && self.smu.support.per_ccd.is_supported();
                self.probe.start(
                    mode,
                    previous,
                    sweep,
                    self.smu.support.fmax.is_supported(),
                    per_ccd,
                )?;
            }
            CancelAutoCoProbe => self.interrupt_probe("Cancelled by the user.", true),
            ApplyAutoCoRecommendation => {
                return self
                    .apply_recommendation(request, params.apply_all_profiles.unwrap_or(false));
            }
            DismissAutoCoResult => self.probe.dismiss().map_err(internal)?,
            ResetCpuCoZero => {
                self.require_cpu_idle()?;
                if self.config.bios_co_takeover {
                    return Err(unavailable("BIOS controls Curve Optimizer"));
                }
                if let Some(previous) = self.stable_tuning() {
                    let mut tuning = previous;
                    tuning.use_all_core_co(0);
                    return self.apply_tuning(request, tuning, previous, None);
                }
                let mut tuning = ScenarioProfile::smart()
                    .cpu_tuning
                    .expect("managed profile");
                tuning.use_all_core_co(0);
                return self.defer(
                    request,
                    Effect::Commit {
                        next: self.config.clone(),
                        rollback: None,
                        clear_hold: true,
                        confirm_trial: false,
                    },
                    SmuOperation::CurveZero,
                );
            }
        }
        Ok(Some(ResponseDetails::EMPTY))
    }

    fn apply_recommendation(
        &mut self,
        request: &Request,
        all: bool,
    ) -> Result<Option<ResponseDetails>, IpcError> {
        let previous = self.require_tuning_idle()?;
        if previous.bios_co_takeover {
            return Err(unavailable("BIOS controls Curve Optimizer"));
        }
        let state = self.probe.state();
        if !matches!(
            state.status,
            AutoCoProbeStatus::Completed | AutoCoProbeStatus::RecoveredAfterReboot
        ) {
            return Err(unavailable("No applicable Auto-CO recommendation"));
        }
        if all && !state.profile_recommendations.is_empty() {
            let mut next = self.config.clone();
            let mut deepest: Option<CpuCcdOffsets> = None;
            let mut trial_required = false;
            for recommendation in &state.profile_recommendations {
                let Some(mut profile) = next
                    .profiles()
                    .into_iter()
                    .find(|p| p.id == recommendation.profile_id)
                else {
                    continue;
                };
                let Some(old) = profile.cpu_tuning else {
                    continue;
                };
                let mut tuning = old;
                apply_recommendation_fields(
                    &mut tuning,
                    recommendation.recommended_co,
                    recommendation.recommended_ccd_offsets,
                );
                if self.smu.support.fmax.is_supported() {
                    tuning.boost_limit_mhz = recommendation.recommended_boost_limit_mhz;
                }
                tuning = tuning.clamped();
                trial_required |= tuning.requires_curve_trial(&old);
                let offsets = offsets_for(tuning);
                deepest = Some(deepest.map_or(offsets, |prior| CpuCcdOffsets {
                    ccd0: prior.ccd0.min(offsets.ccd0),
                    ccd1: prior.ccd1.min(offsets.ccd1),
                }));
                profile.cpu_tuning = Some(tuning);
                next.store(profile);
            }
            let candidate = next.active_profile().cpu_tuning.unwrap_or(previous);
            if trial_required
                || candidate.requires_curve_trial_with_applied(&previous, self.smu.applied.as_ref())
            {
                let mut trial = candidate;
                if let Some(offsets) = deepest {
                    let current = offsets_for(candidate);
                    let offsets = CpuCcdOffsets {
                        ccd0: current.ccd0.min(offsets.ccd0),
                        ccd1: current.ccd1.min(offsets.ccd1),
                    };
                    if offsets.ccd0 == offsets.ccd1 && candidate.ccd_offsets().is_none() {
                        trial.use_all_core_co(offsets.ccd0);
                    } else {
                        trial.set_ccd_offsets(Some(offsets));
                    }
                }
                return self.begin_curve_trial(request, trial, previous, next);
            }
            return self.apply_tuning(request, candidate, previous, Some(next));
        }
        let rec = state
            .profile_recommendations
            .iter()
            .find(|rec| rec.profile_id == self.config.active_profile_id);
        let co = rec
            .and_then(|rec| rec.recommended_co)
            .or(state.recommended_co);
        let offsets = rec
            .and_then(|rec| rec.recommended_ccd_offsets)
            .or(state.recommended_ccd_offsets);
        if co.is_none() && offsets.is_none() {
            return Err(unavailable("No applicable Auto-CO recommendation"));
        }
        let mut tuning = previous;
        apply_recommendation_fields(&mut tuning, co, offsets);
        if self.smu.support.fmax.is_supported()
            && let Some(rec) = rec
        {
            tuning.boost_limit_mhz = rec.recommended_boost_limit_mhz;
        }
        self.apply_tuning(request, tuning.clamped(), previous, None)
    }

    fn apply_tuning(
        &mut self,
        request: &Request,
        tuning: CpuTuningConfig,
        previous: CpuTuningConfig,
        batch: Option<DaemonConfig>,
    ) -> Result<Option<ResponseDetails>, IpcError> {
        let next = batch.unwrap_or_else(|| self.config_with_tuning(tuning));
        if tuning.requires_curve_trial_with_applied(&previous, self.smu.applied.as_ref()) {
            return self.begin_curve_trial(request, tuning, previous, next);
        }
        let op = SmuOperation::Apply {
            tuning,
            limits_only: tuning.has_same_curve(&previous)
                && self.smu.applied.is_some()
                && request.method != IPCMethod::ResetCpuCoZero,
            allow_fallback: false,
            force_verified: false,
            boost: tuning.boost_limit_mhz != previous.boost_limit_mhz,
        };
        self.defer(
            request,
            Effect::Commit {
                next,
                rollback: Some(normal_rollback(previous)),
                clear_hold: !tuning.bios_co_takeover,
                confirm_trial: false,
            },
            op,
        )
    }

    fn begin_curve_trial(
        &mut self,
        request: &Request,
        tuning: CpuTuningConfig,
        previous: CpuTuningConfig,
        next: DaemonConfig,
    ) -> Result<Option<ResponseDetails>, IpcError> {
        if tuning.ccd_offsets().is_some() {
            self.require_fan_control(self.clock.now())?;
            if !self.safe_probe_ec() {
                return Err(unavailable(
                    "Per-CCD trials require live fan control and cool EC sensors",
                ));
            }
        }
        let previous = if let Some(fallback) = self.smu.support.all_core_fallback_co {
            let mut prior = previous;
            prior.use_all_core_co(fallback);
            prior
        } else {
            previous
        };
        self.begin_trial(
            request,
            tuning,
            previous,
            next,
            SmuOperation::tuning(tuning, false, false),
        )
    }

    fn begin_trial(
        &mut self,
        request: &Request,
        candidate: CpuTuningConfig,
        previous: CpuTuningConfig,
        next: DaemonConfig,
        operation: SmuOperation,
    ) -> Result<Option<ResponseDetails>, IpcError> {
        self.smu.ready(self.clock.now())?;
        let boot_id = self
            .boot_id
            .clone()
            .ok_or_else(|| unavailable("Unable to identify current boot"))?;
        self.trial_file
            .save(&Some(TrialJournal {
                boot_id,
                per_ccd: candidate.ccd_offsets().is_some() || previous.ccd_offsets().is_some(),
            }))
            .map_err(internal)?;
        let result = self.defer(
            request,
            Effect::Trial {
                next,
                candidate,
                previous,
            },
            operation,
        );
        if result.is_err() {
            self.trial_file
                .save(&Option::<TrialJournal>::None)
                .map_err(internal)?;
        }
        result
    }

    fn confirm_trial_config(
        &mut self,
        next: DaemonConfig,
        clear_hold: bool,
    ) -> Result<(), IpcError> {
        self.persist(next)?;
        self.smu.end_trial();
        self.trial_config = None;
        self.trial_file
            .save(&Option::<TrialJournal>::None)
            .map_err(internal)?;
        if clear_hold {
            self.probe.clear_hold().map_err(internal)?;
        }
        Ok(())
    }

    fn config_with_tuning(&self, tuning: CpuTuningConfig) -> DaemonConfig {
        let mut next = self.config.clone();
        let mut profile = next.active_profile();
        profile.cpu_tuning = Some(tuning);
        next.store(profile);
        next
    }

    fn check_custom_tuning(&self, id: &str, tuning: CpuTuningConfig) -> Result<(), IpcError> {
        let existing = self.config.profiles();
        if tuning.boost_limit_mhz.is_some()
            && !existing.iter().any(|p| {
                p.cpu_tuning
                    .is_some_and(|t| t.boost_limit_mhz == tuning.boost_limit_mhz)
            })
        {
            return Err(invalid("Verify and save a new Fmax in CPU tuning first"));
        }
        if !existing
            .iter()
            .any(|p| p.cpu_tuning.is_some_and(|t| t.has_same_curve(&tuning)))
            && (tuning.ccd_offsets().is_some() || tuning.co_all() < 0)
        {
            return Err(invalid(
                "Apply and confirm new Curve Optimizer settings in CPU tuning first",
            ));
        }
        if id == self.config.active_profile_id
            && let Some(previous) = self.stable_tuning()
        {
            if previous.boost_limit_mhz != tuning.boost_limit_mhz {
                return Err(invalid(
                    "Use setCpuBoostLimit to edit Fmax on the active profile",
                ));
            }
            if tuning.requires_curve_trial(&previous) {
                return Err(invalid(
                    "Use applyCpuTuning to trial a more negative CO on the active profile",
                ));
            }
        }
        Ok(())
    }

    fn change_profile(
        &mut self,
        request: &Request,
        next: DaemonConfig,
    ) -> Result<Option<ResponseDetails>, IpcError> {
        self.require_config_idle()?;
        let previous = self.stable_tuning();
        let desired = next
            .active_profile()
            .cpu_tuning
            .map(|t| self.with_recovery_hold(t));
        if !self.startup_boost
            && previous != desired
            && let Some(tuning) = desired
            && self.smu.ready(self.clock.now()).is_ok()
        {
            let operation = SmuOperation::Apply {
                tuning,
                limits_only: previous.is_some_and(|p| tuning.has_same_curve(&p))
                    && self.smu.applied.is_some(),
                allow_fallback: true,
                force_verified: false,
                boost: previous.and_then(|p| p.boost_limit_mhz) != tuning.boost_limit_mhz,
            };
            let rollback = previous.map(normal_rollback);
            return self.defer(
                request,
                Effect::Commit {
                    next,
                    rollback,
                    clear_hold: false,
                    confirm_trial: false,
                },
                operation,
            );
        }
        self.persist(next)?;
        Ok(Some(ResponseDetails::EMPTY))
    }

    fn select_auto(&mut self) -> Result<(), IpcError> {
        self.interrupt_tuning("Factory EC control selected.", false);
        self.thermal.clear_manual_fan();
        self.thermal.cancel_turbo_blast();
        self.thermal.reset_control_state();
        self.thermal.observe_only = true;
        if self
            .fan
            .snapshot()
            .is_ok_and(|raw| raw.stateFlags & kFanStateAdminRevoked != 0)
        {
            self.thermal.mark_admin_revoked();
        }
        let result = self.fan.release_auto();
        self.fan_owned = false;
        self.latest.last_io_return = result
            .as_ref()
            .err()
            .and_then(DriverError::code)
            .unwrap_or(0);
        if self.latest.last_io_return == FAN_ADMIN_REVOKED_RETURN {
            self.thermal.mark_admin_revoked();
        }
        self.reset_telemetry();
        self.latest.action = FanControlAction::ReleaseAuto;
        self.latest.reason = "factory EC control".into();
        self.latest.requested_rpm = FanRPM::default();
        let mut next = self.config.clone();
        next.active_profile_id = "auto".into();
        self.startup_boost = true;
        if let Err(error) = self.persist(next) {
            self.config.active_profile_id = "auto".into();
            self.status_error = Some(error.message.clone());
            return Err(error);
        }
        result.map_err(|error| unavailable(format!("Factory profile selected. {error}")))
    }

    fn persist(&mut self, mut next: DaemonConfig) -> Result<(), IpcError> {
        next.cooperative = next.cooperative.clamped();
        let before = self.config.active_profile();
        let after = next.active_profile();
        if self.config != next {
            let cost = encode_json(&next).map_err(internal)?.len()
                + encode_json(&next.profiles()).map_err(internal)?.len();
            if cost >= MAX_FRAME_BYTES - 16_384 {
                return Err(invalid("Profile settings exceed the IPC frame capacity"));
            }
            self.config_file.save(&next).map_err(internal)?;
            self.config = next;
        }
        if before.id != after.id {
            self.thermal.clear_manual_fan();
            self.thermal.cancel_turbo_blast();
        }
        self.thermal.observe_only = self.options.observe || after.is_factory_auto();
        self.thermal.configure(
            &after,
            self.latest.fan_limits.unwrap_or(FanLimits::REFERENCE),
        );
        if after.is_factory_auto() {
            self.smu.applied = None;
        } else if before.cpu_tuning != after.cpu_tuning {
            self.smu_refresh_at = 0.0;
        }
        Ok(())
    }

    fn defer(
        &mut self,
        request: &Request,
        effect: Effect,
        operation: SmuOperation,
    ) -> Result<Option<ResponseDetails>, IpcError> {
        let request = Request {
            peer: request.peer,
            id: request.id.clone(),
            method: request.method,
        };
        self.submit(
            operation,
            Purpose::Rpc(Box::new(PendingRpc { request, effect })),
            self.clock.now(),
        )?;
        Ok(None)
    }

    pub(super) fn finish_rpc(&mut self, pending: PendingRpc, completion: Completion) {
        let rollback = pending.effect.rollback();
        let result = match completion.result {
            Ok(applied) => match pending.effect {
                Effect::Readback => Ok(ResponseDetails {
                    readback: applied.readback,
                    gpu: None,
                }),
                Effect::TestBoost { .. } => Ok(ResponseDetails::EMPTY),
                Effect::Trial {
                    next,
                    candidate,
                    previous,
                } => {
                    self.smu.start_trial(
                        self.clock.now(),
                        self.clock.wall(),
                        self.config.active_profile_id.clone(),
                        candidate,
                        previous,
                    );
                    self.trial_config = Some(next);
                    Ok(ResponseDetails::EMPTY)
                }
                Effect::Commit {
                    next,
                    clear_hold,
                    confirm_trial,
                    ..
                } => {
                    let result = if confirm_trial {
                        self.confirm_trial_config(next, clear_hold)
                    } else {
                        self.persist(next).and_then(|()| {
                            if clear_hold {
                                self.probe.clear_hold().map_err(internal)
                            } else {
                                Ok(())
                            }
                        })
                    };
                    result.map(|()| ResponseDetails::EMPTY)
                }
            },
            Err(error) => Err(error),
        };
        if let Err(error) = &result {
            self.tuning_error = Some(error.message.clone());
            if let Some(rollback) = rollback {
                self.smu.end_trial();
                self.trial_config = None;
                self.rollback = Some(rollback);
                self.smu_at = 0.0;
            }
        } else {
            self.tuning_error = None;
        }
        let peer = pending.request.peer;
        self.replies
            .push((peer, self.response(pending.request, result)));
    }

    pub(super) fn cancel_trial(&mut self, reason: &str) {
        let mut rollback = self.smu.end_trial().as_ref().map(trial_rollback);
        let starts_trial = matches!(&self.operation, Some(Purpose::Rpc(pending))
            if matches!(pending.effect, Effect::Trial { .. } | Effect::Commit { confirm_trial: true, .. }));
        if starts_trial {
            rollback = self.cancel_current(reason).or(rollback);
        }
        if rollback.is_some() {
            self.trial_config = None;
            self.rollback = rollback;
            self.smu_at = 0.0;
        }
    }

    fn cancel_current(&mut self, reason: &str) -> Option<Rollback> {
        let operation = self.operation.take();
        self.smu.interrupt();
        if let Some(Purpose::Rpc(pending)) = operation {
            let rpc = *pending;
            self.replies.push((
                rpc.request.peer,
                self.response(rpc.request, Err(unavailable(reason))),
            ));
            rpc.effect.rollback()
        } else {
            None
        }
    }

    fn interrupt_probe(&mut self, reason: &str, restore_boost: bool) {
        if self.probe.busy() {
            self.probe.interrupt(&mut self.smu, reason, restore_boost);
            if matches!(self.operation, Some(Purpose::Probe)) {
                self.operation = None;
            }
        }
    }

    pub(super) fn interrupt_tuning(&mut self, reason: &str, restore_boost: bool) {
        self.interrupt_probe(reason, restore_boost);
        self.cancel_trial(reason);
        if let Some(rollback) = self.cancel_current(reason) {
            self.rollback = Some(rollback);
            self.smu_at = 0.0;
        }
        if !restore_boost && let Some(rollback) = &mut self.rollback {
            rollback.tuning.boost_limit_mhz = None;
        }
    }

    pub(super) fn check_tuning_safety(&mut self) {
        if self.safe_probe_ec() && !self.smu.inhibited() {
            return;
        }
        if self.probe.is_testing() {
            self.interrupt_probe(
                "Fan, sensor, or SMU availability interrupted the probe.",
                true,
            );
        }
        let per_ccd_trial = self
            .smu
            .trial()
            .is_some_and(|trial| trial.candidate.ccd_offsets().is_some())
            || matches!(&self.operation, Some(Purpose::Rpc(pending)) if matches!(&pending.effect,
                Effect::Trial { candidate, .. } if candidate.ccd_offsets().is_some()));
        if per_ccd_trial || self.smu.inhibited() {
            self.cancel_trial("Fan, sensor, or SMU availability interrupted the trial.");
        }
    }

    fn safe_probe_ec(&self) -> bool {
        self.fan_owned
            && self.healthy_ec(self.clock.now())
            && self.thermal.fault_latched().is_none()
            && !self.latest.thermal_fuse_active
            && self.latest.ec_cpu_c.is_some_and(|c| c < 92.0)
            && self.latest.effective_gpu_c.is_some_and(|c| c < 88.0)
    }

    fn healthy_ec(&self, now: f64) -> bool {
        self.ec_plausible
            && !self.thermal.admin_revoked()
            && !self.latest.full_speed
            && self.latest.driver_error.is_none()
            && self.latest.driver_flags & BAD_FAN_FLAGS == 0
            && self
                .ec_at
                .is_some_and(|at| now - at <= self.thermal.smoothing().stale_timeout_sec)
    }

    fn require_fan_control(&self, now: f64) -> Result<FanLimits, IpcError> {
        self.latest
            .fan_limits
            .filter(|_| {
                !self.config.active_profile().is_factory_auto()
                    && self.thermal.fault_latched().is_none()
                    && self.healthy_ec(now)
            })
            .ok_or_else(|| unavailable("Managed fan control is unavailable"))
    }

    fn require_config_idle(&self) -> Result<(), IpcError> {
        if matches!(self.operation, Some(Purpose::Rpc(_)))
            || self.probe.busy()
            || self.rollback.is_some()
            || self.smu.trial().is_some()
        {
            return Err(unavailable("A profile or CPU tuning change is in progress"));
        }
        Ok(())
    }

    fn require_cpu_idle(&self) -> Result<(), IpcError> {
        if self.probe.busy()
            || self.startup_boost
            || self.rollback.is_some()
            || self.operation.is_some()
            || self.smu.trial().is_some()
        {
            return Err(unavailable(
                "A CPU tuning operation, recovery, or trial is in progress",
            ));
        }
        Ok(())
    }

    fn require_tuning_idle(&self) -> Result<CpuTuningConfig, IpcError> {
        self.require_cpu_idle()?;
        self.stable_tuning()
            .ok_or_else(|| unavailable("Select a managed profile to tune the CPU"))
    }

    fn find_profile(&self, id: &str) -> Result<ScenarioProfile, IpcError> {
        self.config
            .profiles()
            .into_iter()
            .find(|profile| profile.id == id)
            .ok_or_else(|| invalid("Unknown profile"))
    }
}

fn trial_rollback(trial: &TrialModeState) -> Rollback {
    Rollback {
        tuning: trial.previous,
        clear_trial_journal: true,
        force_verified_co: trial.candidate.ccd_offsets().is_some(),
    }
}

fn normal_rollback(tuning: CpuTuningConfig) -> Rollback {
    Rollback {
        tuning,
        clear_trial_journal: false,
        force_verified_co: false,
    }
}

fn builtin(id: &str) -> bool {
    matches!(id, "eco" | "office" | "smart" | "beast" | "auto")
}
fn invalid(message: &str) -> IpcError {
    IpcError::invalid_parameters(message)
}
fn unavailable(message: impl Into<String>) -> IpcError {
    IpcError::unavailable(message)
}
fn internal(error: impl std::fmt::Display) -> IpcError {
    IpcError {
        code: -32603,
        message: error.to_string(),
        data: None,
    }
}

fn duration(seconds: Option<f64>) -> Result<Option<f64>, IpcError> {
    if seconds.is_some_and(|sec| !sec.is_finite() || sec <= 0.0 || sec > f64::from(i32::MAX)) {
        return Err(invalid(
            "Duration must be positive and representable in seconds",
        ));
    }
    Ok(seconds)
}

fn offsets_for(tuning: CpuTuningConfig) -> CpuCcdOffsets {
    tuning.ccd_offsets().unwrap_or(CpuCcdOffsets {
        ccd0: tuning.co_all(),
        ccd1: tuning.co_all(),
    })
}

fn apply_recommendation_fields(
    tuning: &mut CpuTuningConfig,
    co: Option<i64>,
    offsets: Option<CpuCcdOffsets>,
) {
    if let Some(offsets) = offsets {
        tuning.set_ccd_offsets(Some(offsets));
    } else if let Some(co) = co {
        tuning.use_all_core_co(co);
    }
}
