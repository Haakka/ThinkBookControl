use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};

use crate::UnixMillis;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, Copy)]
#[serde(rename_all = "camelCase")]
pub struct FanCurvePoint {
    pub temp_c: f64,
    pub rpm: i64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FanSmoothingConfig {
    pub startup_fresh_samples: i64,
    pub stale_timeout_sec: f64,
    pub emergency_temp_c: f64,
    pub hysteresis_c: f64,
    pub fall_delay_sec: f64,
    #[serde(rename = "maxRampUpRPMPerSec")]
    pub max_ramp_up_rpm_per_sec: f64,
    #[serde(rename = "maxRampDownRPMPerSec")]
    pub max_ramp_down_rpm_per_sec: f64,
    #[serde(rename = "sharedHeatsinkDeltaRPM")]
    pub shared_heatsink_delta_rpm: i64,
    #[serde(rename = "tachMismatchRPM")]
    pub tach_mismatch_rpm: i64,
    pub tach_mismatch_sec: f64,
    pub tach_spinup_grace_sec: f64,
    pub cpu_fan_index: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Copy, Default)]
#[serde(rename_all = "camelCase")]
pub struct CpuCcdOffsets {
    pub ccd0: i64,
    pub ccd1: i64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, Copy)]
#[serde(rename_all = "camelCase")]
pub struct CpuPowerLimits {
    pub stapm_w: i64,
    pub slow_w: i64,
    pub fast_w: i64,
    pub tctl_c: i64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CpuTuningReading {
    pub status: u32,
    pub raw: u32,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CpuTuningCore {
    pub ccd: i64,
    pub core: i64,
    pub status: u32,
    pub raw: u32,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CpuTuningReadback {
    pub cores: Vec<CpuTuningCore>,
    pub boost: CpuTuningReading,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct CpuBoostStatus {
    #[serde(rename = "capMHz")]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cap_mhz: Option<i64>,
    #[serde(rename = "originalMHz")]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub original_mhz: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub enum SmuCapability {
    #[default]
    Unknown,
    Readable,
    Verified,
    Unsupported,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CpuTuningSupport {
    pub per_ccd: SmuCapability,
    pub fmax: SmuCapability,
    #[serde(rename = "allCoreFallbackCO")]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub all_core_fallback_co: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub limits_error: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub curve_error: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ScenarioProfile {
    pub id: String,
    pub name: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cpu_tuning: Option<CpuTuningConfig>,
    pub cpu_curve: Vec<FanCurvePoint>,
    pub gpu_curve: Vec<FanCurvePoint>,
    pub smoothing: FanSmoothingConfig,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub battery_hz: Option<i64>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ManualFanOverride {
    #[serde(rename = "fan1RPM")]
    pub fan1_rpm: i64,
    #[serde(rename = "fan2RPM")]
    pub fan2_rpm: i64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub expires_at: Option<UnixMillis>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TurboBlastState {
    pub expires_at: UnixMillis,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TrialModeState {
    #[serde(rename = "profileID")]
    pub profile_id: String,
    pub candidate: CpuTuningConfig,
    pub previous: CpuTuningConfig,
    pub expires_at: UnixMillis,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum AutoCoProbeMode {
    Quick,
    Deep,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub enum AutoCoProbeStatus {
    #[default]
    Idle,
    Running,
    Completed,
    RecoveredAfterReboot,
    Aborted,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum AutoCoProbePhase {
    Baseline,
    SingleCorePulse,
    AllCoreThroughput,
    CombinedVerify,
    FmaxSweep,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AutoFmaxProfileTarget {
    #[serde(rename = "profileID")]
    pub profile_id: String,
    pub profile_name: String,
    pub stapm_w: i64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AutoFmaxPointResult {
    pub mhz: i64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub single_core_score: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub single_core_peak_temp_c: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub single_core_power_w: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub all_core_score: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub all_core_mean_temp_c: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub all_core_power_w: Option<f64>,
    #[serde(rename = "allCoreFanRPM")]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub all_core_fan_rpm: Option<f64>,
    pub clock_stretched: bool,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AutoProfileTuningRecommendation {
    #[serde(rename = "profileID")]
    pub profile_id: String,
    pub profile_name: String,
    #[serde(rename = "recommendedCO")]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub recommended_co: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub recommended_ccd_offsets: Option<CpuCcdOffsets>,
    #[serde(rename = "recommendedBoostLimitMHz")]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub recommended_boost_limit_mhz: Option<i64>,
    pub clock_stretching_detected: bool,
    pub rationale: String,
    pub fmax_points: Vec<AutoFmaxPointResult>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum AutoCoProbeCCD {
    Ccd0,
    Ccd1,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct AutoCoStepResult {
    pub co: i64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub single_core_score: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub all_core_score: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub mean_cpu_temp_c: Option<f64>,
    #[serde(rename = "meanFanRPM")]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub mean_fan_rpm: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub mean_package_power_w: Option<f64>,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct AutoCoProbeState {
    #[serde(default, deserialize_with = "null_default")]
    pub status: AutoCoProbeStatus,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub mode: Option<AutoCoProbeMode>,
    #[serde(rename = "bootID")]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub boot_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub phase: Option<AutoCoProbePhase>,
    #[serde(rename = "candidateCO")]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub candidate_co: Option<i64>,
    #[serde(rename = "lastPassedCO")]
    #[serde(default, deserialize_with = "null_default")]
    pub last_passed_co: i64,
    #[serde(rename = "failedCO")]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub failed_co: Option<i64>,
    #[serde(rename = "recommendedCO")]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub recommended_co: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub baseline: Option<AutoCoStepResult>,
    #[serde(default, deserialize_with = "null_default")]
    pub steps: Vec<AutoCoStepResult>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub reason: Option<String>,
    #[serde(rename = "holdCOAtZero")]
    #[serde(default, deserialize_with = "null_default")]
    pub hold_co_at_zero: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub ccd: Option<AutoCoProbeCCD>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub completed_ccd0: Option<AutoCoCcdResult>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub recommended_ccd_offsets: Option<CpuCcdOffsets>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub combined_result: Option<AutoCoStepResult>,
    #[serde(default, deserialize_with = "null_default")]
    pub include_combined_verify: bool,
    #[serde(default, deserialize_with = "null_default")]
    pub fmax_targets: Vec<AutoFmaxProfileTarget>,
    #[serde(default, deserialize_with = "null_default")]
    pub fmax_profile_index: i64,
    #[serde(default, deserialize_with = "null_default")]
    pub fmax_candidate_index: i64,
    #[serde(rename = "activeProfileID")]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub active_profile_id: Option<String>,
    #[serde(rename = "activeFmaxMHz")]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub active_fmax_mhz: Option<i64>,
    #[serde(default, deserialize_with = "null_default")]
    pub current_fmax_points: Vec<AutoFmaxPointResult>,
    #[serde(default, deserialize_with = "null_default")]
    pub profile_recommendations: Vec<AutoProfileTuningRecommendation>,
    #[serde(rename = "recommendedBoostLimitMHz")]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub recommended_boost_limit_mhz: Option<i64>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AutoCoCcdResult {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub baseline: Option<AutoCoStepResult>,
    pub steps: Vec<AutoCoStepResult>,
    #[serde(rename = "failedCO")]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub failed_co: Option<i64>,
    #[serde(rename = "recommendedCO")]
    pub recommended_co: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Copy, Default)]
#[serde(rename_all = "camelCase")]
pub struct FanRPM {
    pub fan1: i64,
    pub fan2: i64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, Copy)]
#[serde(rename_all = "camelCase")]
pub struct FanLimits {
    pub minimum: FanRPM,
    pub maximum: FanRPM,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub enum FanControlAction {
    Set,
    #[serde(rename = "release_auto")]
    ReleaseAuto,
    #[default]
    Observe,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GpuProcessUsage {
    pub pid: i32,
    pub gpu_util_pct: i64,
    pub mem_util_pct: i64,
    pub enc_util_pct: i64,
    pub dec_util_pct: i64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TelemetrySnapshot {
    pub timestamp: UnixMillis,
    #[serde(rename = "profileID")]
    pub profile_id: String,
    pub observe_only: bool,
    #[serde(default, deserialize_with = "null_default")]
    pub action: FanControlAction,
    #[serde(
        default = "default_telemetry_reason",
        deserialize_with = "deserialize_default_telemetry_reason"
    )]
    pub reason: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub ec_cpu_c: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub ec_gpu_c: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub ec_cpu_skin_c: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub nvrm_gpu_c: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub effective_gpu_c: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub gpu_p_state: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub gpu_sample_age_sec: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cpu_package_power_w: Option<f64>,
    #[serde(rename = "fan1RPM")]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub fan1_rpm: Option<i64>,
    #[serde(rename = "fan2RPM")]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub fan2_rpm: Option<i64>,
    #[serde(rename = "requestedRPM")]
    #[serde(default, deserialize_with = "null_default")]
    pub requested_rpm: FanRPM,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub fan_limits: Option<FanLimits>,
    #[serde(default, deserialize_with = "null_default")]
    pub full_speed: bool,
    #[serde(default, deserialize_with = "null_default")]
    pub thermal_fuse_active: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub fault_latched: Option<String>,
    #[serde(default, deserialize_with = "null_default")]
    pub admin_revoked: bool,
    #[serde(default, deserialize_with = "null_default")]
    pub driver_flags: u32,
    #[serde(default, deserialize_with = "null_default")]
    pub lease_remaining_ms: u32,
    #[serde(default, deserialize_with = "null_default")]
    pub restore_count: u64,
    #[serde(default, deserialize_with = "null_default")]
    pub restore_error_mask: u32,
    #[serde(rename = "lastIOReturn")]
    #[serde(default, deserialize_with = "null_default")]
    pub last_io_return: u32,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub driver_error: Option<String>,
    #[serde(default, deserialize_with = "null_default")]
    pub firmware_limits: BTreeMap<String, i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cpu_tuning: Option<CpuTuningConfig>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cpu_power_limits: Option<CpuPowerLimits>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cpu_boost: Option<CpuBoostStatus>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cpu_tuning_support: Option<CpuTuningSupport>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cpu_tuning_error: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub manual_fan: Option<ManualFanOverride>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub turbo_blast: Option<TurboBlastState>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub trial_mode: Option<TrialModeState>,
    #[serde(default, deserialize_with = "null_default")]
    pub auto_co_probe: AutoCoProbeState,
    #[serde(default, deserialize_with = "null_default")]
    pub power_source: PowerSourceKind,
    #[serde(default, deserialize_with = "null_default")]
    pub cooperative: CooperativeStatus,
    #[serde(default, deserialize_with = "null_default")]
    pub health: DaemonHealth,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cpu_package_power_raw_w: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub gpu_power_w: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub gpu_power_avg_w: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub gpu_power_limit_w: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub gpu_memory_c: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub gpu_util_pct: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub gpu_memory_util_pct: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub gpu_encode_util_pct: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub gpu_decode_util_pct: Option<i64>,
    #[serde(rename = "gpuGraphicsClockMHz")]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub gpu_graphics_clock_mhz: Option<i64>,
    #[serde(rename = "gpuGraphicsTargetClockMHz")]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub gpu_graphics_target_clock_mhz: Option<i64>,
    #[serde(rename = "gpuMemoryClockMHz")]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub gpu_memory_clock_mhz: Option<i64>,
    #[serde(rename = "gpuVideoClockMHz")]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub gpu_video_clock_mhz: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub gpu_throttle_reasons: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub gpu_vram_total_bytes: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub gpu_vram_used_bytes: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub gpu_tgp_active: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub gpu_telemetry_source: Option<String>,
}

impl Default for TelemetrySnapshot {
    fn default() -> Self {
        Self {
            timestamp: Default::default(),
            profile_id: Default::default(),
            observe_only: Default::default(),
            action: FanControlAction::Observe,
            reason: default_telemetry_reason(),
            ec_cpu_c: Default::default(),
            ec_gpu_c: Default::default(),
            ec_cpu_skin_c: Default::default(),
            nvrm_gpu_c: Default::default(),
            effective_gpu_c: Default::default(),
            gpu_p_state: Default::default(),
            gpu_sample_age_sec: Default::default(),
            cpu_package_power_w: Default::default(),
            fan1_rpm: Default::default(),
            fan2_rpm: Default::default(),
            requested_rpm: Default::default(),
            fan_limits: Default::default(),
            full_speed: Default::default(),
            thermal_fuse_active: Default::default(),
            fault_latched: Default::default(),
            admin_revoked: Default::default(),
            driver_flags: Default::default(),
            lease_remaining_ms: Default::default(),
            restore_count: Default::default(),
            restore_error_mask: Default::default(),
            last_io_return: Default::default(),
            driver_error: Default::default(),
            firmware_limits: Default::default(),
            cpu_tuning: Default::default(),
            cpu_power_limits: Default::default(),
            cpu_boost: Default::default(),
            cpu_tuning_support: Default::default(),
            cpu_tuning_error: Default::default(),
            manual_fan: Default::default(),
            turbo_blast: Default::default(),
            trial_mode: Default::default(),
            auto_co_probe: Default::default(),
            power_source: PowerSourceKind::Unknown,
            cooperative: Default::default(),
            health: Default::default(),
            cpu_package_power_raw_w: Default::default(),
            gpu_power_w: Default::default(),
            gpu_power_avg_w: Default::default(),
            gpu_power_limit_w: Default::default(),
            gpu_memory_c: Default::default(),
            gpu_util_pct: Default::default(),
            gpu_memory_util_pct: Default::default(),
            gpu_encode_util_pct: Default::default(),
            gpu_decode_util_pct: Default::default(),
            gpu_graphics_clock_mhz: Default::default(),
            gpu_graphics_target_clock_mhz: Default::default(),
            gpu_memory_clock_mhz: Default::default(),
            gpu_video_clock_mhz: Default::default(),
            gpu_throttle_reasons: Default::default(),
            gpu_vram_total_bytes: Default::default(),
            gpu_vram_used_bytes: Default::default(),
            gpu_tgp_active: Default::default(),
            gpu_telemetry_source: Default::default(),
        }
    }
}

fn default_telemetry_reason() -> String {
    "waiting for first sample".into()
}

fn deserialize_default_telemetry_reason<'de, D: serde::Deserializer<'de>>(
    deserializer: D,
) -> Result<String, D::Error> {
    Ok(Option::deserialize(deserializer)?.unwrap_or_else(default_telemetry_reason))
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub enum PowerSourceKind {
    Ac,
    Battery,
    #[default]
    Unknown,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub enum CooperativePolicy {
    #[default]
    Balanced,
    GpuPriority,
    CpuPriority,
    QuietSkin,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub enum CooperativeRegime {
    #[default]
    Disabled,
    Suspended,
    Idle,
    CpuHeavy,
    GpuHeavy,
    CombinedLoad,
    ThermalSaturated,
    Battery,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub enum HealthGrade {
    #[default]
    Healthy,
    Degraded,
    Faulted,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct CooperativeStatus {
    #[serde(default, deserialize_with = "null_default")]
    pub enabled: bool,
    #[serde(default, deserialize_with = "null_default")]
    pub policy: CooperativePolicy,
    #[serde(default, deserialize_with = "null_default")]
    pub regime: CooperativeRegime,
    #[serde(
        default = "default_cooperative_reason",
        deserialize_with = "deserialize_default_cooperative_reason"
    )]
    pub reason: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub base_cpu_stapm_w: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub target_cpu_stapm_w: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub target_cpu_slow_w: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub target_cpu_fast_w: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub target_cpu_tctl_c: Option<i64>,
    #[serde(default, deserialize_with = "null_default")]
    pub cpu_power_shift_w: i64,
    #[serde(rename = "fan1FeedforwardRPM")]
    #[serde(default, deserialize_with = "null_default")]
    pub fan1_feedforward_rpm: i64,
    #[serde(rename = "fan2FeedforwardRPM")]
    #[serde(default, deserialize_with = "null_default")]
    pub fan2_feedforward_rpm: i64,
    #[serde(rename = "effectiveSharedDeltaRPM")]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub effective_shared_delta_rpm: Option<i64>,
    #[serde(default, deserialize_with = "null_default")]
    pub gpu_thermal_pressure: f64,
    #[serde(default, deserialize_with = "null_default")]
    pub skin_thermal_pressure: f64,
    #[serde(default, deserialize_with = "null_default")]
    pub cpu_temp_slope_c_per_sec: f64,
    #[serde(default, deserialize_with = "null_default")]
    pub gpu_temp_slope_c_per_sec: f64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub last_smu_apply_at: Option<UnixMillis>,
    #[serde(default, deserialize_with = "null_default")]
    pub smu_adjustment_count: i64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub combined_power_w: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub combined_power_budget_w: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub combined_power_headroom_w: Option<f64>,
    #[serde(rename = "gpuPowerFeedforwardRPM")]
    #[serde(default, deserialize_with = "null_default")]
    pub gpu_power_feedforward_rpm: i64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub gpu_control_source: Option<String>,
}

impl Default for CooperativeStatus {
    fn default() -> Self {
        Self {
            enabled: Default::default(),
            policy: CooperativePolicy::Balanced,
            regime: CooperativeRegime::Disabled,
            reason: default_cooperative_reason(),
            base_cpu_stapm_w: Default::default(),
            target_cpu_stapm_w: Default::default(),
            target_cpu_slow_w: Default::default(),
            target_cpu_fast_w: Default::default(),
            target_cpu_tctl_c: Default::default(),
            cpu_power_shift_w: Default::default(),
            fan1_feedforward_rpm: Default::default(),
            fan2_feedforward_rpm: Default::default(),
            effective_shared_delta_rpm: Default::default(),
            gpu_thermal_pressure: Default::default(),
            skin_thermal_pressure: Default::default(),
            cpu_temp_slope_c_per_sec: Default::default(),
            gpu_temp_slope_c_per_sec: Default::default(),
            last_smu_apply_at: Default::default(),
            smu_adjustment_count: Default::default(),
            combined_power_w: Default::default(),
            combined_power_budget_w: Default::default(),
            combined_power_headroom_w: Default::default(),
            gpu_power_feedforward_rpm: Default::default(),
            gpu_control_source: Default::default(),
        }
    }
}

fn default_cooperative_reason() -> String {
    "协作模式未启用".into()
}

fn deserialize_default_cooperative_reason<'de, D: serde::Deserializer<'de>>(
    deserializer: D,
) -> Result<String, D::Error> {
    Ok(Option::deserialize(deserializer)?.unwrap_or_else(default_cooperative_reason))
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct DaemonHealth {
    #[serde(default, deserialize_with = "null_default")]
    pub grade: HealthGrade,
    #[serde(default, deserialize_with = "null_default")]
    pub uptime_sec: f64,
    #[serde(default, deserialize_with = "null_default")]
    pub tick_count: i64,
    #[serde(default, deserialize_with = "null_default")]
    pub sensor_glitches_rejected: i64,
    #[serde(default, deserialize_with = "null_default")]
    pub rapl_glitches_rejected: i64,
    #[serde(default, deserialize_with = "null_default")]
    pub duplicate_ec_sweeps: i64,
    #[serde(default, deserialize_with = "null_default")]
    pub stale_ec_sweeps: i64,
    #[serde(default, deserialize_with = "null_default")]
    pub fan_reconnect_count: i64,
    #[serde(default, deserialize_with = "null_default")]
    pub fan_consecutive_failures: i64,
    #[serde(default, deserialize_with = "null_default")]
    pub gpu_poll_failures: i64,
    #[serde(default, deserialize_with = "null_default")]
    pub gpu_consecutive_failures: i64,
    #[serde(default, deserialize_with = "null_default")]
    pub smu_apply_count: i64,
    #[serde(default, deserialize_with = "null_default")]
    pub smu_failure_count: i64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub smu_last_duration_ms: Option<i64>,
    #[serde(default, deserialize_with = "null_default")]
    pub rapl_available: bool,
    #[serde(default, deserialize_with = "null_default")]
    pub power_monitor_active: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub config_recovered_warning: Option<String>,
    #[serde(default, deserialize_with = "null_default")]
    pub active_warnings: Vec<String>,
}

fn null_default<'de, D, T>(deserializer: D) -> Result<T, D::Error>
where
    D: serde::Deserializer<'de>,
    T: Deserialize<'de> + Default,
{
    Ok(Option::deserialize(deserializer)?.unwrap_or_default())
}

impl Default for FanSmoothingConfig {
    fn default() -> Self {
        Self {
            startup_fresh_samples: 3,
            stale_timeout_sec: 3.0,
            emergency_temp_c: 90.0,
            hysteresis_c: 3.0,
            fall_delay_sec: 15.0,
            max_ramp_up_rpm_per_sec: 600.0,
            max_ramp_down_rpm_per_sec: 100.0,
            shared_heatsink_delta_rpm: 600,
            tach_mismatch_rpm: 800,
            tach_mismatch_sec: 5.0,
            tach_spinup_grace_sec: 6.0,
            cpu_fan_index: 0,
        }
    }
}

impl FanSmoothingConfig {
    pub fn is_valid(&self) -> bool {
        self.startup_fresh_samples == 3
            && (1.0..=10.0).contains(&self.stale_timeout_sec)
            && (1.0..=96.0).contains(&self.emergency_temp_c)
            && (0.0..=30.0).contains(&self.hysteresis_c)
            && (0.0..=120.0).contains(&self.fall_delay_sec)
            && (1.0..=8000.0).contains(&self.max_ramp_up_rpm_per_sec)
            && (1.0..=8000.0).contains(&self.max_ramp_down_rpm_per_sec)
            && (0..=8000).contains(&self.shared_heatsink_delta_rpm)
            && (1..=8000).contains(&self.tach_mismatch_rpm)
            && (1.0..=60.0).contains(&self.tach_mismatch_sec)
            && (0.0..=60.0).contains(&self.tach_spinup_grace_sec)
            && (0..=1).contains(&self.cpu_fan_index)
    }
}

impl CpuCcdOffsets {
    pub fn clamped(self) -> Self {
        Self {
            ccd0: CpuTuningConfig::clamp_co(self.ccd0),
            ccd1: CpuTuningConfig::clamp_co(self.ccd1),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CpuTuningConfig {
    pub stapm_w: i64,
    pub slow_w: i64,
    pub fast_w: i64,
    pub tctl_c: i64,
    pub bios_co_takeover: bool,
    pub boost_limit_mhz: Option<i64>,
    offset: i64,
    ccd_offsets: Option<CpuCcdOffsets>,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct CpuTuningWire {
    stapm_w: i64,
    slow_w: i64,
    fast_w: i64,
    tctl_c: i64,
    #[serde(rename = "coAll", skip_serializing_if = "Option::is_none")]
    co_all: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    bios_co_takeover: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    ccd_offsets: Option<CpuCcdOffsets>,
    #[serde(rename = "boostLimitMHz", skip_serializing_if = "Option::is_none")]
    boost_limit_mhz: Option<i64>,
}

impl Serialize for CpuTuningConfig {
    fn serialize<S: serde::Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        CpuTuningWire {
            stapm_w: self.stapm_w,
            slow_w: self.slow_w,
            fast_w: self.fast_w,
            tctl_c: self.tctl_c,
            co_all: Some(self.co_all()),
            bios_co_takeover: Some(self.bios_co_takeover),
            ccd_offsets: self.ccd_offsets(),
            boost_limit_mhz: self.boost_limit_mhz,
        }
        .serialize(serializer)
    }
}

impl<'de> Deserialize<'de> for CpuTuningConfig {
    fn deserialize<D: serde::Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        let wire = CpuTuningWire::deserialize(deserializer)?;
        let mut tuning = Self::new(wire.stapm_w, wire.slow_w, wire.fast_w, wire.tctl_c);
        tuning.set_co_all(wire.co_all.unwrap_or(-15));
        tuning.set_ccd_offsets(wire.ccd_offsets);
        tuning.bios_co_takeover = wire.bios_co_takeover.unwrap_or_default();
        tuning.boost_limit_mhz = wire
            .boost_limit_mhz
            .filter(|mhz| Self::BOOST_LIMIT_RANGE.contains(mhz));
        Ok(tuning)
    }
}

impl CpuTuningConfig {
    pub const CO_RANGE: std::ops::RangeInclusive<i64> = -25..=0;
    pub const BOOST_LIMIT_RANGE: std::ops::RangeInclusive<i64> = 4000..=5450;

    pub fn new(stapm_w: i64, slow_w: i64, fast_w: i64, tctl_c: i64) -> Self {
        Self {
            stapm_w,
            slow_w,
            fast_w,
            tctl_c,
            bios_co_takeover: false,
            boost_limit_mhz: None,
            offset: -15,
            ccd_offsets: None,
        }
    }

    pub fn clamp_co(offset: i64) -> i64 {
        offset.clamp(*Self::CO_RANGE.start(), *Self::CO_RANGE.end())
    }

    pub fn co_all(&self) -> i64 {
        self.offset
    }

    pub fn ccd_offsets(&self) -> Option<CpuCcdOffsets> {
        self.ccd_offsets
    }

    pub fn set_co_all(&mut self, offset: i64) {
        self.offset = Self::clamp_co(offset);
        if let Some(ccd) = self.ccd_offsets {
            self.offset = self.offset.max(ccd.ccd0).max(ccd.ccd1);
        }
    }

    pub fn set_ccd_offsets(&mut self, ccd_offsets: Option<CpuCcdOffsets>) {
        self.ccd_offsets = ccd_offsets.map(CpuCcdOffsets::clamped);
        self.set_co_all(self.offset);
    }

    pub fn has_same_curve(&self, other: &Self) -> bool {
        self.bios_co_takeover == other.bios_co_takeover
            && self.offset == other.offset
            && self.ccd_offsets == other.ccd_offsets
    }

    pub fn requires_curve_trial(&self, previous: &Self) -> bool {
        if self.bios_co_takeover {
            return false;
        }
        if let Some(next) = self.ccd_offsets {
            return previous.bios_co_takeover
                || previous
                    .ccd_offsets
                    .is_none_or(|prior| next.ccd0 < prior.ccd0 || next.ccd1 < prior.ccd1);
        }
        let prior = previous
            .ccd_offsets
            .map_or(previous.offset, |ccd| ccd.ccd0.max(ccd.ccd1));
        self.offset < prior
    }

    pub fn requires_curve_trial_with_applied(
        &self,
        previous: &Self,
        applied: Option<&Self>,
    ) -> bool {
        self.requires_curve_trial(previous)
            || (!self.bios_co_takeover
                && self.ccd_offsets.is_some()
                && !self.has_same_curve(previous)
                && applied.is_none_or(|applied| self.requires_curve_trial(applied)))
    }

    pub fn use_all_core_co(&mut self, offset: i64) {
        self.ccd_offsets = None;
        self.set_co_all(offset);
    }

    pub fn clamped(self) -> Self {
        let stapm_w = self.stapm_w.clamp(15, 85);
        let slow_w = self.slow_w.clamp(stapm_w, 105);
        Self {
            stapm_w,
            slow_w,
            fast_w: self.fast_w.clamp(slow_w, 120),
            tctl_c: self.tctl_c.clamp(60, 95),
            boost_limit_mhz: self
                .boost_limit_mhz
                .filter(|mhz| Self::BOOST_LIMIT_RANGE.contains(mhz)),
            ..self
        }
    }
}

impl From<CpuTuningConfig> for CpuPowerLimits {
    fn from(tuning: CpuTuningConfig) -> Self {
        let tuning = tuning.clamped();
        Self {
            stapm_w: tuning.stapm_w,
            slow_w: tuning.slow_w,
            fast_w: tuning.fast_w,
            tctl_c: tuning.tctl_c,
        }
    }
}

impl CpuPowerLimits {
    pub fn tuning(self) -> CpuTuningConfig {
        let mut tuning = CpuTuningConfig::new(self.stapm_w, self.slow_w, self.fast_w, self.tctl_c);
        tuning.use_all_core_co(0);
        tuning
    }
}

impl CpuTuningReadback {
    pub fn has_expected_core_layout(&self) -> bool {
        if self.cores.len() != 16 {
            return false;
        }
        let mut seen = [false; 16];
        self.cores.iter().all(|entry| {
            if !(0..2).contains(&entry.ccd) || !(0..8).contains(&entry.core) {
                return false;
            }
            !std::mem::replace(&mut seen[(entry.ccd * 8 + entry.core) as usize], true)
        })
    }
}

impl SmuCapability {
    pub fn is_supported(self) -> bool {
        matches!(self, Self::Readable | Self::Verified)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CpuBoostRecommendation {
    Limit(i64),
    Firmware,
}

impl CpuBoostRecommendation {
    pub fn limit_mhz(self) -> Option<i64> {
        match self {
            Self::Limit(mhz) => Some(mhz),
            Self::Firmware => None,
        }
    }
}

impl ScenarioProfile {
    pub fn is_factory_auto(&self) -> bool {
        self.id == "auto"
    }

    pub fn boost_recommendation(&self) -> Option<CpuBoostRecommendation> {
        use CpuBoostRecommendation::{Firmware, Limit};
        match self.id.as_str() {
            "eco" => Some(Limit(4750)),
            "office" => Some(Limit(5000)),
            "smart" => Some(Limit(5250)),
            "beast" => Some(Firmware),
            _ => None,
        }
    }

    pub fn is_valid_curve(points: &[FanCurvePoint]) -> bool {
        (2..=64).contains(&points.len())
            && points
                .iter()
                .all(|p| (0.0..=110.0).contains(&p.temp_c) && (0..=8000).contains(&p.rpm))
            && points.windows(2).all(|p| p[0].temp_c < p[1].temp_c)
    }

    pub fn is_valid_managed_profile(&self) -> bool {
        use unicode_segmentation::UnicodeSegmentation;
        !self.is_factory_auto()
            && (1..=64).contains(&self.id.len())
            && self
                .id
                .bytes()
                .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'-' | b'_'))
            && !self.name.trim().is_empty()
            && self.name.graphemes(true).take(81).count() <= 80
            && self.cpu_tuning.is_some()
            && Self::is_valid_curve(&self.cpu_curve)
            && Self::is_valid_curve(&self.gpu_curve)
            && self.smoothing.is_valid()
            && self
                .battery_hz
                .is_none_or(|hz| [60, 120, 240].contains(&hz))
    }

    pub fn eco() -> Self {
        Self {
            id: "eco".into(),
            name: "省电".into(),
            cpu_tuning: Some(CpuTuningConfig::new(25, 35, 45, 72)),
            cpu_curve: curve(&[
                (50, 1500),
                (62, 1800),
                (72, 2200),
                (80, 2800),
                (87, 3600),
                (93, 4500),
                (96, 5500),
            ]),
            gpu_curve: curve(&[
                (50, 1500),
                (58, 1800),
                (66, 2200),
                (74, 2800),
                (81, 3600),
                (87, 4500),
                (96, 5500),
            ]),
            smoothing: FanSmoothingConfig {
                emergency_temp_c: 96.0,
                hysteresis_c: 4.0,
                fall_delay_sec: 12.0,
                max_ramp_up_rpm_per_sec: 400.0,
                ..Default::default()
            },
            battery_hz: Some(60),
        }
    }

    pub fn office() -> Self {
        Self {
            id: "office".into(),
            name: "办公".into(),
            cpu_tuning: Some(CpuTuningConfig::new(40, 50, 60, 78)),
            cpu_curve: curve(&[
                (52, 1800),
                (64, 2200),
                (74, 2700),
                (82, 3300),
                (88, 3900),
                (93, 4500),
                (96, 5500),
            ]),
            gpu_curve: curve(&[
                (48, 1800),
                (58, 2200),
                (66, 2800),
                (73, 3400),
                (80, 4000),
                (86, 4600),
                (92, 5500),
            ]),
            smoothing: FanSmoothingConfig {
                emergency_temp_c: 96.0,
                hysteresis_c: 4.0,
                fall_delay_sec: 12.0,
                max_ramp_up_rpm_per_sec: 400.0,
                ..Default::default()
            },
            battery_hz: Some(240),
        }
    }

    pub fn smart() -> Self {
        Self {
            id: "smart".into(),
            name: "智能".into(),
            cpu_tuning: Some(CpuTuningConfig::new(55, 65, 75, 82)),
            cpu_curve: curve(&[
                (50, 1900),
                (60, 2300),
                (70, 2900),
                (78, 3500),
                (85, 4100),
                (91, 4700),
                (96, 5500),
            ]),
            gpu_curve: curve(&[
                (45, 1900),
                (55, 2400),
                (63, 3000),
                (70, 3600),
                (76, 4200),
                (83, 4800),
                (90, 5500),
            ]),
            smoothing: FanSmoothingConfig {
                emergency_temp_c: 96.0,
                fall_delay_sec: 10.0,
                ..Default::default()
            },
            battery_hz: Some(240),
        }
    }

    pub fn beast() -> Self {
        Self {
            id: "beast".into(),
            name: "野兽".into(),
            cpu_tuning: Some(CpuTuningConfig::new(85, 105, 120, 92)),
            cpu_curve: curve(&[
                (45, 2400),
                (55, 2900),
                (65, 3600),
                (74, 4300),
                (82, 4800),
                (88, 5200),
                (92, 5500),
            ]),
            gpu_curve: curve(&[
                (45, 2400),
                (52, 2900),
                (60, 3600),
                (68, 4300),
                (75, 4800),
                (82, 5200),
                (92, 5500),
            ]),
            smoothing: FanSmoothingConfig {
                emergency_temp_c: 96.0,
                shared_heatsink_delta_rpm: 500,
                ..Default::default()
            },
            battery_hz: Some(240),
        }
    }

    pub fn auto() -> Self {
        Self {
            id: "auto".into(),
            name: "原厂托管".into(),
            cpu_tuning: None,
            cpu_curve: vec![],
            gpu_curve: vec![],
            smoothing: FanSmoothingConfig {
                emergency_temp_c: 96.0,
                ..Default::default()
            },
            battery_hz: None,
        }
    }

    pub fn built_ins() -> [Self; 5] {
        [
            Self::eco(),
            Self::office(),
            Self::smart(),
            Self::beast(),
            Self::auto(),
        ]
    }
}

fn curve(points: &[(i64, i64)]) -> Vec<FanCurvePoint> {
    points
        .iter()
        .map(|&(temp, rpm)| FanCurvePoint {
            temp_c: temp as f64,
            rpm,
        })
        .collect()
}

impl TurboBlastState {
    pub const DEFAULT_DURATION: f64 = 60.0;
}
impl TrialModeState {
    pub const DURATION: f64 = 30.0;
}

impl AutoCoProbeMode {
    pub const fn candidates(self) -> [i64; 5] {
        [-10, -15, -18, -20, -22]
    }
    pub const fn fmax_candidates(self) -> [i64; 5] {
        [4500, 4750, 5000, 5250, 5450]
    }
    pub const fn sweeps_all_profiles(self) -> bool {
        matches!(self, Self::Deep)
    }
    pub const fn margin(self) -> i64 {
        2
    }
    pub fn single_core_seconds(self) -> f64 {
        if self == Self::Quick { 18.0 } else { 35.0 }
    }
    pub fn all_core_seconds(self) -> f64 {
        if self == Self::Quick { 22.0 } else { 40.0 }
    }
    pub fn fmax_single_core_seconds(self) -> f64 {
        if self == Self::Quick { 10.0 } else { 12.0 }
    }
    pub fn fmax_all_core_seconds(self) -> f64 {
        if self == Self::Quick { 16.0 } else { 20.0 }
    }
    pub fn step_load_seconds(self) -> f64 {
        if self == Self::Quick { 12.0 } else { 24.0 }
    }
}

impl AutoCoProbeCCD {
    pub fn offsets(self, candidate: i64) -> CpuCcdOffsets {
        match self {
            Self::Ccd0 => CpuCcdOffsets {
                ccd0: candidate,
                ccd1: 0,
            },
            Self::Ccd1 => CpuCcdOffsets {
                ccd0: 0,
                ccd1: candidate,
            },
        }
    }
}

impl AutoFmaxPointResult {
    pub fn performance_per_watt(&self) -> Option<f64> {
        let power = self.all_core_power_w.filter(|&power| power > 0.0)?;
        Some(self.all_core_score? / power)
    }
}

impl AutoCoStepResult {
    pub fn performance_per_watt(&self) -> Option<f64> {
        let power = self.mean_package_power_w.filter(|&power| power > 0.0)?;
        Some(self.all_core_score? / power)
    }
}

impl FanRPM {
    pub const fn new(fan1: i64, fan2: i64) -> Self {
        Self { fan1, fan2 }
    }
    pub const fn values(self) -> [i64; 2] {
        [self.fan1, self.fan2]
    }
}

impl FanLimits {
    pub const REFERENCE: Self = Self {
        minimum: FanRPM::new(1500, 1500),
        maximum: FanRPM::new(5500, 5500),
    };
}

impl GpuProcessUsage {
    pub fn max_util_pct(&self) -> i64 {
        self.gpu_util_pct
            .max(self.mem_util_pct)
            .max(self.enc_util_pct)
            .max(self.dec_util_pct)
    }
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct CooperativeConfig {
    pub enabled: bool,
    pub policy: CooperativePolicy,
    pub skin_temp_target_c: f64,
    pub min_cpu_stapm_w: i64,
    pub max_fan_feedforward_rpm: i64,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct CooperativeConfigWire {
    enabled: Option<bool>,
    policy: Option<CooperativePolicy>,
    skin_temp_target_c: Option<f64>,
    min_cpu_stapm_w: Option<i64>,
    #[serde(rename = "maxFanFeedforwardRPM")]
    max_fan_feedforward_rpm: Option<i64>,
}

impl Default for CooperativeConfig {
    fn default() -> Self {
        Self {
            enabled: false,
            policy: CooperativePolicy::Balanced,
            skin_temp_target_c: 46.0,
            min_cpu_stapm_w: 25,
            max_fan_feedforward_rpm: 600,
        }
    }
}

impl CooperativeConfig {
    pub fn clamped(self) -> Self {
        Self {
            skin_temp_target_c: if self.skin_temp_target_c.is_finite() {
                self.skin_temp_target_c.clamp(38.0, 55.0)
            } else {
                46.0
            },
            min_cpu_stapm_w: self.min_cpu_stapm_w.clamp(15, 65),
            max_fan_feedforward_rpm: self.max_fan_feedforward_rpm.clamp(0, 1200),
            ..self
        }
    }
}

impl Serialize for CooperativeConfig {
    fn serialize<S: serde::Serializer>(&self, s: S) -> Result<S::Ok, S::Error> {
        CooperativeConfigWire {
            enabled: Some(self.enabled),
            policy: Some(self.policy),
            skin_temp_target_c: Some(self.skin_temp_target_c),
            min_cpu_stapm_w: Some(self.min_cpu_stapm_w),
            max_fan_feedforward_rpm: Some(self.max_fan_feedforward_rpm),
        }
        .serialize(s)
    }
}

impl<'de> Deserialize<'de> for CooperativeConfig {
    fn deserialize<D: serde::Deserializer<'de>>(d: D) -> Result<Self, D::Error> {
        let wire = CooperativeConfigWire::deserialize(d)?;
        let defaults = Self::default();
        Ok(Self {
            enabled: wire.enabled.unwrap_or(defaults.enabled),
            policy: wire.policy.unwrap_or(defaults.policy),
            skin_temp_target_c: wire
                .skin_temp_target_c
                .unwrap_or(defaults.skin_temp_target_c),
            min_cpu_stapm_w: wire.min_cpu_stapm_w.unwrap_or(defaults.min_cpu_stapm_w),
            max_fan_feedforward_rpm: wire
                .max_fan_feedforward_rpm
                .unwrap_or(defaults.max_fan_feedforward_rpm),
        }
        .clamped())
    }
}

impl CooperativePolicy {
    pub const fn display_name(self) -> &'static str {
        match self {
            Self::Balanced => "均衡协作",
            Self::GpuPriority => "GPU 优先",
            Self::CpuPriority => "CPU 优先",
            Self::QuietSkin => "静音控温",
        }
    }

    pub const fn summary(self) -> &'static str {
        match self {
            Self::Balanced => "平衡 CPU 与 GPU 的散热余量",
            Self::GpuPriority => "优先为 GPU 留出散热余量",
            Self::CpuPriority => "优先保留 CPU 持续功耗",
            Self::QuietSkin => "优先降低机身表面温度",
        }
    }
}

impl CooperativeRegime {
    pub const fn display_name(self) -> &'static str {
        match self {
            Self::Disabled => "已关闭",
            Self::Suspended => "暂停让权",
            Self::Idle => "空闲",
            Self::CpuHeavy => "CPU 重载",
            Self::GpuHeavy => "GPU 重载",
            Self::CombinedLoad => "双烤协作",
            Self::ThermalSaturated => "热饱和保护",
            Self::Battery => "电池续航",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct DaemonConfig {
    #[serde(
        rename = "activeProfileID",
        deserialize_with = "deserialize_active_profile_id"
    )]
    pub active_profile_id: String,
    #[serde(deserialize_with = "null_default")]
    pub custom_profiles: Vec<ScenarioProfile>,
    #[serde(deserialize_with = "null_default")]
    pub profile_overrides: BTreeMap<String, ScenarioProfile>,
    #[serde(deserialize_with = "null_default")]
    pub bios_co_takeover: bool,
    #[serde(
        deserialize_with = "null_default",
        serialize_with = "serialize_clamped_cooperative"
    )]
    pub cooperative: CooperativeConfig,
}

fn deserialize_active_profile_id<'de, D: serde::Deserializer<'de>>(
    d: D,
) -> Result<String, D::Error> {
    Ok(Option::deserialize(d)?.unwrap_or_else(|| "smart".into()))
}

fn serialize_clamped_cooperative<S: serde::Serializer>(
    value: &CooperativeConfig,
    s: S,
) -> Result<S::Ok, S::Error> {
    value.clamped().serialize(s)
}

impl Default for DaemonConfig {
    fn default() -> Self {
        Self {
            active_profile_id: "smart".into(),
            custom_profiles: vec![],
            profile_overrides: BTreeMap::new(),
            bios_co_takeover: false,
            cooperative: CooperativeConfig::default(),
        }
    }
}

impl DaemonConfig {
    pub const DIRECTORY: &'static str = "/Library/Application Support/ThinkBookThermal";
    pub const DEFAULT_PATH: &'static str =
        "/Library/Application Support/ThinkBookThermal/control-config.json";
    pub const LEGACY_STATUS_PATH: &'static str = "/tmp/thinkbook-thermald-status.json";

    pub fn profiles(&self) -> Vec<ScenarioProfile> {
        ScenarioProfile::built_ins()
            .into_iter()
            .map(|builtin| {
                self.profile_overrides
                    .get(&builtin.id)
                    .cloned()
                    .unwrap_or(builtin)
            })
            .chain(self.custom_profiles.iter().cloned())
            .map(|mut profile| {
                if let Some(tuning) = &mut profile.cpu_tuning {
                    tuning.bios_co_takeover = self.bios_co_takeover;
                }
                profile
            })
            .collect()
    }

    pub fn active_profile(&self) -> ScenarioProfile {
        self.profiles()
            .into_iter()
            .find(|profile| profile.id == self.active_profile_id)
            .unwrap_or_else(ScenarioProfile::smart)
    }

    pub fn store(&mut self, profile: ScenarioProfile) {
        if matches!(
            profile.id.as_str(),
            "eco" | "office" | "smart" | "beast" | "auto"
        ) {
            self.profile_overrides.insert(profile.id.clone(), profile);
        } else if let Some(existing) = self.custom_profiles.iter_mut().find(|p| p.id == profile.id)
        {
            *existing = profile;
        } else {
            self.custom_profiles.push(profile);
        }
    }
}
