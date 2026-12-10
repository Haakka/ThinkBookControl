use crate::backend::{CancelToken, GpuBackend, HelperBackend, InstalledHelper};
use std::{
    sync::{
        Arc, Mutex,
        atomic::{AtomicU64, Ordering},
        mpsc::{self, Receiver, SyncSender},
    },
    thread::{self, JoinHandle},
    time::Duration,
};
use tb_core::SensorSanitizer;
use tb_protocol::{GpuProcessUsage, TelemetrySnapshot};
use tb_sys::*;

type TimestampField = (u32, fn(&TbNvrmRusdSample) -> u64);
const BLOCKS: [TimestampField; 10] = [
    (TB_NVRM_VALID_GPU_TEMP, |s| s.tempTimestamp),
    (TB_NVRM_VALID_MEM_TEMP, |s| s.memTempTimestamp),
    (TB_NVRM_VALID_AVG_POWER, |s| s.avgPowerTimestamp),
    (TB_NVRM_VALID_INST_POWER, |s| s.instPowerTimestamp),
    (TB_NVRM_VALID_POWER_LIMIT, |s| s.powerLimitTimestamp),
    (TB_NVRM_VALID_PSTATE, |s| s.pstateTimestamp),
    (TB_NVRM_VALID_UTIL, |s| s.utilTimestamp),
    (TB_NVRM_VALID_CLOCKS, |s| s.clockTimestamp),
    (TB_NVRM_VALID_THROTTLE, |s| s.throttleTimestamp),
    (TB_NVRM_VALID_VRAM, |s| s.vramTimestamp),
];

#[derive(Default, Clone)]
struct Frame {
    sample: TbNvrmRusdSample,
    observed: [Option<(u64, f64)>; BLOCKS.len()],
    reset_candidates: [Option<u64>; BLOCKS.len()],
}

impl Frame {
    fn update(&mut self, sample: TbNvrmRusdSample, now: f64) {
        self.sample = sample;
        if !SensorSanitizer::GPU_POWER_RANGE.contains(&sample.instPowerW) {
            self.sample.validMask &= !TB_NVRM_VALID_INST_POWER;
        }
        for (index, (mask, timestamp)) in BLOCKS.into_iter().enumerate() {
            let stamp = timestamp(&sample);
            if self.sample.validMask & mask == 0 || stamp == 0 {
                continue;
            }
            let previous = self.observed[index].map_or(0, |(stamp, _)| stamp);
            // A reset producer can restart its counter. Require progression in the
            // new sequence before trusting it, so a reopened frozen buffer stays stale.
            if stamp > previous
                || (mask == TB_NVRM_VALID_VRAM && stamp != previous)
                || (stamp < previous
                    && self.reset_candidates[index].is_some_and(|seen| stamp > seen))
            {
                self.observed[index] = Some((stamp, now));
                self.reset_candidates[index] = None;
            } else if stamp < previous {
                self.reset_candidates[index] = Some(stamp);
            } else {
                self.reset_candidates[index] = None;
            }
        }
    }

    fn fresh(&self, mask: u32, now: f64, timeout: f64) -> Option<f64> {
        let index = mask.trailing_zeros() as usize;
        let (stamp, at) = self.observed[index]?;
        (self.sample.validMask & mask != 0
            && BLOCKS[index].1(&self.sample) == stamp
            && (mask == TB_NVRM_VALID_VRAM || now - at <= timeout))
            .then_some(at)
    }
}

#[derive(Clone, Default)]
struct Publication {
    frame: Frame,
    fallback: Option<(f64, Option<f64>, Option<String>)>,
    tgp: Option<bool>,
    vram_used: Option<u64>,
    failures: i64,
    consecutive: i64,
}

struct Worker {
    backend: Arc<Mutex<Box<dyn GpuBackend>>>,
    helper: Arc<dyn HelperBackend>,
    published: Publication,
    opened_at: Option<f64>,
    retry_at: f64,
    retry_delay: f64,
    helper_at: f64,
}

impl Worker {
    fn pause(&mut self) {
        self.backend.lock().expect("GPU backend").close();
        self.opened_at = None;
        self.retry_at = 0.0;
        self.retry_delay = 2.0;
        self.helper_at = 0.0;
        self.published.frame = Frame::default();
        self.published.fallback = None;
    }

    fn poll(&mut self, now: f64, cancel: &CancelToken) -> Publication {
        if cancel.cancelled() {
            return self.published.clone();
        }
        {
            let mut backend = self.backend.lock().expect("GPU backend");
            if self.opened_at.is_none() && now >= self.retry_at {
                if backend.open().is_ok() {
                    self.opened_at = Some(now);
                } else {
                    self.retry_at = now + self.retry_delay;
                    self.retry_delay = (self.retry_delay * 2.0).min(30.0);
                }
            }
            if let Some(opened) = self.opened_at {
                if let Some(raw) = backend.read() {
                    self.published.frame.update(raw, now);
                }
                if self
                    .published
                    .frame
                    .fresh(TB_NVRM_VALID_INST_POWER, now, 3.0)
                    .is_some()
                {
                    self.retry_delay = 2.0;
                } else if now
                    - self.published.frame.observed[3].map_or(opened, |(_, time)| time.max(opened))
                    >= 4.0
                {
                    backend.close();
                    self.opened_at = None;
                    self.published.frame.sample = TbNvrmRusdSample::default();
                    self.retry_at = now + self.retry_delay;
                    self.retry_delay = (self.retry_delay * 2.0).min(30.0);
                }
            }
            let tgp = backend.tgp();
            self.published.tgp = tgp.present.then_some(tgp.state != 0);
            self.published.vram_used = if self
                .published
                .frame
                .fresh(TB_NVRM_VALID_VRAM, now, 0.0)
                .is_none()
            {
                backend.vram_used()
            } else {
                None
            };
        }
        if self
            .published
            .frame
            .fresh(TB_NVRM_VALID_INST_POWER, now, 3.0)
            .is_some()
        {
            self.published.fallback = None;
            self.published.consecutive = 0;
        } else if (self.opened_at.is_none() || self.published.frame.observed[3].is_some())
            && now >= self.helper_at
            && !cancel.cancelled()
        {
            let output = self.helper.run(
                InstalledHelper::GpuReadonly,
                &[],
                Duration::from_secs(2),
                cancel,
            );
            let text = output
                .as_ref()
                .ok()
                .filter(|out| out.status == 0)
                .map_or("", |out| out.text.as_str());
            let (temp, state) = parse_helper(text);
            if temp.is_some() || state.is_some() {
                self.published.fallback = Some((now, temp, state));
                self.published.consecutive = 0;
            } else if !cancel.cancelled() {
                self.published.failures += 1;
                self.published.consecutive += 1;
            }
            self.helper_at = now
                + match self.published.consecutive {
                    0 | 1 => 2.0,
                    2 => 5.0,
                    _ => 10.0,
                };
        }
        self.published.clone()
    }
}

fn parse_helper(text: &str) -> (Option<f64>, Option<String>) {
    let field = |prefix: &str| {
        text.lines().find_map(|line| {
            line.trim_start()
                .strip_prefix(prefix)?
                .split_whitespace()
                .next()
        })
    };
    let temp = field("GPU thermal sensor 0 raw reading:").and_then(|value| value.parse().ok());
    let state = field("GPU performance state:")
        .filter(|s| {
            s.strip_prefix('P')
                .and_then(|digits| digits.parse::<u32>().ok())
                .is_some_and(|n| n <= 15)
        })
        .map(str::to_owned);
    (temp, state)
}

enum Job {
    Poll {
        now: f64,
        epoch: u64,
        cancel: CancelToken,
    },
    Lifecycle,
}

pub struct GpuPoller {
    backend: Arc<Mutex<Box<dyn GpuBackend>>>,
    jobs: Option<SyncSender<Job>>,
    results: Receiver<(u64, Publication)>,
    thread: Option<JoinHandle<()>>,
    current: Publication,
    epoch: u64,
    cancel: CancelToken,
    waiting: bool,
    paused: bool,
    lifecycle: Arc<AtomicU64>,
    closed_epoch: Arc<AtomicU64>,
    temperature: (Option<f64>, Option<f64>),
    memory_temperature: (Option<f64>, Option<f64>),
}

impl GpuPoller {
    pub fn new(
        backend: Box<dyn GpuBackend>,
        helper: Arc<dyn HelperBackend>,
    ) -> std::io::Result<Self> {
        let backend = Arc::new(Mutex::new(backend));
        let (jobs, commands) = mpsc::sync_channel(2);
        let (publish, results) = mpsc::channel();
        let lifecycle = Arc::new(AtomicU64::new(0));
        let closed_epoch = Arc::new(AtomicU64::new(0));
        let requested = lifecycle.clone();
        let closed = closed_epoch.clone();
        let shared = backend.clone();
        let thread = thread::Builder::new()
            .name("gpu-poller".into())
            .spawn(move || {
                let mut worker = Worker {
                    backend: shared,
                    helper,
                    published: Publication::default(),
                    opened_at: None,
                    retry_at: 0.0,
                    retry_delay: 2.0,
                    helper_at: 0.0,
                };
                let mut applied_epoch = 0;
                loop {
                    let job = commands.recv_timeout(Duration::from_millis(25));
                    let state = requested.load(Ordering::Acquire);
                    let epoch = state / 2;
                    if epoch != applied_epoch {
                        worker.pause();
                        applied_epoch = epoch;
                        closed.store(epoch, Ordering::Release);
                    }
                    match job {
                        Ok(Job::Poll {
                            now,
                            epoch: job_epoch,
                            cancel,
                        }) if job_epoch == epoch && state.is_multiple_of(2) => {
                            let sample = worker.poll(now, &cancel);
                            if publish.send((epoch, sample)).is_err() {
                                break;
                            }
                        }
                        Err(mpsc::RecvTimeoutError::Disconnected) => break,
                        _ => {}
                    }
                }
                worker.pause();
            })?;
        Ok(Self {
            backend,
            jobs: Some(jobs),
            results,
            thread: Some(thread),
            current: Publication::default(),
            epoch: 0,
            cancel: CancelToken::default(),
            waiting: false,
            paused: false,
            lifecycle,
            closed_epoch,
            temperature: (None, None),
            memory_temperature: (None, None),
        })
    }

    pub fn set_paused(&mut self, paused: bool) {
        if self.paused == paused {
            return;
        }
        self.paused = paused;
        self.cancel.cancel();
        self.epoch += 1;
        self.waiting = false;
        self.current = Publication {
            failures: self.current.failures,
            ..Publication::default()
        };
        self.cancel = CancelToken::default();
        self.reset_temperature_history();
        self.lifecycle
            .store(self.epoch * 2 + u64::from(paused), Ordering::Release);
        if let Some(jobs) = &self.jobs {
            let _ = jobs.try_send(Job::Lifecycle);
        }
    }

    pub(crate) fn pause_complete(&self) -> bool {
        self.closed_epoch.load(Ordering::Acquire) >= self.epoch
    }

    pub(crate) fn reset_temperature_history(&mut self) {
        self.temperature = (None, None);
        self.memory_temperature = (None, None);
    }

    pub fn poll(&mut self, now: f64, wait: bool) {
        if self.paused {
            return;
        }
        while let Ok((epoch, sample)) = self.results.try_recv() {
            self.receive(epoch, sample);
        }
        if !self.waiting {
            let job = Job::Poll {
                now,
                epoch: self.epoch,
                cancel: self.cancel.clone(),
            };
            self.waiting = self
                .jobs
                .as_ref()
                .is_some_and(|jobs| jobs.try_send(job).is_ok());
        }
        if wait && self.waiting {
            let deadline = std::time::Instant::now() + Duration::from_millis(2300);
            while self.waiting {
                match self
                    .results
                    .recv_timeout(deadline.saturating_duration_since(std::time::Instant::now()))
                {
                    Ok((epoch, sample)) => self.receive(epoch, sample),
                    Err(_) => break,
                }
            }
        }
    }

    fn receive(&mut self, epoch: u64, sample: Publication) {
        if epoch == self.epoch {
            self.waiting = false;
            self.current = sample;
        }
    }

    pub fn failures(&self) -> (i64, i64) {
        (self.current.failures, self.current.consecutive)
    }

    pub fn processes(&self) -> Vec<GpuProcessUsage> {
        if self.paused {
            return vec![];
        }
        let Some(snapshot) = self
            .backend
            .try_lock()
            .ok()
            .and_then(|mut backend| backend.processes())
        else {
            return vec![];
        };
        snapshot
            .entries
            .iter()
            .take(snapshot.count as usize)
            .filter(|entry| entry.pid > 0 && entry.pid <= i32::MAX as u32)
            .map(|entry| GpuProcessUsage {
                pid: entry.pid as i32,
                gpu_util_pct: entry.gpuUtilPct.into(),
                mem_util_pct: entry.memUtilPct.into(),
                enc_util_pct: entry.encUtilPct.into(),
                dec_util_pct: entry.decUtilPct.into(),
            })
            .collect()
    }

    pub fn populate(
        &mut self,
        status: &mut TelemetrySnapshot,
        sanitizer: &mut SensorSanitizer,
        now: f64,
        stale: f64,
    ) -> Option<f64> {
        let frame = &self.current.frame;
        let raw = &frame.sample;
        let fresh = |mask| frame.fresh(mask, now, stale);
        let power_at = frame.fresh(TB_NVRM_VALID_INST_POWER, now, 3.0);
        let mut temp_at = fresh(TB_NVRM_VALID_GPU_TEMP);
        let mut temp = temp_at.map(|_| raw.gpuTempC);
        status.gpu_p_state = fresh(TB_NVRM_VALID_PSTATE).map(|_| format!("P{}", raw.pstate));
        if temp_at.is_some() || power_at.is_some() || status.gpu_p_state.is_some() {
            status.gpu_telemetry_source = Some(
                if raw.layoutShiftBytes == 32 {
                    "nvrm-rusd-620"
                } else {
                    "nvrm-rusd-610"
                }
                .into(),
            );
        }
        if let Some((at, fallback_temp, state)) = &self.current.fallback
            && now - at <= stale
        {
            if temp.is_none() && fallback_temp.is_some() {
                temp = *fallback_temp;
                temp_at = Some(*at);
            }
            if status.gpu_p_state.is_none() {
                status.gpu_p_state.clone_from(state);
            }
            if status.gpu_telemetry_source.is_none() {
                status.gpu_telemetry_source = Some("gpu-readonly".into());
            }
        }
        status.gpu_sample_age_sec = temp_at.map(|at| (now - at).max(0.0));
        if temp_at != self.temperature.0 {
            self.temperature = (temp_at, sanitizer.sanitize_nvrm_gpu(temp));
        }
        let memory_at = fresh(TB_NVRM_VALID_MEM_TEMP);
        if memory_at != self.memory_temperature.0 {
            self.memory_temperature = (
                memory_at,
                sanitizer.sanitize_gpu_memory_temperature(memory_at.map(|_| raw.memoryTempC)),
            );
        }
        status.nvrm_gpu_c = self.temperature.1;
        status.gpu_memory_c = self.memory_temperature.1;
        status.gpu_power_w = sanitizer.sanitize_gpu_power(power_at.map(|_| raw.instPowerW));
        status.gpu_power_avg_w =
            sanitizer.sanitize_gpu_power(fresh(TB_NVRM_VALID_AVG_POWER).map(|_| raw.avgPowerW));
        status.gpu_power_limit_w = sanitizer
            .sanitize_gpu_power_limit(fresh(TB_NVRM_VALID_POWER_LIMIT).map(|_| raw.powerLimitW));
        if fresh(TB_NVRM_VALID_UTIL).is_some() {
            status.gpu_util_pct = sanitizer.sanitize_gpu_utilization(Some(raw.gpuUtilPct.into()));
            status.gpu_memory_util_pct =
                sanitizer.sanitize_gpu_utilization(Some(raw.memoryUtilPct.into()));
            status.gpu_encode_util_pct =
                sanitizer.sanitize_gpu_utilization(Some(raw.nvencUtilPct.into()));
            status.gpu_decode_util_pct =
                sanitizer.sanitize_gpu_utilization(Some(raw.nvdecUtilPct.into()));
        }
        if fresh(TB_NVRM_VALID_CLOCKS).is_some() {
            status.gpu_graphics_clock_mhz =
                sanitizer.sanitize_gpu_clock(Some(raw.graphicsClockMHz.into()));
            status.gpu_graphics_target_clock_mhz =
                sanitizer.sanitize_gpu_clock(Some(raw.graphicsTargetClockMHz.into()));
            status.gpu_memory_clock_mhz =
                sanitizer.sanitize_gpu_clock(Some(raw.memoryClockMHz.into()));
            status.gpu_video_clock_mhz =
                sanitizer.sanitize_gpu_clock(Some(raw.videoClockMHz.into()));
        }
        status.gpu_throttle_reasons = fresh(TB_NVRM_VALID_THROTTLE).map(|_| raw.throttleReasons);
        if fresh(TB_NVRM_VALID_VRAM).is_some()
            && let Some((total, used)) =
                sanitizer.sanitize_gpu_vram(raw.vramTotalBytes, raw.vramFreeBytes)
        {
            status.gpu_vram_total_bytes = Some(total);
            status.gpu_vram_used_bytes = Some(used);
        } else {
            status.gpu_vram_used_bytes = self.current.vram_used;
        }
        status.gpu_tgp_active = self.current.tgp;
        power_at.filter(|_| status.gpu_power_w.is_some())
    }
}

impl Drop for GpuPoller {
    fn drop(&mut self) {
        self.cancel.cancel();
        self.jobs.take();
        if let Some(thread) = self.thread.take() {
            let _ = thread.join();
        }
    }
}
