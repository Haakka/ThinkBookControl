use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};

use crate::{CooperativeStatus, DaemonHealth, FanControlAction, PowerSourceKind};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FmaxRestoreJournal {
    #[serde(rename = "bootID")]
    pub boot_id: String,
    #[serde(rename = "originalMHz", skip_serializing_if = "Option::is_none")]
    pub original_mhz: Option<i64>,
}

/// Cached status uses the legacy snake_case layout and explicit nulls for measurements.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct LegacyStatus {
    pub timestamp: Option<String>,
    pub mode: Option<String>,
    pub profile: Option<String>,
    pub action: Option<FanControlAction>,
    pub reason: Option<String>,
    pub last_kr: Option<String>,
    pub limits: LegacyFanLimits,
    pub measured: LegacyMeasurements,
    pub firmware_limits: BTreeMap<String, Option<i64>>,
    pub requested_rpm: Vec<i64>,
    pub driver: LegacyDriverStatus,
    pub fault_latched: Option<String>,
    pub admin_revoked: bool,
    pub thermal_fuse_active: bool,
    pub cpu_package_power_w: Option<f64>,
    pub cpu_package_power_raw_w: Option<f64>,
    pub combined_power_w: Option<f64>,
    pub combined_power_budget_w: Option<f64>,
    pub combined_power_headroom_w: Option<f64>,
    pub gpu_power_feedforward_rpm: i64,
    pub gpu_control_source: Option<String>,
    pub power_source: PowerSourceKind,
    pub cooperative: Option<CooperativeStatus>,
    pub health: Option<DaemonHealth>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct LegacyFanLimits {
    pub min_rpm: Vec<i64>,
    pub max_rpm: Vec<i64>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct LegacyDriverStatus {
    pub state_flags: u32,
    pub lease_remaining_ms: u32,
    pub restore_count: u64,
    pub restore_error_mask: u32,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct LegacyMeasurements {
    pub fan1_rpm: Option<i64>,
    pub fan2_rpm: Option<i64>,
    pub full_speed: bool,
    pub ec_cpu_c: Option<f64>,
    pub ec_gpu_c: Option<f64>,
    pub ec_cpus_c: Option<f64>,
    pub nvrm_gpu_c: Option<f64>,
    pub nvrm_pstate: Option<String>,
    pub nvrm_age_s: Option<f64>,
    pub gpu_power_w: Option<f64>,
    pub gpu_power_avg_w: Option<f64>,
    pub gpu_power_limit_w: Option<f64>,
    pub gpu_memory_c: Option<f64>,
    pub gpu_util_pct: Option<i64>,
    pub gpu_memory_util_pct: Option<i64>,
    pub gpu_encode_util_pct: Option<i64>,
    pub gpu_decode_util_pct: Option<i64>,
    pub gpu_graphics_clock_mhz: Option<i64>,
    pub gpu_graphics_target_clock_mhz: Option<i64>,
    pub gpu_memory_clock_mhz: Option<i64>,
    pub gpu_video_clock_mhz: Option<i64>,
    pub gpu_throttle_reasons: Option<u32>,
    pub gpu_vram_total_bytes: Option<u64>,
    pub gpu_vram_used_bytes: Option<u64>,
    pub gpu_tgp_active: Option<bool>,
    pub gpu_telemetry_source: Option<String>,
}
