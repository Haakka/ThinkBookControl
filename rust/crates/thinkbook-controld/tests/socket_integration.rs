// Exercise the existing CLI client without adding a package to the daemon's dependency graph.
#[path = "../../thinkbook-cli/src/lib.rs"]
mod thinkbook_cli;

use std::{
    fs,
    io::{self, Write},
    os::unix::{fs::PermissionsExt, net::UnixStream},
    path::{Path, PathBuf},
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, AtomicU64, Ordering},
        mpsc,
    },
    thread,
    time::{Duration, Instant},
};
use tb_protocol::*;
use tb_sys::{DriverError, ThinkBookLimitsV2, ThinkBookSnapshotV2};
use thinkbook_controld::{
    autoco::CpuStressBenchmark,
    backend::*,
    daemon::{Backends, ControlDaemon, DaemonOptions},
    socket::SocketServer,
};

static NEXT_DIR: AtomicU64 = AtomicU64::new(0);

struct Temp(PathBuf);

impl Temp {
    fn new() -> Self {
        loop {
            let path = Path::new("/private/tmp").join(format!(
                "tbc-sock-{}-{}",
                std::process::id(),
                NEXT_DIR.fetch_add(1, Ordering::Relaxed)
            ));
            match fs::create_dir(&path) {
                Ok(()) => return Self(path),
                Err(error) if error.kind() == io::ErrorKind::AlreadyExists => {}
                Err(error) => panic!("create temp socket directory: {error}"),
            }
        }
    }
    fn socket(&self) -> PathBuf {
        self.0.join("test.sock")
    }
}

impl Drop for Temp {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn authenticated(_: &UnixStream) -> bool {
    true
}

fn stream(path: &Path) -> UnixStream {
    let wire = UnixStream::connect(path).unwrap();
    wire.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
    wire.set_write_timeout(Some(Duration::from_secs(5)))
        .unwrap();
    wire
}

fn request(wire: &mut UnixStream, id: i64, method: IPCMethod, params: Option<IpcParameters>) {
    let request = IpcRequest::new(IpcId::Number(id), method, params);
    wire.write_all(&encode_frame(&request).unwrap()).unwrap();
}

fn read<T: serde::de::DeserializeOwned>(reader: &mut FrameReader<UnixStream>) -> T {
    serde_json::from_slice(
        &reader
            .read_frame()
            .expect("read IPC frame")
            .expect("IPC EOF"),
    )
    .unwrap()
}

fn subscribe(path: &Path) -> (UnixStream, FrameReader<UnixStream>) {
    let mut wire = stream(path);
    let mut reader = FrameReader::new(wire.try_clone().unwrap());
    request(&mut wire, 1, IPCMethod::SubscribeTelemetry, None);
    let response: IpcResponse = read(&mut reader);
    assert_eq!(response.id, Some(IpcId::Number(1)));
    assert_eq!(response.result.unwrap().subscribed, Some(true));
    (wire, reader)
}

struct Fan {
    reason: &'static str,
}

impl FanBackend for Fan {
    fn limits(&mut self) -> Result<ThinkBookLimitsV2, DriverError> {
        Ok(ThinkBookLimitsV2 {
            minRPM: [1500; 2],
            maxRPM: [5500; 2],
            ..ThinkBookLimitsV2::default()
        })
    }
    fn snapshot(&mut self) -> Result<ThinkBookSnapshotV2, DriverError> {
        Err(DriverError::Service(self.reason))
    }
    fn set_targets(&mut self, _: u32, _: u32, _: u32) -> Result<(), DriverError> {
        Ok(())
    }
    fn relinquish(&mut self) -> Result<(), DriverError> {
        Ok(())
    }
    fn release_auto(&mut self) -> Result<(), DriverError> {
        Ok(())
    }
    fn reconnect(&mut self) -> Result<(), DriverError> {
        Ok(())
    }
    fn close(&mut self) {}
}

struct Rapl;
impl RaplBackend for Rapl {
    fn read(&mut self) -> Result<(u64, u64, u64), DriverError> {
        Err(DriverError::Service("mock RAPL unavailable"))
    }
    fn close(&mut self) {}
}

struct Gpu;
impl GpuBackend for Gpu {
    fn open(&mut self) -> Result<(), DriverError> {
        Err(DriverError::Service("mock GPU unavailable"))
    }
    fn close(&mut self) {}
    fn read(&mut self) -> Option<tb_sys::TbNvrmRusdSample> {
        None
    }
    fn processes(&mut self) -> Option<tb_sys::TbNvrmGpuProcSnapshot> {
        None
    }
}

struct Power(Arc<Mutex<Vec<Instant>>>);
impl PowerBackend for Power {
    fn source(&mut self) -> PowerSourceKind {
        self.0.lock().unwrap().push(Instant::now());
        PowerSourceKind::Ac
    }
}

struct SlowHelper(Arc<AtomicBool>);
impl HelperBackend for SlowHelper {
    fn run(
        &self,
        helper: InstalledHelper,
        args: &[String],
        _: Duration,
        cancel: &CancelToken,
    ) -> io::Result<HelperOutput> {
        if helper == InstalledHelper::RyzenAdj
            && args
                .first()
                .is_some_and(|arg| arg.starts_with("--stapm-limit="))
        {
            self.0.store(true, Ordering::Release);
            let until = Instant::now() + Duration::from_millis(1600);
            while Instant::now() < until && !cancel.cancelled() {
                thread::sleep(Duration::from_millis(5));
            }
        }
        Ok(HelperOutput {
            status: 0,
            text: String::new(),
        })
    }
}

struct DaemonRun {
    stop: Arc<AtomicBool>,
    ticks: Arc<Mutex<Vec<Instant>>>,
    helper_started: Arc<AtomicBool>,
    thread: Option<thread::JoinHandle<u64>>,
}

impl DaemonRun {
    fn start(temp: &Temp, payload: &'static str) -> Self {
        let options = DaemonOptions {
            config_directory: temp.0.clone(),
            legacy_path: temp.0.join("private-status.json"),
            socket_path: temp.socket(),
            skip_path: temp.0.join("private-skip"),
            owner: tb_sys::effective_uid(),
            boot_grace_sec: 0.0,
            write_legacy: true,
            ..DaemonOptions::default()
        };
        let mut socket = SocketServer::bind(&options.socket_path, authenticated)
            .expect("bind a private test socket");
        assert_eq!(
            fs::metadata(&options.socket_path)
                .unwrap()
                .permissions()
                .mode()
                & 0o777,
            0o666
        );
        assert!(SocketServer::bind(&options.socket_path, authenticated).is_err());
        let stop = Arc::new(AtomicBool::new(false));
        let ticks = Arc::new(Mutex::new(Vec::new()));
        let helper_started = Arc::new(AtomicBool::new(false));
        let stop_requested = stop.clone();
        let samples = ticks.clone();
        let helper = helper_started.clone();
        let thread = thread::spawn(move || {
            let mut daemon = ControlDaemon::new(
                options,
                Backends {
                    fan: Box::new(Fan { reason: payload }),
                    rapl: Box::new(Rapl),
                    gpu: Box::new(Gpu),
                    helper: Arc::new(SlowHelper(helper)),
                    power: Box::new(Power(samples)),
                    clock: Box::new(SystemClock),
                    benchmark: Arc::new(CpuStressBenchmark),
                },
            )
            .unwrap();
            daemon
                .run(&mut socket, || stop_requested.load(Ordering::Acquire))
                .unwrap();
            socket.dropped_telemetry()
        });
        Self {
            stop,
            ticks,
            helper_started,
            thread: Some(thread),
        }
    }

    fn finish(&mut self) -> u64 {
        self.stop.store(true, Ordering::Release);
        self.thread
            .take()
            .map_or(0, |thread| thread.join().unwrap())
    }
}

impl Drop for DaemonRun {
    fn drop(&mut self) {
        self.finish();
    }
}

#[test]
fn subscription_ack_precedes_one_hz_events_and_cli_client_works() {
    let temp = Temp::new();
    let mut daemon = DaemonRun::start(&temp, "test fan");
    let (_subscription, mut reader) = subscribe(&temp.socket());
    let a: IpcEvent = read(&mut reader);
    let b: IpcEvent = read(&mut reader);
    assert_eq!(a.method, TelemetryMethod::Telemetry);
    assert_eq!(b.method, TelemetryMethod::Telemetry);
    assert_eq!(b.params.health.tick_count, a.params.health.tick_count + 1);
    assert!(
        (900.0..=1100.0).contains(&(b.params.timestamp.as_f64() - a.params.timestamp.as_f64()))
    );

    // The CLI requires a root server. Its injected credential function models
    // that already verified trust relationship for this private non-root daemon.
    let client = thinkbook_cli::Client::with_endpoints(
        temp.socket(),
        temp.0.join("private-status.json"),
        |_| Ok(0),
        tb_sys::effective_uid(),
    );
    let cli = thinkbook_cli::run(&["status", "--live"], &client);
    assert_eq!(cli.exit_code, 0, "{}", cli.stderr);
    assert!(cli.stdout.contains("smart"));
    daemon.finish();
    assert!(!temp.socket().exists());
}

#[test]
fn slow_subscriber_and_helper_delay_preserve_concurrent_rpc_and_tick_jitter() {
    let temp = Temp::new();
    // Long enough to exceed the socket send buffer without relying on sysctl changes.
    let payload = Box::leak("simulated driver error ".repeat(5500).into_boxed_str());
    let mut daemon = DaemonRun::start(&temp, payload);
    let (mut slow, mut slow_reader) = subscribe(&temp.socket());
    // Confirm another RPC is serviced on the subscribed connection too. Leave
    // the replies unread until telemetry has had time to hit backpressure.
    request(&mut slow, 2, IPCMethod::GetGpuProcesses, None);
    let path = temp.socket();
    let (helper_reply, completed) = mpsc::sync_channel(1);
    let worker = thread::spawn(move || {
        let mut wire = stream(&path);
        let mut reader = FrameReader::new(wire.try_clone().unwrap());
        let mut tuning = ScenarioProfile::smart().cpu_tuning.unwrap();
        tuning.stapm_w -= 2;
        request(
            &mut wire,
            9,
            IPCMethod::ApplyCpuTuning,
            Some(IpcParameters {
                cpu_tuning: Some(tuning),
                ..IpcParameters::default()
            }),
        );
        helper_reply.send(read::<IpcResponse>(&mut reader)).unwrap();
    });
    let deadline = Instant::now() + Duration::from_secs(2);
    while !daemon.helper_started.load(Ordering::Acquire) {
        assert!(
            Instant::now() < deadline,
            "delayed CPU helper did not start"
        );
        thread::sleep(Duration::from_millis(5));
    }

    thread::scope(|scope| {
        let mut concurrent = Vec::new();
        for number in 10..14 {
            let path = temp.socket();
            concurrent.push(scope.spawn(move || {
                let mut wire = stream(&path);
                let mut reader = FrameReader::new(wire.try_clone().unwrap());
                request(&mut wire, number, IPCMethod::GetStatus, None);
                let response: IpcResponse = read(&mut reader);
                assert_eq!(response.id, Some(IpcId::Number(number)));
                assert!(response.result.is_some());
            }));
        }
        for task in concurrent {
            task.join().unwrap();
        }
    });
    assert!(matches!(
        completed.try_recv(),
        Err(mpsc::TryRecvError::Empty)
    ));
    assert!(
        completed
            .recv_timeout(Duration::from_secs(4))
            .unwrap()
            .result
            .is_some()
    );
    worker.join().unwrap();

    // Allow multiple telemetry publications while the subscriber reads nothing.
    thread::sleep(Duration::from_secs(4));
    let mut reply_found = false;
    for _ in 0..5 {
        let value: serde_json::Value = read(&mut slow_reader);
        if value["id"] == 2 {
            assert!(value["result"]["gpuProcesses"].is_array());
            reply_found = true;
            break;
        }
    }
    assert!(reply_found, "slow subscriber lost its RPC reply");
    let dropped = daemon.finish();
    assert!(dropped > 0, "test did not exercise telemetry coalescing");

    let ticks = daemon.ticks.lock().unwrap();
    assert!(ticks.len() >= 5, "expected at least five one-second ticks");
    let mut jitter: Vec<_> = ticks
        .windows(2)
        .map(|pair| (pair[1].duration_since(pair[0]).as_secs_f64() - 1.0).abs())
        .collect();
    jitter.sort_by(f64::total_cmp);
    let p99 = jitter[(jitter.len() * 99).div_ceil(100) - 1];
    let max = *jitter.last().unwrap();
    assert!(
        p99 < 0.150 && max < 0.250,
        "tick jitter p99={p99:.3}s max={max:.3}s"
    );
}
