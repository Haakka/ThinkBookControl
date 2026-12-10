use std::fs;
use std::io::{self, Write};
use std::os::unix::fs::{PermissionsExt, symlink};
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::{Path, PathBuf};
use std::process::Command;
use std::thread;
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use tb_protocol::{
    DaemonConfig, FrameReader, IpcId, IpcRequest, MAX_FRAME_BYTES, encode_frame, encode_json,
};
use thinkbook_cli::{Client, USAGE, run};

const CONTRACT: &str = include_str!("../../../../protocol/golden/cli_contract.json");
const IPC: &str = include_str!("../../../../protocol/golden/ipc_cases.json");
const LEGACY: &str = include_str!("../../../../protocol/golden/configs/legacy-status.json");

struct TempDir(PathBuf);

impl TempDir {
    fn new() -> Self {
        // A short path fits within sockaddr_un even when TMPDIR is long.
        let mut template = b"/tmp/tbcli.XXXXXX\0".to_vec();
        // mkdtemp changes only the Xs and returns null if it cannot create the directory.
        assert!(!unsafe { libc::mkdtemp(template.as_mut_ptr().cast()) }.is_null());
        let path = std::ffi::CStr::from_bytes_with_nul(&template)
            .unwrap()
            .to_str()
            .unwrap();
        Self(PathBuf::from(path))
    }

    fn socket(&self) -> PathBuf {
        self.0.join("mock.sock")
    }

    fn legacy(&self) -> PathBuf {
        self.0.join("status.json")
    }

    fn client(&self) -> Client {
        // This overrides the trusted UID for the legacy file and simulates a
        // root peer. Neither override is exposed through the CLI executable.
        let uid = unsafe { libc::geteuid() };
        Client::with_endpoints(self.socket(), self.legacy(), |_| Ok(0), uid)
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn parse(data: &str) -> Value {
    serde_json::from_str(data).unwrap()
}

fn result() -> Value {
    let cases = parse(IPC);
    let mut result = cases["responses"][0]["response"]["result"].clone();
    result["cpuTuningReadback"] =
        cases["responses"][3]["response"]["result"]["cpuTuningReadback"].clone();
    result
}

fn success(result: Value) -> Value {
    json!({"jsonrpc":"2.0", "id":1, "result":result})
}

struct Exchange {
    method: String,
    params: Value,
    response: Value,
}

impl Exchange {
    fn ok(method: &str, params: Value, result: &Value) -> Self {
        Self {
            method: method.into(),
            params,
            response: success(result.clone()),
        }
    }
}

fn serve(socket: &Path, exchanges: Vec<Exchange>) -> thread::JoinHandle<()> {
    let listener = UnixListener::bind(socket).unwrap();
    listener.set_nonblocking(true).unwrap();
    thread::spawn(move || {
        for exchange in exchanges {
            let deadline = Instant::now() + Duration::from_secs(4);
            let (mut stream, _) = loop {
                match listener.accept() {
                    Ok(connection) => break connection,
                    Err(error)
                        if error.kind() == io::ErrorKind::WouldBlock
                            && Instant::now() < deadline =>
                    {
                        thread::sleep(Duration::from_millis(2));
                    }
                    Err(error) => panic!("waiting for {}: {error}", exchange.method),
                }
            };
            stream.set_nonblocking(false).unwrap();
            stream
                .set_read_timeout(Some(Duration::from_secs(3)))
                .unwrap();
            let frame = FrameReader::new(&stream).read_frame().unwrap().unwrap();
            let wire: Value = serde_json::from_slice(&frame).unwrap();
            let request: IpcRequest = serde_json::from_slice(&frame).unwrap();
            assert_eq!(request.jsonrpc, "2.0");
            assert_eq!(request.id, IpcId::Number(1));
            assert_eq!(request.method, exchange.method);
            assert_eq!(wire["params"], exchange.params, "{}", exchange.method);
            let response = encode_frame(&exchange.response).unwrap();
            let split = response.len().min(11);
            stream.write_all(&response[..split]).unwrap();
            stream.write_all(&response[split..]).unwrap();
        }
    })
}

fn command_params(args: &[&str], result: &Value, alias: &Value) -> (bool, Value) {
    let mut tuning = result["config"]["profileOverrides"]["smart"]["cpuTuning"].clone();
    tuning["biosCoTakeover"] = result["config"]["biosCoTakeover"].clone();
    let mut coop = result["config"]["cooperative"].clone();
    let params = match args {
        [name] if alias.get(*name).is_some() => (false, json!({"profileID":alias[*name]})),
        ["blast"] => (false, json!({})),
        ["blast", "45"] => (false, json!({"seconds":45})),
        ["blast", "0x10"] => (false, json!({"seconds":16})),
        ["manual", "2800", "3000", "60"] => {
            (false, json!({"fan1RPM":2800,"fan2RPM":3000,"seconds":60}))
        }
        ["manual", "2800", "3000"] => (false, json!({"fan1RPM":2800,"fan2RPM":3000})),
        ["co-all", "-15"] => {
            tuning.as_object_mut().unwrap().remove("ccdOffsets");
            tuning["coAll"] = json!(-15);
            (true, json!({"cpuTuning": tuning}))
        }
        ["co-ccd", "-20", "-18"] => {
            tuning["ccdOffsets"] = json!({"ccd0":-20,"ccd1":-18});
            tuning["coAll"] = json!(tuning["coAll"].as_i64().unwrap().max(-18));
            (true, json!({"cpuTuning": tuning}))
        }
        ["fmax", "apply-preset"] => (
            true,
            json!({"profileID":"smart","enabled":true,"boostLimitMHz":5250}),
        ),
        ["fmax", "off"] => (false, json!({"enabled":false})),
        ["fmax", "5000"] | ["fmax", "test", "5000"] => {
            (false, json!({"enabled":true,"boostLimitMHz":5000}))
        }
        ["coop", setting] if *setting != "status" => {
            match *setting {
                "on" => coop["enabled"] = json!(true),
                "off" => coop["enabled"] = json!(false),
                "balanced" => coop["policy"] = json!("balanced"),
                "gpu" => coop["policy"] = json!("gpuPriority"),
                "cpu" => coop["policy"] = json!("cpuPriority"),
                "skin" => coop["policy"] = json!("quietSkin"),
                _ => panic!("unexpected cooperative setting {setting}"),
            }
            (true, coop)
        }
        ["co-probe"] | ["co-probe", "quick"] => (false, json!({"mode":"quick"})),
        ["co-probe", "deep"] => (false, json!({"mode":"deep"})),
        ["co-probe", "apply"] => (false, json!({"applyAllProfiles":false})),
        ["co-probe", "apply-all"] => (false, json!({"applyAllProfiles":true})),
        _ => (false, Value::Null),
    };
    if matches!(args, ["coop", setting] if *setting != "status") {
        return (params.0, json!({"cooperative":params.1}));
    }
    params
}

fn check_command(args: &[&str], method: Option<&str>, exit: i32, result: &Value, aliases: &Value) {
    let dir = TempDir::new();
    let server = method.map(|method| {
        let (initial_status, params) = command_params(args, result, aliases);
        let mut exchanges = vec![];
        if initial_status {
            exchanges.push(Exchange::ok("getStatus", Value::Null, result));
        }
        exchanges.push(Exchange::ok(method, params, result));
        serve(&dir.socket(), exchanges)
    });
    let output = run(args, &dir.client());
    if let Some(server) = server {
        server.join().unwrap();
    }
    assert_eq!(output.exit_code, exit, "{args:?}: {}", output.stderr);
    if exit == 0 {
        assert!(!output.stdout.is_empty(), "{args:?}");
        assert!(output.stderr.is_empty(), "{args:?}");
    } else {
        assert!(output.stdout.is_empty(), "{args:?}");
        assert!(output.stderr.starts_with("thinkbook-cli: "), "{args:?}");
    }
}

#[test]
fn every_golden_command_and_additional_supported_invocation() {
    let contract = parse(CONTRACT);
    let aliases = &contract["profileAliases"];
    let result = result();
    assert_eq!(contract["usage"], USAGE);
    assert_eq!(
        contract["legacyStatusPath"],
        DaemonConfig::LEGACY_STATUS_PATH
    );
    for command in contract["commands"].as_array().unwrap() {
        let args: Vec<_> = command["argv"]
            .as_array()
            .unwrap()
            .iter()
            .map(|arg| arg.as_str().unwrap())
            .collect();
        check_command(
            &args,
            command["method"].as_str(),
            command["expectedExitCode"].as_i64().unwrap() as i32,
            &result,
            aliases,
        );
    }
    for alias in aliases.as_object().unwrap().keys() {
        check_command(&[alias], Some("setProfile"), 0, &result, aliases);
    }
    let extra: &[(&[&str], &str)] = &[
        (&[], "getStatus"),
        (&["co-trial"], "getStatus"),
        (&["co-trial", "status"], "getStatus"),
        (&["fmax"], "getStatus"),
        (&["fmax", "status"], "getStatus"),
        (&["fmax", "5000"], "setCpuBoostLimit"),
        (&["blast"], "triggerTurboBlast"),
        (&["blast", "0x10"], "triggerTurboBlast"),
        (&["manual", "2800", "3000"], "setManualFan"),
        (&["coop"], "getStatus"),
        (&["coop", "status"], "getStatus"),
        (&["coop", "on"], "setCooperativeConfig"),
        (&["coop", "off"], "setCooperativeConfig"),
        (&["coop", "balanced"], "setCooperativeConfig"),
        (&["coop", "cpu"], "setCooperativeConfig"),
        (&["coop", "skin"], "setCooperativeConfig"),
        (&["co-probe"], "startAutoCoProbe"),
        (&["co-probe", "quick"], "startAutoCoProbe"),
        (&["co-probe", "deep"], "startAutoCoProbe"),
        (&["co-probe", "status"], "getStatus"),
        (&["co-probe", "apply"], "applyAutoCoRecommendation"),
        (&["co-probe", "cancel"], "cancelAutoCoProbe"),
    ];
    for (args, method) in extra {
        check_command(args, Some(method), 0, &result, aliases);
    }
}

#[test]
fn server_errors_preserve_exit_status_message_and_fault_snapshot() {
    let cases = parse(IPC);
    for (index, args, method, params, exit) in [
        (
            0,
            &["fmax", "5000"][..],
            "setCpuBoostLimit",
            json!({"enabled":true,"boostLimitMHz":5000}),
            2,
        ),
        (2, &["clear-fault"][..], "clearFaultLatch", Value::Null, 1),
    ] {
        let dir = TempDir::new();
        let mut response = cases["errors"][index]["response"].clone();
        response["id"] = json!(1);
        let server = serve(
            &dir.socket(),
            vec![Exchange {
                method: method.into(),
                params,
                response: response.clone(),
            }],
        );
        let output = run(args, &dir.client());
        server.join().unwrap();
        assert_eq!(output.exit_code, exit);
        assert_eq!(
            output.stderr,
            format!(
                "thinkbook-cli: {}\n",
                response["error"]["message"].as_str().unwrap()
            )
        );
        if exit == 1 {
            assert!(
                output
                    .stdout
                    .contains("ThinkBook 16p Thermal & Scheduling Dashboard\n")
            );
        } else {
            assert!(output.stdout.is_empty());
        }
    }
}

#[test]
fn legacy_fallback_and_file_validation() {
    let dir = TempDir::new();
    let client = dir.client();
    fs::write(dir.legacy(), LEGACY).unwrap();
    fs::set_permissions(dir.legacy(), fs::Permissions::from_mode(0o644)).unwrap();
    let output = run(&["status"], &client);
    assert_eq!(output.exit_code, 0, "{}", output.stderr);
    assert_eq!(
        output.stdout,
        concat!(
            "ThinkBook 16p Thermal & Scheduling Dashboard\n",
            "Cached status: 2025-12-09T22:40:00\n",
            "Profile: smart\n",
            "Fans:    3100 / 3200 RPM\n",
            "Temps:   CPU 71.5 °C · GPU 65.5 °C P0\n",
            "GPU:     70.2 W · 115.0 W TGP · 85% busy\n",
            "Clocks:  graphics 2415 MHz · target 2505 MHz · memory 12000 MHz · video 1800 MHz\n",
            "VRAM:    2.00 / 8.00 GiB used\n",
            "Daemon:  set · active closed-loop\n",
            "CPU+GPU: 124.5 W / 152.8 W budget\n",
            "Coop:    双烤协作 · 均衡协作 · ac\n",
            "         CPU 与 GPU 同时重载，按温度分配散热余量\n",
            "         48/57/65 W · Fan +240/+280 RPM\n",
            "Health:  healthy\n",
        )
    );
    for args in [&["json"][..], &["status", "--live"][..]] {
        let output = run(args, &client);
        assert_eq!(output.exit_code, 1);
        assert!(output.stdout.is_empty());
        assert!(!output.stderr.contains("Legacy status"));
    }

    fs::set_permissions(dir.legacy(), fs::Permissions::from_mode(0o664)).unwrap();
    let output = run(&["status"], &client);
    assert_eq!(output.exit_code, 1);
    assert!(output.stderr.contains("Expected a root-owned state file"));

    fs::set_permissions(dir.legacy(), fs::Permissions::from_mode(0o644)).unwrap();
    let wrong_uid = unsafe { libc::geteuid() }.wrapping_add(1);
    let wrong_owner = Client::with_endpoints(dir.socket(), dir.legacy(), |_| Ok(0), wrong_uid);
    assert!(
        run(&["status"], &wrong_owner)
            .stderr
            .contains("Expected a root-owned state file")
    );

    fs::write(dir.legacy(), vec![b' '; MAX_FRAME_BYTES + 1]).unwrap();
    assert!(
        run(&["status"], &client)
            .stderr
            .contains("State file exceeds the size limit")
    );

    let target = dir.0.join("actual.json");
    fs::rename(dir.legacy(), &target).unwrap();
    fs::write(&target, LEGACY).unwrap();
    symlink(&target, dir.legacy()).unwrap();
    let output = run(&["status"], &client);
    assert_eq!(output.exit_code, 1);
    assert!(output.stdout.is_empty());
    assert!(output.stderr.contains("Legacy status unavailable"));
    assert!(!output.stderr.contains("State file exceeds"));
}

#[test]
fn peer_rejection_precedes_any_request_and_never_reads_the_cache() {
    let dir = TempDir::new();
    fs::write(dir.legacy(), LEGACY).unwrap();
    let listener = UnixListener::bind(dir.socket()).unwrap();
    let server = thread::spawn(move || {
        let (stream, _) = listener.accept().unwrap();
        stream
            .set_read_timeout(Some(Duration::from_secs(3)))
            .unwrap();
        assert!(FrameReader::new(&stream).read_frame().unwrap().is_none());
    });
    let peer_uid = |_: &UnixStream| Ok(501);
    let client = Client::with_endpoints(dir.socket(), dir.legacy(), peer_uid, unsafe {
        libc::geteuid()
    });
    let output = run(&["status"], &client);
    server.join().unwrap();
    assert_eq!(output.exit_code, 1);
    assert_eq!(
        output.stderr,
        "thinkbook-cli: The control socket peer is not root\n"
    );
    assert!(output.stdout.is_empty());
}

#[test]
fn usage_pretty_json_and_live_dashboard_output() {
    let dir = TempDir::new();
    // --help exercises the executable without connecting to any socket.
    let process = Command::new(env!("CARGO_BIN_EXE_thinkbook-cli"))
        .arg("--help")
        .output()
        .unwrap();
    assert!(process.status.success());
    assert_eq!(process.stdout, format!("{USAGE}\n").as_bytes());
    assert!(process.stderr.is_empty());

    let result = result();
    let server = serve(
        &dir.socket(),
        vec![
            Exchange::ok("getStatus", Value::Null, &result),
            Exchange::ok("getCpuTuningReadback", Value::Null, &result),
            Exchange::ok("getStatus", Value::Null, &result),
        ],
    );
    let client = dir.client();
    for (args, field, first) in [
        ("json", "status", "{\n  \"action\" : \"set\",\n"),
        (
            "cpu-tuning-readback",
            "cpuTuningReadback",
            "{\n  \"boost\" : {\n    \"raw\" : ",
        ),
    ] {
        let output = run(&[args], &client);
        assert_eq!(output.exit_code, 0, "{}", output.stderr);
        assert!(output.stdout.starts_with(first), "{}", output.stdout);
        assert!(output.stdout.ends_with("}\n"));
        assert_eq!(
            encode_json(&parse(&output.stdout)).unwrap(),
            encode_json(&result[field]).unwrap()
        );
    }
    let output = run(&["status", "--live"], &client);
    server.join().unwrap();
    assert_eq!(output.exit_code, 0);
    assert!(output.stdout.starts_with(concat!(
        "ThinkBook 16p Thermal & Scheduling Dashboard\n",
        "Profile: smart\n",
        "Fans:    3100 / 3200 RPM\n",
        "Temps:   CPU 71.5 °C · GPU 65.5 °C P0\n",
        "CPU:     54.3 W\n",
        "GPU:     70.2 W · 115.0 W TGP · 85% busy\n",
        "Clocks:  graphics 2415 MHz · target 2505 MHz · memory 12000 MHz · video 1800 MHz\n",
        "VRAM:    2.00 / 8.00 GiB used\n",
        "Tuning:  55/65/75 W · 82 °C · CCD0 CO -20 · CCD1 CO -18\n",
        "Daemon:  set · active closed-loop\n",
    )));
    assert!(output.stdout.contains("Fmax:    5250 MHz\n"));
    assert!(output.stdout.contains("Auto-Tune: completed (deep)"));
}
