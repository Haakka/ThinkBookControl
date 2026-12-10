use tb_protocol::{
    CooperativeConfig, CooperativePolicy, CooperativeRegime, CooperativeStatus, CpuTuningConfig,
    FanRPM, PowerSourceKind, ScenarioProfile, UnixMillis,
};

use crate::SensorSanitizer;

pub type ControlProfile = ScenarioProfile;
pub type SmuLimits = CpuTuningConfig;

#[derive(Debug, Clone)]
pub struct CooperativeInput {
    /// Monotonic seconds, on the same clock as GPU power samples and SMU attempts.
    pub now: f64,
    pub config: CooperativeConfig,
    pub profile: ControlProfile,
    pub power_source: PowerSourceKind,
    pub ec_cpu_c: Option<f64>,
    pub effective_gpu_c: Option<f64>,
    pub ec_cpu_skin_c: Option<f64>,
    pub gpu_p_state: Option<i64>,
    pub cpu_package_power_w: Option<f64>,
    pub gpu_power_w: Option<f64>,
    pub gpu_power_avg_w: Option<f64>,
    pub gpu_power_limit_w: Option<f64>,
    pub gpu_util_pct: Option<i64>,
    pub gpu_throttle_reasons: Option<u32>,
    pub gpu_power_fresh: bool,
    pub gpu_power_sample_at: Option<f64>,
    pub ec_cross_spl_w: Option<i64>,
    pub observe_only: bool,
    pub auto_co_busy: bool,
    pub smu_trial_active: bool,
    pub smu_inhibited: bool,
    pub is_emergency: bool,
    pub is_turbo_blast: bool,
    pub is_manual_fan: bool,
    pub current_applied_smu: Option<SmuLimits>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct CooperativeDecision {
    pub status: CooperativeStatus,
    pub recommended_smu_limits: Option<SmuLimits>,
    pub feedforward_rpm: FanRPM,
    pub shared_heatsink_delta_override_rpm: Option<i64>,
    pub should_restore_base_profile: bool,
}

#[derive(Default)]
struct PowerBudget {
    last_sample_at: Option<f64>,
    cpu_w: Option<f64>,
    over_since: Option<f64>,
    recovered_since: Option<f64>,
    cpu_cap_w: Option<i64>,
}

impl PowerBudget {
    fn clear_cap(&mut self) {
        self.over_since = None;
        self.recovered_since = None;
        self.cpu_cap_w = None;
    }

    fn smooth_cpu(&mut self, watts: f64, sample_at: f64) -> bool {
        if let Some(last) = self.last_sample_at {
            let dt = sample_at - last;
            if dt == 0.0 {
                return false;
            }
            if let Some(cpu_w) = self.cpu_w
                && (0.0..=3.0).contains(&dt)
            {
                self.cpu_w = Some(cpu_w + (1.0 - (-dt / 3.0).exp()) * (watts - cpu_w));
                self.last_sample_at = Some(sample_at);
                return true;
            }
            self.clear_cap();
        }
        self.cpu_w = Some(watts);
        self.last_sample_at = Some(sample_at);
        true
    }

    fn update_cap(
        &mut self,
        sample_at: f64,
        combined_w: f64,
        gpu_w: f64,
        budget_w: f64,
        gpu_active: bool,
        cpu_range: std::ops::RangeInclusive<i64>,
    ) {
        let headroom = budget_w - gpu_w;
        let base_w = *cpu_range.end();
        let target = (headroom.floor() as i64).clamp(*cpu_range.start(), base_w);
        if self.cpu_cap_w.is_some() {
            // The trim lowers measured CPU watts. Release on recovered GPU headroom.
            if gpu_w <= 23.0 || headroom >= base_w as f64 {
                let recovered = *self.recovered_since.get_or_insert(sample_at);
                if sample_at - recovered >= 7.0 {
                    self.clear_cap();
                }
            } else {
                self.recovered_since = None;
                self.cpu_cap_w = Some(target);
            }
        } else if gpu_active && combined_w > budget_w + 5.0 && target < base_w {
            let over = *self.over_since.get_or_insert(sample_at);
            if sample_at - over >= 4.0 {
                self.cpu_cap_w = Some(target);
            }
        } else {
            self.over_since = None;
        }
    }
}

struct ThermalHistory {
    at: f64,
    cpu: Option<f64>,
    gpu: Option<f64>,
}

#[derive(Default)]
pub struct CooperativeController {
    regime: CooperativeRegime,
    regime_since: Option<f64>,
    cooled_since: Option<f64>,
    previous: Option<ThermalHistory>,
    fan_ema: (f64, f64),
    gpu_power_lift_rpm: f64,
    using_gpu_power: bool,
    budget_profile_id: Option<String>,
    power_budget: PowerBudget,
    needs_budget_restore: bool,
    last_smu_attempt_at: Option<f64>,
    first_saturated_write: bool,
    last_smu_apply_at: Option<UnixMillis>,
    smu_adjustment_count: i64,
}

use CooperativeRegime::{
    Battery, CombinedLoad, CpuHeavy, Disabled, GpuHeavy, Idle, Suspended, ThermalSaturated,
};

impl CooperativeController {
    pub fn last_smu_apply_at(&self) -> Option<UnixMillis> {
        self.last_smu_apply_at
    }

    pub fn smu_adjustment_count(&self) -> i64 {
        self.smu_adjustment_count
    }

    pub fn reset(&mut self) {
        *self = Self {
            last_smu_apply_at: self.last_smu_apply_at,
            smu_adjustment_count: self.smu_adjustment_count,
            ..Self::default()
        };
    }

    /// The wall timestamp is supplied by the caller for telemetry only.
    pub fn record_smu_apply(&mut self, now: f64, timestamp: UnixMillis) {
        self.note_smu_write(now);
        self.last_smu_apply_at = Some(timestamp);
        self.smu_adjustment_count += 1;
    }

    pub fn note_smu_write(&mut self, now: f64) {
        self.last_smu_attempt_at = Some(now);
    }

    pub fn restore_base_profile(
        &mut self,
        base: SmuLimits,
        applied: SmuLimits,
        now: f64,
    ) -> Option<SmuLimits> {
        let mut target = base.clamped();
        target.use_all_core_co(applied.co_all());
        target.set_ccd_offsets(applied.ccd_offsets());
        target.bios_co_takeover = applied.bios_co_takeover;
        self.adjustment(target, applied.clamped(), now, true)
    }

    pub fn step(&mut self, input: &CooperativeInput, allow_smu_write: bool) -> CooperativeDecision {
        let config = input.config.clamped();
        let (cpu, gpu, skin) = (input.ec_cpu_c, input.effective_gpu_c, input.ec_cpu_skin_c);
        let old_regime = self.regime;
        let old_sample = self.previous.replace(ThermalHistory {
            at: input.now,
            cpu,
            gpu,
        });
        let dt = old_sample.as_ref().map_or(0.0, |old| input.now - old.at);
        let cpu_slope = slope(cpu, old_sample.as_ref().and_then(|old| old.cpu), dt);
        let gpu_slope = slope(gpu, old_sample.and_then(|old| old.gpu), dt);
        let gpu_watts = input
            .gpu_power_w
            .filter(|w| input.gpu_power_fresh && SensorSanitizer::GPU_POWER_RANGE.contains(w));
        let sustained_gpu_w = input
            .gpu_power_avg_w
            .filter(|w| SensorSanitizer::GPU_POWER_RANGE.contains(w))
            .or(gpu_watts);
        let gpu_limit_w = input
            .gpu_power_limit_w
            .filter(|w| SensorSanitizer::GPU_POWER_LIMIT_RANGE.contains(w))
            .unwrap_or(115.0);
        let power_load = gpu_watts.map(|w| {
            gpu_power_load(
                w,
                sustained_gpu_w.unwrap_or(w),
                gpu_limit_w,
                input,
                matches!(self.regime, GpuHeavy | CombinedLoad),
            )
        });
        if self.using_gpu_power != gpu_watts.is_some() {
            self.using_gpu_power = gpu_watts.is_some();
            self.regime_since = None;
        }
        if self.budget_profile_id.as_ref() != Some(&input.profile.id) {
            self.budget_profile_id = Some(input.profile.id.clone());
            self.power_budget = PowerBudget::default();
        }

        let base = input.profile.cpu_tuning.map(CpuTuningConfig::clamped);
        if !config.enabled {
            self.transition(Disabled, input.now);
        } else if input.observe_only
            || input.profile.is_factory_auto()
            || input.auto_co_busy
            || input.smu_trial_active
            || input.smu_inhibited
            || base.is_none()
        {
            self.transition(Suspended, input.now);
        } else if input.power_source == PowerSourceKind::Battery {
            self.transition(Battery, input.now);
        } else if let Some(base) = base {
            self.classify(input, config, base, gpu_slope, power_load);
        }

        let mut status = CooperativeStatus {
            enabled: config.enabled,
            policy: config.policy,
            regime: self.regime,
            base_cpu_stapm_w: base.map(|base| base.stapm_w),
            cpu_temp_slope_c_per_sec: cpu_slope,
            gpu_temp_slope_c_per_sec: gpu_slope,
            last_smu_apply_at: self.last_smu_apply_at,
            smu_adjustment_count: self.smu_adjustment_count,
            ..CooperativeStatus::default()
        };
        if let Some(base) = base
            && input.power_source == PowerSourceKind::Ac
            && !matches!(self.regime, Disabled | Suspended)
        {
            status.combined_power_budget_w =
                Some(175.0_f64.min(base.stapm_w as f64 + gpu_limit_w * 0.85));
        }
        let sample_at = input.gpu_power_sample_at.unwrap_or(input.now);
        if let (Some(gpu_watts), Some(cpu_w)) = (gpu_watts, input.cpu_package_power_w)
            && SensorSanitizer::PACKAGE_POWER_RANGE.contains(&cpu_w)
            && sample_at.is_finite()
        {
            let is_new = self.power_budget.smooth_cpu(cpu_w, sample_at);
            let sustained_w = sustained_gpu_w.unwrap_or(gpu_watts);
            let combined_w = self.power_budget.cpu_w.unwrap_or(cpu_w) + sustained_w;
            status.combined_power_w = Some(combined_w);
            if let Some(budget) = status.combined_power_budget_w {
                status.combined_power_headroom_w = Some(budget - combined_w);
                if self.regime == ThermalSaturated || input.is_emergency {
                    self.power_budget.clear_cap();
                } else if is_new && let Some(base) = base {
                    self.power_budget.update_cap(
                        sample_at,
                        combined_w,
                        sustained_w,
                        budget,
                        power_load == Some(true),
                        cross_floor(input, config, base)..=base.stapm_w,
                    );
                }
            } else {
                self.power_budget.clear_cap();
            }
        } else {
            self.power_budget = PowerBudget::default();
        }

        let Some(base) = base.filter(|_| !matches!(self.regime, Disabled | Suspended)) else {
            self.fan_ema = (0.0, 0.0);
            self.gpu_power_lift_rpm = 0.0;
            self.needs_budget_restore = false;
            if self.regime == Suspended {
                status.reason = "协作控制暂停，等待风扇与 CPU 调校可用".into();
            }
            return CooperativeDecision {
                status,
                recommended_smu_limits: None,
                feedforward_rpm: FanRPM::default(),
                shared_heatsink_delta_override_rpm: None,
                should_restore_base_profile: !matches!(old_regime, Disabled | Suspended),
            };
        };

        let pstate_pressure = if active_p_state(input) && gpu_watts.is_none() {
            0.15
        } else {
            0.0
        };
        let gpu_pressure = unit(
            (gpu.unwrap_or(58.0) - 58.0) / 27.0
                + pstate_pressure
                + 0.2_f64.min(gpu_slope.max(0.0) * 0.06),
        );
        let skin_target = config.skin_temp_target_c;
        let skin_pressure = unit((skin.unwrap_or(skin_target - 4.0) - skin_target + 4.0) / 8.0);
        let cross_floor = cross_floor(input, config, base);
        let fan_cap = config.max_fan_feedforward_rpm as f64;
        // RUSD clock throttle bits 5 and 6 indicate software and hardware thermal slowdown.
        let gpu_thermally_throttled =
            gpu_watts.is_some() && input.gpu_throttle_reasons.unwrap_or(0) & 0x60 != 0;
        let mut target = base;
        let mut desired_fan = (0.0, 0.0);
        let mut shared_delta = None;

        let reason = match self.regime {
            Battery => {
                target = scaled(base, base.stapm_w.min(35));
                target.slow_w = target.slow_w.min(target.stapm_w + 10);
                target.fast_w = target.fast_w.min(target.slow_w + 15);
                "电池供电，限制 CPU 持续与瞬时功耗"
            }
            ThermalSaturated => {
                target = scaled(base, cross_floor);
                let trim = if config.policy == CooperativePolicy::QuietSkin || skin_pressure >= 1.0
                {
                    4
                } else {
                    2
                };
                target.tctl_c = base.tctl_c.min((base.tctl_c - trim).max(72));
                desired_fan = (fan_cap, fan_cap);
                shared_delta = Some(300);
                "散热接近上限，降低 CPU 功耗并加强双风扇散热"
            }
            CombinedLoad => {
                let pressure = unit(gain(config.policy) * gpu_pressure + 0.5 * skin_pressure);
                let trim = ((base.stapm_w - cross_floor) as f64 * pressure).round() as i64;
                target = scaled(base, base.stapm_w - trim);
                let cooling = gpu_pressure.max(skin_pressure) * fan_cap;
                desired_fan = (0.85 * cooling, cooling);
                shared_delta = Some(300);
                "CPU 与 GPU 同时重载，按温度分配散热余量"
            }
            GpuHeavy => {
                if gpu_watts.is_none() {
                    target.slow_w = base.slow_w.min(base.stapm_w + 10);
                    target.fast_w = base.fast_w.min(base.stapm_w + 20);
                }
                if gpu_slope > 0.0 || gpu.unwrap_or(0.0) >= 68.0 {
                    let cooling = gpu_pressure.max(0.15) * fan_cap;
                    desired_fan = (0.7 * cooling, cooling);
                }
                if gpu_watts.is_none() {
                    "GPU 重载，收敛 CPU 瞬时功耗"
                } else {
                    "GPU 重载，功耗前馈散热"
                }
            }
            CpuHeavy => {
                if let Some(skin) = skin
                    && skin > skin_target + 1.5
                {
                    let trim = 5 + 5.0_f64.min((skin - skin_target - 1.5) * 2.0) as i64;
                    target = scaled(
                        base,
                        base.stapm_w
                            .min(config.min_cpu_stapm_w.max(base.stapm_w - trim)),
                    );
                }
                let cooling = unit(cpu_slope / 4.0) * fan_cap * 0.35;
                desired_fan = (cooling, cooling * 0.6);
                "CPU 重载，优先保留 CPU 功耗"
            }
            Idle => "负载较轻，使用场景默认功耗",
            Disabled | Suspended => {
                unreachable!("inactive regimes return before target calculation")
            }
        };
        status.reason = reason.into();

        if let Some(cap) = self.power_budget.cpu_cap_w
            && cap < target.stapm_w
        {
            let budget_target = scaled(base, cap);
            target.stapm_w = budget_target.stapm_w;
            target.slow_w = target.slow_w.min(budget_target.slow_w);
            target.fast_w = target.fast_w.min(budget_target.fast_w);
            status.reason = "CPU 与 GPU 持续超出联合功耗预算，降低 CPU 功耗".into();
            self.needs_budget_restore = true;
        }

        let fan = if input.is_emergency
            || input.is_turbo_blast
            || input.is_manual_fan
            || self.regime == Battery
        {
            self.fan_ema = (0.0, 0.0);
            self.gpu_power_lift_rpm = 0.0;
            shared_delta = None;
            FanRPM::default()
        } else {
            if let Some(gpu_watts) = gpu_watts {
                let requested = unit((gpu_watts - 22.0) / (gpu_limit_w - 22.0).max(1.0)) * fan_cap;
                let decay = (-dt.clamp(0.0, 10.0) / 3.0).exp();
                let lift = requested + (self.gpu_power_lift_rpm - requested) * decay;
                self.gpu_power_lift_rpm = fan_cap.min(requested.max(lift));
                if self.gpu_power_lift_rpm < 0.5 {
                    self.gpu_power_lift_rpm = 0.0;
                }
            } else {
                self.gpu_power_lift_rpm = 0.0;
            }
            if gpu_thermally_throttled {
                desired_fan.0 = desired_fan.0.max(fan_cap * 0.14);
                desired_fan.1 = desired_fan.1.max(fan_cap * 0.2);
            }
            self.fan_ema = match self.regime {
                ThermalSaturated => desired_fan,
                Idle if !gpu_thermally_throttled => (0.0, 0.0),
                _ => (
                    ema(self.fan_ema.0, desired_fan.0),
                    ema(self.fan_ema.1, desired_fan.1),
                ),
            };
            let cpu = fan_cap
                .min(self.fan_ema.0.max(0.7 * self.gpu_power_lift_rpm))
                .round() as i64;
            let gpu = fan_cap
                .min(self.fan_ema.1.max(self.gpu_power_lift_rpm))
                .round() as i64;
            if input.profile.smoothing.cpu_fan_index == 0 {
                FanRPM::new(cpu, gpu)
            } else {
                FanRPM::new(gpu, cpu)
            }
        };
        status.gpu_power_feedforward_rpm = self.gpu_power_lift_rpm.round() as i64;
        if self.regime != Battery {
            status.gpu_control_source = Some(
                if gpu_watts.is_some() {
                    "power"
                } else {
                    "thermal"
                }
                .into(),
            );
        }
        status.target_cpu_stapm_w = Some(target.stapm_w);
        status.target_cpu_slow_w = Some(target.slow_w);
        status.target_cpu_fast_w = Some(target.fast_w);
        status.target_cpu_tctl_c = Some(target.tctl_c);
        status.cpu_power_shift_w = target.stapm_w - base.stapm_w;
        status.fan1_feedforward_rpm = fan.fan1;
        status.fan2_feedforward_rpm = fan.fan2;
        status.effective_shared_delta_rpm =
            shared_delta.map(|delta| delta.min(input.profile.smoothing.shared_heatsink_delta_rpm));
        status.gpu_thermal_pressure = gpu_pressure;
        status.skin_thermal_pressure = skin_pressure;

        let applied = input
            .current_applied_smu
            .map_or(base, CpuTuningConfig::clamped);
        let recommended_smu_limits = if !allow_smu_write {
            None
        } else if self.needs_budget_restore && target == base {
            if (
                applied.stapm_w,
                applied.slow_w,
                applied.fast_w,
                applied.tctl_c,
            ) == (base.stapm_w, base.slow_w, base.fast_w, base.tctl_c)
            {
                self.needs_budget_restore = false;
                None
            } else {
                self.restore_base_profile(base, applied, input.now)
            }
        } else {
            self.adjustment(target, applied, input.now, false)
        };

        CooperativeDecision {
            status,
            recommended_smu_limits,
            feedforward_rpm: fan,
            shared_heatsink_delta_override_rpm: shared_delta,
            should_restore_base_profile: false,
        }
    }

    fn classify(
        &mut self,
        input: &CooperativeInput,
        config: CooperativeConfig,
        base: SmuLimits,
        gpu_slope: f64,
        power_load: Option<bool>,
    ) {
        let now = input.now;
        let cpu = input.ec_cpu_c.unwrap_or(f64::NEG_INFINITY);
        let gpu = input.effective_gpu_c.unwrap_or(f64::NEG_INFINITY);
        let skin = input.ec_cpu_skin_c.unwrap_or(f64::NEG_INFINITY);
        let limit = base.tctl_c as f64;
        let hot_skin = config.skin_temp_target_c + 4.0;
        if (cpu >= limit - 2.0 && gpu >= 78.0) || skin >= hot_skin || gpu >= 84.0 {
            self.cooled_since = None;
            self.transition(ThermalSaturated, now);
            return;
        }
        if self.regime == ThermalSaturated {
            let still_hot =
                (cpu >= limit - 5.0 && gpu >= 75.0) || skin >= hot_skin - 3.0 || gpu >= 81.0;
            if still_hot || input.ec_cpu_c.is_none() || input.effective_gpu_c.is_none() {
                self.cooled_since = None;
                return;
            }
            if now - *self.cooled_since.get_or_insert(now) < 6.0 {
                return;
            }
        } else if !matches!(self.regime, Disabled | Suspended)
            && self.regime_since.is_some_and(|since| now - since < 4.0)
        {
            return;
        }
        let was_cpu_active = matches!(self.regime, CpuHeavy | CombinedLoad);
        let was_gpu_active = matches!(self.regime, GpuHeavy | CombinedLoad);
        let watts = input.cpu_package_power_w.unwrap_or(0.0);
        let cpu_active = watts >= if was_cpu_active { 24.0 } else { 28.0 }
            || cpu >= if was_cpu_active { 68.0 } else { 70.0 };
        let gpu_hot = gpu >= if was_gpu_active { 62.0 } else { 65.0 };
        let gpu_rising = gpu_slope >= if was_gpu_active { 0.4 } else { 0.8 };
        let gpu_active = match power_load {
            Some(load) => load || gpu_hot || (gpu >= 60.0 && gpu_rising),
            None => active_p_state(input) || gpu_hot || gpu_rising,
        };
        let next = match (cpu_active, gpu_active) {
            (true, true) => CombinedLoad,
            (true, false) => CpuHeavy,
            (false, true) => GpuHeavy,
            (false, false) => Idle,
        };
        self.transition(next, now);
    }

    fn transition(&mut self, next: CooperativeRegime, now: f64) {
        if self.regime == next {
            return;
        }
        self.regime = next;
        self.regime_since = Some(now);
        self.cooled_since = None;
        self.first_saturated_write = next == ThermalSaturated;
    }

    fn adjustment(
        &mut self,
        target: SmuLimits,
        applied: SmuLimits,
        now: f64,
        exact_restore: bool,
    ) -> Option<SmuLimits> {
        let cooldown = if self.first_saturated_write && !exact_restore {
            3.0
        } else {
            5.0
        };
        if self
            .last_smu_attempt_at
            .is_some_and(|last| now - last < cooldown)
        {
            return None;
        }
        let outside_deadband = target.stapm_w.abs_diff(applied.stapm_w) >= 3
            || target.slow_w.abs_diff(applied.slow_w) >= 4
            || target.fast_w.abs_diff(applied.fast_w) >= 5
            || target.tctl_c.abs_diff(applied.tctl_c) >= 2;
        if !(if exact_restore {
            target != applied
        } else {
            outside_deadband
        }) {
            return None;
        }
        let slew = |desired: i64, current: i64| desired.clamp(current - 15, current + 8);
        let mut step = target;
        step.stapm_w = slew(target.stapm_w, applied.stapm_w);
        step.slow_w = slew(target.slow_w, applied.slow_w);
        step.fast_w = slew(target.fast_w, applied.fast_w);
        self.note_smu_write(now);
        if !exact_restore {
            self.first_saturated_write = false;
        }
        Some(step)
    }
}

fn active_p_state(input: &CooperativeInput) -> bool {
    input
        .gpu_p_state
        .is_some_and(|state| (0..=3).contains(&state))
}

fn gpu_power_load(
    instant_w: f64,
    sustained_w: f64,
    limit_w: f64,
    input: &CooperativeInput,
    was_active: bool,
) -> bool {
    if instant_w <= 22.0 {
        return false;
    }
    if was_active {
        return sustained_w >= 23.0;
    }
    if sustained_w >= 30.0_f64.max(0.25 * limit_w) {
        return true;
    }
    let high_util = input
        .gpu_util_pct
        .is_some_and(|util| (60..=100).contains(&util));
    sustained_w >= 25.0
        && (high_util || (active_p_state(input) && input.effective_gpu_c.unwrap_or(0.0) >= 60.0))
}

fn cross_floor(input: &CooperativeInput, config: CooperativeConfig, base: SmuLimits) -> i64 {
    let cross_spl = input
        .ec_cross_spl_w
        .filter(|w| (20..=65).contains(w))
        .unwrap_or(35);
    base.stapm_w.min(config.min_cpu_stapm_w.max(cross_spl))
}

fn scaled(base: SmuLimits, stapm: i64) -> SmuLimits {
    let ratio = stapm as f64 / base.stapm_w as f64;
    let mut tuning = base;
    tuning.stapm_w = stapm;
    tuning.slow_w = stapm.max((base.slow_w as f64 * ratio).round() as i64);
    tuning.fast_w = tuning
        .slow_w
        .max((base.fast_w as f64 * ratio).round() as i64);
    tuning
}

fn gain(policy: CooperativePolicy) -> f64 {
    match policy {
        CooperativePolicy::GpuPriority => 0.90,
        CooperativePolicy::QuietSkin => 0.80,
        CooperativePolicy::Balanced => 0.65,
        CooperativePolicy::CpuPriority => 0.35,
    }
}

fn slope(current: Option<f64>, previous: Option<f64>, seconds: f64) -> f64 {
    if let (Some(current), Some(previous)) = (current, previous)
        && current.is_finite()
        && previous.is_finite()
        && (0.1..=10.0).contains(&seconds)
    {
        return (current - previous) / seconds;
    }
    0.0
}

fn unit(value: f64) -> f64 {
    1.0_f64.min(value.max(0.0))
}

fn ema(old: f64, target: f64) -> f64 {
    old + (if target > old { 0.45 } else { 0.12 }) * (target - old)
}
