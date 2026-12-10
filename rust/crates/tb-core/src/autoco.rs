use tb_protocol::{
    AutoCoCcdResult, AutoCoProbeCCD, AutoCoProbeMode, AutoCoProbePhase, AutoCoProbeState,
    AutoCoProbeStatus, AutoCoStepResult, AutoFmaxPointResult, AutoFmaxProfileTarget,
    AutoProfileTuningRecommendation, CpuCcdOffsets,
};

use AutoCoProbePhase::{AllCoreThroughput, Baseline, CombinedVerify, FmaxSweep, SingleCorePulse};
use AutoCoProbeStatus::{Aborted, Completed, RecoveredAfterReboot, Running};

#[derive(Default)]
pub struct AutoCoStateMachine {
    state: AutoCoProbeState,
}

impl AutoCoStateMachine {
    const THROUGHPUT_FLOOR: f64 = 0.95;
    const PLATEAU_GAIN_THRESHOLD: f64 = 0.0025;

    pub fn new(state: AutoCoProbeState) -> Self {
        Self { state }
    }

    pub fn state(&self) -> &AutoCoProbeState {
        &self.state
    }

    pub fn start(
        &mut self,
        mode: AutoCoProbeMode,
        boot_id: String,
        per_ccd: bool,
        fmax_targets: Vec<AutoFmaxProfileTarget>,
        include_combined_verify: bool,
    ) -> bool {
        if self.state.status == Running || boot_id.is_empty() {
            return false;
        }
        self.state = AutoCoProbeState {
            status: Running,
            mode: Some(mode),
            boot_id: Some(boot_id),
            phase: Some(Baseline),
            hold_co_at_zero: self.state.hold_co_at_zero,
            include_combined_verify,
            fmax_targets,
            ccd: per_ccd.then_some(AutoCoProbeCCD::Ccd0),
            ..AutoCoProbeState::default()
        };
        true
    }

    fn in_phase(&self, phase: AutoCoProbePhase) -> bool {
        self.state.status == Running && self.state.phase == Some(phase)
    }

    pub fn pass_baseline(&mut self, result: AutoCoStepResult) {
        if !self.in_phase(Baseline) || result.co != 0 {
            return;
        }
        self.state.baseline = Some(result);
        self.advance();
    }

    pub fn pass_single_core(&mut self) {
        if self.in_phase(SingleCorePulse) {
            self.state.phase = Some(AllCoreThroughput);
        }
    }

    pub fn has_throughput_regression(&self, result: &AutoCoStepResult) -> bool {
        let Some(score) = result
            .all_core_score
            .filter(|score| score.is_finite() && *score > 0.0)
        else {
            return false;
        };
        let references = [self.state.baseline.as_ref(), self.state.steps.last()];
        references
            .into_iter()
            .flatten()
            .filter_map(|step| step.all_core_score)
            .filter(|score| score.is_finite() && *score > 0.0)
            .reduce(f64::max)
            .is_some_and(|reference| score <= reference * Self::THROUGHPUT_FLOOR)
    }

    pub fn pass_candidate(&mut self, result: AutoCoStepResult) {
        let Some(mode) = self.state.mode else {
            return;
        };
        if !self.in_phase(AllCoreThroughput) || self.state.candidate_co != Some(result.co) {
            return;
        }
        let regressed = self.has_throughput_regression(&result);
        let co = result.co;
        self.state.steps.push(result);
        if regressed {
            self.state.failed_co = Some(co);
            self.state.reason = Some("All-core throughput dropped by at least 5% versus baseline or the previous candidate.".into());
            self.finish_co_stage(mode);
        } else {
            self.state.last_passed_co = co;
            self.advance();
        }
    }

    pub fn pass_combined_verify(&mut self, result: AutoCoStepResult, passed: bool) {
        let Some(mode) = self.state.mode else {
            return;
        };
        if !self.in_phase(CombinedVerify) {
            return;
        }
        self.state.combined_result = Some(result);
        if !passed {
            if let Some(offsets) = self.state.recommended_ccd_offsets {
                self.state.recommended_ccd_offsets = Some(back_off(offsets));
            } else if let Some(co) = self.state.recommended_co
                && co < 0
            {
                self.state.recommended_co = Some((co + 2).min(0));
            }
            self.state.reason = Some("双 CCD 联合复核出现波动，已自动回退 2 档安全余量。".into());
        }
        self.start_fmax_or_finish(mode);
    }

    pub fn record_fmax_point(&mut self, point: AutoFmaxPointResult) {
        if let Some(mode) = self.state.mode
            && self.in_phase(FmaxSweep)
        {
            self.state.current_fmax_points.push(point);
            self.advance_fmax(mode);
        }
    }

    pub fn skip_current_fmax_point(&mut self) {
        if let Some(mode) = self.state.mode
            && self.in_phase(FmaxSweep)
        {
            self.advance_fmax(mode);
        }
    }

    pub fn abort(&mut self, reason: impl Into<String>) {
        if self.state.status != Running {
            return;
        }
        self.finish(Aborted);
        self.state.reason = Some(reason.into());
    }

    pub fn recover_after_reboot(&mut self, boot_id: &str) -> bool {
        if self.state.status != Running
            || boot_id.is_empty()
            || self.state.boot_id.as_deref() == Some(boot_id)
        {
            return false;
        }
        match self.state.phase {
            Some(CombinedVerify) => {
                self.state.recommended_ccd_offsets =
                    self.state.recommended_ccd_offsets.map(back_off);
            }
            Some(FmaxSweep) => {}
            _ => {
                self.state.failed_co = self.state.candidate_co;
                self.store_recommendation(Self::recommendation(
                    self.state.last_passed_co,
                    self.state.mode.unwrap_or(AutoCoProbeMode::Quick),
                ));
            }
        }
        self.finish(RecoveredAfterReboot);
        self.state.reason = Some(
            if self.state.boot_id.is_none() {
                "The probe's previous boot could not be identified."
            } else {
                "The system rebooted during the probe."
            }
            .into(),
        );
        self.state.hold_co_at_zero = true;
        true
    }

    pub fn dismiss(&mut self) {
        if self.state.status != Running {
            self.state = AutoCoProbeState {
                hold_co_at_zero: self.state.hold_co_at_zero,
                ..AutoCoProbeState::default()
            };
        }
    }

    pub fn clear_recovery_hold(&mut self) {
        self.state.hold_co_at_zero = false;
    }

    pub fn recommendation(last_passed_co: i64, mode: AutoCoProbeMode) -> i64 {
        (last_passed_co.clamp(-25, 0) + mode.margin()).min(0)
    }

    pub fn recommendation_with_steps(
        steps: &[AutoCoStepResult],
        last_passed_co: i64,
        mode: AutoCoProbeMode,
    ) -> i64 {
        let base = Self::recommendation(last_passed_co, mode);
        if last_passed_co <= -20
            && let [.., previous, last] = steps
            && last.co == last_passed_co
            && let (Some(last_score), Some(previous_score)) =
                (last.all_core_score, previous.all_core_score)
            && previous_score > 0.0
            && (last_score - previous_score) / previous_score < Self::PLATEAU_GAIN_THRESHOLD
        {
            return base.max(previous.co.saturating_add(mode.margin())).min(0);
        }
        base
    }

    fn advance(&mut self) {
        let Some(mode) = self.state.mode else {
            return;
        };
        if let Some(&co) = mode.candidates().get(self.state.steps.len()) {
            self.state.candidate_co = Some(co);
            self.state.phase = Some(SingleCorePulse);
        } else {
            self.finish_co_stage(mode);
        }
    }

    fn finish_co_stage(&mut self, mode: AutoCoProbeMode) {
        let recommendation = if self.state.failed_co.is_none() {
            Self::recommendation_with_steps(&self.state.steps, self.state.last_passed_co, mode)
        } else {
            Self::recommendation(self.state.last_passed_co, mode)
        };
        if self.state.ccd == Some(AutoCoProbeCCD::Ccd0) {
            self.state.completed_ccd0 = Some(AutoCoCcdResult {
                baseline: self.state.baseline.take(),
                steps: std::mem::take(&mut self.state.steps),
                failed_co: self.state.failed_co.take(),
                recommended_co: recommendation,
            });
            self.state.ccd = Some(AutoCoProbeCCD::Ccd1);
            self.state.phase = Some(Baseline);
            self.state.candidate_co = None;
            self.state.last_passed_co = 0;
            self.state.reason = None;
            return;
        }
        self.store_recommendation(recommendation);
        self.state.candidate_co = None;
        let has_negative_curve = self
            .state
            .recommended_ccd_offsets
            .is_some_and(|ccd| ccd.ccd0 < 0 || ccd.ccd1 < 0)
            || self.state.recommended_co.is_some_and(|co| co < 0);
        if self.state.include_combined_verify
            && self.state.ccd == Some(AutoCoProbeCCD::Ccd1)
            && has_negative_curve
        {
            self.state.phase = Some(CombinedVerify);
        } else {
            self.start_fmax_or_finish(mode);
        }
    }

    fn start_fmax_or_finish(&mut self, mode: AutoCoProbeMode) {
        if let Some(target) = self.state.fmax_targets.first() {
            self.state.fmax_profile_index = 0;
            self.state.fmax_candidate_index = 0;
            self.state.current_fmax_points.clear();
            self.state.phase = Some(FmaxSweep);
            self.state.active_profile_id = Some(target.profile_id.clone());
            self.state.active_fmax_mhz = Some(mode.fmax_candidates()[0]);
        } else {
            self.finish(Completed);
        }
    }

    fn advance_fmax(&mut self, mode: AutoCoProbeMode) {
        self.state.fmax_candidate_index = self.state.fmax_candidate_index.saturating_add(1);
        let candidates = mode.fmax_candidates();
        if let Some(&mhz) = usize::try_from(self.state.fmax_candidate_index)
            .ok()
            .and_then(|i| candidates.get(i))
        {
            self.state.active_fmax_mhz = Some(mhz);
            return;
        }
        let targets = &self.state.fmax_targets;
        if let Some(target) = usize::try_from(self.state.fmax_profile_index)
            .ok()
            .and_then(|i| targets.get(i))
        {
            let rec = AutoTuningRecommender::recommend(
                target,
                &self.state.current_fmax_points,
                self.state.recommended_co,
                self.state.recommended_ccd_offsets,
            );
            if self.state.recommended_boost_limit_mhz.is_none() && targets.len() == 1 {
                self.state.recommended_boost_limit_mhz = rec.recommended_boost_limit_mhz;
            }
            self.state.profile_recommendations.push(rec);
        }
        self.state.current_fmax_points.clear();
        self.state.fmax_profile_index = self.state.fmax_profile_index.saturating_add(1);
        if let Some(target) = usize::try_from(self.state.fmax_profile_index)
            .ok()
            .and_then(|i| targets.get(i))
        {
            self.state.fmax_candidate_index = 0;
            self.state.active_profile_id = Some(target.profile_id.clone());
            self.state.active_fmax_mhz = Some(candidates[0]);
        } else {
            self.finish(Completed);
        }
    }

    fn finish(&mut self, status: AutoCoProbeStatus) {
        self.state.status = status;
        self.state.phase = None;
        self.state.candidate_co = None;
        self.state.active_profile_id = None;
        self.state.active_fmax_mhz = None;
    }

    fn store_recommendation(&mut self, value: i64) {
        match self.state.ccd {
            None => self.state.recommended_co = Some(value),
            Some(AutoCoProbeCCD::Ccd0) => {
                self.state.recommended_ccd_offsets = Some(CpuCcdOffsets {
                    ccd0: value,
                    ccd1: 0,
                })
            }
            Some(AutoCoProbeCCD::Ccd1) => {
                let ccd0 = self
                    .state
                    .completed_ccd0
                    .as_ref()
                    .map_or(0, |ccd| ccd.recommended_co);
                self.state.recommended_ccd_offsets = Some(CpuCcdOffsets { ccd0, ccd1: value });
            }
        }
    }
}

fn back_off(ccd: CpuCcdOffsets) -> CpuCcdOffsets {
    let relax = |co: i64| if co < 0 { (co + 2).min(0) } else { 0 };
    CpuCcdOffsets {
        ccd0: relax(ccd.ccd0),
        ccd1: relax(ccd.ccd1),
    }
}

pub struct AutoTuningRecommender;

impl AutoTuningRecommender {
    pub fn recommend(
        target: &AutoFmaxProfileTarget,
        points: &[AutoFmaxPointResult],
        base_co: Option<i64>,
        base_ccd_offsets: Option<CpuCcdOffsets>,
    ) -> AutoProfileTuningRecommendation {
        let mut annotated = points.to_vec();
        annotated.sort_by_key(|point| point.mhz);
        let mut rec = AutoProfileTuningRecommendation {
            profile_id: target.profile_id.clone(),
            profile_name: target.profile_name.clone(),
            recommended_co: base_co,
            recommended_ccd_offsets: base_ccd_offsets,
            recommended_boost_limit_mhz: None,
            clock_stretching_detected: false,
            rationale: String::new(),
            fmax_points: vec![],
        };
        if annotated.is_empty() {
            rec.rationale = "未采集到有效频点，保持当前固件策略。".into();
            return rec;
        }

        let sc = |pt: &AutoFmaxPointResult| pt.single_core_score.unwrap_or(0.0);
        let ac = |pt: &AutoFmaxPointResult| pt.all_core_score.unwrap_or(0.0);
        // Swift max keeps the first point on ties.
        let best_sc = first_max(annotated.iter(), sc);
        let best_ac = first_max(annotated.iter(), ac);
        let (sc_score, sc_mhz) = (sc(best_sc).max(0.0), best_sc.mhz);
        let (ac_score, ac_mhz) = (ac(best_ac).max(0.0), best_ac.mhz);
        for pt in &mut annotated {
            let sc_drop = sc_score > 0.0
                && pt.mhz > sc_mhz
                && pt.single_core_score.unwrap_or(sc_score) < sc_score * 0.88;
            let ac_drop = ac_score > 0.0
                && pt.mhz > ac_mhz
                && pt.all_core_score.unwrap_or(ac_score) < ac_score * 0.90;
            if sc_drop || ac_drop {
                pt.clock_stretched = true;
                rec.clock_stretching_detected = true;
            }
        }
        let mut pool: Vec<_> = annotated.iter().filter(|p| !p.clock_stretched).collect();
        if pool.is_empty() {
            pool.extend(&annotated);
        }
        let peak_ac = pool.iter().map(|p| ac(p)).fold(0.0, f64::max);
        let near_peak: Vec<_> = pool
            .iter()
            .copied()
            .filter(|p| ac(p) >= peak_ac * 0.985)
            .collect();
        let eligible = if near_peak.is_empty() {
            &pool
        } else {
            &near_peak
        };

        let (chosen, rationale) = if target.stapm_w <= 30 {
            if rec.clock_stretching_detected {
                if let Some(ccd) = base_ccd_offsets
                    && (ccd.ccd0 < -15 || ccd.ccd1 < -15)
                {
                    rec.recommended_ccd_offsets = Some(CpuCcdOffsets {
                        ccd0: ccd.ccd0.max(-15),
                        ccd1: ccd.ccd1.max(-15),
                    });
                } else if base_co.is_some_and(|co| co < -15) {
                    rec.recommended_co = Some(-15);
                }
            }
            let best = eligible
                .iter()
                .copied()
                .reduce(|a, b| {
                    let sa = sc(a);
                    let sb = sc(b);
                    let take_b = if (sa - sb).abs() > sc_score * 0.015 {
                        sa < sb
                    } else {
                        a.mhz > b.mhz
                    };
                    if take_b { b } else { a }
                })
                .expect("nonempty pool");
            let mhz = best.mhz;
            let reason = if rec.clock_stretching_detected {
                format!("低功耗高频段检测到 Clock Stretching，已自动回退保守 CO 并封顶 {mhz} MHz。")
            } else {
                format!("{mhz} MHz 兼顾低功耗全核能效与单核响应，避免高频虚耗。")
            };
            (best, reason)
        } else if target.stapm_w >= 80 {
            let top = *pool.last().expect("nonempty pool");
            let temperature = top.all_core_mean_temp_c.unwrap_or(0.0);
            if top.mhz >= 5450 && temperature < 88.0 {
                (
                    top,
                    format!(
                        "散热余量充足（稳态约 {} °C），建议跟随固件释放满血频率。",
                        temperature.round() as i64
                    ),
                )
            } else {
                let best = first_max(pool.iter().copied(), ac);
                (best, format!("{} MHz 在满载温度与性能间最均衡。", best.mhz))
            }
        } else {
            let mut picked = eligible[0];
            let power_wall = if target.stapm_w <= 45 { 7.5 } else { 10.0 };
            for &next in &eligible[1..] {
                let sc_gain = relative_gain(picked.single_core_score, next.single_core_score);
                let ac_gain = relative_gain(picked.all_core_score, next.all_core_score);
                let power_delta = next.single_core_power_w.unwrap_or(0.0)
                    - picked.single_core_power_w.unwrap_or(0.0);
                let temp_delta = next.single_core_peak_temp_c.unwrap_or(0.0)
                    - picked.single_core_peak_temp_c.unwrap_or(0.0);
                if (power_delta >= power_wall && sc_gain < 0.05 && ac_gain < 0.01)
                    || (temp_delta >= 3.5 && ac_gain < 0.005)
                {
                    break;
                }
                picked = next;
            }
            let mhz = picked.mhz;
            let uncapped = *pool.last().expect("nonempty pool");
            let reason = if uncapped.mhz > mhz
                && let (Some(uncapped_w), Some(picked_w)) =
                    (uncapped.single_core_power_w, picked.single_core_power_w)
                && uncapped_w - picked_w >= 5.0
            {
                format!(
                    "{mhz} MHz 保留满全核性能，同时比不限频单核省约 {} W。",
                    (uncapped_w - picked_w).round() as i64
                )
            } else {
                format!("{mhz} MHz 为该功耗墙下的单/全核能效拐点。")
            };
            (picked, reason)
        };
        rec.recommended_boost_limit_mhz = (chosen.mhz < 5450).then_some(chosen.mhz);
        rec.rationale = rationale;
        rec.fmax_points = annotated;
        rec
    }
}

fn first_max<'a>(
    points: impl Iterator<Item = &'a AutoFmaxPointResult>,
    score: impl Fn(&AutoFmaxPointResult) -> f64,
) -> &'a AutoFmaxPointResult {
    points
        .reduce(|a, b| if score(a) < score(b) { b } else { a })
        .expect("nonempty pool")
}

fn relative_gain(current: Option<f64>, next: Option<f64>) -> f64 {
    match (current, next) {
        (Some(current), Some(next)) if current > 0.0 => (next - current) / current,
        _ => 0.0,
    }
}
