use crate::{
    autoco::BenchmarkBackend,
    backend::*,
    daemon::{Backends, ControlDaemon, DaemonOptions},
    legacy::legacy_status,
    persistence::AtomicJSONFile,
    smu::{SmuBoostLimit, SmuController, SmuOperation, TrialJournal, parse_tuning_readback},
    socket::ClientRequest,
};
use std::{
    fs, io,
    os::unix::fs::MetadataExt,
    path::{Path, PathBuf},
    sync::{
        Arc, Condvar, Mutex,
        atomic::{AtomicBool, AtomicU64, Ordering},
        mpsc,
    },
    thread,
    time::{Duration, Instant},
};
use tb_protocol::*;
use tb_sys::*;

const BOOT: &str = "boot-fixture";
const LEGACY_CONFIG: &[u8] =
    include_bytes!("../../../../protocol/golden/configs/control-config-legacy-minimal.json");
const IPC_CASES: &str = include_str!("../../../../protocol/golden/ipc_cases.json");
const LEGACY: &str = include_str!("../../../../protocol/golden/configs/legacy-status.json");

static TEMP_ID: AtomicU64 = AtomicU64::new(0);

struct Temp(PathBuf);

impl Temp {
    fn new() -> Self {
        loop {
            let path = Path::new("/private/tmp").join(format!(
                "tbc-lib-{}-{}",
                std::process::id(),
                TEMP_ID.fetch_add(1, Ordering::Relaxed)
            ));
            match fs::create_dir(&path) {
                Ok(()) => return Self(path),
                Err(error) if error.kind() == io::ErrorKind::AlreadyExists => {}
                Err(error) => panic!("create temp directory: {error}"),
            }
        }
    }
    fn path(&self, name: &str) -> PathBuf {
        self.0.join(name)
    }
    fn private(&self, name: &str) -> AtomicJSONFile {
        AtomicJSONFile::private(self.path(name), effective_uid())
    }
    fn options(&self) -> DaemonOptions {
        DaemonOptions {
            config_directory: self.0.clone(),
            legacy_path: self.path("legacy.json"),
            socket_path: self.path("socket"),
            skip_path: self.path("skip-cpu-tune"),
            owner: effective_uid(),
            boot_grace_sec: 0.0,
            ..DaemonOptions::default()
        }
    }
}

impl Drop for Temp {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

#[test]
fn atomic_json_recovers_legacy_config_backup_and_quarantines_corruption() {
    let temp = Temp::new();
    let path = temp.path("control-config.json");
    let file = temp.private("control-config.json");
    let missing = file.load_with_recovery::<DaemonConfig>().unwrap();
    assert!(missing.used_default && missing.warning.is_none());
    let legacy: DaemonConfig = serde_json::from_slice(LEGACY_CONFIG).unwrap();
    file.save(&legacy).unwrap();
    fs::write(&path, LEGACY_CONFIG).unwrap();
    let loaded = file.load_with_recovery::<DaemonConfig>().unwrap().value;
    assert_eq!(loaded.active_profile_id, "office");
    let tuning = loaded.custom_profiles[0].cpu_tuning.unwrap();
    assert_eq!(tuning.co_all(), -12);
    assert_eq!(tuning.ccd_offsets(), None);
    assert_eq!(tuning.boost_limit_mhz, None);

    file.save(&DaemonConfig::default()).unwrap();
    fs::write(&path, "{broken").unwrap();
    let recovered = file.load_with_recovery::<DaemonConfig>().unwrap();
    assert_eq!(recovered.value, legacy);
    assert!(recovered.warning.unwrap().contains("backup"));
    assert_eq!(fs::metadata(&path).unwrap().mode() & 0o777, 0o600);
    assert_eq!(
        fs::metadata(temp.path("control-config.json.bak"))
            .unwrap()
            .mode()
            & 0o777,
        0o600
    );

    fs::write(&path, "[]").unwrap();
    fs::write(temp.path("control-config.json.bak"), "bad").unwrap();
    let recovered = file.load_with_recovery::<DaemonConfig>().unwrap();
    assert!(recovered.used_default && recovered.warning.unwrap().contains("Quarantined"));
    assert_eq!(recovered.value, DaemonConfig::default());
    assert!(!path.exists());
    assert_eq!(fs::read_dir(&temp.0).unwrap().count(), 3);
}

#[test]
fn atomic_json_permissions_and_trust_checks() {
    use std::os::unix::fs::{PermissionsExt, symlink};
    let temp = Temp::new();
    let legacy = AtomicJSONFile::legacy(temp.path("legacy.json"), effective_uid());
    legacy.save(&LegacyStatus::default()).unwrap();
    legacy.save(&LegacyStatus::default()).unwrap();
    for name in ["legacy.json", "legacy.json.bak"] {
        assert_eq!(fs::metadata(temp.path(name)).unwrap().mode() & 0o777, 0o644);
    }
    let private = temp.private("co-probe-state.json");
    private.save(&AutoCoProbeState::default()).unwrap();
    assert_eq!(
        fs::metadata(temp.path("co-probe-state.json"))
            .unwrap()
            .mode()
            & 0o777,
        0o600
    );
    fs::set_permissions(&temp.0, fs::Permissions::from_mode(0o777)).unwrap();
    assert_eq!(
        private
            .save(&AutoCoProbeState::default())
            .unwrap_err()
            .kind(),
        io::ErrorKind::PermissionDenied
    );
    fs::set_permissions(&temp.0, fs::Permissions::from_mode(0o700)).unwrap();
    symlink(temp.path("legacy.json"), temp.path("control-config.json")).unwrap();
    assert!(
        temp.private("control-config.json")
            .save(&DaemonConfig::default())
            .is_err()
    );
}

type HelperGate = Arc<(Mutex<bool>, Condvar)>;

#[derive(Default)]
struct FakeHelper {
    calls: Mutex<Vec<Vec<String>>>,
    unsupported_ccd: AtomicBool,
    boost_limit: Mutex<Option<u32>>,
    delay: Mutex<Option<HelperGate>>,
}

impl FakeHelper {
    fn writes(&self) -> Vec<String> {
        self.calls
            .lock()
            .unwrap()
            .iter()
            .flatten()
            .filter(|arg| {
                !matches!(
                    arg.as_str(),
                    "--thinkbook-read-fmax" | "--thinkbook-cpu-tuning-status"
                )
            })
            .cloned()
            .collect()
    }
    fn clear(&self) {
        self.calls.lock().unwrap().clear();
    }
}

impl HelperBackend for FakeHelper {
    fn run(
        &self,
        helper: InstalledHelper,
        args: &[String],
        _timeout: Duration,
        _cancel: &CancelToken,
    ) -> io::Result<HelperOutput> {
        let mut status = 0;
        let text = if helper == InstalledHelper::GpuReadonly {
            "GPU performance state: P8\nGPU thermal sensor 0 raw reading: 46\n".into()
        } else {
            self.calls.lock().unwrap().push(args.to_vec());
            let gate = self.delay.lock().unwrap().take();
            if let Some(gate) = gate {
                let (lock, ready) = &*gate;
                let _wait = ready
                    .wait_timeout_while(lock.lock().unwrap(), Duration::from_secs(2), |released| {
                        !*released
                    })
                    .unwrap();
            }
            let first = args.first().map_or("", String::as_str);
            match first {
                "--thinkbook-cpu-tuning-status" => serde_json::to_string(&readback()).unwrap(),
                "--thinkbook-read-fmax" => format!(
                    "Verified Fmax {} MHz\n",
                    self.boost_limit.lock().unwrap().unwrap_or(5450)
                ),
                _ if first.starts_with("--thinkbook-set-fmax=") => {
                    let mhz = first.split_once('=').unwrap().1.parse().unwrap();
                    let previous = self
                        .boost_limit
                        .lock()
                        .unwrap()
                        .replace(mhz)
                        .unwrap_or(5450);
                    let evidence = if previous == mhz {
                        ""
                    } else {
                        "Verified Fmax write\n"
                    };
                    format!("{evidence}Verified Fmax {mhz} MHz\n")
                }
                _ if first.starts_with("--thinkbook-set-ccd-co=") => {
                    if self.unsupported_ccd.load(Ordering::Relaxed) {
                        status = 6;
                    }
                    "Verified per-CCD write\nVerified Curve Optimizer offsets".into()
                }
                _ if first.starts_with("--thinkbook-set-verified-all-co=") => {
                    "Verified Curve Optimizer offsets".into()
                }
                _ => String::new(),
            }
        };
        Ok(HelperOutput { status, text })
    }
}

fn readback() -> CpuTuningReadback {
    CpuTuningReadback {
        cores: (0..16)
            .map(|i| CpuTuningCore {
                ccd: i / 8,
                core: i % 8,
                status: 1,
                raw: 0,
            })
            .collect(),
        boost: CpuTuningReading {
            status: 1,
            raw: 5450,
        },
    }
}

struct FakeClock {
    seconds: Arc<AtomicU64>,
    boot: String,
}

impl Clock for FakeClock {
    fn now(&self) -> f64 {
        self.seconds.load(Ordering::Relaxed) as f64
    }
    fn wall(&self) -> UnixMillis {
        UnixMillis::Integer(1_765_320_000_000 + self.now() as i64 * 1000)
    }
    fn boot_id(&self) -> Option<String> {
        Some(self.boot.clone())
    }
}

#[derive(Default)]
struct FanState {
    revoked_before_release: AtomicBool,
    revoked_at_release: AtomicBool,
    failed: AtomicBool,
    owns: AtomicBool,
    writes: AtomicU64,
    reconnected: AtomicU64,
    releases: AtomicU64,
}

struct Fan {
    clock: Arc<AtomicU64>,
    state: Arc<FanState>,
}

impl FanBackend for Fan {
    fn limits(&mut self) -> Result<ThinkBookLimitsV2, DriverError> {
        Ok(ThinkBookLimitsV2 {
            minRPM: [1500; 2],
            maxRPM: [5500; 2],
            presentMask: 3,
            ..ThinkBookLimitsV2::default()
        })
    }
    fn snapshot(&mut self) -> Result<ThinkBookSnapshotV2, DriverError> {
        if self.state.failed.load(Ordering::Relaxed) {
            return Err(DriverError::Service("Mock fan offline"));
        }
        Ok(ThinkBookSnapshotV2 {
            sampleEndNs: self.clock.load(Ordering::Relaxed) * 1_000_000_000,
            validMask: 0x1fff,
            values: [3000, 3000, 0, 43, 65, 55, 55, 65, 75, 82, 100, 15, 45],
            stateFlags: if self.state.revoked_before_release.load(Ordering::Relaxed) {
                kFanStateAdminRevoked
            } else if self.state.owns.load(Ordering::Relaxed) {
                kFanStateOwned
            } else {
                0
            },
            ..ThinkBookSnapshotV2::default()
        })
    }
    fn set_targets(&mut self, _: u32, _: u32, lease: u32) -> Result<(), DriverError> {
        assert_eq!(lease, 5000);
        self.state.writes.fetch_add(1, Ordering::Relaxed);
        self.state.owns.store(true, Ordering::Relaxed);
        Ok(())
    }
    fn relinquish(&mut self) -> Result<(), DriverError> {
        self.state.releases.fetch_add(1, Ordering::Relaxed);
        self.state.owns.store(false, Ordering::Relaxed);
        Ok(())
    }
    fn release_auto(&mut self) -> Result<(), DriverError> {
        self.state
            .revoked_before_release
            .store(false, Ordering::Relaxed);
        if self.state.revoked_at_release.swap(false, Ordering::Relaxed) {
            return Err(DriverError::IoKit {
                operation: "release_auto",
                code: FAN_ADMIN_REVOKED_RETURN,
            });
        }
        self.relinquish()
    }
    fn reconnect(&mut self) -> Result<(), DriverError> {
        self.state.reconnected.fetch_add(1, Ordering::Relaxed);
        Ok(())
    }
    fn close(&mut self) {
        self.state.owns.store(false, Ordering::Relaxed);
    }
}

struct Rapl(Arc<AtomicU64>);
impl RaplBackend for Rapl {
    fn read(&mut self) -> Result<(u64, u64, u64), DriverError> {
        let now = self.0.load(Ordering::Relaxed);
        Ok((0, now * 55, now * 1_000_000_000))
    }
    fn close(&mut self) {}
}

struct Gpu {
    timestamp: Arc<AtomicU64>,
    active: bool,
    closed: Arc<AtomicBool>,
}

impl GpuBackend for Gpu {
    fn open(&mut self) -> Result<(), DriverError> {
        self.active = true;
        self.closed.store(false, Ordering::Relaxed);
        Ok(())
    }
    fn close(&mut self) {
        self.active = false;
        self.closed.store(true, Ordering::Relaxed);
    }
    fn read(&mut self) -> Option<TbNvrmRusdSample> {
        let stamp = self.timestamp.load(Ordering::Relaxed);
        self.active.then_some(TbNvrmRusdSample {
            validMask: TB_NVRM_VALID_GPU_TEMP | TB_NVRM_VALID_INST_POWER | TB_NVRM_VALID_VRAM,
            tempTimestamp: stamp,
            instPowerTimestamp: stamp,
            gpuTempC: 52.0,
            instPowerW: 20.0,
            vramTimestamp: 1,
            vramTotalBytes: 8_000_000_000,
            vramFreeBytes: 6_000_000_000,
            layoutShiftBytes: 32,
            ..TbNvrmRusdSample::default()
        })
    }
    fn processes(&mut self) -> Option<TbNvrmGpuProcSnapshot> {
        let mut sample = TbNvrmGpuProcSnapshot {
            count: 1,
            ..TbNvrmGpuProcSnapshot::default()
        };
        sample.entries[0] = TbNvrmGpuProcEntry {
            pid: 42,
            gpuUtilPct: 56,
            ..TbNvrmGpuProcEntry::default()
        };
        self.active.then_some(sample)
    }
}

struct Power(mpsc::Receiver<PowerEvent>);
impl PowerBackend for Power {
    fn source(&mut self) -> tb_protocol::PowerSourceKind {
        tb_protocol::PowerSourceKind::Ac
    }
    fn active(&self) -> bool {
        true
    }
    fn event(&mut self) -> Option<PowerEvent> {
        self.0.try_recv().ok()
    }
}

struct Benchmark;
impl BenchmarkBackend for Benchmark {
    fn score(&self, _: usize, _: Duration, _: &CancelToken) -> Option<f64> {
        Some(100.0)
    }
}

struct Rig {
    clock: Arc<AtomicU64>,
    fan: Arc<FanState>,
    gpu_stamp: Arc<AtomicU64>,
    gpu_closed: Arc<AtomicBool>,
    helper: Arc<FakeHelper>,
    power: mpsc::Sender<PowerEvent>,
    daemon: ControlDaemon,
}

impl Rig {
    fn new(temp: &Temp, boot: &str) -> Self {
        let clock = Arc::new(AtomicU64::new(30));
        let fan = Arc::new(FanState::default());
        let gpu_stamp = Arc::new(AtomicU64::new(1));
        let gpu_closed = Arc::new(AtomicBool::new(false));
        let helper = Arc::new(FakeHelper::default());
        let (power, events) = mpsc::channel();
        let daemon = ControlDaemon::new(
            temp.options(),
            Backends {
                fan: Box::new(Fan {
                    clock: clock.clone(),
                    state: fan.clone(),
                }),
                rapl: Box::new(Rapl(clock.clone())),
                gpu: Box::new(Gpu {
                    active: false,
                    timestamp: gpu_stamp.clone(),
                    closed: gpu_closed.clone(),
                }),
                helper: helper.clone(),
                power: Box::new(Power(events)),
                clock: Box::new(FakeClock {
                    seconds: clock.clone(),
                    boot: boot.into(),
                }),
                benchmark: Arc::new(Benchmark),
            },
        )
        .unwrap();
        Self {
            clock,
            fan,
            gpu_stamp,
            gpu_closed,
            helper,
            power,
            daemon,
        }
    }

    fn ready(&mut self) {
        self.pump(|_| false, 80);
    }

    fn tick(&mut self, count: u64) {
        for _ in 0..count {
            self.clock.fetch_add(1, Ordering::Relaxed);
            self.gpu_stamp.fetch_add(1, Ordering::Relaxed);
            self.daemon.service();
            self.daemon.tick();
            thread::sleep(Duration::from_millis(3));
            self.daemon.service();
        }
    }

    fn pump(&mut self, mut stop: impl FnMut(&ControlDaemon) -> bool, milliseconds: u64) {
        let deadline = Instant::now() + Duration::from_millis(milliseconds);
        while !stop(&self.daemon) && Instant::now() < deadline {
            self.daemon.service();
            thread::sleep(Duration::from_millis(1));
        }
    }

    fn call(&mut self, method: IPCMethod, params: IpcParameters) -> IpcResponse {
        let request = IpcRequest::new(IpcId::Number(42), method, Some(params));
        self.request(request)
    }

    fn request(&mut self, request: IpcRequest) -> IpcResponse {
        if let Some((_, reply)) = self.daemon.dispatch(ClientRequest { peer: 3, request }) {
            return reply;
        }
        let deadline = Instant::now() + Duration::from_secs(2);
        loop {
            self.daemon.service();
            if let Some((_, reply)) = self.daemon.take_replies().into_iter().next() {
                return reply;
            }
            assert!(Instant::now() < deadline, "worker did not reply");
            thread::sleep(Duration::from_millis(1));
        }
    }
}

#[test]
fn hardware_degrades_releases_lease_and_recovers_without_helper_writes_when_inhibited() {
    let temp = Temp::new();
    fs::write(temp.path("skip-cpu-tune"), "").unwrap();
    let mut rig = Rig::new(&temp, BOOT);
    rig.tick(5);
    let status = rig.daemon.status();
    assert_eq!(status.action, FanControlAction::Set);
    assert_eq!(status.cpu_package_power_w, Some(55.0));
    assert_eq!(status.gpu_vram_used_bytes, Some(2_000_000_000));

    rig.fan.failed.store(true, Ordering::Relaxed);
    rig.tick(3);
    let status = rig.daemon.status();
    assert_eq!(status.health.grade, HealthGrade::Faulted);
    assert!(!rig.fan.owns.load(Ordering::Relaxed));
    assert!(rig.fan.releases.load(Ordering::Relaxed) > 0);

    rig.fan.failed.store(false, Ordering::Relaxed);
    rig.tick(6);
    assert_eq!(rig.daemon.status().action, FanControlAction::Set);
    assert!(rig.fan.reconnected.load(Ordering::Relaxed) > 0);
    for method in [
        IPCMethod::ApplyCpuTuning,
        IPCMethod::SetCpuBoostLimit,
        IPCMethod::ResetCpuCoZero,
        IPCMethod::StartAutoCoProbe,
    ] {
        let reply = rig.call(
            method,
            IpcParameters {
                cpu_tuning: ScenarioProfile::smart().cpu_tuning,
                boost_limit_mhz: Some(5000),
                mode: Some(AutoCoProbeMode::Quick),
                ..IpcParameters::default()
            },
        );
        assert_eq!(reply.error.unwrap().code, IpcError::UNAVAILABLE);
    }
    rig.daemon.shutdown();
    assert!(rig.helper.writes().is_empty());
}

#[test]
fn sleep_closes_gpu_and_releases_lease_before_acknowledging() {
    let temp = Temp::new();
    let mut rig = Rig::new(&temp, BOOT);
    rig.tick(5);
    assert!(rig.fan.owns.load(Ordering::Relaxed));
    assert!(!rig.gpu_closed.load(Ordering::Relaxed));
    let (ack, acknowledged) = mpsc::sync_channel(1);
    rig.power.send(PowerEvent::Sleep(ack)).unwrap();
    rig.pump(|_| false, 50);
    acknowledged.try_recv().unwrap();
    assert!(rig.gpu_closed.load(Ordering::Relaxed));
    assert!(!rig.fan.owns.load(Ordering::Relaxed));
    assert_eq!(rig.daemon.status().action, FanControlAction::Observe);
    rig.power.send(PowerEvent::Wake).unwrap();
    rig.tick(5);
    assert!(rig.fan.owns.load(Ordering::Relaxed));
    assert!(!rig.gpu_closed.load(Ordering::Relaxed));
}

#[test]
fn trial_deadline_and_cancel_restore_prior_tuning_without_persisting_candidate() {
    let temp = Temp::new();
    let original = DaemonConfig::default();
    temp.private("control-config.json").save(&original).unwrap();
    let mut rig = Rig::new(&temp, BOOT);
    rig.ready();
    let mut candidate = original.active_profile().cpu_tuning.unwrap();
    candidate.use_all_core_co(-23);
    let params = IpcParameters {
        cpu_tuning: Some(candidate),
        ..IpcParameters::default()
    };
    for cancel in [false, true] {
        let reply = rig
            .call(IPCMethod::ApplyCpuTuning, params.clone())
            .result
            .unwrap();
        let trial = reply.status.trial_mode.unwrap();
        assert_eq!(trial.candidate.co_all(), -23);
        assert_eq!(
            trial.expires_at.as_f64()
                - 1_765_320_030_000.0
                - (rig.clock.load(Ordering::Relaxed) as f64 - 30.0) * 1000.0,
            30_000.0
        );
        let recovered = temp
            .private("control-config.json")
            .load_with_recovery::<DaemonConfig>()
            .unwrap();
        assert_eq!(recovered.value, original);
        if cancel {
            assert!(
                rig.call(IPCMethod::CancelTrialMode, IpcParameters::default())
                    .result
                    .is_some()
            );
        } else {
            rig.clock.fetch_add(29, Ordering::Relaxed);
            rig.daemon.service();
            assert!(rig.daemon.status().trial_mode.is_some());
            rig.clock.fetch_add(1, Ordering::Relaxed);
        }
        rig.pump(|_| false, 20);
        assert!(rig.daemon.status().trial_mode.is_none());
        assert!(
            rig.daemon
                .status()
                .cpu_tuning_support
                .unwrap()
                .curve_error
                .is_none()
        );
        assert!(
            temp.private("co-trial-state.json")
                .load_with_recovery::<Option<TrialJournal>>()
                .unwrap()
                .value
                .is_none()
        );
        assert_eq!(
            temp.private("control-config.json")
                .load_with_recovery::<DaemonConfig>()
                .unwrap()
                .value,
            original
        );
    }
}

#[test]
fn confirmed_trial_commits_and_interrupted_trial_recovers_at_zero() {
    let temp = Temp::new();
    let original = DaemonConfig::default();
    temp.private("control-config.json").save(&original).unwrap();
    let mut candidate = original.active_profile().cpu_tuning.unwrap();
    candidate.use_all_core_co(-24);
    let params = IpcParameters {
        cpu_tuning: Some(candidate),
        ..IpcParameters::default()
    };
    {
        let mut rig = Rig::new(&temp, BOOT);
        rig.ready();
        assert!(
            rig.call(IPCMethod::ApplyCpuTuning, params.clone())
                .result
                .unwrap()
                .status
                .trial_mode
                .is_some()
        );
        // Dropping the process owner models a crash before confirmation or shutdown.
    }
    {
        let mut rig = Rig::new(&temp, BOOT);
        rig.ready();
        let status = rig.daemon.status();
        assert!(status.auto_co_probe.hold_co_at_zero);
        assert_eq!(status.cpu_tuning.unwrap().co_all(), 0);
        assert!(rig.helper.writes().contains(&"--set-coall=0".into()));
        assert_eq!(
            temp.private("control-config.json")
                .load_with_recovery::<DaemonConfig>()
                .unwrap()
                .value,
            original
        );
        assert!(rig.call(IPCMethod::ApplyCpuTuning, params).result.is_some());
        assert!(
            rig.call(IPCMethod::ConfirmTrialMode, IpcParameters::default())
                .result
                .is_some()
        );
        let saved = temp
            .private("control-config.json")
            .load_with_recovery::<DaemonConfig>()
            .unwrap()
            .value;
        assert_eq!(saved.active_profile().cpu_tuning.unwrap().co_all(), -24);
        assert!(!rig.daemon.status().auto_co_probe.hold_co_at_zero);
    }
}

#[test]
fn autoco_reconciles_same_boot_at_zero_and_cross_boot_with_hold() {
    for same_boot in [true, false] {
        let temp = Temp::new();
        temp.private("co-probe-state.json")
            .save(&AutoCoProbeState {
                status: AutoCoProbeStatus::Running,
                mode: Some(AutoCoProbeMode::Quick),
                phase: Some(AutoCoProbePhase::AllCoreThroughput),
                candidate_co: Some(-18),
                last_passed_co: -15,
                boot_id: Some(BOOT.into()),
                ..AutoCoProbeState::default()
            })
            .unwrap();
        let mut rig = Rig::new(&temp, if same_boot { BOOT } else { "next-boot" });
        rig.ready();
        let status = rig.daemon.status().auto_co_probe;
        let expected = if same_boot {
            AutoCoProbeStatus::Aborted
        } else {
            AutoCoProbeStatus::RecoveredAfterReboot
        };
        assert_eq!(status.status, expected);
        assert!(status.hold_co_at_zero);
        assert_eq!(
            rig.helper.writes().contains(&"--set-coall=0".into()),
            same_boot
        );
        let state = temp
            .private("co-probe-state.json")
            .load_with_recovery::<AutoCoProbeState>()
            .unwrap()
            .value;
        assert_eq!(state, status);
    }
}

#[test]
fn autoco_runs_combined_verification_and_fmax_sweep_then_restores_prior_tuning() {
    let temp = Temp::new();
    let mut config = DaemonConfig::default();
    let mut profile = config.active_profile();
    let mut tuning = profile.cpu_tuning.unwrap();
    tuning.set_ccd_offsets(Some(CpuCcdOffsets {
        ccd0: -10,
        ccd1: -12,
    }));
    tuning.boost_limit_mhz = Some(5000);
    profile.cpu_tuning = Some(tuning);
    config.store(profile);
    temp.private("control-config.json").save(&config).unwrap();
    let mut rig = Rig::new(&temp, BOOT);
    rig.tick(7);
    rig.pump(
        |daemon| {
            daemon
                .status()
                .cpu_boost
                .is_some_and(|b| b.cap_mhz == Some(5000))
        },
        1000,
    );
    let reply = rig.call(
        IPCMethod::StartAutoCoProbe,
        IpcParameters {
            mode: Some(AutoCoProbeMode::Quick),
            ..IpcParameters::default()
        },
    );
    assert!(reply.result.is_some(), "{:?}", reply.error);
    assert_eq!(
        rig.daemon.status().auto_co_probe.status,
        AutoCoProbeStatus::Running
    );
    rig.pump(
        |daemon| daemon.status().auto_co_probe.status == AutoCoProbeStatus::Completed,
        1500,
    );
    let status = rig.daemon.status();
    assert_eq!(status.auto_co_probe.status, AutoCoProbeStatus::Completed);
    assert!(status.auto_co_probe.combined_result.is_some());
    assert!(
        !status.auto_co_probe.profile_recommendations[0]
            .fmax_points
            .is_empty()
    );
    assert_eq!(status.cpu_boost.unwrap().cap_mhz, Some(5000));
    assert!(
        rig.helper
            .writes()
            .iter()
            .any(|arg| arg == "--thinkbook-set-ccd-co=-10,-12")
    );
    assert_eq!(
        temp.private("control-config.json")
            .load_with_recovery::<DaemonConfig>()
            .unwrap()
            .value,
        config
    );
}

#[test]
fn fmax_journal_restores_same_boot_and_discards_cross_boot_value() {
    for same in [true, false] {
        let temp = Temp::new();
        let file = temp.private("fmax-restore.json");
        file.save(&FmaxRestoreJournal {
            boot_id: BOOT.into(),
            original_mhz: Some(5300),
        })
        .unwrap();
        let limit = SmuBoostLimit::new(
            file.clone(),
            Some(if same { BOOT } else { "new-boot" }.into()),
        );
        let mut calls = vec![];
        let status = limit
            .apply(None, |args, write| {
                assert!(write);
                calls.extend_from_slice(args);
                Ok(HelperOutput {
                    status: 0,
                    text: "Verified Fmax 5300 MHz".into(),
                })
            })
            .unwrap();
        assert_eq!(status.cap_mhz, same.then_some(5300));
        assert_eq!(
            calls,
            if same {
                vec!["--thinkbook-set-fmax=5300"]
            } else {
                vec![]
            }
        );
        assert_eq!(
            file.load_with_recovery::<Option<FmaxRestoreJournal>>()
                .unwrap()
                .value
                .unwrap()
                .original_mhz,
            None
        );
        assert_eq!(
            fs::metadata(temp.path("fmax-restore.json")).unwrap().mode() & 0o777,
            0o600
        );
    }
}

#[test]
fn cancelling_inflight_helper_fences_late_results_and_restores_prior_state() {
    let temp = Temp::new();
    let helper = Arc::new(FakeHelper::default());
    let gate = Arc::new((Mutex::new(false), Condvar::new()));
    *helper.delay.lock().unwrap() = Some(gate.clone());
    let mut controller = SmuController::new(
        helper.clone(),
        temp.path("skip"),
        0.0,
        SmuBoostLimit::new(temp.private("fmax-restore.json"), Some(BOOT.into())),
    )
    .unwrap();
    let mut old = ScenarioProfile::smart().cpu_tuning.unwrap();
    old.use_all_core_co(-22);
    let mut new = old;
    new.use_all_core_co(0);
    let old_gen = controller
        .submit(SmuOperation::tuning(old, false, false), 30.0)
        .unwrap();
    let deadline = Instant::now() + Duration::from_secs(1);
    while helper.writes().is_empty() {
        assert!(Instant::now() < deadline);
        thread::sleep(Duration::from_millis(1));
    }
    controller.interrupt();
    let new_gen = controller
        .submit(SmuOperation::tuning(new, false, false), 30.0)
        .unwrap();
    *gate.0.lock().unwrap() = true;
    gate.1.notify_one();
    let accepted = loop {
        if let Some(reply) = controller.poll() {
            break reply;
        }
        assert!(Instant::now() < deadline);
        thread::sleep(Duration::from_millis(1));
    };
    assert_ne!(old_gen, new_gen);
    assert_eq!(accepted.generation, new_gen);
    assert!(accepted.result.is_ok());
    assert_eq!(controller.applied, Some(new));
    assert!(!helper.writes().contains(&"--set-coall=0xFFFEA".into()));
}

#[test]
fn per_ccd_fallback_is_conservative_and_parser_requires_all_sixteen_selectors() {
    let temp = Temp::new();
    let helper = Arc::new(FakeHelper::default());
    helper.unsupported_ccd.store(true, Ordering::Relaxed);
    let mut smu = SmuController::new(
        helper,
        temp.path("skip"),
        0.0,
        SmuBoostLimit::new(temp.private("fmax-restore.json"), Some(BOOT.into())),
    )
    .unwrap();
    let mut tuning = ScenarioProfile::smart().cpu_tuning.unwrap();
    tuning.set_ccd_offsets(Some(CpuCcdOffsets {
        ccd0: -20,
        ccd1: -10,
    }));
    smu.submit(SmuOperation::tuning(tuning, false, true), 30.0)
        .unwrap();
    let deadline = Instant::now() + Duration::from_secs(1);
    while smu.poll().is_none() {
        assert!(Instant::now() < deadline);
        thread::sleep(Duration::from_millis(1));
    }
    assert_eq!(smu.support.per_ccd, SmuCapability::Unsupported);
    assert_eq!(smu.applied.unwrap().co_all(), -10);
    assert_eq!(smu.applied.unwrap().ccd_offsets(), None);
    let mut sample = readback();
    sample.cores[15] = sample.cores[0].clone();
    assert!(
        parse_tuning_readback(&HelperOutput {
            status: 0,
            text: serde_json::to_string(&sample).unwrap()
        })
        .is_err()
    );
}

#[test]
fn dispatches_every_golden_method_and_legacy_output_matches_golden() {
    let temp = Temp::new();
    let mut rig = Rig::new(&temp, BOOT);
    rig.ready();
    let cases: serde_json::Value = serde_json::from_str(IPC_CASES).unwrap();
    let mut seen = std::collections::HashSet::new();
    for case in cases["requests"].as_array().unwrap() {
        let request: IpcRequest = serde_json::from_value(case["request"].clone()).unwrap();
        let name = request.method.clone();
        let id = request.id.clone();
        let reply = rig.request(request);
        assert_eq!(reply.id, Some(id), "{name}");
        assert!(
            reply.error.as_ref().is_none_or(|e| e.code != -32601),
            "{name}"
        );
        seen.insert(name);
    }
    assert_eq!(seen.len(), IPCMethod::ALL.len());
    let response: IpcResponse =
        serde_json::from_value(cases["responses"][0]["response"].clone()).unwrap();
    let expected: serde_json::Value = serde_json::from_str(LEGACY).unwrap();
    let status = response.result.unwrap().status;
    let actual = legacy_status(&status, expected["timestamp"].as_str().map(str::to_owned));
    assert_eq!(
        serde_json::from_slice::<serde_json::Value>(&pretty_json(&actual).unwrap()).unwrap(),
        expected
    );
}

#[test]
fn factory_mode_latches_revocation_between_ticks() {
    for revoked_in_snapshot in [true, false] {
        let temp = Temp::new();
        let mut rig = Rig::new(&temp, BOOT);
        rig.ready();
        rig.fan
            .revoked_before_release
            .store(revoked_in_snapshot, Ordering::Relaxed);
        rig.fan
            .revoked_at_release
            .store(!revoked_in_snapshot, Ordering::Relaxed);
        let reply = rig.call(IPCMethod::ReleaseAutoEc, IpcParameters::default());
        assert_eq!(reply.result.is_some(), revoked_in_snapshot);
        assert!(rig.daemon.status().admin_revoked);
        rig.ready();
        let reply = rig.call(
            IPCMethod::SetProfile,
            IpcParameters {
                profile_id: Some("smart".into()),
                ..Default::default()
            },
        );
        assert!(reply.result.is_some());
        rig.tick(6);
        assert!(rig.daemon.status().admin_revoked);
        assert_eq!(rig.fan.writes.load(Ordering::Relaxed), 0);
    }
}

#[test]
fn boost_rpc_tests_then_restores_and_only_set_updates_config() {
    let temp = Temp::new();
    let mut rig = Rig::new(&temp, BOOT);
    rig.ready();
    let params = |mhz| IpcParameters {
        boost_limit_mhz: Some(mhz),
        ..IpcParameters::default()
    };
    let unchanged = rig
        .call(IPCMethod::SetCpuBoostLimit, params(5450))
        .result
        .unwrap();
    assert_eq!(
        unchanged.status.cpu_tuning_support.unwrap().fmax,
        SmuCapability::Readable
    );
    assert!(
        rig.call(IPCMethod::SetCpuBoostLimit, params(5000))
            .result
            .is_some()
    );
    rig.helper.clear();
    let result = rig
        .call(IPCMethod::TestCpuBoostLimit, params(4750))
        .result
        .unwrap();
    assert_eq!(
        result.status.cpu_tuning_support.unwrap().fmax,
        SmuCapability::Verified
    );
    assert_eq!(result.status.cpu_boost.unwrap().cap_mhz, Some(5000));
    assert_eq!(
        rig.helper.writes(),
        ["--thinkbook-set-fmax=4750", "--thinkbook-set-fmax=5000"]
    );
    let saved = temp
        .private("control-config.json")
        .load_with_recovery::<DaemonConfig>()
        .unwrap()
        .value;
    assert_eq!(
        saved.active_profile().cpu_tuning.unwrap().boost_limit_mhz,
        Some(5000)
    );
}

#[test]
fn gpu_drops_stale_per_field_samples_and_uses_trusted_fallback() {
    let temp = Temp::new();
    let mut rig = Rig::new(&temp, BOOT);
    rig.tick(4);
    assert_eq!(rig.daemon.status().nvrm_gpu_c, Some(52.0));
    assert_eq!(rig.daemon.status().gpu_power_w, Some(20.0));
    for _ in 0..7 {
        rig.clock.fetch_add(1, Ordering::Relaxed);
        rig.daemon.service();
        rig.daemon.tick();
        thread::sleep(Duration::from_millis(3));
    }
    let status = rig.daemon.status();
    assert_eq!(status.gpu_power_w, None);
    assert_eq!(status.gpu_p_state.as_deref(), Some("P8"));
    assert_eq!(status.gpu_telemetry_source.as_deref(), Some("gpu-readonly"));
}

#[test]
fn damaged_probe_primary_requires_zero_even_with_idle_backup() {
    let temp = Temp::new();
    let journal = temp.private("co-probe-state.json");
    journal.save(&AutoCoProbeState::default()).unwrap();
    journal
        .save(&AutoCoProbeState {
            status: AutoCoProbeStatus::Running,
            boot_id: Some(BOOT.into()),
            mode: Some(AutoCoProbeMode::Deep),
            ccd: Some(AutoCoProbeCCD::Ccd1),
            ..AutoCoProbeState::default()
        })
        .unwrap();
    fs::write(temp.path("co-probe-state.json"), "damaged primary").unwrap();
    let mut rig = Rig::new(&temp, BOOT);
    rig.pump(
        |daemon| daemon.status().auto_co_probe.status == AutoCoProbeStatus::Aborted,
        500,
    );
    let recovered = rig.daemon.status().auto_co_probe;
    assert_eq!(recovered.status, AutoCoProbeStatus::Aborted);
    assert!(recovered.hold_co_at_zero);
    assert!(
        rig.helper
            .writes()
            .contains(&"--thinkbook-set-verified-all-co=0".into())
    );
}

#[test]
fn inhibit_marker_is_checked_between_helper_invocations() {
    let temp = Temp::new();
    let skip = temp.path("skip");
    let helper = Arc::new(FakeHelper::default());
    let gate = Arc::new((Mutex::new(false), Condvar::new()));
    *helper.delay.lock().unwrap() = Some(gate.clone());
    let mut controller = SmuController::new(
        helper.clone(),
        skip.clone(),
        0.0,
        SmuBoostLimit::new(temp.private("fmax-restore.json"), Some(BOOT.into())),
    )
    .unwrap();
    let tuning = ScenarioProfile::smart().cpu_tuning.unwrap();
    controller
        .submit(SmuOperation::tuning(tuning, false, false), 30.0)
        .unwrap();
    let deadline = Instant::now() + Duration::from_secs(1);
    while helper.writes().is_empty() {
        assert!(Instant::now() < deadline);
        thread::sleep(Duration::from_millis(1));
    }
    fs::write(skip, "").unwrap();
    *gate.0.lock().unwrap() = true;
    gate.1.notify_one();
    loop {
        if let Some(reply) = controller.poll() {
            assert!(reply.result.is_err());
            break;
        }
        assert!(Instant::now() < deadline);
        thread::sleep(Duration::from_millis(1));
    }
    assert_eq!(helper.calls.lock().unwrap().len(), 1);
}
