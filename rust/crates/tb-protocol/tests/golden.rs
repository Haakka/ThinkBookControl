use std::fmt::Debug;
use std::io::{self, Cursor, Read};

use serde::{Serialize, de::DeserializeOwned};
use serde_json::{Value, json};
use tb_protocol::*;

const MANIFEST: &str = include_str!("../../../../protocol/golden/manifest.json");
const CASES: &str = include_str!("../../../../protocol/golden/ipc_cases.json");
const FRAMES: &[u8] = include_bytes!("../../../../protocol/golden/ipc_wire_frames.jsonl");
const CONFIG: &str = include_str!("../../../../protocol/golden/configs/control-config-full.json");
const LEGACY_CONFIG: &str =
    include_str!("../../../../protocol/golden/configs/control-config-legacy-minimal.json");
const LEGACY_STATUS: &str = include_str!("../../../../protocol/golden/configs/legacy-status.json");
const PROBE_STATE: &str =
    include_str!("../../../../protocol/golden/configs/co-probe-state-sample.json");
const FMAX_RESTORE: &str =
    include_str!("../../../../protocol/golden/configs/fmax-restore-sample.json");

#[test]
fn manifest_matches_all_methods() {
    let manifest: Value = serde_json::from_str(MANIFEST).unwrap();
    assert_eq!(manifest["methodCount"], IPCMethod::ALL.len());
    assert_eq!(manifest["socketPath"], SOCKET_PATH);
    assert_eq!(manifest["maxFrameBytes"], MAX_FRAME_BYTES);
    assert_eq!(
        manifest["methods"],
        json!(IPCMethod::ALL.map(IPCMethod::as_str))
    );
    for method in IPCMethod::ALL {
        assert_eq!(serde_json::to_value(method).unwrap(), method.as_str());
        assert_eq!(
            serde_json::from_value::<IPCMethod>(json!(method.as_str())).unwrap(),
            method
        );
    }
}

fn round_trip<T: Debug + PartialEq + Serialize + DeserializeOwned>(value: &Value, name: &str) -> T {
    let typed: T = serde_json::from_value(value.clone()).unwrap_or_else(|e| panic!("{name}: {e}"));
    let encoded = encode_json(&typed).unwrap();
    let redecoded: T = serde_json::from_slice(&encoded).unwrap();
    assert_eq!(typed, redecoded, "{name}");
    let fields: Value = serde_json::from_slice(&encoded).unwrap();
    let expected: Value = serde_json::from_slice(&encode_json(value).unwrap()).unwrap();
    assert_eq!(fields, expected, "{name}");
    typed
}

fn frame_case<T: Debug + PartialEq + Serialize + DeserializeOwned>(
    frames: &mut FrameReader<&[u8]>,
    case: &Value,
    key: &str,
) {
    let name = case["name"].as_str().unwrap();
    let expected: T = round_trip(&case[key], name);
    let payload = frames.read_frame().unwrap().expect("fixture frame");
    let actual: T = serde_json::from_slice(&payload).unwrap_or_else(|e| panic!("{name}: {e}"));
    assert_eq!(actual, expected, "{name}");
    let wire: Value = serde_json::from_slice(&payload).unwrap();
    round_trip::<T>(&wire, name);
    let frame = encode_frame(&actual).unwrap();
    assert_eq!(frame.last(), Some(&b'\n'));
    assert_eq!(&frame[..frame.len() - 1], payload.as_slice(), "{name}");
}

#[test]
fn ipc_fixtures_round_trip() {
    let cases: Value = serde_json::from_str(CASES).unwrap();
    let mut frames = FrameReader::new(FRAMES);
    for case in cases["requests"].as_array().unwrap() {
        frame_case::<IpcRequest>(&mut frames, case, "request");
    }
    for group in ["responses", "errors"] {
        for case in cases[group].as_array().unwrap() {
            frame_case::<IpcResponse>(&mut frames, case, "response");
        }
    }
    for case in cases["events"].as_array().unwrap() {
        frame_case::<IpcEvent>(&mut frames, case, "event");
    }
    assert!(frames.read_frame().unwrap().is_none());

    let response: IpcResponse =
        serde_json::from_value(cases["errors"][1]["response"].clone()).unwrap();
    let fields = serde_json::to_value(response).unwrap();
    assert_eq!(fields.get("id"), Some(&Value::Null));
    assert!(!fields.as_object().unwrap().contains_key("result"));
}

#[test]
fn config_fixtures_and_defaults() {
    round_trip::<DaemonConfig>(&serde_json::from_str(CONFIG).unwrap(), "full config");
    round_trip::<LegacyStatus>(
        &serde_json::from_str(LEGACY_STATUS).unwrap(),
        "legacy status",
    );
    round_trip::<AutoCoProbeState>(&serde_json::from_str(PROBE_STATE).unwrap(), "probe state");
    round_trip::<FmaxRestoreJournal>(&serde_json::from_str(FMAX_RESTORE).unwrap(), "Fmax journal");

    let mut legacy: Value = serde_json::from_str(LEGACY_CONFIG).unwrap();
    let config: DaemonConfig = serde_json::from_value(legacy.clone()).unwrap();
    assert_eq!(config.active_profile(), ScenarioProfile::office());
    assert!(!config.bios_co_takeover);
    assert!(config.profile_overrides.is_empty());
    assert_eq!(config.cooperative, CooperativeConfig::default());
    assert!(
        !config.custom_profiles[0]
            .cpu_tuning
            .unwrap()
            .bios_co_takeover
    );
    legacy["profileOverrides"] = json!({});
    legacy["biosCoTakeover"] = json!(false);
    legacy["cooperative"] = serde_json::to_value(CooperativeConfig::default()).unwrap();
    legacy["customProfiles"][0]["cpuTuning"]["biosCoTakeover"] = json!(false);
    assert_eq!(
        round_trip::<DaemonConfig>(&legacy, "normalized legacy config"),
        config
    );

    let built_ins = ScenarioProfile::built_ins();
    let cases: Value = serde_json::from_str(CASES).unwrap();
    let mut profiles: Vec<ScenarioProfile> =
        serde_json::from_value(cases["responses"][0]["response"]["result"]["profiles"].clone())
            .unwrap();
    let original_smart = round_trip::<ScenarioProfile>(
        &serde_json::from_str::<Value>(include_str!(
            "../../../../protocol/replay/thermal_safety_replay.json"
        ))
        .unwrap()["initial"]["profile"],
        "original smart profile",
    );
    assert_eq!(profiles[2].cpu_curve, original_smart.cpu_curve);
    assert_eq!(profiles[2].gpu_curve, original_smart.gpu_curve);
    profiles[2] = original_smart;
    assert_eq!(profiles[..5], built_ins);
    assert!(
        built_ins[..4]
            .iter()
            .all(ScenarioProfile::is_valid_managed_profile)
    );
    assert!(!built_ins[4].is_valid_managed_profile());
}

#[test]
fn wire_sorting_dates_and_size_limit() {
    let value = json!({"z": [{"y": 2.0, "a": "/path"}], "a": UnixMillis::Fractional(1_765_320_000_000.125)});
    assert_eq!(
        encode_frame(&value).unwrap(),
        b"{\"a\":1765320000000.125,\"z\":[{\"a\":\"/path\",\"y\":2}]}\n"
    );
    assert_eq!(
        serde_json::from_str::<UnixMillis>("1765320000000.125").unwrap(),
        UnixMillis::Fractional(1_765_320_000_000.125)
    );
    assert_eq!(
        serde_json::from_str::<UnixMillis>("9223372036854775807").unwrap(),
        UnixMillis::Integer(i64::MAX)
    );
    assert!(serde_json::from_str::<UnixMillis>("1e400").is_err());
    assert!(encode_frame(&UnixMillis::Fractional(f64::INFINITY)).is_err());

    let exact = "x".repeat(MAX_FRAME_BYTES - 3);
    let frame = encode_frame(&exact).unwrap();
    assert_eq!(frame.len(), MAX_FRAME_BYTES);
    assert_eq!(
        FrameReader::new(frame.as_slice())
            .read_frame()
            .unwrap()
            .unwrap()
            .len(),
        MAX_FRAME_BYTES - 1
    );

    let oversized = exact + "x";
    assert!(matches!(
        encode_frame(&oversized),
        Err(WireError::FrameTooLarge)
    ));
    let raw = format!("\"{oversized}\"\n");
    assert!(matches!(
        FrameReader::new(raw.as_bytes()).read_frame(),
        Err(WireError::FrameTooLarge)
    ));
}

#[test]
fn streaming_supports_partial_and_multiple_frames_and_rejects_truncated_eof() {
    struct Chunked(Cursor<&'static [u8]>);
    impl Read for Chunked {
        fn read(&mut self, out: &mut [u8]) -> io::Result<usize> {
            let count = out.len().min(4);
            self.0.read(&mut out[..count])
        }
    }

    let mut reader = FrameReader::new(Chunked(Cursor::new(b"12345\n6\n7\npartial")));
    for payload in [b"12345".as_slice(), b"6", b"7"] {
        assert_eq!(reader.read_frame().unwrap().as_deref(), Some(payload));
    }
    assert!(matches!(
        reader.read_frame(),
        Err(WireError::IncompleteFrame)
    ));
    let mut reader = FrameReader::new(b"{}\n{}\n".as_slice());
    assert!(reader.read_frame().unwrap().is_some());
    assert!(reader.read_frame().unwrap().is_some());
    assert!(reader.read_frame().unwrap().is_none());
}

#[test]
fn cpu_tuning_preserves_the_safe_fallback_and_trial_rules() {
    let mut tuning: CpuTuningConfig = serde_json::from_value(json!({
        "stapmW": 3, "slowW": 4, "fastW": 5, "tctlC": 100,
        "coAll": -80, "ccdOffsets": {"ccd0": -30, "ccd1": -18}, "boostLimitMHz": 5600
    }))
    .unwrap();
    assert_eq!(tuning.co_all(), -18);
    assert_eq!(
        tuning.ccd_offsets(),
        Some(CpuCcdOffsets {
            ccd0: -25,
            ccd1: -18
        })
    );
    assert_eq!(tuning.boost_limit_mhz, None);
    let limits = CpuPowerLimits::from(tuning);
    assert_eq!(
        (limits.stapm_w, limits.slow_w, limits.fast_w, limits.tctl_c),
        (15, 15, 15, 95)
    );
    tuning.set_co_all(-21);
    assert_eq!(tuning.co_all(), -18);
    let previous = tuning;
    tuning.use_all_core_co(-20);
    assert!(tuning.requires_curve_trial(&previous));
    assert!(tuning.ccd_offsets().is_none());
    tuning.bios_co_takeover = true;
    assert!(!tuning.requires_curve_trial(&previous));
}

#[test]
fn ids_and_scientific_notation_match_wire_types() {
    assert_eq!(
        serde_json::from_str::<IpcId>("1e0").unwrap(),
        IpcId::Number(1)
    );
    assert_eq!(
        serde_json::from_str::<IpcId>("\"1\"").unwrap(),
        IpcId::String("1".into())
    );
    assert_eq!(
        serde_json::from_str::<IpcId>("-9223372036854775808").unwrap(),
        IpcId::Number(i64::MIN)
    );
    assert!(serde_json::from_str::<IpcId>("9223372036854775808").is_err());
    assert!(serde_json::from_str::<IpcId>("1.25").is_err());
    assert_eq!(
        encode_frame(&[1e-7, -0.0, 1e18]).unwrap(),
        b"[1e-07,-0,1e+18]\n"
    );
}
