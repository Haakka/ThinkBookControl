use std::sync::{
    Arc,
    atomic::{AtomicBool, Ordering},
};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use tb_protocol::{PowerSourceKind, UnixMillis};
use tb_sys::{
    DriverError, IOKitFanClient, NvrmRusdClient, PowerEvent, PowerSourceReader, RaplClient,
    SystemPowerMonitor, TbNvrmGpuProcSnapshot, TbNvrmRusdSample, TbNvrmTgpStatus,
    ThinkBookLimitsV2, ThinkBookSnapshotV2,
};

pub trait FanBackend {
    fn limits(&mut self) -> Result<ThinkBookLimitsV2, DriverError>;
    fn snapshot(&mut self) -> Result<ThinkBookSnapshotV2, DriverError>;
    fn set_targets(&mut self, fan1: u32, fan2: u32, lease_ms: u32) -> Result<(), DriverError>;
    fn relinquish(&mut self) -> Result<(), DriverError>;
    fn release_auto(&mut self) -> Result<(), DriverError>;
    fn reconnect(&mut self) -> Result<(), DriverError>;
    fn close(&mut self);
}

#[derive(Default)]
pub struct LiveFan(Option<IOKitFanClient>);

impl LiveFan {
    fn client(&mut self) -> Result<&mut IOKitFanClient, DriverError> {
        if self.0.is_none() {
            self.0 = Some(IOKitFanClient::open()?);
        }
        Ok(self.0.as_mut().expect("fan has opened"))
    }
}

impl FanBackend for LiveFan {
    fn limits(&mut self) -> Result<ThinkBookLimitsV2, DriverError> {
        self.client()?.limits()
    }
    fn snapshot(&mut self) -> Result<ThinkBookSnapshotV2, DriverError> {
        self.client()?.snapshot()
    }
    fn set_targets(&mut self, fan1: u32, fan2: u32, lease_ms: u32) -> Result<(), DriverError> {
        self.client()?.set_targets(fan1, fan2, lease_ms)
    }
    fn relinquish(&mut self) -> Result<(), DriverError> {
        self.0.as_mut().map_or(Ok(()), IOKitFanClient::relinquish)
    }
    fn release_auto(&mut self) -> Result<(), DriverError> {
        let result = self.client()?.release_auto();
        self.0 = None;
        result
    }
    fn reconnect(&mut self) -> Result<(), DriverError> {
        self.close();
        self.client().map(|_| ())
    }
    fn close(&mut self) {
        self.0 = None;
    }
}

pub trait RaplBackend {
    fn read(&mut self) -> Result<(u64, u64, u64), DriverError>;
    fn close(&mut self);
}

#[derive(Default)]
pub struct LiveRapl(Option<RaplClient>);

impl RaplBackend for LiveRapl {
    fn read(&mut self) -> Result<(u64, u64, u64), DriverError> {
        if self.0.is_none() {
            self.0 = Some(RaplClient::open()?);
        }
        self.0.as_ref().expect("RAPL has opened").read()
    }
    fn close(&mut self) {
        self.0 = None;
    }
}

pub trait GpuBackend: Send {
    fn open(&mut self) -> Result<(), DriverError>;
    fn close(&mut self);
    fn read(&mut self) -> Option<TbNvrmRusdSample>;
    fn processes(&mut self) -> Option<TbNvrmGpuProcSnapshot>;
    fn tgp(&mut self) -> TbNvrmTgpStatus {
        TbNvrmTgpStatus::default()
    }
    fn vram_used(&mut self) -> Option<u64> {
        None
    }
}

#[derive(Default)]
pub struct LiveGpu(Option<NvrmRusdClient>);

impl GpuBackend for LiveGpu {
    fn open(&mut self) -> Result<(), DriverError> {
        self.0 = Some(NvrmRusdClient::open(0)?);
        Ok(())
    }
    fn close(&mut self) {
        self.0 = None;
    }
    fn read(&mut self) -> Option<TbNvrmRusdSample> {
        self.0.as_mut()?.read()
    }
    fn processes(&mut self) -> Option<TbNvrmGpuProcSnapshot> {
        self.0.as_mut()?.read_proc_util()
    }
    fn tgp(&mut self) -> TbNvrmTgpStatus {
        NvrmRusdClient::read_tgp_status()
    }
    fn vram_used(&mut self) -> Option<u64> {
        NvrmRusdClient::read_nvaccel_vram_used()
    }
}

#[derive(Clone, Default)]
pub struct CancelToken(Arc<AtomicBool>);

impl CancelToken {
    pub fn cancel(&self) {
        self.0.store(true, Ordering::Relaxed);
    }
    pub fn cancelled(&self) -> bool {
        self.0.load(Ordering::Relaxed)
    }
}

#[derive(Debug)]
pub struct HelperOutput {
    pub status: i32,
    pub text: String,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum InstalledHelper {
    RyzenAdj,
    GpuReadonly,
}

pub trait HelperBackend: Send + Sync + 'static {
    fn run(
        &self,
        helper: InstalledHelper,
        args: &[String],
        timeout: Duration,
        cancel: &CancelToken,
    ) -> std::io::Result<HelperOutput>;
}

pub trait PowerBackend {
    fn source(&mut self) -> PowerSourceKind;
    fn event(&mut self) -> Option<PowerEvent> {
        None
    }
    fn active(&self) -> bool {
        false
    }
}

#[derive(Default)]
pub struct LivePower {
    reader: PowerSourceReader,
    monitor: Option<SystemPowerMonitor>,
}

impl LivePower {
    pub fn start() -> Self {
        Self {
            monitor: SystemPowerMonitor::start().ok(),
            ..Self::default()
        }
    }
}

impl PowerBackend for LivePower {
    fn source(&mut self) -> PowerSourceKind {
        match self.reader.read() {
            tb_sys::PowerSourceKind::Ac => PowerSourceKind::Ac,
            tb_sys::PowerSourceKind::Battery => PowerSourceKind::Battery,
            tb_sys::PowerSourceKind::Unknown => PowerSourceKind::Unknown,
        }
    }
    fn event(&mut self) -> Option<PowerEvent> {
        self.monitor.as_ref()?.try_event()
    }
    fn active(&self) -> bool {
        self.monitor.is_some()
    }
}

pub trait Clock {
    fn now(&self) -> f64;
    fn wall(&self) -> UnixMillis;
    fn boot_id(&self) -> Option<String>;
}

#[derive(Default)]
pub struct SystemClock;

impl Clock for SystemClock {
    fn now(&self) -> f64 {
        tb_sys::monotonic_now_sec()
    }
    fn wall(&self) -> UnixMillis {
        UnixMillis::Integer(
            SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap_or_default()
                .as_millis() as i64,
        )
    }
    fn boot_id(&self) -> Option<String> {
        tb_sys::current_boot_session_id()
    }
}
