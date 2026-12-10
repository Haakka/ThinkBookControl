mod client;
mod display;

use std::fmt::Write as _;
use std::time::{SystemTime, UNIX_EPOCH};

use tb_protocol::{
    AutoCoProbeMode, CooperativePolicy, CpuCcdOffsets, CpuTuningConfig, IPCMethod, IpcError,
    IpcParameters, pretty_json,
};

pub use client::Client;
use client::Error;
use display::{show_boost, show_cooperative, show_legacy, show_probe, show_status};

pub const USAGE: &str = "Usage: thinkbook-cli [status [--live] | json | eco | quiet | office | smart | balanced | active |
                      beast | perf | performance | auto | blast [sec] |
                      manual <f1> <f2> [sec] | co-probe [quick | deep | status | apply | apply-all | cancel] | cpu-tuning-readback |
                      co-all <offset> | co-ccd <ccd0> <ccd1> | co-trial [status | confirm | cancel] |
                      fmax [status | apply-preset | off | <MHz> | test <MHz>] |
                      coop [status | on | off | balanced | gpu | cpu | skin] | clear-fault]";

pub struct CliOutput {
    pub stdout: String,
    pub stderr: String,
    pub exit_code: i32,
}

pub fn run(arguments: &[&str], client: &Client) -> CliOutput {
    let mut stdout = String::new();
    match execute(arguments, client, &mut stdout) {
        Ok(()) => CliOutput {
            stdout,
            stderr: String::new(),
            exit_code: 0,
        },
        Err(error) => CliOutput {
            stdout,
            stderr: format!("thinkbook-cli: {}\n", error.message()),
            exit_code: error.exit_code(),
        },
    }
}

fn execute(arguments: &[&str], client: &Client, out: &mut String) -> Result<(), Error> {
    use IPCMethod::*;
    let (&command, rest) = arguments.split_first().unwrap_or((&"status", &[]));
    let profile = match command {
        "eco" | "quiet" => Some("eco"),
        "office" => Some("office"),
        "smart" | "balanced" | "active" => Some("smart"),
        "beast" | "perf" | "performance" => Some("beast"),
        _ => None,
    };
    if let Some(profile) = profile
        && rest.is_empty()
    {
        let params = IpcParameters {
            profile_id: Some(profile.into()),
            ..Default::default()
        };
        show_status(
            out,
            &client.call(SetProfile, Some(params))?.status,
            now_millis,
        );
        return Ok(());
    }

    match (command, rest) {
        ("-h" | "--help", _) => writeln!(out, "{USAGE}").unwrap(),
        ("status", []) => match client.call(GetStatus, None) {
            Ok(result) => show_status(out, &result.status, now_millis),
            Err(connection @ Error::Socket(_)) => {
                client
                    .read_legacy()
                    .and_then(|legacy| show_legacy(out, &legacy))
                    .map_err(|error| {
                        IpcError::unavailable(format!(
                            "Socket unavailable ({}). Legacy status unavailable ({}).",
                            connection.message(),
                            error.message()
                        ))
                    })?;
            }
            Err(error) => return Err(error),
        },
        ("status", ["--live"]) => {
            show_status(out, &client.call(GetStatus, None)?.status, now_millis)
        }
        ("json", []) => {
            let status = client.call(GetStatus, None)?.status;
            let bytes = pretty_json(&status)?;
            writeln!(
                out,
                "{}",
                std::str::from_utf8(&bytes).expect("JSON is UTF-8")
            )
            .unwrap();
        }
        ("cpu-tuning-readback", []) => {
            let readback = client
                .call(GetCpuTuningReadback, None)?
                .cpu_tuning_readback
                .ok_or_else(|| {
                    IpcError::unavailable("The daemon did not return CPU tuning readback")
                })?;
            let bytes = pretty_json(&readback)?;
            writeln!(
                out,
                "{}",
                std::str::from_utf8(&bytes).expect("JSON is UTF-8")
            )
            .unwrap();
        }
        ("co-all" | "co-ccd", offsets) => {
            let count = if command == "co-all" { 1 } else { 2 };
            let offsets: Vec<i64> = offsets
                .iter()
                .filter_map(|offset| offset.parse().ok())
                .collect();
            if rest.len() != count
                || offsets.len() != count
                || !offsets
                    .iter()
                    .all(|offset| CpuTuningConfig::CO_RANGE.contains(offset))
            {
                return Err(IpcError::invalid_parameters(format!(
                    "Provide {count} CO offset(s) in -25...0"
                ))
                .into());
            }
            let mut tuning = client
                .call(GetStatus, None)?
                .config
                .and_then(|config| config.active_profile().cpu_tuning)
                .filter(|tuning| !tuning.bios_co_takeover)
                .ok_or_else(|| {
                    IpcError::unavailable("Select a managed profile with software Curve Optimizer")
                })?;
            if let [ccd0, ccd1] = offsets.as_slice() {
                tuning.set_ccd_offsets(Some(CpuCcdOffsets {
                    ccd0: *ccd0,
                    ccd1: *ccd1,
                }));
            } else {
                tuning.use_all_core_co(offsets[0]);
            }
            let params = IpcParameters {
                cpu_tuning: Some(tuning),
                ..Default::default()
            };
            show_status(
                out,
                &client.call(ApplyCpuTuning, Some(params))?.status,
                now_millis,
            );
        }
        ("co-trial", []) | ("co-trial", ["status"]) => {
            show_status(out, &client.call(GetStatus, None)?.status, now_millis)
        }
        ("co-trial", ["confirm"]) => show_status(
            out,
            &client.call(ConfirmTrialMode, None)?.status,
            now_millis,
        ),
        ("co-trial", ["cancel"]) => {
            show_status(out, &client.call(CancelTrialMode, None)?.status, now_millis)
        }
        ("fmax", rest) if rest.len() <= 2 => run_fmax(rest, client, out)?,
        ("auto", []) => show_status(out, &client.call(ReleaseAutoEc, None)?.status, now_millis),
        ("blast", rest) if rest.len() <= 1 => {
            let params = IpcParameters {
                seconds: duration(rest.first().copied())?,
                ..Default::default()
            };
            show_status(
                out,
                &client.call(TriggerTurboBlast, Some(params))?.status,
                now_millis,
            );
        }
        ("manual", [first, second, rest @ ..]) if rest.len() <= 1 => {
            let rpm = |text: &str| text.parse::<i64>().ok().filter(|rpm| *rpm > 0);
            let (Some(fan1), Some(fan2)) = (rpm(first), rpm(second)) else {
                return Err(IpcError::invalid_parameters(
                    "Both fan RPM values must be positive integers",
                )
                .into());
            };
            let params = IpcParameters {
                fan1_rpm: Some(fan1),
                fan2_rpm: Some(fan2),
                seconds: duration(rest.first().copied())?,
                ..Default::default()
            };
            show_status(
                out,
                &client.call(SetManualFan, Some(params))?.status,
                now_millis,
            );
        }
        ("coop", rest) if rest.len() <= 1 => {
            let command = rest.first().copied().unwrap_or("status");
            let status = if command == "status" {
                client.call(GetStatus, None)?.status
            } else {
                let policy = match command {
                    "balanced" => Some(CooperativePolicy::Balanced),
                    "gpu" => Some(CooperativePolicy::GpuPriority),
                    "cpu" => Some(CooperativePolicy::CpuPriority),
                    "skin" => Some(CooperativePolicy::QuietSkin),
                    "on" | "off" => None,
                    _ => return Err(IpcError::invalid_parameters(USAGE).into()),
                };
                let mut settings = client
                    .call(GetStatus, None)?
                    .config
                    .map(|config| config.cooperative)
                    .ok_or_else(|| {
                        IpcError::unavailable("The daemon did not return cooperative settings")
                    })?;
                if let Some(policy) = policy {
                    settings.policy = policy;
                } else {
                    settings.enabled = command == "on";
                }
                let params = IpcParameters {
                    cooperative: Some(settings),
                    ..Default::default()
                };
                client.call(SetCooperativeConfig, Some(params))?.status
            };
            show_cooperative(out, &status.cooperative, status.power_source);
        }
        ("clear-fault", []) => match client.call(ClearFaultLatch, None) {
            Ok(result) => show_status(out, &result.status, now_millis),
            Err(error) => {
                if let Error::Rpc(rpc) = &error
                    && let Some(status) = &rpc.data
                {
                    show_status(out, status, now_millis);
                }
                return Err(error);
            }
        },
        ("co-probe", rest) if rest.len() <= 1 => {
            let command = rest.first().copied().unwrap_or("quick");
            let (method, params) = match command {
                "quick" | "deep" => (
                    StartAutoCoProbe,
                    Some(IpcParameters {
                        mode: Some(if command == "quick" {
                            AutoCoProbeMode::Quick
                        } else {
                            AutoCoProbeMode::Deep
                        }),
                        ..Default::default()
                    }),
                ),
                "apply" | "apply-all" => (
                    ApplyAutoCoRecommendation,
                    Some(IpcParameters {
                        apply_all_profiles: Some(command == "apply-all"),
                        ..Default::default()
                    }),
                ),
                "status" => (GetStatus, None),
                "cancel" => (CancelAutoCoProbe, None),
                _ => return Err(IpcError::invalid_parameters(USAGE).into()),
            };
            show_probe(out, &client.call(method, params)?.status.auto_co_probe);
        }
        _ => return Err(IpcError::invalid_parameters(USAGE).into()),
    }
    Ok(())
}

fn run_fmax(rest: &[&str], client: &Client, out: &mut String) -> Result<(), Error> {
    use IPCMethod::*;
    let describe = |mhz: Option<i64>| {
        mhz.map_or_else(|| "firmware control".into(), |mhz| format!("{mhz} MHz"))
    };
    let boost = match rest {
        [] | ["status"] => {
            let current = client.call(GetStatus, None)?;
            if let Some(profile) = current.config.map(|config| config.active_profile()) {
                writeln!(
                    out,
                    "Fmax setting ({}): {}",
                    profile.id,
                    describe(profile.cpu_tuning.and_then(|tuning| tuning.boost_limit_mhz))
                )
                .unwrap();
                if let Some(recommendation) = profile.boost_recommendation() {
                    writeln!(
                        out,
                        "Preset recommendation: {}",
                        describe(recommendation.limit_mhz())
                    )
                    .unwrap();
                }
            }
            current.status.cpu_boost
        }
        ["apply-preset"] => {
            let (profile, mhz) = client
                .call(GetStatus, None)?
                .config
                .map(|config| config.active_profile())
                .and_then(|profile| {
                    profile
                        .boost_recommendation()
                        .map(|rec| (profile.id, rec.limit_mhz()))
                })
                .ok_or_else(|| {
                    IpcError::unavailable("The active profile has no Fmax recommendation")
                })?;
            let params = IpcParameters {
                profile_id: Some(profile.clone()),
                enabled: Some(mhz.is_some()),
                boost_limit_mhz: mhz,
                ..Default::default()
            };
            let result = client.call(SetCpuBoostLimit, Some(params))?;
            writeln!(out, "Fmax setting ({profile}): {}", describe(mhz)).unwrap();
            result.status.cpu_boost
        }
        ["off"] => {
            let params = IpcParameters {
                enabled: Some(false),
                ..Default::default()
            };
            client
                .call(SetCpuBoostLimit, Some(params))?
                .status
                .cpu_boost
        }
        rest => {
            let test = matches!(rest, ["test", _]);
            let mhz = rest
                .last()
                .and_then(|mhz| mhz.parse().ok())
                .filter(|mhz| {
                    (rest.len() == 1 || test) && CpuTuningConfig::BOOST_LIMIT_RANGE.contains(mhz)
                })
                .ok_or_else(|| IpcError::invalid_parameters("Fmax must be in 4000...5450 MHz"))?;
            let params = IpcParameters {
                enabled: Some(true),
                boost_limit_mhz: Some(mhz),
                ..Default::default()
            };
            let method = if test {
                TestCpuBoostLimit
            } else {
                SetCpuBoostLimit
            };
            let result = client.call(method, Some(params))?;
            if test {
                writeln!(
                    out,
                    "Verified {mhz} MHz and restored the prior Fmax setting."
                )
                .unwrap();
            }
            result.status.cpu_boost
        }
    };
    if let Some(boost) = boost {
        show_boost(out, &boost);
    }
    Ok(())
}

fn duration(value: Option<&str>) -> Result<Option<f64>, Error> {
    value
        .map(|value| {
            parse_seconds(value)
                .filter(|seconds| seconds.is_finite() && *seconds > 0.0)
                .ok_or_else(|| {
                    IpcError::invalid_parameters("Duration must be a positive number of seconds")
                        .into()
                })
        })
        .transpose()
}

fn parse_seconds(value: &str) -> Option<f64> {
    if let Ok(seconds) = value.parse() {
        return Some(seconds);
    }
    // Swift's Double initializer also accepts hexadecimal floating-point input.
    let hex = value.strip_prefix(['+', '-']).unwrap_or(value);
    if !(hex.starts_with("0x") || hex.starts_with("0X")) {
        return None;
    }
    let value = std::ffi::CString::new(value).ok()?;
    let mut end = std::ptr::null_mut();
    // The input is NUL-terminated and end points into that string on return.
    let seconds = unsafe { libc::strtod(value.as_ptr(), &mut end) };
    std::ptr::eq(end.cast::<u8>(), value.as_bytes_with_nul().last()?).then_some(seconds)
}

fn now_millis() -> f64 {
    match SystemTime::now().duration_since(UNIX_EPOCH) {
        Ok(duration) => duration.as_secs_f64() * 1000.0,
        Err(error) => -error.duration().as_secs_f64() * 1000.0,
    }
}
