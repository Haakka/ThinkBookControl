import CNvrmTelemetry
import Darwin
import Foundation
import ThinkBookShared

struct HelperOutput {
    let status: Int32
    let text: String
}

func runInstalledHelper(_ name: String, args: [String] = [], timeout: TimeInterval = 2,
                        cancelled: () -> Bool = { false }) throws -> HelperOutput {
    let path = DaemonConfig.directory + "/" + name
    var metadata = stat()
    var directory = stat()
    guard lstat(DaemonConfig.directory, &directory) == 0, directory.st_uid == 0,
          directory.st_mode & S_IFMT == S_IFDIR, directory.st_mode & 0o022 == 0,
          lstat(path, &metadata) == 0, metadata.st_uid == 0,
          metadata.st_mode & S_IFMT == S_IFREG, metadata.st_mode & 0o022 == 0,
          access(path, X_OK) == 0 else {
        throw IPCError.unavailable("Trusted \(name) helper unavailable")
    }

    let pipe = Pipe()
    let reader = pipe.fileHandleForReading
    let fd = reader.fileDescriptor
    guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw posixError() }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = args
    process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C"]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    try? pipe.fileHandleForWriting.close()
    let deadline = monotonicNow() + timeout
    var output = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)

    func drain() {
        for _ in 0..<16 {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            guard count > 0 else { return }
            let retained = min(count, 65_536 - output.count)
            output.append(contentsOf: buffer.prefix(retained))
        }
    }

    while process.isRunning {
        drain()
        let wasCancelled = cancelled()
        if wasCancelled || monotonicNow() >= deadline {
            kill(process.processIdentifier, SIGKILL)
            process.waitUntilExit()
            throw IPCError.unavailable(wasCancelled ? "\(name) cancelled" : "\(name) timed out")
        }
        Thread.sleep(forTimeInterval: 0.02)
    }
    drain()
    return .init(status: process.terminationStatus, text: String(decoding: output, as: UTF8.self))
}

func monotonicNow() -> TimeInterval {
    Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000
}

final class GpuPoller {
    struct Reading {
        var tempC: Double?
        var pState: String?
        var age: TimeInterval?
        var sampleAt: TimeInterval?
        var powerSampleAt: TimeInterval?
        var memorySampleAt: TimeInterval?
        var memoryC: Double?
        var powerW: Double?
        var powerAvgW: Double?
        var powerLimitW: Double?
        var utilPct: Int?
        var memoryUtilPct: Int?
        var encodeUtilPct: Int?
        var decodeUtilPct: Int?
        var graphicsClockMHz: Int?
        var graphicsTargetClockMHz: Int?
        var memoryClockMHz: Int?
        var videoClockMHz: Int?
        var throttleReasons: UInt32?
        var vramTotalBytes: UInt64?
        var vramFreeBytes: UInt64?
        var nvaccelUsedBytes: UInt64?
        var tgpActive: Bool?
        var source: String?
    }

    private enum Block: CaseIterable {
        case temp, memoryTemp, averagePower, power, powerLimit, pState, utilization, clocks, throttle, vram

        var field: (mask: UInt32, timestamp: KeyPath<tb_nvrm_rusd_sample_t, UInt64>) {
            switch self {
            case .temp: (UInt32(TB_NVRM_VALID_GPU_TEMP), \.tempTimestamp)
            case .memoryTemp: (UInt32(TB_NVRM_VALID_MEM_TEMP), \.memTempTimestamp)
            case .averagePower: (UInt32(TB_NVRM_VALID_AVG_POWER), \.avgPowerTimestamp)
            case .power: (UInt32(TB_NVRM_VALID_INST_POWER), \.instPowerTimestamp)
            case .powerLimit: (UInt32(TB_NVRM_VALID_POWER_LIMIT), \.powerLimitTimestamp)
            case .pState: (UInt32(TB_NVRM_VALID_PSTATE), \.pstateTimestamp)
            case .utilization: (UInt32(TB_NVRM_VALID_UTIL), \.utilTimestamp)
            case .clocks: (UInt32(TB_NVRM_VALID_CLOCKS), \.clockTimestamp)
            case .throttle: (UInt32(TB_NVRM_VALID_THROTTLE), \.throttleTimestamp)
            case .vram: (UInt32(TB_NVRM_VALID_VRAM), \.vramTimestamp)
            }
        }
    }

    private struct RusdFrame {
        var sample = tb_nvrm_rusd_sample_t()
        private var observations: [Block: (producer: UInt64, observedAt: TimeInterval)] = [:]

        mutating func update(_ next: tb_nvrm_rusd_sample_t, now: TimeInterval) {
            sample = next
            if !SensorSanitizer.gpuPowerRange.contains(sample.instPowerW) {
                sample.validMask &= ~UInt32(TB_NVRM_VALID_INST_POWER)
            }
            for block in Block.allCases {
                let (mask, keyPath) = block.field
                let timestamp = next[keyPath: keyPath]
                guard sample.validMask & mask != 0 else { continue }
                let previous = observations[block]?.producer ?? 0
                if timestamp > previous || (block == .vram && timestamp != previous) {
                    observations[block] = (timestamp, now)
                }
            }
        }

        func observedAt(_ block: Block) -> TimeInterval? { observations[block]?.observedAt }

        func freshAt(_ block: Block, now: TimeInterval, timeout: TimeInterval) -> TimeInterval? {
            let (mask, timestamp) = block.field
            guard sample.validMask & mask != 0, let observation = observations[block],
                  sample[keyPath: timestamp] == observation.producer else { return nil }
            // PMA is event-driven, so its last coherent value remains valid while this mapping is live.
            return block == .vram || now - observation.observedAt <= timeout ? observation.observedAt : nil
        }
    }

    private struct Publication {
        var rusd: RusdFrame?
        var helper: (temp: Double?, pState: String?, timestamp: TimeInterval)?
        var ancillary: (tgpActive: Bool?, nvaccelUsedBytes: UInt64?, timestamp: TimeInterval)?
    }

    private let queue = DispatchQueue(label: "thinkbook.gpu", qos: .utility)
    private let lock = NSLock()
    // Publication and cancellation state are shared with the daemon.
    private var published = Publication()
    private var generation = 0
    private var paused = false
    private var pollFailures = 0
    private var consecutiveFailures = 0

    // The utility queue owns the mapping, the timer, and all retry state.
    private var timer: DispatchSourceTimer?
    // Only the utility queue replaces the client. On-demand readers share its lifetime lock.
    private let rusdReadLock = NSLock()
    private var client: OpaquePointer?
    private var frame: RusdFrame?
    private var openedAt: TimeInterval = 0
    private var retryRusdAt: TimeInterval = 0
    private var rusdRetryDelay: TimeInterval = 2
    private var retryHelperAt: TimeInterval = 0
    private var helper: (temp: Double?, pState: String?, timestamp: TimeInterval)?
    private static let powerTimeout: TimeInterval = 3
    private static let mappingGrace: TimeInterval = 4

    var failures: (total: Int, consecutive: Int) {
        lock.withLock { (pollFailures, consecutiveFailures) }
    }

    func start() {
        queue.sync {
            guard timer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), leeway: .milliseconds(50))
            timer.setEventHandler { [weak self] in self?.pollAndSchedule() }
            self.timer = timer
            timer.resume()
        }
    }

    func pollOnce() {
        queue.sync {
            guard let current = activeGeneration() else { return }
            poll(generation: current, waitForPower: true)
        }
    }

    func stop() {
        setPaused(true)
        queue.sync {
            timer?.cancel()
            timer = nil
        }
    }

    func setPaused(_ value: Bool) {
        let current = lock.withLock {
            paused = true
            generation += 1
            published = .init()
            return generation
        }
        queue.sync {
            closeMapping()
            helper = nil
            retryHelperAt = 0
            retryRusdAt = 0
            rusdRetryDelay = 2
            let resumed = lock.withLock {
                guard generation == current, !value else { return false }
                paused = false
                return true
            }
            if resumed { timer?.schedule(deadline: .now(), leeway: .milliseconds(50)) }
        }
    }

    func readGpuProcesses() -> [GpuProcessUsage] {
        var snapshot = tb_nvrm_gpu_proc_snapshot_t()
        // A close may be inside IOKit. Keep the daemon responsive during teardown.
        guard rusdReadLock.try() else { return [] }
        let available = client.map { tb_nvrm_rusd_read_proc_util($0, &snapshot) } ?? false
        rusdReadLock.unlock()
        guard available else { return [] }

        return withUnsafeBytes(of: &snapshot.entries) { bytes in
            bytes.bindMemory(to: tb_nvrm_gpu_proc_entry_t.self).prefix(Int(snapshot.count)).map {
                GpuProcessUsage(pid: Int32(bitPattern: $0.pid), gpuUtilPct: Int($0.gpuUtilPct),
                                memUtilPct: Int($0.memUtilPct), encUtilPct: Int($0.encUtilPct),
                                decUtilPct: Int($0.decUtilPct))
            }
        }
    }

    func read(staleAfter: TimeInterval) -> Reading {
        let publication = lock.withLock { published }
        let now = monotonicNow()
        var reading = Reading()
        let primaryTimes = [
            publication.rusd?.observedAt(.temp), publication.rusd?.observedAt(.pState),
            publication.rusd?.observedAt(.power), publication.helper?.timestamp,
        ]
        reading.age = primaryTimes.compactMap { $0 }.max().map { now - $0 }
        if let helper = publication.helper, now - helper.timestamp <= staleAfter {
            reading.tempC = helper.temp
            reading.sampleAt = helper.temp == nil ? nil : helper.timestamp
            reading.pState = helper.pState
            reading.source = "gpu-readonly"
        }
        if let ancillary = publication.ancillary, now - ancillary.timestamp <= staleAfter {
            reading.tgpActive = ancillary.tgpActive
            reading.nvaccelUsedBytes = ancillary.nvaccelUsedBytes
        }
        guard let rusd = publication.rusd else { return reading }
        let raw = rusd.sample
        func fresh(_ block: Block, timeout: TimeInterval = .infinity) -> TimeInterval? {
            rusd.freshAt(block, now: now, timeout: min(timeout, staleAfter))
        }
        if let time = fresh(.temp) {
            reading.tempC = raw.gpuTempC
            reading.sampleAt = time
            reading.source = "rusd"
        }
        if let time = fresh(.memoryTemp) {
            reading.memoryC = raw.memoryTempC
            reading.memorySampleAt = time
        }
        if let time = fresh(.power, timeout: Self.powerTimeout) {
            reading.powerW = raw.instPowerW
            reading.powerSampleAt = time
            reading.source = "rusd"
        }
        if fresh(.averagePower, timeout: Self.powerTimeout) != nil { reading.powerAvgW = raw.avgPowerW }
        if fresh(.powerLimit) != nil { reading.powerLimitW = raw.powerLimitW }
        if fresh(.pState) != nil, (0...15).contains(raw.pstate) {
            reading.pState = "P\(raw.pstate)"
            reading.source = "rusd"
        }
        if fresh(.utilization) != nil {
            reading.utilPct = Int(raw.gpuUtilPct)
            reading.memoryUtilPct = Int(raw.memoryUtilPct)
            reading.encodeUtilPct = Int(raw.nvencUtilPct)
            reading.decodeUtilPct = Int(raw.nvdecUtilPct)
        }
        if fresh(.clocks) != nil {
            reading.graphicsClockMHz = Int(raw.graphicsClockMHz)
            reading.graphicsTargetClockMHz = Int(raw.graphicsTargetClockMHz)
            reading.memoryClockMHz = Int(raw.memoryClockMHz)
            reading.videoClockMHz = Int(raw.videoClockMHz)
        }
        if fresh(.throttle) != nil { reading.throttleReasons = raw.throttleReasons }
        if fresh(.vram) != nil {
            reading.vramTotalBytes = raw.vramTotalBytes
            reading.vramFreeBytes = raw.vramFreeBytes
        }
        return reading
    }

    private func activeGeneration() -> Int? {
        lock.withLock { paused ? nil : generation }
    }

    private func pollAndSchedule() {
        guard let current = activeGeneration() else { return }
        let startedAt = monotonicNow()
        poll(generation: current)
        guard activeGeneration() == current else { return }
        let due = client != nil ? startedAt + 1 : min(retryRusdAt, retryHelperAt)
        timer?.schedule(deadline: .now() + max(0.1, due - monotonicNow()), leeway: .milliseconds(50))
    }

    private func closeMapping() {
        rusdReadLock.withLock {
            tb_nvrm_rusd_close(client)
            client = nil
        }
        frame = nil
    }

    private func retryMapping() {
        closeMapping()
        retryRusdAt = monotonicNow() + rusdRetryDelay
        rusdRetryDelay = min(30, rusdRetryDelay * 2)
    }

    private func pollRusd(generation current: Int, waitForPower: Bool) {
        if client == nil, monotonicNow() >= retryRusdAt {
            let opened = tb_nvrm_rusd_open(0, nil)
            rusdReadLock.withLock { client = opened }
            if client == nil {
                retryMapping()
            } else {
                openedAt = monotonicNow()
                frame = .init()
            }
        }
        guard let client else { return }
        let deadline = monotonicNow() + (waitForPower ? 1.2 : 0)
        repeat {
            guard activeGeneration() == current else { return }
            var sample = tb_nvrm_rusd_sample_t()
            let readOK = rusdReadLock.withLock { tb_nvrm_rusd_read(client, &sample) }
            let now = monotonicNow()
            if readOK {
                let previousPowerAt = frame?.observedAt(.power)
                frame?.update(sample, now: now)
                if let powerAt = frame?.freshAt(.power, now: now, timeout: Self.powerTimeout) {
                    if let previousPowerAt, powerAt > previousPowerAt { rusdRetryDelay = 2 }
                    return
                }
            }
            if waitForPower && now < deadline {
                Thread.sleep(forTimeInterval: min(0.15, deadline - now))
            } else {
                // A newly opened mapping may contain no data until the first producer tick.
                let lastPowerAt = frame?.observedAt(.power) ?? openedAt
                if waitForPower || (!readOK && frame?.observedAt(.power) != nil)
                    || now - lastPowerAt >= Self.mappingGrace {
                    retryMapping()
                }
                return
            }
        } while true
    }

    private func poll(generation current: Int, waitForPower: Bool = false) {
        pollRusd(generation: current, waitForPower: waitForPower)
        guard activeGeneration() == current else { return }
        let now = monotonicNow()
        let rusdHealthy = frame?.freshAt(.power, now: now, timeout: Self.powerTimeout) != nil
        var helperSucceeded: Bool?
        if rusdHealthy {
            helper = nil
            retryHelperAt = 0
        } else if now >= retryHelperAt, client == nil || frame?.observedAt(.power) != nil {
            let result = try? runInstalledHelper("gpu-readonly", cancelled: { self.activeGeneration() != current })
            guard activeGeneration() == current else { return }
            let text = result?.status == 0 ? result?.text ?? "" : ""
            let pState = text.firstMatch(of: #/GPU performance state:\s*(P[0-9]+)/#).map { String($0.1) }
            let temp = text.firstMatch(of: #/GPU thermal sensor 0 raw reading:\s*(-?[0-9]+)/#).flatMap { Double($0.1) }
            let succeeded = pState != nil || temp != nil
            helperSucceeded = succeeded
            let finishedAt = monotonicNow()
            if succeeded { helper = (temp, pState, finishedAt) }
            let failures = lock.withLock { consecutiveFailures }
            retryHelperAt = finishedAt + (succeeded || failures == 0 ? 2 : failures == 1 ? 5 : 10)
        }
        var tgp = tb_nvrm_tgp_status_t()
        tb_nvrm_read_tgp_status(&tgp)
        var usedBytes: UInt64 = 0
        let fallbackUsed = frame?.freshAt(.vram, now: now, timeout: 0) == nil
            && tb_nvrm_read_nvaccel_vram_used(&usedBytes)
        let next = Publication(rusd: frame, helper: helper,
                               ancillary: (tgp.present ? tgp.state != 0 : nil,
                                           fallbackUsed ? usedBytes : nil, monotonicNow()))
        lock.withLock {
            guard !paused, generation == current else { return }
            published = next
            if rusdHealthy || helperSucceeded == true {
                consecutiveFailures = 0
            } else if helperSucceeded == false {
                pollFailures += 1
                consecutiveFailures += 1
            }
        }
    }
}
