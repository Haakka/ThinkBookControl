use crate::*;
use std::ffi::{CStr, c_void};
use std::mem::size_of;
use std::ptr::{NonNull, null, null_mut};

unsafe extern "C" {
    static mach_task_self_: u32;
    fn IOServiceMatching(name: *const libc::c_char) -> *mut c_void;
    fn IOServiceGetMatchingService(port: u32, matching: *mut c_void) -> u32;
    fn IOObjectRelease(object: u32) -> i32;
    fn IOServiceOpen(service: u32, task: u32, kind: u32, out: *mut u32) -> i32;
    fn IOServiceClose(connection: u32) -> i32;
    fn IOConnectCallStructMethod(
        connection: u32,
        selector: u32,
        input: *const c_void,
        input_size: usize,
        output: *mut c_void,
        output_size: *mut usize,
    ) -> i32;
    fn IOConnectCallScalarMethod(
        connection: u32,
        selector: u32,
        input: *const u64,
        input_count: u32,
        output: *mut u64,
        output_count: *mut u32,
    ) -> i32;

    fn tb_nvrm_rusd_open(index: u32, status: *mut u32) -> *mut c_void;
    fn tb_nvrm_rusd_close(client: *mut c_void);
    fn tb_nvrm_rusd_read(client: *mut c_void, sample: *mut TbNvrmRusdSample) -> bool;
    fn tb_nvrm_rusd_read_proc_util(client: *mut c_void, sample: *mut TbNvrmGpuProcSnapshot)
    -> bool;
    fn tb_nvrm_rusd_parse_buffer(
        buffer: *const u8,
        len: usize,
        shift: u32,
        sample: *mut TbNvrmRusdSample,
    ) -> bool;
    fn tb_nvrm_rusd_parse_proc_util_buffer(
        buffer: *const u8,
        len: usize,
        shift: u32,
        sample: *mut TbNvrmGpuProcSnapshot,
    ) -> bool;
    fn tb_nvrm_read_tgp_status(status: *mut TbNvrmTgpStatus);
    fn tb_nvrm_read_nvaccel_vram_used(bytes: *mut u64) -> bool;
}

#[derive(Debug, thiserror::Error)]
pub enum DriverError {
    #[error("{0} service unavailable")]
    Service(&'static str),
    #[error("{operation} failed (0x{code:08x})")]
    IoKit { operation: &'static str, code: u32 },
    #[error("Invalid {0} response")]
    Invalid(&'static str),
    #[error("RUSD open failed (0x{0:08x})")]
    Rusd(u32),
}

impl DriverError {
    pub fn code(&self) -> Option<u32> {
        match self {
            Self::IoKit { code, .. } | Self::Rusd(code) => Some(*code),
            _ => None,
        }
    }
}

fn checked(code: i32, operation: &'static str) -> Result<(), DriverError> {
    if code == 0 {
        Ok(())
    } else {
        Err(DriverError::IoKit {
            operation,
            code: code as u32,
        })
    }
}

pub(crate) struct Connection(pub(crate) u32);
impl Drop for Connection {
    fn drop(&mut self) {
        // This object owns the nonzero connection returned by IOKit.
        if self.0 != 0 {
            unsafe { IOServiceClose(self.0) };
        }
    }
}

impl Connection {
    fn open(name: &'static CStr, kind: u32) -> Result<Self, DriverError> {
        let name_text = name.to_str().expect("static service name");
        // IOKit consumes the matching dictionary. Service and connection have distinct lifetimes.
        unsafe {
            let matching = IOServiceMatching(name.as_ptr());
            if matching.is_null() {
                return Err(DriverError::Service(name_text));
            }
            let service = IOServiceGetMatchingService(0, matching);
            if service == 0 {
                return Err(DriverError::Service(name_text));
            }
            let mut connection = Self(0);
            let result = IOServiceOpen(service, mach_task_self_, kind, &mut connection.0);
            IOObjectRelease(service);
            checked(result, name_text)?;
            if connection.0 == 0 {
                return Err(DriverError::Invalid(name_text));
            }
            Ok(connection)
        }
    }

    fn structure<T: Default>(
        &self,
        selector: u32,
        operation: &'static str,
    ) -> Result<T, DriverError> {
        let mut out = T::default();
        let mut len = size_of::<T>();
        // Only called with the concrete C-layout output structs below.
        checked(
            unsafe {
                IOConnectCallStructMethod(
                    self.0,
                    selector,
                    null(),
                    0,
                    (&raw mut out).cast(),
                    &mut len,
                )
            },
            operation,
        )?;
        if len == size_of::<T>() {
            Ok(out)
        } else {
            Err(DriverError::Invalid(operation))
        }
    }

    fn command(
        &self,
        selector: u32,
        input: Option<&ThinkBookSetTargetsV2>,
    ) -> Result<(), DriverError> {
        let (ptr, len) = input.map_or((null(), 0), |value| {
            (
                (value as *const ThinkBookSetTargetsV2).cast(),
                size_of::<ThinkBookSetTargetsV2>(),
            )
        });
        // Empty output is required by both write selectors.
        checked(
            unsafe {
                IOConnectCallStructMethod(self.0, selector, ptr, len, null_mut(), null_mut())
            },
            "Fan command",
        )
    }
}

pub const FAN_ADMIN_REVOKED_RETURN: u32 = 0xe00002eb;

#[derive(Default)]
pub struct IOKitFanClient {
    connection: Option<(Connection, ThinkBookLimitsV2)>,
    owns_lease: bool,
}

impl IOKitFanClient {
    pub fn open() -> Result<Self, DriverError> {
        // The released v2 kext registers LocalThinkBookFan. Also accept the service ABI name.
        let connection =
            Connection::open(c"LocalThinkBookFan", THINKBOOK_FAN_CONN_V2).or_else(|error| {
                match error {
                    DriverError::Service(_) => {
                        Connection::open(c"ThinkBookFan", THINKBOOK_FAN_CONN_V2)
                    }
                    _ => Err(error),
                }
            })?;
        let limits = Self::read_limits(&connection)?;
        Ok(Self {
            connection: Some((connection, limits)),
            owns_lease: false,
        })
    }

    fn connection(&self) -> Result<&Connection, DriverError> {
        self.connection
            .as_ref()
            .map(|(connection, _)| connection)
            .ok_or(DriverError::Service("ThinkBookFan"))
    }

    pub fn snapshot(&mut self) -> Result<ThinkBookSnapshotV2, DriverError> {
        let out: ThinkBookSnapshotV2 = self
            .connection()?
            .structure(kThinkBookSelGetSnapshot, "fan snapshot")?;
        if out.abiVersion != THINKBOOK_FAN_ABI_VERSION
            || out.structBytes as usize != size_of::<ThinkBookSnapshotV2>()
        {
            return Err(DriverError::Invalid("fan snapshot ABI"));
        }
        if out.stateFlags & kFanStateOwned == 0 || out.stateFlags & kFanStateAdminRevoked != 0 {
            self.owns_lease = false;
        }
        Ok(out)
    }

    pub fn limits(&self) -> Result<ThinkBookLimitsV2, DriverError> {
        self.connection
            .as_ref()
            .map(|(_, limits)| *limits)
            .ok_or(DriverError::Service("ThinkBookFan"))
    }

    fn read_limits(connection: &Connection) -> Result<ThinkBookLimitsV2, DriverError> {
        let out: ThinkBookLimitsV2 = connection.structure(kThinkBookSelGetLimits, "fan limits")?;
        if out.abiVersion != THINKBOOK_FAN_ABI_VERSION
            || out.structBytes as usize != size_of::<ThinkBookLimitsV2>()
            || out.presentMask & 3 != 3
            || !out
                .minRPM
                .iter()
                .zip(out.maxRPM)
                .all(|(&min, max)| min > 0 && min <= max && max <= 8000)
        {
            return Err(DriverError::Invalid("fan limits ABI"));
        }
        Ok(out)
    }

    pub fn set_targets(&mut self, fan1: u32, fan2: u32, lease_ms: u32) -> Result<(), DriverError> {
        if !(THINKBOOK_FAN_LEASE_MIN_MS..=THINKBOOK_FAN_LEASE_MAX_MS).contains(&lease_ms) {
            return Err(DriverError::Invalid("fan lease duration"));
        }
        self.connection()?.command(
            kThinkBookSelSetFanTargets,
            Some(&ThinkBookSetTargetsV2 {
                fan1RPM: fan1,
                fan2RPM: fan2,
                leaseMs: lease_ms,
                reserved: 0,
            }),
        )?;
        self.owns_lease = fan1 != 0 || fan2 != 0;
        Ok(())
    }

    pub fn relinquish(&mut self) -> Result<(), DriverError> {
        if self.owns_lease {
            let result = self.set_targets(0, 0, 5000);
            if result.is_err() {
                self.connection = None;
                self.owns_lease = false;
            }
            result
        } else {
            Ok(())
        }
    }

    pub fn release_auto(&mut self) -> Result<(), DriverError> {
        let (connection, _) = self
            .connection
            .take()
            .ok_or(DriverError::Service("ThinkBookFan"))?;
        self.owns_lease = false;
        connection.command(kThinkBookSelReleaseAuto, None)
    }

    pub fn reconnect(&mut self) -> Result<(), DriverError> {
        *self = Self::default();
        *self = Self::open()?;
        Ok(())
    }
}

impl Drop for IOKitFanClient {
    fn drop(&mut self) {
        let _ = self.relinquish();
    }
}

pub struct RaplClient(Connection);

impl RaplClient {
    pub fn open() -> Result<Self, DriverError> {
        Connection::open(c"LocalThinkBookSMU", kTBSMUConnRapl)
            .or_else(|error| match error {
                DriverError::Service(_) => Connection::open(c"ThinkBookSMU", kTBSMUConnRapl),
                _ => Err(error),
            })
            .map(Self)
    }

    pub fn read(&self) -> Result<(u64, u64, u64), DriverError> {
        let mut out = [0; kTBSMURaplOutputCount as usize];
        let mut count = kTBSMURaplOutputCount;
        // The output buffer has the exact scalar count expected by the read-only selector.
        checked(
            unsafe {
                IOConnectCallScalarMethod(
                    self.0.0,
                    kTBSMUReadRapl,
                    null(),
                    0,
                    out.as_mut_ptr(),
                    &mut count,
                )
            },
            "RAPL read",
        )?;
        if count != kTBSMURaplOutputCount {
            return Err(DriverError::Invalid("RAPL scalar count"));
        }
        Ok((out[0], out[1], out[2]))
    }
}

pub struct NvrmRusdClient(NonNull<c_void>);

impl NvrmRusdClient {
    pub fn open(index: u32) -> Result<Self, DriverError> {
        let mut status = 0;
        // The returned mapping is exclusively owned by this wrapper.
        let handle = unsafe { tb_nvrm_rusd_open(index, &mut status) };
        NonNull::new(handle)
            .map(Self)
            .ok_or(DriverError::Rusd(status))
    }

    pub fn read(&mut self) -> Option<TbNvrmRusdSample> {
        let mut sample = TbNvrmRusdSample::default();
        unsafe { tb_nvrm_rusd_read(self.0.as_ptr(), &mut sample) }.then_some(sample)
    }

    pub fn read_proc_util(&mut self) -> Option<TbNvrmGpuProcSnapshot> {
        let mut sample = TbNvrmGpuProcSnapshot::default();
        unsafe { tb_nvrm_rusd_read_proc_util(self.0.as_ptr(), &mut sample) }.then_some(sample)
    }

    pub fn read_tgp_status() -> TbNvrmTgpStatus {
        let mut status = TbNvrmTgpStatus::default();
        unsafe { tb_nvrm_read_tgp_status(&mut status) };
        status
    }

    pub fn read_nvaccel_vram_used() -> Option<u64> {
        let mut bytes = 0;
        unsafe { tb_nvrm_read_nvaccel_vram_used(&mut bytes) }.then_some(bytes)
    }
}

impl Drop for NvrmRusdClient {
    fn drop(&mut self) {
        unsafe { tb_nvrm_rusd_close(self.0.as_ptr()) };
    }
}

pub fn parse_rusd_buffer(bytes: &[u8], shift: u32) -> Option<TbNvrmRusdSample> {
    let mut sample = TbNvrmRusdSample::default();
    (matches!(shift, 0 | 32)
        && unsafe { tb_nvrm_rusd_parse_buffer(bytes.as_ptr(), bytes.len(), shift, &mut sample) })
    .then_some(sample)
}

pub fn parse_proc_util_buffer(bytes: &[u8], shift: u32) -> Option<TbNvrmGpuProcSnapshot> {
    let mut sample = TbNvrmGpuProcSnapshot::default();
    (matches!(shift, 0 | 32)
        && unsafe {
            tb_nvrm_rusd_parse_proc_util_buffer(bytes.as_ptr(), bytes.len(), shift, &mut sample)
        })
    .then_some(sample)
}

// The C client owns Mach resources and a mapping, with no thread-local state.
// Moving ownership is safe. Reads require exclusive access and the client is not Sync.
unsafe impl Send for NvrmRusdClient {}
