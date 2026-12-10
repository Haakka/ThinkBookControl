use crate::{
    backend::{CancelToken, HelperBackend, HelperOutput, InstalledHelper},
    persistence::AtomicJSONFile,
};
use serde::{Deserialize, Serialize};
use std::{
    fs, io,
    path::{Path, PathBuf},
    sync::{
        Arc,
        mpsc::{self, Receiver, SyncSender},
    },
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};
use tb_protocol::{
    CpuBoostStatus, CpuTuningConfig, CpuTuningReadback, CpuTuningSupport, FmaxRestoreJournal,
    IpcError, SmuCapability, TrialModeState, UnixMillis,
};

const TIMEOUT: Duration = Duration::from_secs(2);
const UNSUPPORTED_EXIT: i32 = 6;
const FIRMWARE_RANGE: std::ops::RangeInclusive<i64> = 3000..=5450;
pub const SKIP_PATH: &str = "/tmp/skip-cpu-tune";
pub const BOOT_GRACE_SEC: f64 = 15.0;
pub const TRIAL_DURATION_SEC: f64 = TrialModeState::DURATION;

pub fn inhibited(path: &Path) -> bool {
    // A dangling symlink also inhibits writes. Fail closed if the path is inaccessible.
    !matches!(fs::symlink_metadata(path), Err(error) if error.kind() == io::ErrorKind::NotFound)
}

pub struct SmuBoostLimit {
    journal: AtomicJSONFile,
    boot_id: Option<String>,
}

impl SmuBoostLimit {
    pub fn new(journal: AtomicJSONFile, boot_id: Option<String>) -> Self {
        Self { journal, boot_id }
    }

    pub fn apply(
        &self,
        requested: Option<i64>,
        mut run: impl FnMut(&[String], bool) -> Result<HelperOutput, IpcError>,
    ) -> Result<CpuBoostStatus, IpcError> {
        let recovered = self
            .journal
            .load_with_recovery::<Option<FmaxRestoreJournal>>()
            .map_err(unavailable)?;
        if recovered.used_default && recovered.warning.is_some() {
            // After both records are lost we cannot prove what the firmware ceiling was.
            self.journal
                .save(&Some(FmaxRestoreJournal {
                    boot_id: self.boot_id.clone().unwrap_or_default(),
                    original_mhz: Some(0),
                }))
                .map_err(unavailable)?;
            return Err(IpcError::unavailable("Corrupt Fmax recovery record"));
        }
        let saved = recovered.value;
        if requested.is_none() && saved.as_ref().and_then(|s| s.original_mhz).is_none() {
            return Ok(CpuBoostStatus::default());
        }
        let boot = self
            .boot_id
            .as_deref()
            .ok_or_else(|| IpcError::unavailable("Unable to identify boot for Fmax recovery"))?;
        if saved
            .as_ref()
            .is_some_and(|s| s.boot_id.is_empty() && s.original_mhz.is_some())
        {
            return Err(IpcError::unavailable(
                "Firmware Fmax recovery requires a known original limit",
            ));
        }
        let original = saved
            .filter(|s| s.boot_id == boot)
            .and_then(|s| s.original_mhz);
        if original.is_some_and(|mhz| !FIRMWARE_RANGE.contains(&mhz)) {
            return Err(IpcError::unavailable(
                "Invalid original Fmax in recovery record",
            ));
        }
        let save = |original_mhz| {
            self.journal
                .save(&FmaxRestoreJournal {
                    boot_id: boot.to_owned(),
                    original_mhz,
                })
                .map_err(unavailable)
        };
        if let Some(mhz) = requested {
            if !CpuTuningConfig::BOOST_LIMIT_RANGE.contains(&mhz) {
                return Err(IpcError::invalid_parameters(
                    "Fmax must be in 4000...5450 MHz",
                ));
            }
            let ceiling = match original {
                Some(ceiling) => ceiling,
                None => parse_fmax(&run(&["--thinkbook-read-fmax".into()], false)?)?,
            };
            if mhz > ceiling {
                return Err(IpcError::invalid_parameters(format!(
                    "Fmax exceeds the original {ceiling} MHz"
                )));
            }
            if original.is_none() {
                save(Some(ceiling))?;
                // The backup must contain the ceiling as well before the first
                // cap write. Either copy can then recover a damaged journal.
                save(Some(ceiling))?;
            }
            let output = run(&[format!("--thinkbook-set-fmax={mhz}")], true)?;
            if parse_fmax(&output)? != mhz {
                return Err(IpcError::unavailable(
                    "Fmax readback differs from requested limit",
                ));
            }
            Ok(CpuBoostStatus {
                cap_mhz: Some(mhz),
                original_mhz: Some(ceiling),
                error: None,
            })
        } else {
            if let Some(mhz) = original {
                let output = run(&[format!("--thinkbook-set-fmax={mhz}")], true)?;
                if parse_fmax(&output)? != mhz {
                    return Err(IpcError::unavailable(
                        "Fmax restore readback differs from the original limit",
                    ));
                }
            }
            save(None)?;
            Ok(CpuBoostStatus {
                cap_mhz: original,
                ..CpuBoostStatus::default()
            })
        }
    }
}

fn unavailable(error: impl std::fmt::Display) -> IpcError {
    IpcError::unavailable(error.to_string())
}

fn check_output(output: &HelperOutput) -> Result<(), IpcError> {
    if let Some(failure) = output.text.lines().rev().find(|line| {
        line.starts_with("Failed to set")
            || line.starts_with("Unable to init ryzenadj")
            || line.starts_with("set_")
                && (line.contains("is rejected by SMU") || line.contains("is not supported"))
    }) {
        return Err(unavailable(failure));
    }
    if output.status != 0 {
        return Err(unavailable(format!(
            "ryzenadj exited {} {}",
            output.status,
            output.text.lines().last().unwrap_or("")
        )));
    }
    Ok(())
}

pub fn parse_fmax(output: &HelperOutput) -> Result<i64, IpcError> {
    check_output(output)?;
    output
        .text
        .lines()
        .last()
        .and_then(|line| {
            line.strip_prefix("Verified Fmax ")?
                .strip_suffix(" MHz")?
                .parse()
                .ok()
        })
        .filter(|mhz| FIRMWARE_RANGE.contains(mhz))
        .ok_or_else(|| IpcError::unavailable("RyzenAdj did not return a valid Fmax readback"))
}

pub fn parse_tuning_readback(output: &HelperOutput) -> Result<CpuTuningReadback, IpcError> {
    check_output(output)?;
    let readback: CpuTuningReadback = serde_json::from_str(&output.text).map_err(unavailable)?;
    if !readback.has_expected_core_layout() {
        return Err(IpcError::unavailable(
            "RyzenAdj returned an incomplete 9955HX selector list",
        ));
    }
    Ok(readback)
}

#[derive(Clone)]
pub(crate) enum SmuOperation {
    Apply {
        tuning: CpuTuningConfig,
        limits_only: bool,
        allow_fallback: bool,
        force_verified: bool,
        boost: bool,
    },
    RestoreBoost,
    CurveZero,
    Boost(Option<i64>),
    TestBoost {
        requested: Option<i64>,
        previous: Option<i64>,
    },
    Readback,
}

impl SmuOperation {
    pub(crate) fn tuning(tuning: CpuTuningConfig, boost: bool, allow_fallback: bool) -> Self {
        Self::Apply {
            tuning,
            limits_only: false,
            allow_fallback,
            force_verified: false,
            boost,
        }
    }
    fn can_write(&self) -> bool {
        !matches!(self, Self::Readback)
    }
}

#[derive(Default)]
pub(crate) struct Applied {
    pub tuning: Option<CpuTuningConfig>,
    pub limits_only: bool,
    pub boost: Option<CpuBoostStatus>,
    pub readback: Option<CpuTuningReadback>,
}

pub(crate) struct Completion {
    pub generation: u64,
    pub result: Result<Applied, IpcError>,
    pub support: CpuTuningSupport,
    pub duration_ms: i64,
    pub wrote: bool,
}

struct Work {
    generation: u64,
    cancel: CancelToken,
    operation: SmuOperation,
}

struct WriteContext<'a> {
    backend: &'a dyn HelperBackend,
    skip_path: &'a Path,
    cancel: &'a CancelToken,
    wrote: bool,
}

impl WriteContext<'_> {
    fn run(&mut self, args: &[String], write: bool) -> Result<HelperOutput, IpcError> {
        if self.cancel.cancelled() {
            return Err(IpcError::unavailable("CPU tuning operation cancelled"));
        }
        if write && inhibited(self.skip_path) {
            return Err(unavailable(format!(
                "CPU tuning paused by {}",
                self.skip_path.display()
            )));
        }
        self.wrote |= write;
        let result = self
            .backend
            .run(InstalledHelper::RyzenAdj, args, TIMEOUT, self.cancel)
            .map_err(unavailable)?;
        if self.cancel.cancelled() {
            return Err(IpcError::unavailable("CPU tuning operation cancelled"));
        }
        Ok(result)
    }
}

struct Worker {
    boost: SmuBoostLimit,
    support: CpuTuningSupport,
    requires_verified_all_core: bool,
}

impl Worker {
    fn run(
        &mut self,
        operation: SmuOperation,
        run: &mut WriteContext<'_>,
    ) -> Result<Applied, IpcError> {
        match operation {
            SmuOperation::Apply {
                tuning,
                limits_only,
                allow_fallback,
                force_verified,
                boost,
            } => {
                let mut tuning = tuning.clamped();
                let args = [
                    format!("--stapm-limit={}", tuning.stapm_w * 1000),
                    format!("--slow-limit={}", tuning.slow_w * 1000),
                    format!("--fast-limit={}", tuning.fast_w * 1000),
                    format!("--tctl-temp={}", tuning.tctl_c),
                ];
                let limits_result = run
                    .run(&args, true)
                    .and_then(|output| check_output(&output));
                self.support.limits_error = limits_result.as_ref().err().map(ToString::to_string);
                limits_result?;
                if !limits_only && !tuning.bios_co_takeover {
                    self.requires_verified_all_core |= force_verified;
                    let curve_result = self.write_curve(&mut tuning, run, allow_fallback);
                    self.support.curve_error = curve_result.as_ref().err().map(ToString::to_string);
                    curve_result?;
                }
                let boost_status = if boost {
                    Some(self.write_boost(tuning.boost_limit_mhz, run)?)
                } else {
                    None
                };
                Ok(Applied {
                    tuning: Some(tuning),
                    limits_only,
                    boost: boost_status,
                    ..Applied::default()
                })
            }
            SmuOperation::Boost(mhz) => Ok(Applied {
                boost: Some(self.write_boost(mhz, run)?),
                ..Applied::default()
            }),
            SmuOperation::TestBoost {
                requested,
                previous,
            } => {
                let test = self.write_boost(requested, run);
                let restored = self.write_boost(previous, run);
                test?;
                Ok(Applied {
                    boost: Some(restored?),
                    ..Applied::default()
                })
            }
            SmuOperation::RestoreBoost => Ok(Applied {
                boost: Some(self.write_boost(None, run)?),
                ..Applied::default()
            }),
            SmuOperation::CurveZero => {
                self.write_all_core(0, run)?;
                Ok(Applied::default())
            }
            SmuOperation::Readback => {
                let value = parse_tuning_readback(
                    &run.run(&["--thinkbook-cpu-tuning-status".into()], false)?,
                )?;
                if value.cores.iter().any(|core| core.status == 0xfe) {
                    self.support.per_ccd = SmuCapability::Unsupported;
                } else if self.support.per_ccd == SmuCapability::Unknown
                    && value.cores.iter().all(|core| {
                        core.status == 1 && (-50..=50).contains(&(core.raw.cast_signed()))
                    })
                {
                    self.support.per_ccd = SmuCapability::Readable;
                }
                if value.boost.status == 0xfe {
                    self.support.fmax = SmuCapability::Unsupported;
                } else if self.support.fmax == SmuCapability::Unknown
                    && value.boost.status == 1
                    && FIRMWARE_RANGE.contains(&i64::from(value.boost.raw))
                {
                    self.support.fmax = SmuCapability::Readable;
                }
                Ok(Applied {
                    readback: Some(value),
                    ..Applied::default()
                })
            }
        }
    }

    fn write_boost(
        &mut self,
        mhz: Option<i64>,
        run: &mut WriteContext<'_>,
    ) -> Result<CpuBoostStatus, IpcError> {
        self.boost.apply(mhz, |args, write| {
            let result = run.run(args, write)?;
            if result.status == UNSUPPORTED_EXIT {
                self.support.fmax = SmuCapability::Unsupported;
            } else if parse_fmax(&result).is_ok() {
                if write
                    && result
                        .text
                        .lines()
                        .any(|line| line == "Verified Fmax write")
                {
                    self.support.fmax = SmuCapability::Verified;
                } else if self.support.fmax == SmuCapability::Unknown {
                    self.support.fmax = SmuCapability::Readable;
                }
            }
            Ok(result)
        })
    }

    fn write_curve(
        &mut self,
        tuning: &mut CpuTuningConfig,
        run: &mut WriteContext<'_>,
        fallback: bool,
    ) -> Result<(), IpcError> {
        self.support.all_core_fallback_co = None;
        if let Some(ccd) = tuning.ccd_offsets() {
            let result = if self.support.per_ccd == SmuCapability::Unsupported {
                Err(IpcError::unavailable(
                    "Firmware per-CCD control is unsupported",
                ))
            } else {
                let prior = self.requires_verified_all_core;
                // A killed or partial per-CCD write can leave individual offsets programmed.
                self.requires_verified_all_core = true;
                run.run(
                    &[format!("--thinkbook-set-ccd-co={},{}", ccd.ccd0, ccd.ccd1)],
                    true,
                )
                .and_then(|output| {
                    if output.status == UNSUPPORTED_EXIT {
                        self.support.per_ccd = SmuCapability::Unsupported;
                        self.requires_verified_all_core = prior;
                    }
                    verified_curve(&output)?;
                    self.support.per_ccd = if output
                        .text
                        .lines()
                        .any(|line| line == "Verified per-CCD write")
                    {
                        SmuCapability::Verified
                    } else {
                        SmuCapability::Readable
                    };
                    Ok(())
                })
            };
            if result.is_ok() || !fallback {
                return result;
            }
            tuning.use_all_core_co(tuning.co_all().max(ccd.ccd0).max(ccd.ccd1));
            self.write_all_core(tuning.co_all(), run)?;
            self.support.all_core_fallback_co = Some(tuning.co_all());
            return Ok(());
        }
        self.write_all_core(tuning.co_all(), run)
    }

    fn write_all_core(&mut self, co: i64, run: &mut WriteContext<'_>) -> Result<(), IpcError> {
        if self.requires_verified_all_core {
            let output = run.run(&[format!("--thinkbook-set-verified-all-co={co}")], true)?;
            if output.status == UNSUPPORTED_EXIT && co == 0 {
                // This firmware lacks the per-core read selector. A plain
                // all-core reset is still available and only moves toward zero.
                check_output(&run.run(&["--set-coall=0".into()], true)?)?;
                self.support.per_ccd = SmuCapability::Unsupported;
            } else {
                verified_curve(&output)?;
            }
            self.requires_verified_all_core = false;
        } else {
            let raw = if co == 0 {
                "0".into()
            } else {
                format!("0x{:X}", 0x100000 + co)
            };
            check_output(&run.run(&[format!("--set-coall={raw}")], true)?)?;
        }
        Ok(())
    }
}

fn verified_curve(output: &HelperOutput) -> Result<(), IpcError> {
    check_output(output)?;
    if output
        .text
        .lines()
        .any(|line| line == "Verified Curve Optimizer offsets")
    {
        Ok(())
    } else {
        Err(IpcError::unavailable(
            "RyzenAdj did not confirm the Curve Optimizer readback",
        ))
    }
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct TrialJournal {
    pub boot_id: String,
    pub per_ccd: bool,
}

pub struct SmuController {
    queue: Option<SyncSender<Work>>,
    results: Receiver<Completion>,
    thread: Option<JoinHandle<()>>,
    skip_path: PathBuf,
    boot_grace: f64,
    generation: u64,
    active: Option<CancelToken>,
    pub(crate) applied: Option<CpuTuningConfig>,
    pub(crate) boost: Option<CpuBoostStatus>,
    pub(crate) support: CpuTuningSupport,
    pub(crate) apply_count: i64,
    pub(crate) failure_count: i64,
    pub(crate) last_duration_ms: Option<i64>,
    trial: Option<(f64, TrialModeState)>,
}

impl SmuController {
    pub fn new(
        backend: Arc<dyn HelperBackend>,
        skip_path: PathBuf,
        boot_grace: f64,
        boost: SmuBoostLimit,
    ) -> io::Result<Self> {
        let (queue, requests) = mpsc::sync_channel::<Work>(4);
        let (reply, results) = mpsc::channel();
        let worker_skip = skip_path.clone();
        let thread = thread::Builder::new()
            .name("smu-helper".into())
            .spawn(move || {
                let mut worker = Worker {
                    boost,
                    support: CpuTuningSupport::default(),
                    requires_verified_all_core: false,
                };
                while let Ok(job) = requests.recv() {
                    if job.cancel.cancelled() {
                        continue;
                    }
                    let start = Instant::now();
                    let mut run = WriteContext {
                        backend: backend.as_ref(),
                        skip_path: &worker_skip,
                        cancel: &job.cancel,
                        wrote: false,
                    };
                    let prior_capabilities = worker.support.clone();
                    let result = worker.run(job.operation, &mut run);
                    if job.cancel.cancelled() {
                        // Keep the conservative hardware tracking, since a cancelled
                        // helper may have touched some registers before it exited.
                        worker.support = prior_capabilities;
                        continue;
                    }
                    if reply
                        .send(Completion {
                            generation: job.generation,
                            result,
                            support: worker.support.clone(),
                            duration_ms: start.elapsed().as_millis() as i64,
                            wrote: run.wrote,
                        })
                        .is_err()
                    {
                        break;
                    }
                }
            })?;
        Ok(Self {
            queue: Some(queue),
            results,
            thread: Some(thread),
            skip_path,
            boot_grace,
            generation: 0,
            active: None,
            applied: None,
            boost: None,
            support: CpuTuningSupport::default(),
            apply_count: 0,
            failure_count: 0,
            last_duration_ms: None,
            trial: None,
        })
    }

    pub fn inhibited(&self) -> bool {
        inhibited(&self.skip_path)
    }
    pub fn busy(&self) -> bool {
        self.active.is_some()
    }
    pub fn trial(&self) -> Option<&TrialModeState> {
        self.trial.as_ref().map(|(_, state)| state)
    }

    pub(crate) fn ready(&self, now: f64) -> Result<(), IpcError> {
        if self.inhibited() {
            return Err(unavailable(format!(
                "CPU tuning paused by {}",
                self.skip_path.display()
            )));
        }
        if now < self.boot_grace {
            return Err(unavailable(
                "CPU tuning is waiting for the boot grace period",
            ));
        }
        Ok(())
    }

    pub(crate) fn submit(&mut self, operation: SmuOperation, now: f64) -> Result<u64, IpcError> {
        if operation.can_write() {
            self.ready(now)?;
        }
        if self.busy() {
            return Err(unavailable("A CPU tuning operation is in progress"));
        }
        let generation = self.generation.wrapping_add(1);
        let cancel = CancelToken::default();
        self.queue
            .as_ref()
            .ok_or_else(|| unavailable("SMU worker stopped"))?
            .try_send(Work {
                operation,
                generation,
                cancel: cancel.clone(),
            })
            .map_err(|_| unavailable("SMU worker queue is full or stopped"))?;
        self.generation = generation;
        self.active = Some(cancel);
        Ok(generation)
    }

    pub(crate) fn poll(&mut self) -> Option<Completion> {
        while let Ok(completion) = self.results.try_recv() {
            if completion.generation != self.generation || self.active.is_none() {
                continue;
            }
            self.active = None;
            self.support = completion.support.clone();
            if completion.wrote {
                self.apply_count += 1;
                self.last_duration_ms = Some(completion.duration_ms);
            }
            match &completion.result {
                Ok(applied) => {
                    if let Some(tuning) = applied.tuning {
                        if applied.limits_only
                            && let Some(previous) = &mut self.applied
                        {
                            previous.stapm_w = tuning.stapm_w;
                            previous.slow_w = tuning.slow_w;
                            previous.fast_w = tuning.fast_w;
                            previous.tctl_c = tuning.tctl_c;
                        } else {
                            self.applied = Some(tuning);
                        }
                    }
                    if let Some(status) = &applied.boost {
                        self.boost = Some(status.clone());
                    }
                }
                Err(error) if completion.wrote => {
                    self.failure_count += 1;
                    self.applied = None;
                    if let Some(boost) = &mut self.boost {
                        boost.error = Some(error.message.clone());
                    }
                }
                Err(_) => {}
            }
            return Some(completion);
        }
        None
    }

    pub(crate) fn interrupt(&mut self) {
        if let Some(cancel) = self.active.take() {
            cancel.cancel();
            self.applied = None;
        }
        self.generation = self.generation.wrapping_add(1);
    }

    pub(crate) fn start_trial(
        &mut self,
        now: f64,
        wall: UnixMillis,
        profile_id: String,
        candidate: CpuTuningConfig,
        previous: CpuTuningConfig,
    ) {
        self.trial = Some((
            now + TRIAL_DURATION_SEC,
            TrialModeState {
                profile_id,
                candidate,
                previous,
                expires_at: UnixMillis::Fractional(wall.as_f64() + TRIAL_DURATION_SEC * 1000.0),
            },
        ));
    }

    pub(crate) fn trial_expired(&self, now: f64) -> bool {
        self.trial
            .as_ref()
            .is_some_and(|(deadline, _)| now >= *deadline)
    }

    pub(crate) fn end_trial(&mut self) -> Option<TrialModeState> {
        self.trial.take().map(|(_, trial)| trial)
    }
}

impl Drop for SmuController {
    fn drop(&mut self) {
        self.interrupt();
        self.queue.take();
        if let Some(thread) = self.thread.take() {
            let _ = thread.join();
        }
    }
}
