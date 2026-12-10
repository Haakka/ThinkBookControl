mod rpc;

use crate::{
    autoco::{AutoCoRunner, BenchmarkBackend, CpuStressBenchmark},
    backend::{
        Clock, FanBackend, GpuBackend, HelperBackend, LiveFan, LiveGpu, LivePower, LiveRapl,
        PowerBackend, RaplBackend, SystemClock,
    },
    gpu::GpuPoller,
    helper::TrustedHelpers,
    legacy::{FIRMWARE_FIELDS, legacy_status},
    persistence::{AtomicJSONFile, Recovered, prepare_directory},
    smu::{BOOT_GRACE_SEC, SKIP_PATH, SmuBoostLimit, SmuController, SmuOperation, TrialJournal},
    socket::{ClientRequest, SocketServer},
};
use std::{
    collections::HashSet,
    io,
    path::PathBuf,
    sync::{
        Arc,
        mpsc::{self, SyncSender},
    },
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};
use tb_core::{
    CooperativeController, CooperativeDecision, CooperativeInput, EcReading, RaplPowerCalculator,
    RaplSample, SensorSanitizer, ThermalController, ThermalSample,
};
use tb_protocol::*;
use tb_sys::*;

const FAN_LEASE_MS: u32 = 5000;
const BAD_FAN_FLAGS: u32 = kFanStateOffline | kFanStateRestorePending | kFanStateAdminRevoked;

#[derive(Clone)]
pub struct DaemonOptions {
    pub observe: bool,
    pub read_only: bool,
    pub write_legacy: bool,
    pub config_directory: PathBuf,
    pub legacy_path: PathBuf,
    pub socket_path: PathBuf,
    pub skip_path: PathBuf,
    pub owner: u32,
    pub boot_grace_sec: f64,
}

impl Default for DaemonOptions {
    fn default() -> Self {
        Self {
            observe: false,
            read_only: false,
            write_legacy: true,
            config_directory: DaemonConfig::DIRECTORY.into(),
            legacy_path: DaemonConfig::LEGACY_STATUS_PATH.into(),
            socket_path: SOCKET_PATH.into(),
            skip_path: SKIP_PATH.into(),
            owner: 0,
            boot_grace_sec: BOOT_GRACE_SEC,
        }
    }
}

pub struct Backends {
    pub fan: Box<dyn FanBackend>,
    pub rapl: Box<dyn RaplBackend>,
    pub gpu: Box<dyn GpuBackend>,
    pub helper: Arc<dyn HelperBackend>,
    pub power: Box<dyn PowerBackend>,
    pub clock: Box<dyn Clock>,
    pub benchmark: Arc<dyn BenchmarkBackend>,
}

impl Backends {
    pub fn live(options: &DaemonOptions) -> Self {
        let power = if options.read_only {
            LivePower::default()
        } else {
            LivePower::start()
        };
        Self {
            fan: Box::<LiveFan>::default(),
            rapl: Box::<LiveRapl>::default(),
            gpu: Box::<LiveGpu>::default(),
            helper: Arc::new(TrustedHelpers::new(options.config_directory.clone())),
            power: Box::new(power),
            clock: Box::new(SystemClock),
            benchmark: Arc::new(CpuStressBenchmark),
        }
    }
}

struct StatusWriter {
    queue: Option<SyncSender<LegacyStatus>>,
    errors: mpsc::Receiver<Result<(), String>>,
    thread: Option<JoinHandle<()>>,
}

impl StatusWriter {
    fn start(file: AtomicJSONFile) -> io::Result<Self> {
        let (queue, messages) = mpsc::sync_channel::<LegacyStatus>(1);
        let (report, errors) = mpsc::sync_channel(1);
        let thread = thread::Builder::new()
            .name("legacy-status".into())
            .spawn(move || {
                while let Ok(status) = messages.recv() {
                    let result = file.save(&status).map_err(|e| e.to_string());
                    let _ = report.try_send(result);
                }
            })?;
        Ok(Self {
            queue: Some(queue),
            errors,
            thread: Some(thread),
        })
    }
}

impl Drop for StatusWriter {
    fn drop(&mut self) {
        self.queue.take();
        if let Some(thread) = self.thread.take() {
            let _ = thread.join();
        }
    }
}

#[derive(Clone, Copy)]
struct Rollback {
    tuning: CpuTuningConfig,
    clear_trial_journal: bool,
    force_verified_co: bool,
}

enum Purpose {
    StartupBoost,
    Rollback,
    Background { cooperative: bool },
    Probe,
    Rpc(Box<rpc::PendingRpc>),
}

pub struct ControlDaemon {
    options: DaemonOptions,
    config: DaemonConfig,
    config_file: AtomicJSONFile,
    trial_file: AtomicJSONFile,
    status_file: AtomicJSONFile,
    status_writer: Option<StatusWriter>,
    clock: Box<dyn Clock>,
    boot_id: Option<String>,
    fan: Box<dyn FanBackend>,
    power: Box<dyn PowerBackend>,
    rapl_backend: Box<dyn RaplBackend>,
    gpu: GpuPoller,
    smu: SmuController,
    probe: AutoCoRunner,
    thermal: ThermalController,
    cooperative: CooperativeController,
    rapl: RaplPowerCalculator,
    sanitizer: SensorSanitizer,
    latest: TelemetrySnapshot,
    health: DaemonHealth,
    started: f64,
    last_tick: Option<(f64, f64)>,
    previous_sweep: Option<u64>,
    latest_ec: EcReading,
    ec_plausible: bool,
    ec_at: Option<f64>,
    fan_owned: bool,
    read_failures: i64,
    write_failures: i64,
    reconnect_step: usize,
    reconnect_at: f64,
    rapl_retry_at: f64,
    smu_at: f64,
    smu_refresh_at: f64,
    capabilities_probed: bool,
    restore_coop: bool,
    startup_boost: bool,
    rollback: Option<Rollback>,
    operation: Option<Purpose>,
    trial_config: Option<DaemonConfig>,
    sleeping: bool,
    sleep_ack: Option<(Instant, SyncSender<()>)>,
    stopping: bool,
    replies: Vec<(u64, IpcResponse)>,
    status_error: Option<String>,
    tuning_error: Option<String>,
}

impl ControlDaemon {
    pub fn new(options: DaemonOptions, backends: Backends) -> io::Result<Self> {
        let active = !options.observe && !options.read_only;
        if active {
            prepare_directory(&options.config_directory, options.owner)?;
        }
        let private =
            |name| AtomicJSONFile::private(options.config_directory.join(name), options.owner);
        let config_file = private("control-config.json");
        let trial_file = private("co-trial-state.json");
        let status_path =
            if options.legacy_path == std::path::Path::new(DaemonConfig::LEGACY_STATUS_PATH) {
                PathBuf::from("/private/tmp/thinkbook-thermald-status.json")
            } else {
                options.legacy_path.clone()
            };
        let status_file = AtomicJSONFile::legacy(status_path, options.owner);

        let Recovered { value, warning, .. } = if active {
            config_file.load_with_recovery::<DaemonConfig>()?
        } else {
            config_file
                .load_read_only()
                .unwrap_or_else(|error| Recovered {
                    value: DaemonConfig::default(),
                    warning: Some(error.to_string()),
                    used_default: true,
                })
        };
        let mut config = value;
        validate_profiles(&mut config);
        let profile = config.active_profile();
        let mut thermal = ThermalController::new(
            FanLimits::REFERENCE,
            profile.smoothing.clone(),
            options.observe || profile.is_factory_auto(),
        );
        thermal.configure(&profile, FanLimits::REFERENCE);
        let boot_id = backends.clock.boot_id();
        let started = backends.clock.now();
        let mut probe = AutoCoRunner::new(
            private("co-probe-state.json"),
            boot_id.clone(),
            backends.benchmark,
            !active,
        )?;
        let smu = SmuController::new(
            backends.helper.clone(),
            options.skip_path.clone(),
            options.boot_grace_sec,
            SmuBoostLimit::new(private("fmax-restore.json"), boot_id.clone()),
        )?;
        let mut rollback = None;
        if active {
            let pending = trial_file.load_with_recovery::<Option<TrialJournal>>()?;
            if pending.value.is_some() || pending.warning.is_some() {
                if pending.warning.is_some()
                    || pending.value.as_ref().is_none_or(|record| {
                        Some(&record.boot_id) == boot_id.as_ref() || boot_id.is_none()
                    })
                {
                    let mut safe = profile.cpu_tuning.unwrap_or_else(|| {
                        ScenarioProfile::smart()
                            .cpu_tuning
                            .expect("managed profile")
                    });
                    safe.use_all_core_co(0);
                    safe.bios_co_takeover = false;
                    safe.boost_limit_mhz = None;
                    rollback = Some(Rollback {
                        tuning: safe,
                        clear_trial_journal: true,
                        force_verified_co: pending.warning.is_some()
                            || pending.value.as_ref().is_some_and(|record| record.per_ccd),
                    });
                } else {
                    trial_file.save(&Option::<TrialJournal>::None)?;
                }
                probe.hold_at_zero()?;
            }
            probe.reconcile_at_startup(profile.cpu_tuning.map(|mut tuning| {
                // A restart restores the firmware ceiling before reapplying any profile cap.
                tuning.boost_limit_mhz = None;
                tuning
            }))?;
        }
        let latest = TelemetrySnapshot {
            timestamp: backends.clock.wall(),
            profile_id: profile.id,
            observe_only: options.observe,
            ..TelemetrySnapshot::default()
        };
        Ok(Self {
            options,
            config,
            config_file,
            trial_file,
            status_file,
            status_writer: None,
            clock: backends.clock,
            boot_id,
            fan: backends.fan,
            power: backends.power,
            rapl_backend: backends.rapl,
            gpu: GpuPoller::new(backends.gpu, backends.helper)?,
            smu,
            probe,
            thermal,
            cooperative: CooperativeController::default(),
            rapl: RaplPowerCalculator::default(),
            sanitizer: SensorSanitizer::default(),
            latest,
            health: DaemonHealth {
                config_recovered_warning: warning,
                ..DaemonHealth::default()
            },
            started,
            last_tick: None,
            previous_sweep: None,
            latest_ec: EcReading::default(),
            ec_plausible: false,
            ec_at: None,
            fan_owned: false,
            read_failures: 0,
            write_failures: 0,
            reconnect_step: 0,
            reconnect_at: 0.0,
            rapl_retry_at: 0.0,
            smu_at: 0.0,
            smu_refresh_at: 0.0,
            capabilities_probed: false,
            restore_coop: false,
            startup_boost: active,
            rollback,
            operation: None,
            trial_config: None,
            sleeping: false,
            sleep_ack: None,
            stopping: false,
            replies: Vec::new(),
            status_error: None,
            tuning_error: None,
        })
    }

    pub fn status(&self) -> TelemetrySnapshot {
        let mut status = self.latest.clone();
        status.profile_id.clone_from(&self.config.active_profile_id);
        status.cpu_tuning = self.stable_tuning();
        status.cpu_power_limits = self.smu.applied.map(power_limits);
        status.cpu_boost.clone_from(&self.smu.boost);
        status.cpu_tuning_support = Some(self.smu.support.clone());
        status.cpu_tuning_error = self.tuning_error.clone().or_else(|| {
            self.smu
                .inhibited()
                .then(|| format!("CPU tuning paused by {}", self.options.skip_path.display()))
        });
        status.manual_fan = self.thermal.manual_fan().cloned();
        status.turbo_blast = self.thermal.turbo_blast().cloned();
        status.trial_mode = self.smu.trial().cloned();
        status.auto_co_probe = self.probe.state().clone();
        status.fault_latched = self.thermal.fault_latched().map(str::to_owned);
        status.admin_revoked = self.thermal.admin_revoked();
        status.health = self.health.clone();
        status
    }

    pub fn run_once(&mut self) -> io::Result<Vec<u8>> {
        self.tick_inner(true);
        let status = self.status();
        let legacy = self.make_legacy(&status);
        if self.options.write_legacy {
            self.status_file.save(&legacy)?;
        }
        tb_protocol::pretty_json(&legacy).map_err(io::Error::from)
    }

    pub fn run(&mut self, socket: &mut SocketServer, stop: impl Fn() -> bool) -> io::Result<()> {
        if self.options.write_legacy {
            self.status_writer = Some(StatusWriter::start(self.status_file.clone())?);
        }
        let mut due = self.clock.now();
        let result = (|| {
            while !stop() {
                self.service();
                let now = self.clock.now();
                if now >= due {
                    if !self.sleeping {
                        self.tick();
                        let status = self.status();
                        socket.publish(&status);
                        if let Some(writer) = &self.status_writer {
                            if let Ok(result) = writer.errors.try_recv() {
                                self.status_error = result.err();
                            }
                            if let Some(queue) = &writer.queue {
                                let _ = queue.try_send(self.make_legacy(&status));
                            }
                        }
                    }
                    due += ((now - due).floor() + 1.0).max(1.0);
                }
                for (peer, response) in self.take_replies() {
                    socket.reply(peer, response);
                }
                let wait = (due - self.clock.now()).clamp(0.0, 0.025);
                for request in socket.poll(Duration::from_secs_f64(wait))? {
                    if let Some((peer, response)) = self.dispatch(request) {
                        socket.reply(peer, response);
                    }
                }
            }
            Ok(())
        })();
        socket.close_endpoint();
        self.shutdown();
        self.status_writer.take();
        result
    }

    pub fn tick(&mut self) {
        self.tick_inner(self.options.read_only);
    }

    fn tick_inner(&mut self, read_only: bool) {
        let now = self.clock.now();
        let wall = self.clock.wall();
        if let Some((prev, old_wall)) = self.last_tick
            && (now - prev > 10.0 || !(0.0..=10_000.0).contains(&(wall.as_f64() - old_wall)))
        {
            self.interrupt_tuning("System time or wake interrupted the operation.", true);
            self.gpu.set_paused(true);
            self.wake();
        }
        self.last_tick = Some((now, wall.as_f64()));
        self.health.tick_count += 1;
        let profile = self.config.active_profile();
        let mut status = TelemetrySnapshot {
            timestamp: wall,
            profile_id: profile.id.clone(),
            observe_only: self.options.observe,
            ..TelemetrySnapshot::default()
        };
        let distinct = self.read_fans(&mut status, &profile, now);
        self.gpu.poll(now, read_only);
        let gpu_at = self.gpu.populate(
            &mut status,
            &mut self.sanitizer,
            now,
            profile.smoothing.stale_timeout_sec,
        );
        self.read_rapl(&mut status, now);
        status.power_source = self.power.source();

        self.thermal.expire_overrides(now);
        let mut sample = ThermalSample {
            now,
            ec_cpu_c: status.ec_cpu_c,
            ec_gpu_c: status.ec_gpu_c,
            nvrm_gpu_c: status.nvrm_gpu_c,
            measured_rpm: [status.fan1_rpm, status.fan2_rpm],
            full_speed: status.full_speed,
            driver_flags: status.driver_flags,
            counts_toward_warmup: distinct,
            ..ThermalSample::default()
        };
        let coop = self.cooperative_decision(&status, sample, profile, gpu_at, read_only);
        sample.feedforward_rpm = coop.feedforward_rpm;
        sample.shared_heatsink_delta_override_rpm = coop.shared_heatsink_delta_override_rpm;
        let mut decision = self.thermal.step(sample);
        if !self.options.observe && !read_only {
            if decision.action == FanControlAction::Set {
                match self.fan.set_targets(
                    decision.targets.fan1 as u32,
                    decision.targets.fan2 as u32,
                    FAN_LEASE_MS,
                ) {
                    Ok(()) => {
                        self.fan_owned = true;
                        self.write_failures = 0;
                        self.reconnect_step = 0;
                    }
                    Err(error) if error.code() == Some(FAN_ADMIN_REVOKED_RETURN) => {
                        self.thermal.mark_admin_revoked();
                        self.fan_owned = false;
                        decision.action = FanControlAction::Observe;
                        decision.targets = FanRPM::default();
                        decision.reason = "admin-revoked by operator".into();
                        status.last_io_return = FAN_ADMIN_REVOKED_RETURN;
                    }
                    Err(error) => {
                        self.write_failures += 1;
                        self.thermal.reset_control_state();
                        self.release_lease();
                        self.note_reconnect(now);
                        status.last_io_return = error.code().unwrap_or(0);
                        status.driver_error = Some(format!("Unable to renew fan lease ({error})"));
                        decision.action = FanControlAction::ReleaseAuto;
                        decision.targets = FanRPM::default();
                    }
                }
            } else if self.fan_owned || decision.action == FanControlAction::ReleaseAuto {
                self.release_lease();
            }
        }
        status.action = decision.action;
        status.requested_rpm = decision.targets;
        status.reason = status.driver_error.clone().unwrap_or(decision.reason);
        status.effective_gpu_c = decision.effective_gpu_c;
        status.thermal_fuse_active = decision.thermal_fuse_active;
        status.cooperative = coop.status.clone();
        if decision.action != FanControlAction::Set || status.driver_error.is_some() {
            status.cooperative.gpu_power_feedforward_rpm = 0;
            status.cooperative.fan1_feedforward_rpm = 0;
            status.cooperative.fan2_feedforward_rpm = 0;
            status.cooperative.effective_shared_delta_rpm = None;
        }
        self.latest = status;
        if !read_only && !self.options.observe {
            self.check_tuning_safety();
            self.probe.sample(&self.latest);
            self.maintain_smu(coop, now);
        }
        self.update_health(now);
    }

    fn read_fans(
        &mut self,
        status: &mut TelemetrySnapshot,
        profile: &ScenarioProfile,
        now: f64,
    ) -> bool {
        self.ec_at = None;
        if now < self.reconnect_at {
            status.driver_error = Some("Waiting to reconnect to the fan driver".into());
            return false;
        }
        let readings = (|| {
            if self.read_failures >= 3 || self.write_failures >= 3 {
                self.health.fan_reconnect_count += 1;
                self.fan.reconnect()?;
                self.previous_sweep = None;
                self.sanitizer.reset();
                self.gpu.reset_temperature_history();
                self.thermal.reset_control_state();
            }
            Ok::<_, DriverError>((self.fan.limits()?, self.fan.snapshot()?))
        })();
        let (limits, raw) = match readings {
            Ok(readings) => readings,
            Err(error) => {
                self.read_failures += 1;
                self.note_reconnect(now);
                self.release_lease();
                self.thermal.reset_control_state();
                status.last_io_return = error.code().unwrap_or(0);
                status.driver_error = Some(error.to_string());
                return false;
            }
        };
        self.read_failures = 0;
        if self.write_failures >= 3 {
            self.write_failures = 0;
        }
        if self.write_failures == 0 {
            self.reconnect_step = 0;
        }
        let limits = FanLimits {
            minimum: FanRPM::new(limits.minRPM[0].into(), limits.minRPM[1].into()),
            maximum: FanRPM::new(limits.maxRPM[0].into(), limits.maxRPM[1].into()),
        };
        self.thermal.configure(profile, limits);
        status.fan_limits = Some(limits);
        status.driver_flags = raw.stateFlags;
        status.lease_remaining_ms = raw.leaseRemainingMs;
        status.restore_count = raw.restoreCount;
        status.restore_error_mask = raw.restoreErrorMask;
        if self.fan_owned && raw.stateFlags & kFanStateOwned == 0 {
            self.fan_owned = false;
            self.thermal.reset_control_state();
        }
        let value = |index: u32| {
            raw.values
                .get(index as usize)
                .copied()
                .filter(|_| raw.validMask & (1_u32 << index) != 0)
                .map(i64::from)
        };
        status.full_speed =
            value(kValFullSpeed) == Some(1) || raw.stateFlags & kFanStateFullSpeedBlocked != 0;
        let sample_at = raw.sampleEndNs as f64 / 1e9;
        let now = now.max(self.clock.now());
        if raw.sampleEndNs == 0
            || sample_at > now
            || now - sample_at > profile.smoothing.stale_timeout_sec
        {
            self.health.stale_ec_sweeps += 1;
            return false;
        }
        let distinct = self.previous_sweep != Some(raw.sampleEndNs);
        if distinct {
            self.previous_sweep = Some(raw.sampleEndNs);
            let readings = EcReading {
                cpu_c: value(kValEcCpuTemp).map(|v| v as f64),
                gpu_c: value(kValEcGpuTemp).map(|v| v as f64),
                skin_c: value(kValEcCpuSkinTemp).map(|v| v as f64),
                fan1_rpm: value(kValFan1Rpm),
                fan2_rpm: value(kValFan2Rpm),
            };
            self.ec_plausible = [readings.cpu_c, readings.gpu_c]
                .into_iter()
                .all(|v| v.is_some_and(|v| SensorSanitizer::DIE_TEMPERATURE_RANGE.contains(&v)))
                && [readings.fan1_rpm, readings.fan2_rpm]
                    .into_iter()
                    .all(|v| v.is_some_and(|v| SensorSanitizer::FAN_RPM_RANGE.contains(&v)));
            self.latest_ec = self.sanitizer.sanitize_ec(readings);
        } else {
            self.health.duplicate_ec_sweeps += 1;
        }
        status.ec_cpu_c = self.latest_ec.cpu_c;
        status.ec_gpu_c = self.latest_ec.gpu_c;
        status.ec_cpu_skin_c = self.latest_ec.skin_c;
        status.fan1_rpm = self.latest_ec.fan1_rpm;
        status.fan2_rpm = self.latest_ec.fan2_rpm;
        if status.ec_cpu_c.is_some() && status.ec_gpu_c.is_some() {
            self.ec_at = Some(sample_at);
        }
        for (name, index) in FIRMWARE_FIELDS {
            if let Some(value) = value(index) {
                status.firmware_limits.insert(name.into(), value);
            }
        }
        distinct && self.ec_plausible
    }

    fn note_reconnect(&mut self, now: f64) {
        const DELAY: [f64; 4] = [2.0, 5.0, 10.0, 30.0];
        if self.read_failures >= 3 || self.write_failures >= 3 {
            self.reconnect_at = now + DELAY[self.reconnect_step];
            self.reconnect_step = (self.reconnect_step + 1).min(DELAY.len() - 1);
        }
    }

    fn read_rapl(&mut self, status: &mut TelemetrySnapshot, now: f64) {
        if now < self.rapl_retry_at {
            return;
        }
        match self.rapl_backend.read() {
            Ok((unit, energy, timestamp)) => {
                self.health.rapl_available = true;
                status.cpu_package_power_raw_w = self
                    .rapl
                    .update(RaplSample::from_registers(unit, energy, timestamp));
                status.cpu_package_power_w =
                    self.sanitizer.sanitize_rapl(status.cpu_package_power_raw_w);
            }
            Err(_) => {
                self.health.rapl_available = false;
                self.rapl.reset();
                self.rapl_backend.close();
                self.rapl_retry_at = now + 5.0;
            }
        }
    }

    fn cooperative_decision(
        &mut self,
        status: &TelemetrySnapshot,
        sample: ThermalSample,
        mut profile: ScenarioProfile,
        gpu_at: Option<f64>,
        read_only: bool,
    ) -> CooperativeDecision {
        profile.cpu_tuning = self.stable_tuning();
        self.cooperative.step(
            &CooperativeInput {
                now: sample.now,
                config: self.config.cooperative,
                profile,
                power_source: status.power_source,
                ec_cpu_c: status.ec_cpu_c,
                effective_gpu_c: sample.effective_gpu_c(),
                ec_cpu_skin_c: status.ec_cpu_skin_c,
                gpu_p_state: status
                    .gpu_p_state
                    .as_ref()
                    .and_then(|text| text.strip_prefix('P')?.parse().ok()),
                cpu_package_power_w: status.cpu_package_power_w,
                gpu_power_w: status.gpu_power_w,
                gpu_power_avg_w: status.gpu_power_avg_w,
                gpu_power_limit_w: status.gpu_power_limit_w,
                gpu_util_pct: status.gpu_util_pct,
                gpu_throttle_reasons: status.gpu_throttle_reasons,
                gpu_power_fresh: gpu_at.is_some(),
                gpu_power_sample_at: gpu_at,
                ec_cross_spl_w: status.firmware_limits.get("cpu_cross_spl_w").copied(),
                observe_only: self.options.observe || read_only || self.sleeping,
                auto_co_busy: self.probe.busy(),
                smu_trial_active: self.smu.trial().is_some(),
                smu_inhibited: self.smu.ready(sample.now).is_err()
                    || self.startup_boost
                    || self.rollback.is_some()
                    || self.thermal.admin_revoked()
                    || self.thermal.fault_latched().is_some()
                    || sample.full_speed
                    || sample.driver_flags & BAD_FAN_FLAGS != 0,
                is_emergency: self.thermal.is_emergency(sample),
                is_turbo_blast: self.thermal.turbo_blast().is_some(),
                is_manual_fan: self.thermal.manual_fan().is_some(),
                current_applied_smu: self.smu.applied,
            },
            !read_only
                && self.operation.is_none()
                && !self.restore_coop
                && self.smu.applied.is_some()
                && status.ec_cpu_c.is_some()
                && status.ec_gpu_c.is_some(),
        )
    }

    fn maintain_smu(&mut self, decision: CooperativeDecision, now: f64) {
        self.restore_coop |= decision.should_restore_base_profile;
        let Some(base) = self.stable_tuning() else {
            self.restore_coop = false;
            return;
        };
        if self.operation.is_some()
            || self.startup_boost
            || self.probe.busy()
            || self.rollback.is_some()
            || self.smu.trial().is_some()
            || now < self.smu_at
            || self.smu.ready(now).is_err()
            || !self.fan_owned
            || self.latest.driver_error.is_some()
            || self.latest.action != FanControlAction::Set
        {
            return;
        }
        if !self.capabilities_probed {
            if self
                .submit(
                    SmuOperation::Readback,
                    Purpose::Background { cooperative: false },
                    now,
                )
                .is_ok()
            {
                self.capabilities_probed = true;
            }
            return;
        }
        let mut target = decision.recommended_smu_limits;
        if self.restore_coop {
            if let Some(applied) = self
                .smu
                .applied
                .filter(|applied| power_limits(*applied) != power_limits(base))
            {
                target = self.cooperative.restore_base_profile(base, applied, now);
                if target.is_none() {
                    return;
                }
            } else {
                self.restore_coop = false;
            }
        }
        if let Some(tuning) = target {
            let operation = SmuOperation::Apply {
                tuning,
                limits_only: true,
                allow_fallback: false,
                force_verified: false,
                boost: false,
            };
            let _ = self.submit(operation, Purpose::Background { cooperative: true }, now);
        } else if now >= self.smu_refresh_at {
            let mut tuning = base;
            if self.config.cooperative.enabled
                && let Some(applied) = self.smu.applied
            {
                tuning.stapm_w = applied.stapm_w;
                tuning.slow_w = applied.slow_w;
                tuning.fast_w = applied.fast_w;
                tuning.tctl_c = applied.tctl_c;
            }
            let boost = self.smu.support.fmax != SmuCapability::Unsupported;
            if self
                .submit(
                    SmuOperation::tuning(tuning, boost, true),
                    Purpose::Background { cooperative: false },
                    now,
                )
                .is_ok()
            {
                self.smu_refresh_at = now + 30.0;
            }
        }
    }

    fn update_health(&mut self, now: f64) {
        self.health.uptime_sec = (now - self.started).max(0.0);
        self.health.sensor_glitches_rejected = self.sanitizer.sensor_glitches_rejected();
        self.health.rapl_glitches_rejected = self.sanitizer.rapl_glitches_rejected();
        self.health.fan_consecutive_failures = self.read_failures.max(self.write_failures);
        (
            self.health.gpu_poll_failures,
            self.health.gpu_consecutive_failures,
        ) = self.gpu.failures();
        self.health.smu_apply_count = self.smu.apply_count;
        self.health.smu_failure_count = self.smu.failure_count;
        self.health.smu_last_duration_ms = self.smu.last_duration_ms;
        self.health.power_monitor_active = self.power.active();
        let mut warnings: Vec<_> = [
            self.latest.driver_error.as_deref(),
            self.health.config_recovered_warning.as_deref(),
            self.probe.warning(),
            self.status_error.as_deref(),
            self.tuning_error.as_deref(),
        ]
        .into_iter()
        .flatten()
        .map(str::to_owned)
        .collect();
        if self.smu.inhibited() {
            warnings.push("CPU tuning paused".into());
        }
        if self.latest.ec_cpu_c.is_none() || self.latest.ec_gpu_c.is_none() {
            warnings.push("EC temperature readings unavailable".into());
        }
        if !self.health.rapl_available {
            warnings.push("CPU package power unavailable".into());
        }
        if self.health.gpu_consecutive_failures > 0 {
            warnings.push("GPU telemetry degraded".into());
        }
        if self.thermal.admin_revoked() {
            warnings.push("Fan control was revoked by the operator".into());
        }
        self.health.grade = if self.thermal.fault_latched().is_some()
            || self.health.fan_consecutive_failures >= 3
        {
            HealthGrade::Faulted
        } else if warnings.is_empty() {
            HealthGrade::Healthy
        } else {
            HealthGrade::Degraded
        };
        self.health.active_warnings = warnings;
    }

    pub fn service(&mut self) {
        let now = self.clock.now();
        if !self.stopping {
            while let Some(event) = self.power.event() {
                match event {
                    PowerEvent::Sleep(ack) => self.sleep(ack),
                    PowerEvent::Wake => self.wake(),
                }
            }
        }
        if self.smu.trial_expired(now) {
            self.cancel_trial("The CPU tuning trial expired.");
        }
        if let Some(completion) = self.smu.poll() {
            if completion.wrote {
                self.cooperative.note_smu_write(now);
            }
            match self.operation.take() {
                Some(Purpose::Probe) => self.probe.completed(completion, now),
                Some(Purpose::StartupBoost) => match completion.result {
                    Ok(_) => {
                        self.startup_boost = false;
                        self.tuning_error = None;
                    }
                    Err(error) => {
                        self.tuning_error = Some(error.message);
                        self.smu_at = now + 5.0;
                    }
                },
                Some(Purpose::Rollback) => match completion.result {
                    Ok(_) => {
                        let clear = self
                            .rollback
                            .is_some_and(|rollback| rollback.clear_trial_journal);
                        let result = if clear {
                            self.trial_file.save(&Option::<TrialJournal>::None)
                        } else {
                            Ok(())
                        };
                        match result {
                            Ok(()) => {
                                self.rollback = None;
                                self.tuning_error = None;
                                self.smu_refresh_at = 0.0;
                            }
                            Err(error) => {
                                self.tuning_error = Some(error.to_string());
                                self.smu_at = now + 2.0;
                            }
                        }
                    }
                    Err(error) => {
                        self.tuning_error = Some(error.message);
                        self.smu_at = now + 2.0;
                    }
                },
                Some(Purpose::Background { cooperative }) => match completion.result {
                    Ok(_) => {
                        if cooperative {
                            self.cooperative.record_smu_apply(now, self.clock.wall());
                        }
                        self.tuning_error = None;
                    }
                    Err(error) => {
                        self.tuning_error = Some(error.message);
                        self.smu_at = now + 5.0;
                    }
                },
                Some(Purpose::Rpc(pending)) => self.finish_rpc(*pending, completion),
                None => {}
            }
        }
        if self.operation.is_none() {
            self.service_recovery(now);
        }
        if let Some((deadline, _)) = &self.sleep_ack
            && (Instant::now() >= *deadline
                || !self.probe.busy()
                    && self.rollback.is_none()
                    && self.operation.is_none()
                    && self.gpu.pause_complete())
            && let Some((_, ack)) = self.sleep_ack.take()
        {
            let _ = ack.try_send(());
        }
    }

    fn service_recovery(&mut self, now: f64) {
        if self.options.observe
            || self.options.read_only
            || self.sleeping && self.sleep_ack.is_none()
        {
            return;
        }
        if self.probe.busy() {
            self.probe.service(&mut self.smu, now);
            if self.smu.busy() {
                self.operation = Some(Purpose::Probe);
            }
            return;
        }
        if now < self.smu_at {
            return;
        }
        if let Some(rollback) = self.rollback {
            let operation = SmuOperation::Apply {
                tuning: rollback.tuning,
                limits_only: false,
                allow_fallback: false,
                force_verified: rollback.force_verified_co,
                boost: true,
            };
            if let Err(error) = self.submit(operation, Purpose::Rollback, now) {
                self.tuning_error = Some(error.message);
                self.smu_at = now + 2.0;
            }
        } else if self.startup_boost
            && !self.sleeping
            && let Err(error) = self.submit(SmuOperation::RestoreBoost, Purpose::StartupBoost, now)
        {
            self.tuning_error = Some(error.message);
            self.smu_at = now + 2.0;
        }
    }

    fn submit(
        &mut self,
        operation: SmuOperation,
        purpose: Purpose,
        now: f64,
    ) -> Result<(), IpcError> {
        if self.operation.is_some() {
            return Err(IpcError::unavailable(
                "A CPU tuning operation is in progress",
            ));
        }
        self.smu.submit(operation, now)?;
        self.operation = Some(purpose);
        Ok(())
    }

    fn release_lease(&mut self) {
        if self.fan.relinquish().is_err() {
            self.fan.close();
        }
        self.fan_owned = false;
    }

    fn reset_telemetry(&mut self) {
        self.previous_sweep = None;
        self.latest_ec = EcReading::default();
        self.ec_at = None;
        self.ec_plausible = false;
        self.rapl.reset();
        self.rapl_retry_at = 0.0;
        self.sanitizer.reset();
        self.gpu.reset_temperature_history();
        self.thermal.reset_control_state();
        self.cooperative.reset();
    }

    fn sleep(&mut self, ack: SyncSender<()>) {
        self.sleeping = true;
        self.sleep_ack = Some((Instant::now() + Duration::from_secs(10), ack));
        self.release_lease();
        self.gpu.set_paused(true);
        self.interrupt_tuning("System sleep interrupted the operation.", true);
        self.reset_telemetry();
        self.last_tick = None;
        self.latest = TelemetrySnapshot {
            timestamp: self.clock.wall(),
            action: FanControlAction::Observe,
            reason: "System entering sleep".into(),
            observe_only: self.options.observe,
            ..TelemetrySnapshot::default()
        };
    }

    fn wake(&mut self) {
        self.sleep_ack.take();
        self.sleeping = false;
        self.fan.close();
        self.rapl_backend.close();
        self.gpu.set_paused(false);
        self.reset_telemetry();
        self.smu.applied = None;
        self.smu_at = 0.0;
        self.smu_refresh_at = 0.0;
        self.last_tick = None;
    }

    pub fn shutdown(&mut self) {
        if self.stopping {
            return;
        }
        self.stopping = true;
        self.release_lease();
        self.fan.close();
        self.gpu.set_paused(true);
        self.rapl_backend.close();
        self.interrupt_tuning("The daemon stopped during the operation.", false);
        self.sleeping = false;
        let deadline = Instant::now() + Duration::from_secs(10);
        while Instant::now() < deadline
            && (self.rollback.is_some() || self.probe.busy())
            && !self.smu.inhibited()
        {
            self.service();
            thread::sleep(Duration::from_millis(10));
        }
        if !self.options.observe && !self.options.read_only && self.operation.is_none() {
            self.startup_boost = true;
            self.smu_at = 0.0;
            self.service();
            while Instant::now() < deadline && self.operation.is_some() {
                self.service();
                thread::sleep(Duration::from_millis(10));
            }
        }
        self.sleep_ack.take();
    }

    fn stable_tuning(&self) -> Option<CpuTuningConfig> {
        self.config
            .active_profile()
            .cpu_tuning
            .map(|tuning| self.with_recovery_hold(tuning))
    }

    fn with_recovery_hold(&self, mut tuning: CpuTuningConfig) -> CpuTuningConfig {
        tuning = tuning.clamped();
        if self.probe.state().hold_co_at_zero {
            tuning.use_all_core_co(0);
        }
        tuning
    }

    fn make_legacy(&self, status: &TelemetrySnapshot) -> LegacyStatus {
        legacy_status(
            status,
            tb_sys::local_timestamp((status.timestamp.as_f64() / 1000.0).floor() as i64),
        )
    }

    pub fn take_replies(&mut self) -> Vec<(u64, IpcResponse)> {
        std::mem::take(&mut self.replies)
    }

    pub fn dispatch(&mut self, request: ClientRequest) -> Option<(u64, IpcResponse)> {
        self.dispatch_request(request)
    }
}

fn power_limits(tuning: CpuTuningConfig) -> CpuPowerLimits {
    CpuPowerLimits {
        stapm_w: tuning.stapm_w,
        slow_w: tuning.slow_w,
        fast_w: tuning.fast_w,
        tctl_c: tuning.tctl_c,
    }
}

fn validate_profiles(config: &mut DaemonConfig) {
    let mut ids: HashSet<_> = ScenarioProfile::built_ins()
        .into_iter()
        .map(|p| p.id)
        .collect();
    config.profile_overrides.retain(|id, profile| {
        ids.contains(id) && profile.id == *id && profile.is_valid_managed_profile()
    });
    config
        .custom_profiles
        .retain(|profile| profile.is_valid_managed_profile() && ids.insert(profile.id.clone()));
    config.active_profile_id = config.active_profile().id;
    config.cooperative = config.cooperative.clamped();
}
