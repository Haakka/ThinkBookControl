use crate::{
    backend::CancelToken,
    persistence::{AtomicJSONFile, Recovered},
    smu::{Completion, SmuController, SmuOperation},
};
use std::{
    io,
    sync::{
        Arc,
        mpsc::{self, Receiver, SyncSender},
    },
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};
use tb_core::AutoCoStateMachine;
use tb_protocol::{
    AutoCoProbeMode, AutoCoProbePhase as Phase, AutoCoProbeState, AutoCoProbeStatus,
    AutoCoStepResult, AutoFmaxPointResult, AutoFmaxProfileTarget, CpuTuningConfig, IpcError,
    ScenarioProfile, TelemetrySnapshot,
};

pub trait BenchmarkBackend: Send + Sync + 'static {
    fn score(&self, workers: usize, duration: Duration, cancel: &CancelToken) -> Option<f64>;
}

pub struct CpuStressBenchmark;

impl BenchmarkBackend for CpuStressBenchmark {
    fn score(&self, workers: usize, duration: Duration, cancel: &CancelToken) -> Option<f64> {
        let start = Instant::now();
        let deadline = start + duration;
        let count = thread::scope(|scope| {
            let mut tasks = Vec::with_capacity(workers);
            for index in 0..workers {
                tasks.push(scope.spawn(move || {
                    let mut value = (index + 1) as u64;
                    let mut count = 0_u64;
                    while !cancel.cancelled() && Instant::now() < deadline {
                        for _ in 0..4096 {
                            value ^= value << 13;
                            value ^= value >> 7;
                            value ^= value << 17;
                        }
                        std::hint::black_box(value);
                        count += 4096;
                    }
                    count
                }));
            }
            tasks
                .into_iter()
                .map(|task| task.join().unwrap_or(0))
                .sum::<u64>()
        });
        (!cancel.cancelled() && count > 0).then(|| count as f64 / start.elapsed().as_secs_f64())
    }
}

struct Measurement {
    epoch: u64,
    score: Option<f64>,
}

struct BenchmarkWork {
    epoch: u64,
    workers: usize,
    duration: Duration,
    cancel: CancelToken,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Stage {
    Idle,
    Apply,
    Applying,
    Boost,
    Boosting,
    Pulse,
    Throughput,
    Restore,
    Restoring,
    Publish,
}

#[derive(Default)]
struct Average {
    sum: f64,
    samples: u32,
}

impl Average {
    fn push(&mut self, value: Option<f64>) {
        if let Some(value) = value.filter(|v| v.is_finite()) {
            self.sum += value;
            self.samples += 1;
        }
    }
    fn value(&self) -> Option<f64> {
        (self.samples > 0).then(|| self.sum / f64::from(self.samples))
    }
}

#[derive(Default)]
struct Metrics {
    temp: Average,
    fan: Average,
    watts: Average,
    peak: Option<f64>,
}

impl Metrics {
    fn add(&mut self, status: &TelemetrySnapshot) {
        self.temp.push(status.ec_cpu_c);
        self.fan.push(
            status
                .fan1_rpm
                .zip(status.fan2_rpm)
                .map(|(a, b)| (a + b) as f64 / 2.0),
        );
        self.watts.push(status.cpu_package_power_w);
        if let Some(temp) = status.ec_cpu_c {
            self.peak = Some(self.peak.map_or(temp, |previous| previous.max(temp)));
        }
    }
}

pub struct AutoCoRunner {
    machine: AutoCoStateMachine,
    journal: AtomicJSONFile,
    boot_id: Option<String>,
    warning: Option<String>,
    pending_finish: Option<AutoCoProbeState>,
    stable: Option<CpuTuningConfig>,
    profiles: Vec<ScenarioProfile>,
    stage: Stage,
    epoch: u64,
    cancel: CancelToken,
    queue: Option<SyncSender<BenchmarkWork>>,
    results: Receiver<Measurement>,
    thread: Option<JoinHandle<()>>,
    single_score: Option<f64>,
    single_metrics: Metrics,
    metrics: Metrics,
    benchmark_pending: bool,
    next_restore_at: f64,
    retest: bool,
}

impl AutoCoRunner {
    pub fn new(
        journal: AtomicJSONFile,
        boot_id: Option<String>,
        benchmark: Arc<dyn BenchmarkBackend>,
        read_only: bool,
    ) -> io::Result<Self> {
        let Recovered {
            mut value, warning, ..
        } = if read_only {
            journal
                .load_read_only::<AutoCoProbeState>()
                .unwrap_or_else(|error| Recovered {
                    value: AutoCoProbeState::default(),
                    warning: Some(error.to_string()),
                    used_default: true,
                })
        } else {
            journal.load_with_recovery::<AutoCoProbeState>()?
        };
        if warning.is_some() {
            value.hold_co_at_zero = true;
            if !read_only && value.status != AutoCoProbeStatus::Running {
                // The primary could have been an in-flight probe even if the
                // backup was idle. Journal an interrupted run until CO is reset.
                value.status = AutoCoProbeStatus::Running;
                value.boot_id.clone_from(&boot_id);
            }
        }
        let (queue, work) = mpsc::sync_channel::<BenchmarkWork>(1);
        let (publish, results) = mpsc::channel();
        let thread = thread::Builder::new()
            .name("autoco-benchmark".into())
            .spawn(move || {
                while let Ok(job) = work.recv() {
                    if job.cancel.cancelled() {
                        continue;
                    }
                    let score = benchmark.score(job.workers, job.duration, &job.cancel);
                    if publish
                        .send(Measurement {
                            epoch: job.epoch,
                            score,
                        })
                        .is_err()
                    {
                        break;
                    }
                }
            })?;
        let runner = Self {
            machine: AutoCoStateMachine::new(value),
            journal,
            boot_id,
            warning,
            pending_finish: None,
            stable: None,
            profiles: Vec::new(),
            stage: Stage::Idle,
            epoch: 0,
            cancel: CancelToken::default(),
            queue: Some(queue),
            results,
            thread: Some(thread),
            single_score: None,
            single_metrics: Metrics::default(),
            metrics: Metrics::default(),
            benchmark_pending: false,
            next_restore_at: 0.0,
            retest: false,
        };
        if !read_only && runner.warning.is_some() {
            runner.journal.save(runner.state())?;
        }
        Ok(runner)
    }

    pub fn state(&self) -> &AutoCoProbeState {
        self.machine.state()
    }
    pub fn busy(&self) -> bool {
        self.stage != Stage::Idle
    }
    pub(crate) fn is_testing(&self) -> bool {
        self.busy() && self.pending_finish.is_none()
    }
    pub fn warning(&self) -> Option<&str> {
        self.warning.as_deref()
    }

    pub fn reconcile_at_startup(&mut self, stable: Option<CpuTuningConfig>) -> io::Result<()> {
        if self.state().status != AutoCoProbeStatus::Running {
            return Ok(());
        }
        let mut next = self.next();
        if self
            .boot_id
            .as_deref()
            .is_some_and(|id| next.recover_after_reboot(id))
        {
            return self.commit(next);
        }
        next.abort("The daemon restarted during the probe.");
        let mut interrupted = next.state().clone();
        interrupted.hold_co_at_zero = true;
        let mut safe = stable.unwrap_or_else(|| {
            ScenarioProfile::smart()
                .cpu_tuning
                .expect("managed profile")
        });
        safe.bios_co_takeover = false;
        safe.use_all_core_co(0);
        self.stable = Some(safe);
        self.finish(interrupted);
        Ok(())
    }

    pub(crate) fn start(
        &mut self,
        mode: AutoCoProbeMode,
        tuning: CpuTuningConfig,
        profiles: Vec<ScenarioProfile>,
        include_fmax: bool,
        per_ccd: bool,
    ) -> Result<(), IpcError> {
        if self.busy() || tuning.bios_co_takeover {
            return Err(IpcError::unavailable(
                "Auto-CO requires idle, software-controlled CPU tuning",
            ));
        }
        let boot = self
            .boot_id
            .clone()
            .ok_or_else(|| IpcError::unavailable("Unable to identify current boot"))?;
        let targets = if include_fmax {
            profiles
                .iter()
                .filter_map(|profile| {
                    Some(AutoFmaxProfileTarget {
                        profile_id: profile.id.clone(),
                        profile_name: profile.name.clone(),
                        stapm_w: profile.cpu_tuning?.stapm_w,
                    })
                })
                .collect()
        } else {
            vec![]
        };
        let mut next = self.next();
        if !next.start(mode, boot, per_ccd, targets, true) {
            return Err(IpcError::unavailable("An Auto-CO probe is already running"));
        }
        self.commit(next).map_err(unavailable)?;
        self.stable = Some(tuning);
        self.profiles = profiles;
        self.stage = Stage::Apply;
        Ok(())
    }

    pub(crate) fn interrupt(&mut self, smu: &mut SmuController, reason: &str, restore_boost: bool) {
        if !self.busy() {
            return;
        }
        if matches!(
            self.stage,
            Stage::Applying | Stage::Boosting | Stage::Restoring
        ) {
            smu.interrupt();
        }
        if !restore_boost && let Some(tuning) = &mut self.stable {
            tuning.boost_limit_mhz = None;
        }
        if self.pending_finish.is_some() {
            self.stage = Stage::Restore;
            self.next_restore_at = 0.0;
            return;
        }
        let mut next = self.next();
        next.abort(reason);
        self.finish(next.state().clone());
    }

    pub(crate) fn sample(&mut self, status: &TelemetrySnapshot) {
        if matches!(self.stage, Stage::Pulse | Stage::Throughput) && self.benchmark_pending {
            self.metrics.add(status);
        }
    }

    pub(crate) fn completed(&mut self, completion: Completion, now: f64) {
        match self.stage {
            Stage::Applying => match completion.result {
                Ok(_) => {
                    self.stage = if self.state().phase == Some(Phase::FmaxSweep) {
                        Stage::Boost
                    } else if self.state().phase == Some(Phase::CombinedVerify) {
                        Stage::Throughput
                    } else {
                        Stage::Pulse
                    }
                }
                Err(error) => self.abort(&error.message),
            },
            Stage::Boosting => match completion.result {
                Ok(_) => self.stage = Stage::Pulse,
                Err(_) => {
                    let mut next = self.next();
                    next.skip_current_fmax_point();
                    self.advance(next);
                }
            },
            Stage::Restoring => {
                if completion.result.is_ok() {
                    self.stage = Stage::Publish;
                } else {
                    self.stage = Stage::Restore;
                    self.next_restore_at = now + 2.0;
                    self.warning = completion.result.err().map(|error| error.message);
                }
            }
            _ => {}
        }
    }

    pub(crate) fn service(&mut self, smu: &mut SmuController, now: f64) {
        while let Ok(measurement) = self.results.try_recv() {
            if measurement.epoch == self.epoch && self.benchmark_pending {
                self.benchmark_pending = false;
                if let Some(score) = measurement.score.filter(|s| s.is_finite() && *s > 0.0) {
                    self.measured(score);
                } else {
                    self.abort("CPU benchmark did not complete.");
                }
            }
        }
        match self.stage {
            Stage::Apply if !smu.busy() => {
                let operation = SmuOperation::tuning(self.target(), false, false);
                match smu.submit(operation, now) {
                    Ok(_) => self.stage = Stage::Applying,
                    Err(error) => self.abort(&error.message),
                }
            }
            Stage::Boost if !smu.busy() => {
                let mhz = self.state().active_fmax_mhz.filter(|mhz| *mhz < 5450);
                match smu.submit(SmuOperation::Boost(mhz), now) {
                    Ok(_) => self.stage = Stage::Boosting,
                    Err(error) => self.abort(&error.message),
                }
            }
            Stage::Pulse | Stage::Throughput if !self.benchmark_pending => self.launch(),
            Stage::Restore if now >= self.next_restore_at && !smu.busy() => {
                let Some(tuning) = self.stable else {
                    return;
                };
                let op = SmuOperation::Apply {
                    tuning,
                    limits_only: false,
                    allow_fallback: false,
                    force_verified: (self.state().ccd.is_some() || self.state().hold_co_at_zero)
                        && tuning.ccd_offsets().is_none(),
                    boost: true,
                };
                match smu.submit(op, now) {
                    Ok(_) => self.stage = Stage::Restoring,
                    Err(error) => {
                        self.warning = Some(error.message);
                        self.next_restore_at = now + 2.0;
                    }
                }
            }
            Stage::Publish if now >= self.next_restore_at => {
                let Some(state) = self.pending_finish.clone() else {
                    return;
                };
                match self.commit(AutoCoStateMachine::new(state)) {
                    Ok(()) => {
                        self.pending_finish = None;
                        self.stage = Stage::Idle;
                        self.stable = None;
                        self.profiles.clear();
                    }
                    Err(error) => {
                        self.warning = Some(error.to_string());
                        self.next_restore_at = now + 2.0;
                    }
                }
            }
            _ => {}
        }
    }

    fn launch(&mut self) {
        let mode = self.state().mode.unwrap_or(AutoCoProbeMode::Quick);
        let (workers, seconds) = match (self.stage, self.state().phase) {
            (Stage::Pulse, Some(Phase::FmaxSweep)) => (1, mode.fmax_single_core_seconds()),
            (Stage::Pulse, _) => (1, mode.single_core_seconds()),
            (_, Some(Phase::FmaxSweep)) => (32, mode.fmax_all_core_seconds()),
            (_, Some(Phase::CombinedVerify)) => (32, mode.step_load_seconds()),
            _ => (32, mode.all_core_seconds()),
        };
        let workers = workers.min(thread::available_parallelism().map_or(1, |n| n.get()));
        self.metrics = Metrics::default();
        let work = BenchmarkWork {
            epoch: self.epoch,
            workers,
            duration: Duration::from_secs_f64(seconds),
            cancel: self.cancel.clone(),
        };
        if self
            .queue
            .as_ref()
            .is_some_and(|queue| queue.try_send(work).is_ok())
        {
            self.benchmark_pending = true;
        } else {
            self.abort("CPU benchmark worker unavailable");
        }
    }

    fn measured(&mut self, score: f64) {
        let mut next = self.next();
        if self.stage == Stage::Pulse {
            self.single_score = Some(score);
            self.single_metrics = std::mem::take(&mut self.metrics);
            if self.state().phase == Some(Phase::SingleCorePulse) {
                next.pass_single_core();
                if let Err(error) = self.commit(next) {
                    self.abort(&error.to_string());
                    return;
                }
            }
            self.stage = Stage::Throughput;
            return;
        }
        let result = AutoCoStepResult {
            co: self.state().candidate_co.unwrap_or(0),
            single_core_score: self.single_score,
            all_core_score: Some(score),
            mean_cpu_temp_c: self.metrics.temp.value(),
            mean_fan_rpm: self.metrics.fan.value(),
            mean_package_power_w: self.metrics.watts.value(),
        };
        match self.state().phase {
            Some(Phase::Baseline) => next.pass_baseline(result),
            Some(Phase::AllCoreThroughput) => {
                if !self.retest && next.has_throughput_regression(&result) {
                    self.retest = true;
                    return;
                }
                next.pass_candidate(result);
            }
            Some(Phase::CombinedVerify) => {
                let reference = [
                    self.state().baseline.as_ref(),
                    self.state()
                        .completed_ccd0
                        .as_ref()
                        .and_then(|ccd| ccd.baseline.as_ref()),
                ]
                .into_iter()
                .flatten()
                .filter_map(|step| step.all_core_score)
                .reduce(f64::max);
                let mut result = result;
                result.single_core_score = None;
                result.co = self
                    .state()
                    .recommended_ccd_offsets
                    .map(|offsets| offsets.ccd0)
                    .or(self.state().recommended_co)
                    .unwrap_or(0);
                next.pass_combined_verify(result, reference.is_none_or(|r| score >= r * 0.94));
            }
            Some(Phase::FmaxSweep) => {
                let state = self.state();
                let reference = state
                    .current_fmax_points
                    .iter()
                    .filter_map(|point| point.all_core_score)
                    .reduce(f64::max);
                next.record_fmax_point(AutoFmaxPointResult {
                    mhz: state.active_fmax_mhz.unwrap_or(5450),
                    single_core_score: self.single_score,
                    single_core_peak_temp_c: self.single_metrics.peak,
                    single_core_power_w: self.single_metrics.watts.value(),
                    all_core_score: Some(score),
                    all_core_mean_temp_c: self.metrics.temp.value(),
                    all_core_power_w: self.metrics.watts.value(),
                    all_core_fan_rpm: self.metrics.fan.value(),
                    clock_stretched: reference.is_some_and(|r| score < r * 0.95),
                });
            }
            _ => {
                self.abort("Invalid Auto-CO benchmark phase");
                return;
            }
        }
        self.advance(next);
    }

    fn target(&self) -> CpuTuningConfig {
        let state = self.state();
        let mut tuning = state
            .active_profile_id
            .as_ref()
            .and_then(|id| self.profiles.iter().find(|p| &p.id == id))
            .and_then(|p| p.cpu_tuning)
            .or(self.stable)
            .expect("active probe has prior tuning");
        tuning.bios_co_takeover = false;
        if matches!(state.phase, Some(Phase::CombinedVerify | Phase::FmaxSweep)) {
            tuning.use_all_core_co(state.recommended_co.unwrap_or(0));
            tuning.set_ccd_offsets(state.recommended_ccd_offsets);
        } else {
            let co = state.candidate_co.unwrap_or(0);
            tuning.use_all_core_co(co);
            tuning.set_ccd_offsets(state.ccd.map(|ccd| ccd.offsets(co)));
        }
        tuning
    }

    fn abort(&mut self, reason: &str) {
        let mut next = self.next();
        next.abort(reason);
        self.finish(next.state().clone());
    }

    fn finish(&mut self, state: AutoCoProbeState) {
        self.cancel.cancel();
        self.cancel = CancelToken::default();
        self.epoch += 1;
        self.benchmark_pending = false;
        self.pending_finish = Some(state);
        self.stage = Stage::Restore;
        self.next_restore_at = 0.0;
    }

    fn advance(&mut self, next: AutoCoStateMachine) {
        self.retest = false;
        self.single_score = None;
        if next.state().status != AutoCoProbeStatus::Running {
            self.finish(next.state().clone());
        } else if let Err(error) = self.commit(next) {
            self.abort(&error.to_string());
        } else {
            self.stage = Stage::Apply;
        }
    }

    pub(crate) fn dismiss(&mut self) -> io::Result<()> {
        if self.busy() {
            return Ok(());
        }
        let mut next = self.next();
        next.dismiss();
        self.commit(next)
    }

    pub(crate) fn clear_hold(&mut self) -> io::Result<()> {
        if !self.state().hold_co_at_zero {
            return Ok(());
        }
        let mut next = self.next();
        next.clear_recovery_hold();
        self.commit(next)
    }

    pub(crate) fn hold_at_zero(&mut self) -> io::Result<()> {
        let mut state = self.state().clone();
        state.hold_co_at_zero = true;
        self.commit(AutoCoStateMachine::new(state))
    }

    fn next(&self) -> AutoCoStateMachine {
        AutoCoStateMachine::new(self.state().clone())
    }
    fn commit(&mut self, machine: AutoCoStateMachine) -> io::Result<()> {
        self.journal.save(machine.state())?;
        self.machine = machine;
        Ok(())
    }
}

fn unavailable(error: impl std::fmt::Display) -> IpcError {
    IpcError::unavailable(error.to_string())
}

impl Drop for AutoCoRunner {
    fn drop(&mut self) {
        self.cancel.cancel();
        self.queue.take();
        if let Some(thread) = self.thread.take() {
            let _ = thread.join();
        }
    }
}
