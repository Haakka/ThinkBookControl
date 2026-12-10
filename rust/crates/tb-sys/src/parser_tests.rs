use crate::*;

const STAMP: u64 = 123_456_789;
const VRAM: u64 = 8 * 1024 * 1024 * 1024;
const SEQ: u64 = 0xff00_0000_0000_0002;

fn put<const N: usize>(bytes: &mut [u8], at: usize, value: [u8; N]) {
    bytes[at..at + N].copy_from_slice(&value);
}

fn fixture(shift: usize) -> Vec<u8> {
    let mut bytes = vec![0; TB_NVRM_RUSD_SIZE_RM610 as usize + shift];
    put(&mut bytes, 16, SEQ.to_le_bytes());
    put(&mut bytes, 24, VRAM.to_le_bytes());
    put(&mut bytes, 32, (VRAM / 2).to_le_bytes());
    for offset in [
        72,
        112,
        1992,
        2280,
        2296,
        2312,
        2328,
        2440 + shift,
        2464 + shift,
    ] {
        put(&mut bytes, offset, STAMP.to_le_bytes());
    }
    for (offset, value) in [
        (80, 1800_u32),
        (84, 1_605_000),
        (88, 7000),
        (92, 6_750_000),
        (96, 1500),
        (100, 1_350_000),
        (120, 0x8000_0040),
        (2000, 45),
        (2004, 20),
        (2008, 7),
        (2016, 11),
        (2288, 0x10),
        (2308, 115_000),
        (2320, 54 * 256 + 128),
        (2336, 62 * 256 + 64),
        (2448 + shift, 15_561),
        (2472 + shift, 16_228),
    ] {
        put(&mut bytes, offset, value.to_le_bytes());
    }
    bytes
}

#[test]
fn parses_rm610_and_rm620_telemetry() {
    for shift in [0, 32] {
        let bytes = fixture(shift);
        let sample = parse_rusd_buffer(&bytes, shift as u32).unwrap();
        assert_eq!(sample.layoutShiftBytes, shift as u32);
        assert_eq!(sample.mappedBytes, bytes.len() as u64);
        assert_eq!(sample.validMask, 0x3ff);
        assert_eq!(
            [
                sample.gpuTempC,
                sample.memoryTempC,
                sample.powerLimitW,
                sample.avgPowerW,
                sample.instPowerW
            ],
            [54.5, 62.25, 115.0, 15.561, 16.228]
        );
        assert_eq!(sample.pstate, 4);
        assert_eq!(
            [
                sample.gpuUtilPct,
                sample.memoryUtilPct,
                sample.nvencUtilPct,
                sample.nvdecUtilPct
            ],
            [45, 20, 7, 11]
        );
        assert_eq!(
            [
                sample.graphicsClockMHz,
                sample.graphicsTargetClockMHz,
                sample.memoryClockMHz,
                sample.memoryTargetClockMHz,
                sample.videoClockMHz,
                sample.videoTargetClockMHz
            ],
            [1605, 1800, 6750, 7000, 1350, 1500]
        );
        assert_eq!(sample.throttleReasons, 0x8000_0040);
        assert_eq!(
            [
                sample.vramTotalBytes,
                sample.vramFreeBytes,
                sample.vramTimestamp
            ],
            [VRAM, VRAM / 2, SEQ]
        );
        assert_eq!(
            [
                sample.tempTimestamp,
                sample.memTempTimestamp,
                sample.avgPowerTimestamp,
                sample.instPowerTimestamp,
                sample.pstateTimestamp,
                sample.powerLimitTimestamp,
                sample.utilTimestamp,
                sample.clockTimestamp,
                sample.throttleTimestamp
            ],
            [STAMP; 9]
        );
    }
}

#[test]
fn parses_latest_process_entries_per_engine_for_both_layouts() {
    for shift in [0, 32] {
        let block = 2624 + shift;
        let mut bytes = fixture(shift);
        put(&mut bytes, block, STAMP.to_le_bytes());
        for (slot, ts) in [30, 20, 0, u64::MAX, 40].into_iter().enumerate() {
            put(&mut bytes, block + 8 + 104 * slot, ts.to_le_bytes());
        }
        for (slot, offset, pid, util) in [
            (0, 8, 7, 1),
            (0, 24, 7, 1249),
            (0, 40, u32::MAX, 9999),
            (0, 56, 7, 3200),
            (0, 72, 7, 8400),
            (0, 88, 7, 8300),
            (1, 24, 7, 9999),
            (1, 40, 7, 1250),
            (1, 72, 9, 10000),
            (2, 24, 11, 8000),
            (3, 24, 12, 8000),
            (4, 8, 8, u32::MAX),
            (4, 56, 9, 500),
            (4, 72, 7, 0),
            (4, 88, 8, 1250),
        ] {
            let start = block + 8 + 104 * slot + offset;
            put(&mut bytes, start, util.to_le_bytes());
            put(&mut bytes, start + 8, pid.to_le_bytes());
        }
        let snapshot = parse_proc_util_buffer(&bytes, shift as u32).unwrap();
        assert_eq!(snapshot.timestamp, STAMP);
        assert_eq!(snapshot.count, 3);
        let find = |pid| {
            snapshot.entries[..3]
                .iter()
                .find(|entry| entry.pid == pid)
                .unwrap()
        };
        let metrics = |entry: &TbNvrmGpuProcEntry| {
            [
                entry.gpuUtilPct,
                entry.memUtilPct,
                entry.encUtilPct,
                entry.decUtilPct,
            ]
        };
        assert_eq!(snapshot.entries[2].pid, 7);
        assert_eq!(metrics(find(7)), [12, 1, 13, 83]);
        assert_eq!(metrics(find(8)), [0, 100, 0, 13]);
        assert_eq!(find(9).decUtilPct, 100);
    }
}

#[test]
fn rejects_truncated_malformed_and_incoherent_buffers() {
    let bytes = fixture(0);
    for size in [0, 16, 2464, bytes.len() - 1] {
        assert!(parse_rusd_buffer(&bytes[..size], 0).is_none());
    }
    assert!(parse_rusd_buffer(&vec![0; TB_NVRM_RUSD_SIZE_RM620 as usize], 32).is_none());
    assert!(parse_rusd_buffer(&bytes, 16).is_none());
    for shift in [0, 32] {
        let mut bytes = fixture(shift);
        for stamp in [0, SEQ + 1, SEQ, u64::MAX] {
            put(&mut bytes, 2624 + shift, stamp.to_le_bytes());
            assert!(parse_proc_util_buffer(&bytes, shift as u32).is_none());
        }
        put(&mut bytes, 2624 + shift, STAMP.to_le_bytes());
        assert_eq!(
            parse_proc_util_buffer(&bytes, shift as u32).unwrap().count,
            0
        );
        assert!(parse_proc_util_buffer(&bytes[..bytes.len() - 1], shift as u32).is_none());
    }
}

#[test]
fn rejects_interrupted_blocks_and_requires_one_pstate_bit() {
    let mut bytes = fixture(32);
    put(&mut bytes, 16, (SEQ + 1).to_le_bytes());
    put(&mut bytes, 2312, u64::MAX.to_le_bytes());
    put(&mut bytes, 2464 + 32, u64::MAX.to_le_bytes());
    let sample = parse_rusd_buffer(&bytes, 32).unwrap();
    assert_eq!(
        sample.validMask & (TB_NVRM_VALID_VRAM | TB_NVRM_VALID_GPU_TEMP | TB_NVRM_VALID_INST_POWER),
        0
    );
    assert_eq!([sample.tempTimestamp, sample.instPowerTimestamp], [0, 0]);
    assert_eq!([sample.avgPowerW, sample.memoryTempC], [15.561, 62.25]);

    let mut bytes = fixture(0);
    for (mask, expected) in [(1_u32, 0), (0x10, 4), (0x8000, 15), (0, -1), (0x11, -1)] {
        put(&mut bytes, 2288, mask.to_le_bytes());
        let sample = parse_rusd_buffer(&bytes, 0).unwrap();
        assert_eq!(sample.pstate, expected);
        assert_eq!(sample.validMask & TB_NVRM_VALID_PSTATE != 0, expected >= 0);
    }
}
