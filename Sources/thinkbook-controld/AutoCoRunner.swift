import Darwin
import Foundation
import ThinkBookShared

@MainActor
final class AutoCoRunner {
    private static let path = DaemonConfig.directory + "/co-probe-state.json"
    private let smu: SmuController
    private let bootID: String?
    private var machine: AutoCoStateMachine
    private var worker: BenchmarkCancellation?
    private var stable: CpuTuningConfig?
    private var probeGeneration = 0
    private var pendingFinish: AutoCoStateMachine?
    private var nextRestoreAttempt: TimeInterval = 0
    private var restoreAttempts = 0
    private var restoreInFlight = false
    private(set) var recoveryWarning: String?
    private var singleScore: Double?
    private var collectingAllCore = false
    private var temperatures = Average()
    private var fanSpeeds = Average()
    private var packageWatts = Average()

    private struct Average {
        var sum: Double = 0
        var count = 0
        var value: Double? { count > 0 ? sum / Double(count) : nil }

        mutating func add(_ value: Double?) {
            guard let value else { return }
            sum += value
            count += 1
        }
    }

    var state: AutoCoProbeState { machine.state }
    var isBusy: Bool { state.status == .running }

    init(smu: SmuController) {
        self.smu = smu
        bootID = Self.readBootID()
        let recovered = AtomicJSONFile.loadWithRecovery(AutoCoProbeState.self, from: Self.path, defaultValue: .init())
        var state = recovered.value
        if recovered.warning != nil { state.holdCOAtZero = true }
        recoveryWarning = recovered.warning
        machine = .init(state: state)
        if recovered.warning != nil { commitRecovery(machine) }
    }

    func reconcileAtStartup(stable: CpuTuningConfig?) {
        guard isBusy else { return }
        var next = machine
        if let bootID, next.recoverAfterReboot(bootID: bootID) {
            commitRecovery(next)
        } else {
            self.stable = stable
            next.abort(reason: "The daemon restarted during the probe.")
            if bootID == nil {
                self.stable?.coAll = 0
                var safe = next.state
                safe.holdCOAtZero = true
                next = .init(state: safe)
            }
            beginFinish(next)
            finishIfPossible(now: monotonicNow())
        }
    }

    func start(_ mode: AutoCoProbeMode, tuning: CpuTuningConfig) async throws {
        guard !isBusy else { throw IPCError.unavailable("An Auto-CO probe is already running") }
        guard !tuning.biosCoTakeover else { throw IPCError.unavailable("BIOS controls Curve Optimizer") }
        guard let bootID else { throw IPCError.unavailable("Unable to identify the current boot") }
        try SmuController.ensureReady()

        var next = machine
        guard next.start(mode, bootID: bootID) else { return }
        try commit(next)
        probeGeneration += 1
        let generation = probeGeneration
        stable = tuning
        var baseline = tuning
        baseline.coAll = 0
        do { try await smu.applyProfile(baseline) }
        catch {
            if probeGeneration == generation, pendingFinish == nil {
                cancel(reason: "Unable to apply the baseline: \(error.localizedDescription)")
            }
            throw error
        }
        guard probeGeneration == generation, isBusy, pendingFinish == nil else {
            throw IPCError.unavailable("Auto-CO was interrupted")
        }
        launchPulse(mode)
    }

    func update(telemetry: TelemetrySnapshot, ownsFanLease: Bool, now: TimeInterval) {
        guard isBusy else { return }
        if pendingFinish != nil {
            finishIfPossible(now: now)
        } else if smu.inhibited {
            cancel(reason: "CPU tuning was paused.")
        } else if !ownsFanLease || telemetry.thermalFuseActive
                    || telemetry.driverError != nil || telemetry.ecCpuC == nil || telemetry.ecGpuC == nil
                    || telemetry.adminRevoked || telemetry.fullSpeed || telemetry.faultLatched != nil
                    || (telemetry.ecCpuC ?? 0) >= 96 || (telemetry.effectiveGpuC ?? 0) >= 94 {
            cancel(reason: "Fan control or CPU/GPU thermal telemetry is unavailable or at its safety limit.")
        } else if collectingAllCore {
            temperatures.add(telemetry.ecCpuC)
            fanSpeeds.add(telemetry.fan1RPM.map(Double.init))
            fanSpeeds.add(telemetry.fan2RPM.map(Double.init))
            packageWatts.add(telemetry.cpuPackagePowerW)
        }
    }

    func cancel(reason: String = "Cancelled by the user.", immediateRestore: Bool = false) {
        guard isBusy else { return }
        worker?.cancel()
        worker = nil
        collectingAllCore = false
        var next = machine
        next.abort(reason: reason)
        if pendingFinish == nil { beginFinish(next) }
        else { pendingFinish = next }
        if immediateRestore { nextRestoreAttempt = 0 }
        finishIfPossible(now: monotonicNow())
    }

    func clearRecoveryHold() throws {
        guard state.holdCOAtZero else { return }
        var next = machine
        next.clearRecoveryHold()
        try commit(next)
    }

    func dismiss() throws {
        guard !isBusy else { throw IPCError.unavailable("Cancel the running probe first") }
        var next = machine
        next.dismiss()
        try commit(next)
    }

    private func commit(_ next: AutoCoStateMachine) throws {
        try prepareConfigDirectory()
        try AtomicJSONFile.save(next.state, to: Self.path)
        machine = next
    }

    private func commitRecovery(_ next: AutoCoStateMachine) {
        do { try commit(next) }
        catch {
            machine = next
            let warning = "无法保存 Auto-CO 恢复状态"
            recoveryWarning = recoveryWarning.map { $0 + "，" + warning } ?? warning
        }
    }

    private func beginFinish(_ next: AutoCoStateMachine) {
        pendingFinish = next
        nextRestoreAttempt = 0
        restoreAttempts = 0
    }

    private func finishIfPossible(now: TimeInterval) {
        guard pendingFinish != nil, !restoreInFlight, now >= nextRestoreAttempt else { return }
        restoreInFlight = true
        restoreAttempts += 1
        let completion: (Result<Void, Error>) -> Void = { [weak self] result in
            guard let self, let next = pendingFinish else { return }
            restoreInFlight = false
            nextRestoreAttempt = monotonicNow() + 2
            do {
                try result.get()
                try commit(next)
            } catch {
                // Leave the running journal intact until restored or the retry budget is exhausted.
                guard restoreAttempts >= 5 else { return }
                var aborted = machine.state
                aborted.status = .aborted
                aborted.phase = nil
                aborted.candidateCO = nil
                aborted.recommendedCO = nil
                aborted.holdCOAtZero = true
                aborted.reason = "无法恢复 Auto-CO 原设置，已中止探测，后续 CPU 调校将使用 CO 0。"
                commitRecovery(.init(state: aborted))
                smu.refreshAfterWake()
            }
            pendingFinish = nil
            self.stable = nil
        }
        if let stable {
            smu.applyProfile(stable, completion: completion)
        } else {
            smu.resetCO(completion: completion)
        }
    }

    private func launchPulse(_ mode: AutoCoProbeMode) {
        launch(.pulse(mode)) { [weak self] score in
            guard let self else { return }
            singleScore = score
            if state.phase != .baseline {
                var next = machine
                next.passSingleCore()
                try commit(next)
            }
            temperatures = .init()
            fanSpeeds = .init()
            packageWatts = .init()
            collectingAllCore = true
            launch(.allCore(mode)) { [weak self] score in try self?.finishBenchmark(score) }
        }
    }

    private func finishBenchmark(_ score: Double) throws {
        guard let mode = state.mode, let stable else { return }
        collectingAllCore = false
        let result = AutoCoStepResult(
            co: state.candidateCO ?? 0, singleCoreScore: singleScore, allCoreScore: score,
            meanCpuTempC: temperatures.value, meanFanRPM: fanSpeeds.value, meanPackagePowerW: packageWatts.value
        )
        var next = machine
        if state.phase == .baseline {
            next.passBaseline(result)
        } else {
            next.passCandidate(result)
        }
        if let candidate = next.state.candidateCO {
            // Persist the candidate before sending it to the SMU so a reboot can identify the failed step.
            try commit(next)
            smu.applyProbeOffset(candidate, stable: stable) { [weak self] result in
                guard let self, isBusy, pendingFinish == nil, state.candidateCO == candidate else { return }
                switch result {
                case .success: launchPulse(mode)
                case .failure(let error): cancel(reason: error.localizedDescription)
                }
            }
        } else {
            beginFinish(next)
            finishIfPossible(now: monotonicNow())
        }
    }

    private func launch(_ benchmark: CoBenchmark, completion: @escaping (Double) throws -> Void) {
        let cancellation = BenchmarkCancellation()
        worker = cancellation
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let score = benchmark.run(cancellation)
            DispatchQueue.main.async { [weak self] in
                guard let self, worker === cancellation, !cancellation.cancelled else { return }
                worker = nil
                do {
                    guard let score else { throw IPCError.unavailable("Benchmark checksum failed") }
                    try completion(score)
                } catch {
                    cancel(reason: error.localizedDescription)
                }
            }
        }
    }

    private static func readBootID() -> String? {
        var length = 0
        if sysctlbyname("kern.bootsessionuuid", nil, &length, nil, 0) == 0, (2...128).contains(length) {
            var bytes = [UInt8](repeating: 0, count: length)
            if sysctlbyname("kern.bootsessionuuid", &bytes, &length, nil, 0) == 0, (2...bytes.count).contains(length),
               bytes[length - 1] == 0, bytes[0] != 0 {
                return String(decoding: bytes.prefix(length - 1), as: UTF8.self)
            }
        }
        var boot = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &boot, &size, nil, 0) == 0, boot.tv_sec > 0 else { return nil }
        return "\(boot.tv_sec).\(boot.tv_usec)"
    }
}

private final class BenchmarkCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    var cancelled: Bool { lock.withLock { stopped } }
    func cancel() { lock.withLock { stopped = true } }
}

private enum CoBenchmark: Sendable {
    case pulse(AutoCoProbeMode)
    case allCore(AutoCoProbeMode)

    func run(_ token: BenchmarkCancellation) -> Double? {
        switch self {
        case .pulse(let mode):
            let deadline = monotonicNow() + mode.singleCoreSeconds
            let lanes = mode == .quick ? 1 : ProcessInfo.processInfo.activeProcessorCount
            var batches = 0
            var workTime = 0.0
            var pulse = 0
            while monotonicNow() < deadline && !token.cancelled {
                let start = monotonicNow()
                let end = min(deadline, start + 0.20)
                let count = mode == .deep
                    ? runPulseOnNewThread(tag: Int32(1 + pulse % lanes), until: end, token: token)
                    : crunch(until: end, token: token)
                guard let count else { return nil }
                batches += count
                workTime += monotonicNow() - start
                pulse += 1
                let idle = min(0.30, deadline - monotonicNow())
                if idle > 0 { Thread.sleep(forTimeInterval: idle) }
            }
            return workTime > 0 ? Double(batches) / workTime : nil

        case .allCore(let mode):
            let lock = NSLock()
            var batches = 0
            var failed = false
            let started = monotonicNow()
            let deadline = started + mode.allCoreSeconds
            DispatchQueue.concurrentPerform(iterations: ProcessInfo.processInfo.activeProcessorCount) { _ in
                let result = crunch(until: deadline, token: token)
                lock.withLock {
                    if let result { batches += result }
                    else { failed = true }
                }
            }
            return failed ? nil : Double(batches) / (monotonicNow() - started)
        }
    }

    private func runPulseOnNewThread(tag: Int32, until deadline: TimeInterval, token: BenchmarkCancellation) -> Int? {
        let done = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var batches: Int?
        Thread.detachNewThread {
            // Each pulse gets its own scheduler placement. Mach affinity tags are hints.
            setAffinityHint(tag)
            let result = crunch(until: deadline, token: token)
            lock.withLock { batches = result }
            done.signal()
        }
        done.wait()
        return lock.withLock { batches }
    }

    private func setAffinityHint(_ tag: Int32) {
        let thread = mach_thread_self()
        defer { mach_port_deallocate(mach_task_self_, thread) }
        var policy = thread_affinity_policy_data_t(affinity_tag: tag)
        withUnsafeMutablePointer(to: &policy) {
            $0.withMemoryRebound(to: integer_t.self, capacity: 1) {
                _ = thread_policy_set(thread, thread_policy_flavor_t(THREAD_AFFINITY_POLICY), $0, 1)
            }
        }
    }

    private func crunch(until deadline: TimeInterval, token: BenchmarkCancellation) -> Int? {
        let seeds: [UInt64] = [0x123456789ABCDEF, 0xDEADBEEF, 0xBADC0FFEE, 0xFEEDFACE]
        let checksums: [UInt64] = [0x64fdfc01516bae46, 0xb3adc3170eb5ce57, 0xce4c59f7377a2a62, 0xb5a83ef46937ab26]
        var batches = 0
        while monotonicNow() < deadline && !token.cancelled {
            let index = batches & 3
            guard mix(seeds[index]) == checksums[index] else { return nil }
            batches += 1
        }
        return batches
    }

    @inline(never)
    private func mix(_ seed: UInt64) -> UInt64 {
        var value = seed
        for _ in 0..<8192 {
            value ^= value >> 29
            value = value &* 0x9E3779B185EBCA87 &+ 0xD1B54A32D192ED03
            value ^= value << 17
        }
        return value
    }
}
