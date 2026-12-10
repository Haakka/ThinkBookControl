use std::array;

use tb_protocol::{
    FanControlAction, FanCurvePoint, FanLimits, FanRPM, FanSmoothingConfig, ManualFanOverride,
    ScenarioProfile, TurboBlastState, UnixMillis,
};

/// Fan state flags from Sources/CThinkBookABI/include/thinkbook_fan_abi.h.
pub const K_FAN_STATE_OWNED: u32 = 1;
pub const K_FAN_STATE_RESTORE_PENDING: u32 = 2;
pub const K_FAN_STATE_OFFLINE: u32 = 4;
pub const K_FAN_STATE_ADMIN_REVOKED: u32 = 8;
pub const K_FAN_STATE_FULL_SPEED_BLOCKED: u32 = 16;

#[derive(Debug, Clone, Copy)]
pub struct ThermalSample {
    pub now: f64,
    pub ec_cpu_c: Option<f64>,
    pub ec_gpu_c: Option<f64>,
    pub nvrm_gpu_c: Option<f64>,
    pub measured_rpm: [Option<i64>; 2],
    pub full_speed: bool,
    pub driver_flags: u32,
    pub feedforward_rpm: FanRPM,
    pub shared_heatsink_delta_override_rpm: Option<i64>,
    pub counts_toward_warmup: bool,
}

impl Default for ThermalSample {
    fn default() -> Self {
        Self {
            now: 0.0,
            ec_cpu_c: None,
            ec_gpu_c: None,
            nvrm_gpu_c: None,
            measured_rpm: [None; 2],
            full_speed: false,
            driver_flags: 0,
            feedforward_rpm: FanRPM::default(),
            shared_heatsink_delta_override_rpm: None,
            counts_toward_warmup: true,
        }
    }
}

impl ThermalSample {
    pub fn effective_gpu_c(self) -> Option<f64> {
        match (self.ec_gpu_c, self.nvrm_gpu_c) {
            (Some(ec), Some(nvrm)) => Some(ec.max(nvrm)),
            (ec, nvrm) => ec.or(nvrm),
        }
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct ThermalDecision {
    pub action: FanControlAction,
    pub targets: FanRPM,
    pub reason: String,
    pub effective_cpu_c: Option<f64>,
    pub effective_gpu_c: Option<f64>,
    pub thermal_fuse_active: bool,
}

#[derive(Default)]
struct ControlState {
    fresh_streak: i64,
    current_targets: Option<[i64; 2]>,
    last_tick: Option<f64>,
    below_hysteresis_since: [Option<f64>; 2],
    peak_temp_for_target: [f64; 2],
    last_increase: [f64; 2],
    mismatch_since: [Option<f64>; 2],
    fixed_cooling_was_active: bool,
    direct_cooldown: [bool; 2],
    last_feedforward: FanRPM,
    last_shared_delta: Option<i64>,
    ramp_credit: [f64; 2],
}

pub struct ThermalController {
    limits: FanLimits,
    smoothing: FanSmoothingConfig,
    fault_latched: Option<String>,
    admin_revoked: bool,
    pub observe_only: bool,
    manual_fan: Option<ManualFanOverride>,
    turbo_blast: Option<TurboBlastState>,
    is_factory_auto: bool,
    cpu_curve: Vec<FanCurvePoint>,
    gpu_curve: Vec<FanCurvePoint>,
    manual_deadline: Option<f64>,
    turbo_deadline: Option<f64>,
    state: ControlState,
}

impl Default for ThermalController {
    fn default() -> Self {
        Self::new(FanLimits::REFERENCE, FanSmoothingConfig::default(), false)
    }
}

impl ThermalController {
    pub fn new(limits: FanLimits, smoothing: FanSmoothingConfig, observe_only: bool) -> Self {
        let curve = |points: &[(f64, i64)]| {
            points
                .iter()
                .map(|&(temp_c, rpm)| FanCurvePoint { temp_c, rpm })
                .collect()
        };
        Self {
            limits,
            smoothing,
            observe_only,
            fault_latched: None,
            admin_revoked: false,
            is_factory_auto: false,
            cpu_curve: curve(&[
                (45.0, 2000),
                (55.0, 2300),
                (65.0, 2900),
                (72.0, 3500),
                (78.0, 4100),
                (84.0, 4700),
                (90.0, 5500),
            ]),
            gpu_curve: curve(&[
                (45.0, 2000),
                (55.0, 2300),
                (65.0, 3000),
                (72.0, 3700),
                (78.0, 4300),
                (84.0, 4900),
                (90.0, 5500),
            ]),
            manual_fan: None,
            turbo_blast: None,
            manual_deadline: None,
            turbo_deadline: None,
            state: ControlState::default(),
        }
    }

    pub fn limits(&self) -> FanLimits {
        self.limits
    }

    pub fn smoothing(&self) -> &FanSmoothingConfig {
        &self.smoothing
    }

    pub fn fault_latched(&self) -> Option<&str> {
        self.fault_latched.as_deref()
    }

    pub fn admin_revoked(&self) -> bool {
        self.admin_revoked
    }

    pub fn manual_fan(&self) -> Option<&ManualFanOverride> {
        self.manual_fan.as_ref()
    }

    pub fn turbo_blast(&self) -> Option<&TurboBlastState> {
        self.turbo_blast.as_ref()
    }

    pub fn configure(&mut self, profile: &ScenarioProfile, limits: FanLimits) {
        let needs_warmup = self.limits != limits
            || self.smoothing.cpu_fan_index != profile.smoothing.cpu_fan_index;
        let mut cpu_curve = profile.cpu_curve.clone();
        let mut gpu_curve = profile.gpu_curve.clone();
        cpu_curve.sort_by(|a, b| a.temp_c.total_cmp(&b.temp_c));
        gpu_curve.sort_by(|a, b| a.temp_c.total_cmp(&b.temp_c));
        let curve_changed = self.cpu_curve != cpu_curve || self.gpu_curve != gpu_curve;
        self.limits = limits;
        self.smoothing = profile.smoothing.clone();
        self.is_factory_auto = profile.is_factory_auto();
        self.cpu_curve = cpu_curve;
        self.gpu_curve = gpu_curve;
        if needs_warmup {
            self.reset_control_state();
        } else if curve_changed && self.state.current_targets.is_some() {
            self.state.direct_cooldown = [true; 2];
            self.state.below_hysteresis_since = [None; 2];
        }
    }

    pub fn reset_control_state(&mut self) {
        self.state = ControlState::default();
    }

    pub fn clear_fault_latch(&mut self, sensors_healthy: bool) -> bool {
        if !sensors_healthy {
            return self.fault_latched.is_none();
        }
        self.fault_latched = None;
        self.state.mismatch_since = [None; 2];
        true
    }

    pub fn is_emergency(&self, sample: ThermalSample) -> bool {
        sample
            .ec_cpu_c
            .is_some_and(|cpu| cpu >= 96.0_f64.min(self.smoothing.emergency_temp_c))
            || sample
                .effective_gpu_c()
                .is_some_and(|gpu| gpu >= 94.0_f64.min(self.smoothing.emergency_temp_c))
    }

    pub fn mark_admin_revoked(&mut self) {
        self.admin_revoked = true;
        self.reset_control_state();
    }

    pub fn set_manual_fan(
        &mut self,
        rpm: FanRPM,
        seconds: Option<f64>,
        now: f64,
        date: UnixMillis,
    ) {
        self.manual_deadline = seconds.map(|seconds| now + seconds);
        self.manual_fan = Some(ManualFanOverride {
            fan1_rpm: rpm.fan1,
            fan2_rpm: rpm.fan2,
            expires_at: seconds
                .map(|seconds| UnixMillis::Fractional(date.as_f64() + seconds * 1000.0)),
        });
    }

    pub fn clear_manual_fan(&mut self) {
        self.manual_fan = None;
        self.manual_deadline = None;
    }

    pub fn trigger_turbo_blast(&mut self, seconds: f64, now: f64, date: UnixMillis) {
        self.turbo_deadline = Some(now + seconds);
        self.turbo_blast = Some(TurboBlastState {
            expires_at: UnixMillis::Fractional(date.as_f64() + seconds * 1000.0),
        });
    }

    pub fn cancel_turbo_blast(&mut self) {
        self.turbo_blast = None;
        self.turbo_deadline = None;
    }

    pub fn expire_overrides(&mut self, now: f64) {
        if self.manual_deadline.is_some_and(|deadline| now >= deadline) {
            self.clear_manual_fan();
        }
        if self.turbo_deadline.is_some_and(|deadline| now >= deadline) {
            self.cancel_turbo_blast();
        }
    }

    pub fn step(&mut self, sample: ThermalSample) -> ThermalDecision {
        use FanControlAction::{Observe, ReleaseAuto, Set};
        let now = sample.now;
        let dt = self
            .state
            .last_tick
            .replace(now)
            .map_or(1.0, |last| (now - last).clamp(0.1, 5.0));
        self.expire_overrides(now);
        let measured = sample.measured_rpm;
        let effective_gpu = sample.effective_gpu_c();
        let fuse = self.manual_fan.is_some()
            && (sample.ec_cpu_c.is_some_and(|cpu| cpu >= 92.0)
                || effective_gpu.is_some_and(|gpu| gpu >= 88.0));
        let decision = |action, reason: &str, targets: [i64; 2], ec_gpu_only| ThermalDecision {
            action,
            reason: reason.into(),
            targets: FanRPM::new(targets[0], targets[1]),
            effective_cpu_c: sample.ec_cpu_c,
            effective_gpu_c: if ec_gpu_only {
                sample.ec_gpu_c
            } else {
                effective_gpu
            },
            thermal_fuse_active: fuse,
        };
        let zero = [0; 2];
        if self.observe_only {
            return decision(Observe, "observe-only mode", zero, false);
        }
        if self.is_factory_auto {
            return decision(Observe, "factory EC control", zero, false);
        }
        if self.admin_revoked || sample.driver_flags & K_FAN_STATE_ADMIN_REVOKED != 0 {
            self.mark_admin_revoked();
            return decision(Observe, "admin-revoked sticky auto", zero, true);
        }
        if let Some(fault) = &self.fault_latched {
            let reason = format!("fault latched: {fault}");
            self.reset_control_state();
            return decision(Observe, &reason, zero, true);
        }
        if sample.full_speed || sample.driver_flags & K_FAN_STATE_FULL_SPEED_BLOCKED != 0 {
            self.reset_control_state();
            return decision(ReleaseAuto, "firmware full-speed active", zero, true);
        }
        if sample.driver_flags & (K_FAN_STATE_OFFLINE | K_FAN_STATE_RESTORE_PENDING) != 0 {
            self.reset_control_state();
            return decision(Observe, "driver offline or restore pending", zero, true);
        }
        let (Some(cpu), Some(_), Some(gpu)) = (sample.ec_cpu_c, sample.ec_gpu_c, effective_gpu)
        else {
            self.reset_control_state();
            return decision(ReleaseAuto, "missing EC primary temp sensor", zero, true);
        };
        if sample.counts_toward_warmup {
            self.state.fresh_streak =
                (self.state.fresh_streak + 1).min(self.smoothing.startup_fresh_samples);
        }
        let is_emergency = self.is_emergency(sample);
        if !is_emergency && self.state.fresh_streak < self.smoothing.startup_fresh_samples {
            return decision(
                Observe,
                &format!(
                    "warming up samples ({}/{})",
                    self.state.fresh_streak, self.smoothing.startup_fresh_samples
                ),
                zero,
                false,
            );
        }
        if let Some(fault) = self.check_tach(measured, now) {
            let result = decision(ReleaseAuto, &fault, zero, false);
            self.fault_latched = Some(fault);
            self.reset_control_state();
            return result;
        }

        let maximum = self.limits.maximum.values();
        let hot = cpu.max(gpu);
        if is_emergency {
            for (index, max) in maximum.iter().enumerate() {
                if *max
                    > self
                        .state
                        .current_targets
                        .map_or(0, |current| current[index])
                {
                    self.state.last_increase[index] = now;
                }
            }
            self.state.current_targets = Some(maximum);
            self.state.peak_temp_for_target = [hot; 2];
            self.state.below_hysteresis_since = [None; 2];
            self.state.direct_cooldown = [false; 2];
            self.state.ramp_credit = [0.0; 2];
            return decision(Set, "emergency max RPM", maximum, false);
        }

        let fixed = if self.turbo_blast.is_some() {
            Some((maximum, "turbo blast"))
        } else {
            self.manual_fan.as_ref().map(|manual| {
                let requested = [manual.fan1_rpm, manual.fan2_rpm];
                let targets = array::from_fn(|index| {
                    let rpm = self.quantize(requested[index] as f64, index);
                    if fuse {
                        let floor = self.quantize(maximum[index] as f64 * 0.90, index);
                        rpm.max(floor).max(
                            self.state
                                .current_targets
                                .map_or(0, |current| current[index]),
                        )
                    } else {
                        rpm
                    }
                });
                (
                    targets,
                    if fuse {
                        "manual thermal fuse"
                    } else {
                        "manual fixed RPM"
                    },
                )
            })
        };
        if let Some((targets, reason)) = fixed {
            for (index, &target) in targets.iter().enumerate() {
                let base = self
                    .state
                    .current_targets
                    .map(|current| current[index])
                    .or(measured[index])
                    .unwrap_or(0);
                if target > base {
                    self.state.last_increase[index] = now;
                }
            }
            self.state.current_targets = Some(targets);
            self.state.fixed_cooling_was_active = true;
            self.state.ramp_credit = [0.0; 2];
            return decision(Set, reason, targets, false);
        }
        let (targets, reason) = self.closed_loop(sample, cpu, gpu, dt);
        decision(Set, reason, targets, false)
    }

    fn check_tach(&mut self, measured: [Option<i64>; 2], now: f64) -> Option<String> {
        let targets = self.state.current_targets?;
        for (index, (rpm, target)) in measured.into_iter().zip(targets).enumerate() {
            let Some(rpm) = rpm else {
                self.state.mismatch_since[index] = None;
                continue;
            };
            if rpm.saturating_add(self.smoothing.tach_mismatch_rpm) >= target {
                self.state.mismatch_since[index] = None;
            } else if now - self.state.last_increase[index] >= self.smoothing.tach_spinup_grace_sec
            {
                let duration = self.smoothing.tach_mismatch_sec;
                if let Some(started) = self.state.mismatch_since[index] {
                    if now - started >= duration {
                        return Some(format!(
                            "fan{} tach {rpm} < target {target} for {duration:.0}s",
                            index + 1
                        ));
                    }
                } else {
                    self.state.mismatch_since[index] = Some(now);
                }
            }
        }
        None
    }

    fn closed_loop(
        &mut self,
        sample: ThermalSample,
        cpu: f64,
        gpu: f64,
        dt: f64,
    ) -> ([i64; 2], &'static str) {
        let now = sample.now;
        let cpu_index = usize::from(self.smoothing.cpu_fan_index == 1);
        let gpu_index = 1 - cpu_index;
        let feedforward = sample.feedforward_rpm.values();
        let maximum = self.limits.maximum.values();
        let mut raw = [0.0; 2];
        raw[cpu_index] = self.interpolate(cpu, &self.cpu_curve, cpu_index)
            + feedforward[cpu_index].max(0) as f64;
        raw[gpu_index] = self.interpolate(gpu, &self.gpu_curve, gpu_index)
            + feedforward[gpu_index].max(0) as f64;
        for (value, max) in raw.iter_mut().zip(maximum) {
            *value = value.min(max as f64);
        }
        let own = raw;
        let shared = self.smoothing.shared_heatsink_delta_rpm;
        let shared_delta = shared.min(
            sample
                .shared_heatsink_delta_override_rpm
                .unwrap_or(shared)
                .max(0),
        );
        let delta = shared_delta as f64;
        raw[0] = raw[0].max(raw[1] - delta);
        raw[1] = raw[1].max(raw[0] - delta);
        let desired: [i64; 2] = array::from_fn(|i| self.quantize(raw[i], i));
        let governor: [f64; 2] = array::from_fn(|i| {
            if raw[i] > own[i] {
                cpu.max(gpu)
            } else if i == cpu_index {
                cpu
            } else {
                gpu
            }
        });
        let feedforward_reduced = feedforward
            .into_iter()
            .zip(self.state.last_feedforward.values())
            .any(|(new, old)| new < old);
        if feedforward_reduced
            || self
                .state
                .last_shared_delta
                .is_some_and(|old| shared_delta > old)
        {
            self.state.direct_cooldown = [true; 2];
        }
        self.state.last_feedforward = sample.feedforward_rpm;
        self.state.last_shared_delta = Some(shared_delta);
        let returning_from_override = std::mem::take(&mut self.state.fixed_cooling_was_active);
        if returning_from_override {
            self.state.direct_cooldown = [true; 2];
            self.state.below_hysteresis_since = [None; 2];
            self.state.mismatch_since = [None; 2];
        }

        let Some(current_targets) = self.state.current_targets else {
            let max_up = self.smoothing.max_ramp_up_rpm_per_sec * dt;
            let targets = array::from_fn(|i| {
                let base = sample.measured_rpm[i].unwrap_or(desired[i]);
                if desired[i] > base {
                    self.state.last_increase[i] = now;
                    let ceiling = base as f64 + max_up;
                    if ceiling < desired[i] as f64 {
                        return self.quantize((ceiling / 100.0).floor() * 100.0, i);
                    }
                }
                desired[i]
            });
            self.state.peak_temp_for_target = governor;
            self.state.current_targets = Some(targets);
            return (targets, "initial active ramp");
        };

        let next = array::from_fn(|i| {
            let current = current_targets[i];
            let target = desired[i];
            let temp = governor[i];
            if target > current {
                let elapsed = if returning_from_override && feedforward[i] == 0 {
                    dt.max(100.0 / self.smoothing.max_ramp_up_rpm_per_sec)
                } else {
                    dt
                };
                let next = self.ramp(current, target, elapsed, i);
                self.state.peak_temp_for_target[i] = self.state.peak_temp_for_target[i].max(temp);
                self.state.below_hysteresis_since[i] = None;
                if next > current {
                    self.state.last_increase[i] = now;
                }
                self.state.direct_cooldown[i] = false;
                next
            } else if target < current
                && (self.state.direct_cooldown[i]
                    || temp <= self.state.peak_temp_for_target[i] - self.smoothing.hysteresis_c)
            {
                if self.state.direct_cooldown[i]
                    || self.state.below_hysteresis_since[i]
                        .is_some_and(|since| now - since >= self.smoothing.fall_delay_sec)
                {
                    let next = self.ramp(current, target, dt, i);
                    if next <= target {
                        self.state.peak_temp_for_target[i] = temp;
                        self.state.below_hysteresis_since[i] = None;
                        self.state.direct_cooldown[i] = false;
                    }
                    next
                } else {
                    self.state.below_hysteresis_since[i].get_or_insert(now);
                    self.state.ramp_credit[i] = 0.0;
                    current
                }
            } else {
                self.state.below_hysteresis_since[i] = None;
                self.state.direct_cooldown[i] = false;
                self.state.ramp_credit[i] = 0.0;
                current
            }
        });
        self.state.current_targets = Some(next);
        (next, "active closed-loop")
    }

    fn ramp(&mut self, current: i64, target: i64, dt: f64, index: usize) -> i64 {
        let rising = target > current;
        let (rate, direction) = if rising {
            (self.smoothing.max_ramp_up_rpm_per_sec, 1.0)
        } else {
            (self.smoothing.max_ramp_down_rpm_per_sec, -1.0)
        };
        let allowance = rate * dt + (direction * self.state.ramp_credit[index]).max(0.0);
        let next = if target.abs_diff(current) as f64 <= allowance {
            target
        } else if rising {
            current.max(((current as f64 + allowance) / 100.0).floor() as i64 * 100)
        } else {
            current.min(((current as f64 - allowance) / 100.0).ceil() as i64 * 100)
        };
        self.state.ramp_credit[index] = if next == current {
            direction * allowance
        } else {
            0.0
        };
        next
    }

    fn quantize(&self, rpm: f64, index: usize) -> i64 {
        let rounded = (((rpm + 50.0) / 100.0).floor() * 100.0) as i64;
        self.limits.minimum.values()[index].max(self.limits.maximum.values()[index].min(rounded))
    }

    fn interpolate(&self, temp: f64, curve: &[FanCurvePoint], index: usize) -> f64 {
        let minimum = self.limits.minimum.values()[index] as f64;
        let maximum = self.limits.maximum.values()[index] as f64;
        let (Some(first), Some(last)) = (curve.first(), curve.last()) else {
            return minimum;
        };
        let rpm = if temp <= first.temp_c {
            first.rpm as f64
        } else if temp < last.temp_c {
            curve
                .windows(2)
                .find(|p| p[0].temp_c <= temp && temp <= p[1].temp_c)
                .map_or(last.rpm as f64, |p| {
                    let fraction = (temp - p[0].temp_c) / (p[1].temp_c - p[0].temp_c).max(1.0);
                    p[0].rpm as f64 + fraction * (p[1].rpm - p[0].rpm) as f64
                })
        } else {
            last.rpm as f64
        };
        minimum.max(maximum.min(rpm))
    }
}
