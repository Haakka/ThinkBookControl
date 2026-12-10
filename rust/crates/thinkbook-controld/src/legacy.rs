use tb_protocol::{
    LegacyDriverStatus, LegacyFanLimits, LegacyMeasurements, LegacyStatus, TelemetrySnapshot,
};

pub(crate) const FIRMWARE_FIELDS: [(&str, u32); 7] = [
    ("cpu_spl_w", tb_sys::kValCpuSplW),
    ("cpu_sppt_w", tb_sys::kValCpuSpptW),
    ("cpu_fppt_w", tb_sys::kValCpuFpptW),
    ("cpu_cross_spl_w", tb_sys::kValCpuCrossSplW),
    ("cpu_tlim_c", tb_sys::kValCpuTempLimitC),
    ("gpu_ctgp_w", tb_sys::kValGpuCtgpW),
    ("gpu_dboost_w", tb_sys::kValGpuDynBoostW),
];

pub fn legacy_status(status: &TelemetrySnapshot, timestamp: Option<String>) -> LegacyStatus {
    let mode = if status.observe_only || status.profile_id == "auto" {
        "observe"
    } else {
        "active"
    };
    LegacyStatus {
        timestamp,
        mode: Some(mode.into()),
        profile: Some(status.profile_id.clone()),
        action: Some(status.action),
        reason: Some(status.reason.clone()),
        last_kr: Some(format!("0x{:08x}", status.last_io_return)),
        limits: status
            .fan_limits
            .map_or_else(LegacyFanLimits::default, |limits| LegacyFanLimits {
                min_rpm: vec![limits.minimum.fan1, limits.minimum.fan2],
                max_rpm: vec![limits.maximum.fan1, limits.maximum.fan2],
            }),
        measured: LegacyMeasurements {
            fan1_rpm: status.fan1_rpm,
            fan2_rpm: status.fan2_rpm,
            full_speed: status.full_speed,
            ec_cpu_c: status.ec_cpu_c,
            ec_gpu_c: status.ec_gpu_c,
            ec_cpus_c: status.ec_cpu_skin_c,
            nvrm_gpu_c: status.nvrm_gpu_c,
            nvrm_pstate: status.gpu_p_state.clone(),
            nvrm_age_s: status
                .gpu_sample_age_sec
                .map(|age| (age * 100.0).round() / 100.0),
            gpu_power_w: status.gpu_power_w,
            gpu_power_avg_w: status.gpu_power_avg_w,
            gpu_power_limit_w: status.gpu_power_limit_w,
            gpu_memory_c: status.gpu_memory_c,
            gpu_util_pct: status.gpu_util_pct,
            gpu_memory_util_pct: status.gpu_memory_util_pct,
            gpu_encode_util_pct: status.gpu_encode_util_pct,
            gpu_decode_util_pct: status.gpu_decode_util_pct,
            gpu_graphics_clock_mhz: status.gpu_graphics_clock_mhz,
            gpu_graphics_target_clock_mhz: status.gpu_graphics_target_clock_mhz,
            gpu_memory_clock_mhz: status.gpu_memory_clock_mhz,
            gpu_video_clock_mhz: status.gpu_video_clock_mhz,
            gpu_throttle_reasons: status.gpu_throttle_reasons,
            gpu_vram_total_bytes: status.gpu_vram_total_bytes,
            gpu_vram_used_bytes: status.gpu_vram_used_bytes,
            gpu_tgp_active: status.gpu_tgp_active,
            gpu_telemetry_source: status.gpu_telemetry_source.clone(),
        },
        firmware_limits: FIRMWARE_FIELDS
            .iter()
            .map(|(name, _)| ((*name).into(), status.firmware_limits.get(*name).copied()))
            .collect(),
        requested_rpm: vec![status.requested_rpm.fan1, status.requested_rpm.fan2],
        driver: LegacyDriverStatus {
            state_flags: status.driver_flags,
            lease_remaining_ms: status.lease_remaining_ms,
            restore_count: status.restore_count,
            restore_error_mask: status.restore_error_mask,
        },
        fault_latched: status.fault_latched.clone(),
        admin_revoked: status.admin_revoked,
        thermal_fuse_active: status.thermal_fuse_active,
        cpu_package_power_w: status.cpu_package_power_w,
        cpu_package_power_raw_w: status.cpu_package_power_raw_w,
        combined_power_w: status.cooperative.combined_power_w,
        combined_power_budget_w: status.cooperative.combined_power_budget_w,
        combined_power_headroom_w: status.cooperative.combined_power_headroom_w,
        gpu_power_feedforward_rpm: status.cooperative.gpu_power_feedforward_rpm,
        gpu_control_source: status.cooperative.gpu_control_source.clone(),
        power_source: status.power_source,
        cooperative: Some(status.cooperative.clone()),
        health: Some(status.health.clone()),
    }
}

pub fn legacy_json(status: &TelemetrySnapshot) -> Result<Vec<u8>, serde_json::Error> {
    let timestamp = tb_sys::local_timestamp((status.timestamp.as_f64() / 1000.0).floor() as i64);
    tb_protocol::pretty_json(&legacy_status(status, timestamp))
}
