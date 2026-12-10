use std::fmt::{Display, Write as _};

use serde_json::Value;
use tb_protocol::{
    AutoCoProbePhase, AutoCoProbeState, AutoCoProbeStatus, CooperativeStatus, CpuBoostStatus,
    CpuPowerLimits, CpuTuningConfig, DaemonHealth, IpcError, PowerSourceKind, TelemetrySnapshot,
};

use super::client::Error;

const DASHBOARD: &str = "ThinkBook 16p Thermal & Scheduling Dashboard";
const UNAVAILABLE: &str = "—";

fn label(value: Option<impl Display>) -> String {
    value.map_or_else(|| UNAVAILABLE.into(), |value| value.to_string())
}

fn float_label(value: Option<f64>) -> String {
    label(value.map(tb_protocol::describe_double))
}

fn raw(value: impl serde::Serialize) -> String {
    // All callers pass wire enums serialized as a single string.
    match serde_json::to_value(value) {
        Ok(Value::String(value)) => value,
        _ => unreachable!("expected a wire enum"),
    }
}

pub(crate) fn show_status(
    out: &mut String,
    status: &TelemetrySnapshot,
    now_millis: impl FnOnce() -> f64,
) {
    writeln!(out, "{DASHBOARD}").unwrap();
    let observe = if status.observe_only {
        " (observe)"
    } else {
        ""
    };
    writeln!(out, "Profile: {}{observe}", status.profile_id).unwrap();
    writeln!(
        out,
        "Fans:    {} / {} RPM",
        label(status.fan1_rpm),
        label(status.fan2_rpm)
    )
    .unwrap();
    writeln!(
        out,
        "Temps:   CPU {} °C · GPU {} °C {}",
        float_label(status.ec_cpu_c),
        float_label(status.effective_gpu_c),
        label(status.gpu_p_state.as_deref())
    )
    .unwrap();
    if let Some(watts) = status.cpu_package_power_w {
        writeln!(out, "CPU:     {watts:.1} W").unwrap();
    }
    show_gpu(
        out,
        GpuStatus {
            power: status.gpu_power_w,
            limit: status.gpu_power_limit_w,
            utilization: status.gpu_util_pct,
            graphics: status.gpu_graphics_clock_mhz,
            target: status.gpu_graphics_target_clock_mhz,
            memory: status.gpu_memory_clock_mhz,
            video: status.gpu_video_clock_mhz,
            used: status.gpu_vram_used_bytes,
            total: status.gpu_vram_total_bytes,
        },
    );
    if let Some(limits) = status
        .cpu_power_limits
        .or_else(|| status.cpu_tuning.map(CpuPowerLimits::from))
    {
        let co = status
            .cpu_tuning
            .map_or_else(|| "CO unconfirmed".into(), curve_summary);
        writeln!(
            out,
            "Tuning:  {}/{}/{} W · {} °C · {co}",
            limits.stapm_w, limits.slow_w, limits.fast_w, limits.tctl_c
        )
        .unwrap();
    }
    writeln!(out, "Daemon:  {} · {}", raw(status.action), status.reason).unwrap();
    show_cooperative(out, &status.cooperative, status.power_source);
    show_health(out, &status.health);
    if status.thermal_fuse_active {
        writeln!(out, "Manual thermal fuse active").unwrap();
    }
    if let Some(fault) = &status.fault_latched {
        writeln!(out, "Fan fault: {fault}").unwrap();
    }
    if let Some(error) = &status.cpu_tuning_error {
        writeln!(out, "CPU tuning: {error}").unwrap();
    }
    if let Some(support) = &status.cpu_tuning_support {
        writeln!(
            out,
            "SMU support: per-CCD {} · Fmax {}",
            raw(support.per_ccd),
            raw(support.fmax)
        )
        .unwrap();
        if let Some(fallback) = support.all_core_fallback_co {
            writeln!(out, "CO fallback: all-core {fallback}").unwrap();
        }
    }
    if let Some(boost) = &status.cpu_boost {
        show_boost(out, boost);
    }
    if let Some(trial) = &status.trial_mode {
        let remaining = ((trial.expires_at.as_f64() - now_millis()) / 1000.0)
            .max(0.0)
            .ceil() as i64;
        writeln!(
            out,
            "Trial:   {} · {remaining}s remaining",
            curve_summary(trial.candidate)
        )
        .unwrap();
    }
    if status.auto_co_probe.status != AutoCoProbeStatus::Idle {
        show_probe(out, &status.auto_co_probe);
    }
}

pub(crate) fn show_boost(out: &mut String, boost: &CpuBoostStatus) {
    if let Some(mhz) = boost.cap_mhz {
        writeln!(out, "Fmax:    {mhz} MHz").unwrap();
    }
    if let Some(error) = &boost.error {
        writeln!(out, "Fmax:    {error}").unwrap();
    }
}

fn curve_summary(tuning: CpuTuningConfig) -> String {
    if tuning.bios_co_takeover {
        "BIOS CO".into()
    } else if let Some(ccd) = tuning.ccd_offsets() {
        format!("CCD0 CO {} · CCD1 CO {}", ccd.ccd0, ccd.ccd1)
    } else {
        format!("CO {}", tuning.co_all())
    }
}

struct GpuStatus {
    power: Option<f64>,
    limit: Option<f64>,
    utilization: Option<i64>,
    graphics: Option<i64>,
    target: Option<i64>,
    memory: Option<i64>,
    video: Option<i64>,
    used: Option<u64>,
    total: Option<u64>,
}

fn show_gpu(out: &mut String, gpu: GpuStatus) {
    let metrics: Vec<_> = [
        gpu.power.map(|power| format!("{power:.1} W")),
        gpu.limit.map(|limit| format!("{limit:.1} W TGP")),
        gpu.utilization.map(|util| format!("{util}% busy")),
    ]
    .into_iter()
    .flatten()
    .collect();
    if !metrics.is_empty() {
        writeln!(out, "GPU:     {}", metrics.join(" · ")).unwrap();
    }

    let clocks: Vec<_> = [
        ("graphics", gpu.graphics),
        ("target", gpu.target),
        ("memory", gpu.memory),
        ("video", gpu.video),
    ]
    .into_iter()
    .filter_map(|(name, mhz)| mhz.map(|mhz| format!("{name} {mhz} MHz")))
    .collect();
    if !clocks.is_empty() {
        writeln!(out, "Clocks:  {}", clocks.join(" · ")).unwrap();
    }

    if gpu.used.is_some() || gpu.total.is_some() {
        let gib = |bytes: Option<u64>| {
            label(bytes.map(|bytes| format!("{:.2}", bytes as f64 / 1_073_741_824.0)))
        };
        writeln!(
            out,
            "VRAM:    {} / {} GiB used",
            gib(gpu.used),
            gib(gpu.total)
        )
        .unwrap();
    }
}

fn show_combined_power(out: &mut String, watts: Option<f64>, budget: Option<f64>) {
    if let Some(watts) = watts {
        let limit = budget.map_or_else(String::new, |budget| format!(" / {budget:.1} W budget"));
        writeln!(out, "CPU+GPU: {watts:.1} W{limit}").unwrap();
    }
}

pub(crate) fn show_cooperative(
    out: &mut String,
    status: &CooperativeStatus,
    power_source: PowerSourceKind,
) {
    show_combined_power(out, status.combined_power_w, status.combined_power_budget_w);
    writeln!(
        out,
        "Coop:    {} · {} · {}",
        status.regime.display_name(),
        status.policy.display_name(),
        raw(power_source)
    )
    .unwrap();
    writeln!(out, "         {}", status.reason).unwrap();
    if let (Some(stapm), Some(slow), Some(fast)) = (
        status.target_cpu_stapm_w,
        status.target_cpu_slow_w,
        status.target_cpu_fast_w,
    ) {
        writeln!(
            out,
            "         {stapm}/{slow}/{fast} W · Fan +{}/+{} RPM",
            status.fan1_feedforward_rpm, status.fan2_feedforward_rpm
        )
        .unwrap();
    }
}

fn show_health(out: &mut String, health: &DaemonHealth) {
    writeln!(out, "Health:  {}", raw(health.grade)).unwrap();
    for warning in &health.active_warnings {
        writeln!(out, "         {warning}").unwrap();
    }
}

pub(crate) fn show_legacy(out: &mut String, status: &Value) -> Result<(), Error> {
    // Older state files may omit groups or contain values from earlier schemas.
    // The Swift CLI reads scalar labels dynamically and only decodes typed subobjects.
    if !status.is_object() {
        return Err(IpcError::unavailable("Invalid legacy status file").into());
    }
    let measured = &status["measured"];
    let label = |value: &Value| match value {
        Value::Null => UNAVAILABLE.into(),
        Value::String(value) => value.clone(),
        Value::Bool(value) => u8::from(*value).to_string(),
        Value::Number(value) if value.is_f64() => value.as_f64().unwrap().to_string(),
        value => value.to_string(),
    };
    writeln!(out, "{DASHBOARD}").unwrap();
    writeln!(out, "Cached status: {}", label(&status["timestamp"])).unwrap();
    writeln!(
        out,
        "Profile: {}",
        label(status.get("profile").unwrap_or(&status["mode"]))
    )
    .unwrap();
    writeln!(
        out,
        "Fans:    {} / {} RPM",
        label(&measured["fan1_rpm"]),
        label(&measured["fan2_rpm"])
    )
    .unwrap();
    writeln!(
        out,
        "Temps:   CPU {} °C · GPU {} °C {}",
        label(&measured["ec_cpu_c"]),
        label(&measured["nvrm_gpu_c"]),
        label(&measured["nvrm_pstate"])
    )
    .unwrap();
    show_gpu(
        out,
        GpuStatus {
            power: measured["gpu_power_w"].as_f64(),
            limit: measured["gpu_power_limit_w"].as_f64(),
            utilization: legacy_i64(&measured["gpu_util_pct"]),
            graphics: legacy_i64(&measured["gpu_graphics_clock_mhz"]),
            target: legacy_i64(&measured["gpu_graphics_target_clock_mhz"]),
            memory: legacy_i64(&measured["gpu_memory_clock_mhz"]),
            video: legacy_i64(&measured["gpu_video_clock_mhz"]),
            used: legacy_u64(&measured["gpu_vram_used_bytes"]),
            total: legacy_u64(&measured["gpu_vram_total_bytes"]),
        },
    );
    writeln!(
        out,
        "Daemon:  {} · {}",
        label(&status["action"]),
        label(&status["reason"])
    )
    .unwrap();
    if status["cooperative"].is_object() {
        let source = serde_json::from_value(status["power_source"].clone()).unwrap_or_default();
        show_cooperative(
            out,
            &serde_json::from_value(status["cooperative"].clone())?,
            source,
        );
    } else {
        show_combined_power(
            out,
            status["combined_power_w"].as_f64(),
            status["combined_power_budget_w"].as_f64(),
        );
    }
    if status["health"].is_object() {
        show_health(out, &serde_json::from_value(status["health"].clone())?);
    }
    if let Some(fault) = status["fault_latched"].as_str() {
        writeln!(out, "Fan fault: {fault}").unwrap();
    }
    Ok(())
}

fn legacy_i64(value: &Value) -> Option<i64> {
    value.as_i64().or_else(|| {
        value
            .as_f64()
            .filter(|&float| {
                float.fract() == 0.0 && (i64::MIN as f64..-(i64::MIN as f64)).contains(&float)
            })
            .map(|float| float as i64)
    })
}

fn legacy_u64(value: &Value) -> Option<u64> {
    value.as_u64().or_else(|| {
        value
            .as_f64()
            .filter(|&float| float.fract() == 0.0 && (0.0..(u64::MAX as f64)).contains(&float))
            .map(|float| float as u64)
    })
}

pub(crate) fn show_probe(out: &mut String, state: &AutoCoProbeState) {
    write!(out, "Auto-Tune: {}", raw(state.status)).unwrap();
    if let Some(mode) = state.mode {
        write!(out, " ({})", raw(mode)).unwrap();
    }
    if let Some(phase) = state.phase {
        write!(out, " · {}", raw(phase)).unwrap();
    }
    if state.phase == Some(AutoCoProbePhase::FmaxSweep) {
        if let Some(profile) = &state.active_profile_id {
            write!(out, " · {profile}").unwrap();
        }
        if let Some(mhz) = state.active_fmax_mhz {
            write!(out, " {mhz} MHz").unwrap();
        }
    } else {
        if let Some(ccd) = state.ccd {
            write!(out, " · {}", raw(ccd).to_ascii_uppercase()).unwrap();
        }
        if let Some(candidate) = state.candidate_co {
            write!(out, " · CO {candidate}").unwrap();
        }
    }
    if let Some(failed) = state.failed_co {
        let cause = if state.status == AutoCoProbeStatus::RecoveredAfterReboot {
            "reboot during"
        } else {
            "throughput drop at"
        };
        write!(out, " · {cause} CO {failed}").unwrap();
    }
    if let Some(co) = state.recommended_co {
        write!(out, " · recommended CO {co}").unwrap();
    }
    if let Some(ccd) = state.recommended_ccd_offsets {
        write!(
            out,
            " · recommended CCD0 CO {} · CCD1 CO {}",
            ccd.ccd0, ccd.ccd1
        )
        .unwrap();
    }
    if let Some(mhz) = state.recommended_boost_limit_mhz {
        write!(out, " · Fmax {mhz} MHz").unwrap();
    }
    out.push('\n');
    for rec in &state.profile_recommendations {
        let co = if let Some(ccd) = rec.recommended_ccd_offsets {
            format!("CCD0 {} / CCD1 {}", ccd.ccd0, ccd.ccd1)
        } else {
            label(rec.recommended_co.map(|co| format!("CO {co}")))
        };
        let fmax = rec
            .recommended_boost_limit_mhz
            .map_or_else(|| "firmware (5450 MHz)".into(), |mhz| format!("{mhz} MHz"));
        let flag = if rec.clock_stretching_detected {
            " [CS-safe]"
        } else {
            ""
        };
        writeln!(
            out,
            "  [{}] {co} · Fmax {fmax}{flag} — {}",
            rec.profile_id, rec.rationale
        )
        .unwrap();
    }
    if let Some(reason) = &state.reason {
        writeln!(out, "{reason}").unwrap();
    }
}
