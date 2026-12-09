import CNvrmTelemetry
import Testing

@Suite struct NvrmRusdParserTests {
    private let timestamp: UInt64 = 123_456_789
    private let vram: UInt64 = 8 * 1024 * 1024 * 1024

    private func write<T: FixedWidthInteger>(_ value: T, at offset: Int, to bytes: inout [UInt8]) {
        withUnsafeBytes(of: value.littleEndian) {
            bytes.replaceSubrange(offset..<(offset + $0.count), with: $0)
        }
    }

    private func fixture(shift: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: Int(TB_NVRM_RUSD_SIZE_RM610) + shift)
        write(UInt64(0xFF00_0000_0000_0002), at: 16, to: &bytes)
        write(vram, at: 24, to: &bytes)
        write(vram / 2, at: 32, to: &bytes)
        for offset in [72, 112, 1992, 2280, 2296, 2312, 2328, 2440 + shift, 2464 + shift] {
            write(timestamp, at: offset, to: &bytes)
        }
        write(UInt32(1800), at: 80, to: &bytes)
        write(UInt32(1_605_000), at: 84, to: &bytes)
        write(UInt32(7000), at: 88, to: &bytes)
        write(UInt32(6_750_000), at: 92, to: &bytes)
        write(UInt32(1500), at: 96, to: &bytes)
        write(UInt32(1_350_000), at: 100, to: &bytes)
        write(UInt32(0x8000_0040), at: 120, to: &bytes)
        write(UInt32(45), at: 2000, to: &bytes)
        write(UInt32(20), at: 2004, to: &bytes)
        write(UInt32(7), at: 2008, to: &bytes)
        write(UInt32(11), at: 2016, to: &bytes)
        write(UInt32(0x10), at: 2288, to: &bytes)
        write(UInt32(115_000), at: 2308, to: &bytes)
        write(Int32(54 * 256 + 128), at: 2320, to: &bytes)
        write(Int32(62 * 256 + 64), at: 2336, to: &bytes)
        write(UInt32(15_561), at: 2448 + shift, to: &bytes)
        write(UInt32(16_228), at: 2472 + shift, to: &bytes)
        return bytes
    }

    private func parse(_ bytes: [UInt8], shift: UInt32, sample: inout tb_nvrm_rusd_sample_t) -> Bool {
        bytes.withUnsafeBufferPointer { tb_nvrm_rusd_parse_buffer($0.baseAddress, $0.count, shift, &sample) }
    }

    @Test(arguments: [0, 32]) func parsesBothLayoutsAndReportsProducerTimestamps(shift: Int) {
        let bytes = fixture(shift: shift)
        let expectedSize = shift == 0 ? TB_NVRM_RUSD_SIZE_RM610 : TB_NVRM_RUSD_SIZE_RM620
        #expect(bytes.count == Int(expectedSize))
        var sample = tb_nvrm_rusd_sample_t()
        #expect(parse(bytes, shift: UInt32(shift), sample: &sample))
        #expect(sample.layoutShiftBytes == UInt32(shift))
        #expect(sample.mappedBytes == UInt64(expectedSize))
        #expect(sample.validMask == 0x3ff)
        #expect(sample.gpuTempC == 54.5)
        #expect(sample.memoryTempC == 62.25)
        #expect(sample.powerLimitW == 115)
        #expect(sample.avgPowerW == 15.561)
        #expect(sample.instPowerW == 16.228)
        #expect(sample.pstate == 4)
        #expect(sample.gpuUtilPct == 45)
        #expect(sample.memoryUtilPct == 20)
        #expect(sample.nvencUtilPct == 7)
        #expect(sample.nvdecUtilPct == 11)
        #expect(sample.graphicsClockMHz == 1605)
        #expect(sample.graphicsTargetClockMHz == 1800)
        #expect(sample.memoryClockMHz == 6750)
        #expect(sample.memoryTargetClockMHz == 7000)
        #expect(sample.videoClockMHz == 1350)
        #expect(sample.videoTargetClockMHz == 1500)
        #expect(sample.throttleReasons == 0x8000_0040)
        #expect(sample.vramTotalBytes == vram)
        #expect(sample.vramFreeBytes == vram / 2)
        #expect(sample.vramTimestamp == 0xFF00_0000_0000_0002)
        for stamp in [sample.tempTimestamp, sample.memTempTimestamp, sample.avgPowerTimestamp,
                      sample.instPowerTimestamp, sample.pstateTimestamp, sample.powerLimitTimestamp,
                      sample.utilTimestamp, sample.clockTimestamp, sample.throttleTimestamp] {
            #expect(stamp == timestamp)
        }
    }

    private func parseProcesses(_ bytes: [UInt8], shift: Int, into snapshot: inout tb_nvrm_gpu_proc_snapshot_t) -> Bool {
        bytes.withUnsafeBufferPointer {
            tb_nvrm_rusd_parse_proc_util_buffer($0.baseAddress, $0.count, UInt32(shift), &snapshot)
        }
    }

    @Test(arguments: [0, 32]) func aggregatesLatestProcessReadingPerEngine(shift: Int) throws {
        let block = 2624 + shift
        var bytes = fixture(shift: shift)
        write(timestamp, at: block, to: &bytes)
        for (slot, ts) in [30, 20, 0, UInt64.max, 40].enumerated() {
            write(ts, at: block + 8 + 104 * slot, to: &bytes)
        }
        func engine(_ slot: Int, _ offset: Int, pid: UInt32, util: UInt32) {
            let start = block + 8 + 104 * slot + offset
            write(util, at: start, to: &bytes)
            write(pid, at: start + 8, to: &bytes)
        }
        engine(0, 8, pid: 7, util: 1)
        engine(0, 24, pid: 7, util: 1249)
        engine(0, 40, pid: .max, util: 9999)
        engine(0, 56, pid: 7, util: 3200)
        engine(0, 72, pid: 7, util: 8400)
        engine(0, 88, pid: 7, util: 8300)
        engine(1, 24, pid: 7, util: 9999)
        engine(1, 40, pid: 7, util: 1250)
        engine(1, 72, pid: 9, util: 10000)
        engine(2, 24, pid: 11, util: 8000)
        engine(3, 24, pid: 12, util: 8000)
        engine(4, 8, pid: 8, util: .max)
        engine(4, 56, pid: 9, util: 500)
        engine(4, 72, pid: 7, util: 0)
        engine(4, 88, pid: 8, util: 1250)
        var snap = tb_nvrm_gpu_proc_snapshot_t()
        try #require(parseProcesses(bytes, shift: shift, into: &snap))
        #expect(snap.timestamp == timestamp)
        try #require(snap.count == 3)
        let entries = [snap.entries.0, snap.entries.1, snap.entries.2]
        #expect(Set(entries.prefix(2).map(\.pid)) == [8, 9])
        let p7 = entries[2]
        #expect(p7.pid == 7)
        #expect([p7.gpuUtilPct, p7.memUtilPct, p7.encUtilPct, p7.decUtilPct] == [12, 1, 13, 83])
        let p8 = try #require(entries.first { $0.pid == 8 })
        #expect([p8.gpuUtilPct, p8.memUtilPct, p8.encUtilPct, p8.decUtilPct] == [0, 100, 0, 13])
        #expect(entries.first { $0.pid == 9 }?.decUtilPct == 100)
    }

    @Test(arguments: [0, 32]) func requiresCompleteCoherentProcessBlock(shift: Int) {
        var bytes = fixture(shift: shift)
        var snap = tb_nvrm_gpu_proc_snapshot_t()
        for ts in [0, 0xFF00_0000_0000_0003, 0xFF00_0000_0000_0002, UInt64.max] {
            write(ts, at: 2624 + shift, to: &bytes)
            #expect(!parseProcesses(bytes, shift: shift, into: &snap))
        }
        write(timestamp, at: 2624 + shift, to: &bytes)
        #expect(parseProcesses(bytes, shift: shift, into: &snap))
        #expect(snap.count == 0)
        bytes.removeLast()
        #expect(!parseProcesses(bytes, shift: shift, into: &snap))
        #expect(!tb_nvrm_rusd_read_proc_util(nil, &snap))
    }

    @Test func rejectsTruncatedAndEmptyBuffers() {
        var sample = tb_nvrm_rusd_sample_t()
        for size in [0, 16, 2464, Int(TB_NVRM_RUSD_SIZE_RM610) - 1] {
            #expect(!parse(Array(fixture(shift: 0).prefix(size)), shift: 0, sample: &sample))
        }
        let blank = [UInt8](repeating: 0, count: Int(TB_NVRM_RUSD_SIZE_RM620))
        #expect(!parse(blank, shift: 32, sample: &sample))
    }

    @Test func rejectsInterruptedWritesPerBlockAndKeepsCoherentNeighbors() {
        var bytes = fixture(shift: 32)
        write(UInt64(0xFF00_0000_0000_0003), at: 16, to: &bytes)
        write(UInt64.max, at: 2312, to: &bytes)
        write(UInt64.max, at: 2464 + 32, to: &bytes)
        var sample = tb_nvrm_rusd_sample_t()
        #expect(parse(bytes, shift: 32, sample: &sample))
        let rejected = UInt32(TB_NVRM_VALID_VRAM | TB_NVRM_VALID_GPU_TEMP | TB_NVRM_VALID_INST_POWER)
        #expect(sample.validMask & rejected == 0)
        #expect(sample.tempTimestamp == 0)
        #expect(sample.instPowerTimestamp == 0)
        #expect(sample.avgPowerW == 15.561)
        #expect(sample.memoryTempC == 62.25)
    }

    @Test(arguments: [(0x0001, 0), (0x0010, 4), (0x8000, 15), (0, -1), (0x0011, -1)])
    func pStateRequiresExactlyOneBit(mask: Int, expected: Int) {
        var bytes = fixture(shift: 0)
        write(UInt32(mask), at: 2288, to: &bytes)
        var sample = tb_nvrm_rusd_sample_t()
        #expect(parse(bytes, shift: 0, sample: &sample))
        #expect(sample.pstate == Int32(expected))
        #expect((sample.validMask & UInt32(TB_NVRM_VALID_PSTATE) != 0) == (expected >= 0))
    }
}
