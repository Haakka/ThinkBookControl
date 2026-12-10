#![allow(non_upper_case_globals, non_snake_case)]

pub const THINKBOOK_FAN_ABI_VERSION: u32 = 2;
pub const THINKBOOK_FAN_CONN_V2: u32 = 2;
pub const THINKBOOK_FAN_VALUE_COUNT: u32 = 13;
pub const THINKBOOK_FAN_LEASE_MIN_MS: u32 = 2000;
pub const THINKBOOK_FAN_LEASE_MAX_MS: u32 = 15000;
pub const THINKBOOK_FAN_RPM_STEP: u32 = 100;
pub const kThinkBookSelGetSnapshot: u32 = 0;
pub const kThinkBookSelGetLimits: u32 = 1;
pub const kThinkBookSelSetFanTargets: u32 = 2;
pub const kThinkBookSelReleaseAuto: u32 = 3;
pub const kThinkBookSelCount: u32 = 4;
pub const kValFan1Rpm: u32 = 0;
pub const kValFan2Rpm: u32 = 1;
pub const kValFullSpeed: u32 = 2;
pub const kValEcCpuSkinTemp: u32 = 3;
pub const kValEcCpuTemp: u32 = 4;
pub const kValEcGpuTemp: u32 = 5;
pub const kValCpuSplW: u32 = 6;
pub const kValCpuSpptW: u32 = 7;
pub const kValCpuFpptW: u32 = 8;
pub const kValCpuTempLimitC: u32 = 9;
pub const kValGpuCtgpW: u32 = 10;
pub const kValGpuDynBoostW: u32 = 11;
pub const kValCpuCrossSplW: u32 = 12;
pub const kFanStateOwned: u32 = 1_u32 << 0;
pub const kFanStateRestorePending: u32 = 1_u32 << 1;
pub const kFanStateOffline: u32 = 1_u32 << 2;
pub const kFanStateAdminRevoked: u32 = 1_u32 << 3;
pub const kFanStateFullSpeedBlocked: u32 = 1_u32 << 4;

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct ThinkBookSnapshotV2 {
    pub abiVersion: u32,
    pub structBytes: u32,
    pub sampleStartNs: u64,
    pub sampleEndNs: u64,
    pub restoreCount: u64,
    pub validMask: u32,
    pub stateFlags: u32,
    pub leaseRemainingMs: u32,
    pub restoreErrorMask: u32,
    pub values: [u32; THINKBOOK_FAN_VALUE_COUNT as usize],
    pub reserved: u32,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct ThinkBookLimitsV2 {
    pub abiVersion: u32,
    pub structBytes: u32,
    pub fanID: [u32; 2],
    pub minRPM: [u32; 2],
    pub maxRPM: [u32; 2],
    pub presentMask: u32,
    pub wqa9Flags: [u32; THINKBOOK_FAN_VALUE_COUNT as usize],
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct ThinkBookSetTargetsV2 {
    pub fan1RPM: u32,
    pub fan2RPM: u32,
    pub leaseMs: u32,
    pub reserved: u32,
}
pub const kTBSMURaplOutputCount: u32 = 3;
pub const kTBSMUConnSmu: u32 = 0;
pub const kTBSMUConnRapl: u32 = 1;
pub const kTBSMURead: u32 = 0;
pub const kTBSMUWrite: u32 = 1;
pub const kTBSMUReadRapl: u32 = 2;
pub const kTBSMUCount: u32 = 3;
pub const TB_NVRM_RUSD_MAX_PROC_ENTRIES: u32 = 32;
pub const TB_NVRM_RUSD_SIZE_RM610: u32 = 3152;
pub const TB_NVRM_RUSD_SIZE_RM620: u32 = 3184;
pub const TB_NVRM_VALID_GPU_TEMP: u32 = 1_u32 << 0;
pub const TB_NVRM_VALID_MEM_TEMP: u32 = 1_u32 << 1;
pub const TB_NVRM_VALID_AVG_POWER: u32 = 1_u32 << 2;
pub const TB_NVRM_VALID_INST_POWER: u32 = 1_u32 << 3;
pub const TB_NVRM_VALID_POWER_LIMIT: u32 = 1_u32 << 4;
pub const TB_NVRM_VALID_PSTATE: u32 = 1_u32 << 5;
pub const TB_NVRM_VALID_UTIL: u32 = 1_u32 << 6;
pub const TB_NVRM_VALID_CLOCKS: u32 = 1_u32 << 7;
pub const TB_NVRM_VALID_THROTTLE: u32 = 1_u32 << 8;
pub const TB_NVRM_VALID_VRAM: u32 = 1_u32 << 9;
pub const TB_NVRM_VALID_FAN: u32 = 1_u32 << 10;

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct TbNvrmGpuProcEntry {
    pub pid: u32,
    pub gpuUtilPct: u32,
    pub memUtilPct: u32,
    pub encUtilPct: u32,
    pub decUtilPct: u32,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct TbNvrmGpuProcSnapshot {
    pub timestamp: u64,
    pub count: u32,
    pub entries: [TbNvrmGpuProcEntry; TB_NVRM_RUSD_MAX_PROC_ENTRIES as usize],
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct TbNvrmRusdSample {
    pub validMask: u32,
    pub layoutShiftBytes: u32,
    pub mappedBytes: u64,
    pub tempTimestamp: u64,
    pub memTempTimestamp: u64,
    pub avgPowerTimestamp: u64,
    pub instPowerTimestamp: u64,
    pub powerLimitTimestamp: u64,
    pub pstateTimestamp: u64,
    pub utilTimestamp: u64,
    pub clockTimestamp: u64,
    pub throttleTimestamp: u64,
    pub vramTimestamp: u64,
    pub gpuTempC: f64,
    pub memoryTempC: f64,
    pub avgPowerW: f64,
    pub instPowerW: f64,
    pub powerLimitW: f64,
    pub pstate: i32,
    pub gpuUtilPct: u32,
    pub memoryUtilPct: u32,
    pub nvencUtilPct: u32,
    pub nvdecUtilPct: u32,
    pub graphicsClockMHz: u32,
    pub graphicsTargetClockMHz: u32,
    pub memoryClockMHz: u32,
    pub memoryTargetClockMHz: u32,
    pub videoClockMHz: u32,
    pub videoTargetClockMHz: u32,
    pub throttleReasons: u32,
    pub vramTotalBytes: u64,
    pub vramFreeBytes: u64,
    pub fanRPM: u32,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct TbNvrmTgpStatus {
    pub present: bool,
    pub enable: i32,
    pub state: i32,
    pub ac: i32,
    pub lastStatus: i32,
    pub applies: i32,
}
const _: [(); 104] = [(); std::mem::size_of::<ThinkBookSnapshotV2>()];
const _: [(); 88] = [(); std::mem::size_of::<ThinkBookLimitsV2>()];
const _: [(); 16] = [(); std::mem::size_of::<ThinkBookSetTargetsV2>()];
const _: [(); 20] = [(); std::mem::size_of::<TbNvrmGpuProcEntry>()];
const _: [(); 656] = [(); std::mem::size_of::<TbNvrmGpuProcSnapshot>()];
const _: [(); 208] = [(); std::mem::size_of::<TbNvrmRusdSample>()];
const _: [(); 24] = [(); std::mem::size_of::<TbNvrmTgpStatus>()];

#[cfg(test)]
mod tests {
    use super::*;
    use std::mem::{align_of, offset_of, size_of};
    #[test]
    fn c_layouts() {
        assert_eq!(size_of::<ThinkBookSnapshotV2>(), 104);
        assert_eq!(align_of::<ThinkBookSnapshotV2>(), 8);
        assert_eq!(offset_of!(ThinkBookSnapshotV2, abiVersion), 0);
        assert_eq!(offset_of!(ThinkBookSnapshotV2, structBytes), 4);
        assert_eq!(offset_of!(ThinkBookSnapshotV2, sampleStartNs), 8);
        assert_eq!(offset_of!(ThinkBookSnapshotV2, sampleEndNs), 16);
        assert_eq!(offset_of!(ThinkBookSnapshotV2, restoreCount), 24);
        assert_eq!(offset_of!(ThinkBookSnapshotV2, validMask), 32);
        assert_eq!(offset_of!(ThinkBookSnapshotV2, stateFlags), 36);
        assert_eq!(offset_of!(ThinkBookSnapshotV2, leaseRemainingMs), 40);
        assert_eq!(offset_of!(ThinkBookSnapshotV2, restoreErrorMask), 44);
        assert_eq!(offset_of!(ThinkBookSnapshotV2, values), 48);
        assert_eq!(offset_of!(ThinkBookSnapshotV2, reserved), 100);
        assert_eq!(size_of::<ThinkBookLimitsV2>(), 88);
        assert_eq!(align_of::<ThinkBookLimitsV2>(), 4);
        assert_eq!(offset_of!(ThinkBookLimitsV2, abiVersion), 0);
        assert_eq!(offset_of!(ThinkBookLimitsV2, structBytes), 4);
        assert_eq!(offset_of!(ThinkBookLimitsV2, fanID), 8);
        assert_eq!(offset_of!(ThinkBookLimitsV2, minRPM), 16);
        assert_eq!(offset_of!(ThinkBookLimitsV2, maxRPM), 24);
        assert_eq!(offset_of!(ThinkBookLimitsV2, presentMask), 32);
        assert_eq!(offset_of!(ThinkBookLimitsV2, wqa9Flags), 36);
        assert_eq!(size_of::<ThinkBookSetTargetsV2>(), 16);
        assert_eq!(align_of::<ThinkBookSetTargetsV2>(), 4);
        assert_eq!(offset_of!(ThinkBookSetTargetsV2, fan1RPM), 0);
        assert_eq!(offset_of!(ThinkBookSetTargetsV2, fan2RPM), 4);
        assert_eq!(offset_of!(ThinkBookSetTargetsV2, leaseMs), 8);
        assert_eq!(offset_of!(ThinkBookSetTargetsV2, reserved), 12);
        assert_eq!(size_of::<TbNvrmGpuProcEntry>(), 20);
        assert_eq!(align_of::<TbNvrmGpuProcEntry>(), 4);
        assert_eq!(offset_of!(TbNvrmGpuProcEntry, pid), 0);
        assert_eq!(offset_of!(TbNvrmGpuProcEntry, gpuUtilPct), 4);
        assert_eq!(offset_of!(TbNvrmGpuProcEntry, memUtilPct), 8);
        assert_eq!(offset_of!(TbNvrmGpuProcEntry, encUtilPct), 12);
        assert_eq!(offset_of!(TbNvrmGpuProcEntry, decUtilPct), 16);
        assert_eq!(size_of::<TbNvrmGpuProcSnapshot>(), 656);
        assert_eq!(align_of::<TbNvrmGpuProcSnapshot>(), 8);
        assert_eq!(offset_of!(TbNvrmGpuProcSnapshot, timestamp), 0);
        assert_eq!(offset_of!(TbNvrmGpuProcSnapshot, count), 8);
        assert_eq!(offset_of!(TbNvrmGpuProcSnapshot, entries), 12);
        assert_eq!(size_of::<TbNvrmRusdSample>(), 208);
        assert_eq!(align_of::<TbNvrmRusdSample>(), 8);
        assert_eq!(offset_of!(TbNvrmRusdSample, validMask), 0);
        assert_eq!(offset_of!(TbNvrmRusdSample, layoutShiftBytes), 4);
        assert_eq!(offset_of!(TbNvrmRusdSample, mappedBytes), 8);
        assert_eq!(offset_of!(TbNvrmRusdSample, tempTimestamp), 16);
        assert_eq!(offset_of!(TbNvrmRusdSample, memTempTimestamp), 24);
        assert_eq!(offset_of!(TbNvrmRusdSample, avgPowerTimestamp), 32);
        assert_eq!(offset_of!(TbNvrmRusdSample, instPowerTimestamp), 40);
        assert_eq!(offset_of!(TbNvrmRusdSample, powerLimitTimestamp), 48);
        assert_eq!(offset_of!(TbNvrmRusdSample, pstateTimestamp), 56);
        assert_eq!(offset_of!(TbNvrmRusdSample, utilTimestamp), 64);
        assert_eq!(offset_of!(TbNvrmRusdSample, clockTimestamp), 72);
        assert_eq!(offset_of!(TbNvrmRusdSample, throttleTimestamp), 80);
        assert_eq!(offset_of!(TbNvrmRusdSample, vramTimestamp), 88);
        assert_eq!(offset_of!(TbNvrmRusdSample, gpuTempC), 96);
        assert_eq!(offset_of!(TbNvrmRusdSample, memoryTempC), 104);
        assert_eq!(offset_of!(TbNvrmRusdSample, avgPowerW), 112);
        assert_eq!(offset_of!(TbNvrmRusdSample, instPowerW), 120);
        assert_eq!(offset_of!(TbNvrmRusdSample, powerLimitW), 128);
        assert_eq!(offset_of!(TbNvrmRusdSample, pstate), 136);
        assert_eq!(offset_of!(TbNvrmRusdSample, gpuUtilPct), 140);
        assert_eq!(offset_of!(TbNvrmRusdSample, memoryUtilPct), 144);
        assert_eq!(offset_of!(TbNvrmRusdSample, nvencUtilPct), 148);
        assert_eq!(offset_of!(TbNvrmRusdSample, nvdecUtilPct), 152);
        assert_eq!(offset_of!(TbNvrmRusdSample, graphicsClockMHz), 156);
        assert_eq!(offset_of!(TbNvrmRusdSample, graphicsTargetClockMHz), 160);
        assert_eq!(offset_of!(TbNvrmRusdSample, memoryClockMHz), 164);
        assert_eq!(offset_of!(TbNvrmRusdSample, memoryTargetClockMHz), 168);
        assert_eq!(offset_of!(TbNvrmRusdSample, videoClockMHz), 172);
        assert_eq!(offset_of!(TbNvrmRusdSample, videoTargetClockMHz), 176);
        assert_eq!(offset_of!(TbNvrmRusdSample, throttleReasons), 180);
        assert_eq!(offset_of!(TbNvrmRusdSample, vramTotalBytes), 184);
        assert_eq!(offset_of!(TbNvrmRusdSample, vramFreeBytes), 192);
        assert_eq!(offset_of!(TbNvrmRusdSample, fanRPM), 200);
        assert_eq!(size_of::<TbNvrmTgpStatus>(), 24);
        assert_eq!(align_of::<TbNvrmTgpStatus>(), 4);
        assert_eq!(offset_of!(TbNvrmTgpStatus, present), 0);
        assert_eq!(offset_of!(TbNvrmTgpStatus, enable), 4);
        assert_eq!(offset_of!(TbNvrmTgpStatus, state), 8);
        assert_eq!(offset_of!(TbNvrmTgpStatus, ac), 12);
        assert_eq!(offset_of!(TbNvrmTgpStatus, lastStatus), 16);
        assert_eq!(offset_of!(TbNvrmTgpStatus, applies), 20);
    }
}
