import Darwin
import Foundation
import ThinkBookShared

@MainActor
final class AutoCoRunner {
    private static let path = DaemonConfig.directory + "/co-probe-state.json"
    private let smu: SmuController
    private let bootID: String?
    private let persistState: (AutoCoProbeState) throws -> Void
    private let runBenchmark: @Sendable (CoBenchmark, BenchmarkCancellation) -> Double?
    private var machine: AutoCoStateMachine
    private var worker: BenchmarkCancellation?
    private var stable: CpuTuningConfig?
    private var sweepConfigs: [String: CpuTuningConfig] = [:]
    private var fmaxTouched = false
    private var skipBoostRestoreOnFinish = false
    private var probeGeneration = 0
    private var pendingFinish: AutoCoStateMachine?
    private var nextRestoreAttempt: TimeInterval = 0
    private var restoreAttempts = 0
    private var restoreInFlight = false
    private(set) var recoveryWarning: String?
    private var singleScore: Double?
    private var singlePeakTemp: Double?
    private var singlePower = Average()
    private var telemetryMode: TelemetryCollectionMode = .none
    private var telemetryStart: TimeInterval = 0
    private var telemetryWarmupSec: TimeInterval = 0
    private var temperatures = Average()
    private var fanSpeeds = Average()
    private var packageWatts = Average()

    private enum TelemetryCollectionMode {
        case none, allCore, fmaxSingleCore, fmaxAllCore
    }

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

    convenience init(smu: SmuController) {
        let recovered = AtomicJSONFile.loadWithRecovery(AutoCoProbeState.self, from: Self.path, defaultValue: .init())
        self.init(smu: smu, bootID: currentBootSessionID(), recovered: recovered, persistState: {
            try prepareConfigDirectory()
            try AtomicJSONFile.save($0, to: Self.path)
        }, runBenchmark: { $0.run($1) })
    }

    init(smu: SmuController, bootID: String?, recovered: (value: AutoCoProbeState, warning: String?),
         persistState: @escaping (AutoCoProbeState) throws -> Void,
         runBenchmark: @escaping @Sendable (CoBenchmark, BenchmarkCancellation) -> Double?) {
        self.smu = smu
        self.bootID = bootID
        self.persistState = persistState
        self.runBenchmark = runBenchmark
        var state = recovered.value
        if recovered.warning != nil { state.holdCOAtZero = true }
        recoveryWarning = recovered.warning
        machine = .init(state: state)
        if recovered.warning != nil { commitRecovery(machine) }
    }

    func reconcileAtStartup(stable: CpuTuningConfig?) {
        guard isBusy else { return }
        if machine.state.ccd != nil { smu.requireVerifiedAllCore() }
        var next = machine
        if let bootID, next.recoverAfterReboot(bootID: bootID) {
            commitRecovery(next)
        } else {
            self.stable = stable
            next.abort(reason: "The daemon restarted during the probe.")
            self.stable?.useAllCoreCO(0)
            var safe = next.state
            safe.holdCOAtZero = true
            next = .init(state: safe)
            beginFinish(next)
            finishIfPossible(now: monotonicNow())
        }
    }

    func start(
        _ mode: AutoCoProbeMode, tuning: CpuTuningConfig, profiles: [ScenarioProfile] = [],
        includeFmax: Bool = false, includeCombinedVerify: Bool = false, forcePerCcd: Bool = false
    ) async throws {
        guard !isBusy else { throw IPCError.unavailable("An Auto-CO probe is already running") }
        guard !tuning.biosCoTakeover else { throw IPCError.unavailable("BIOS controls Curve Optimizer") }
        guard let bootID else { throw IPCError.unavailable("Unable to identify the current boot") }
        try smu.requireReady()

        let targets: [AutoFmaxProfileTarget] = includeFmax ? profiles.compactMap { profile in
            guard let t = profile.cpuTuning else { return nil }
            return .init(profileID: profile.id, profileName: profile.name, stapmW: t.stapmW)
        } : []
        let usePerCcd = tuning.ccdOffsets != nil || forcePerCcd

        var next = machine
        guard next.start(mode, bootID: bootID, perCcd: usePerCcd, fmaxTargets: targets,
                         includeCombinedVerify: includeCombinedVerify) else { return }
        try commit(next)
        probeGeneration += 1
        let generation = probeGeneration
        stable = tuning
        sweepConfigs = Dictionary(uniqueKeysWithValues: profiles.compactMap { p in p.cpuTuning.map { (p.id, $0) } })
        fmaxTouched = false
        skipBoostRestoreOnFinish = false

        var baseline = tuning
        baseline.useAllCoreCO(0)
        baseline.ccdOffsets = state.ccd?.offsets(for: 0)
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
        } else {
            switch telemetryMode {
            case .none:
                break
            case .allCore:
                if now - telemetryStart >= telemetryWarmupSec {
                    temperatures.add(telemetry.ecCpuC)
                    fanSpeeds.add(telemetry.fan1RPM.map(Double.init))
                    fanSpeeds.add(telemetry.fan2RPM.map(Double.init))
                    packageWatts.add(telemetry.cpuPackagePowerW)
                }
            case .fmaxSingleCore:
                if let cpu = telemetry.ecCpuC {
                    singlePeakTemp = max(singlePeakTemp ?? cpu, cpu)
                }
                singlePower.add(telemetry.cpuPackagePowerW)
            case .fmaxAllCore:
                if now - telemetryStart >= telemetryWarmupSec {
                    temperatures.add(telemetry.ecCpuC)
                    fanSpeeds.add(telemetry.fan1RPM.map(Double.init))
                    fanSpeeds.add(telemetry.fan2RPM.map(Double.init))
                    packageWatts.add(telemetry.cpuPackagePowerW)
                }
            }
        }
    }

    func cancel(reason: String = "Cancelled by the user.", immediateRestore: Bool = false, restoreBoost: Bool = true) {
        guard isBusy else { return }
        worker?.cancel()
        worker = nil
        telemetryMode = .none
        if !restoreBoost { skipBoostRestoreOnFinish = true }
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
        try persistState(next.state)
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
        let restoreBoost = fmaxTouched && !skipBoostRestoreOnFinish
        let targetBoost = stable?.boostLimitMHz
        let completeRestore: (Result<Void, Error>) -> Void = { [weak self] result in
            guard let self, let next = pendingFinish else { return }
            restoreInFlight = false
            nextRestoreAttempt = monotonicNow() + 2
            do {
                try result.get()
                try commit(next)
            } catch {
                guard restoreAttempts >= 5 else { return }
                var aborted = machine.state
                aborted.status = .aborted
                aborted.phase = nil
                aborted.candidateCO = nil
                aborted.activeProfileID = nil
                aborted.activeFmaxMHz = nil
                aborted.recommendedCO = nil
                aborted.recommendedCcdOffsets = nil
                aborted.profileRecommendations = []
                aborted.holdCOAtZero = true
                aborted.reason = "无法恢复 Auto-CO 原设置，已中止探测，后续 CPU 调校将使用 CO 0。"
                commitRecovery(.init(state: aborted))
                smu.refreshAfterWake()
            }
            pendingFinish = nil
            self.stable = nil
            self.sweepConfigs = [:]
            self.fmaxTouched = false
            self.skipBoostRestoreOnFinish = false
        }

        let afterCurveRestore: (Result<Void, Error>) -> Void = { [weak self] curveResult in
            guard let self else { return }
            switch curveResult {
            case .failure(let error):
                completeRestore(.failure(error))
            case .success:
                guard restoreBoost else {
                    completeRestore(.success(()))
                    return
                }
                smu.setBoostLimit(targetBoost, completion: completeRestore)
            }
        }

        if let stable {
            smu.applyProfile(stable, completion: afterCurveRestore)
        } else {
            smu.resetCO(completion: afterCurveRestore)
        }
    }

    private func launchPulse(_ mode: AutoCoProbeMode) {
        telemetryMode = .none
        launch(.pulse(mode)) { [weak self] score in
            guard let self else { return }
            singleScore = score
            if state.phase != .baseline {
                var next = machine
                next.passSingleCore()
                try commit(next)
            }
            launchThroughput(mode)
        }
    }

    private func launchThroughput(_ mode: AutoCoProbeMode, isRetest: Bool = false) {
        temperatures = .init()
        fanSpeeds = .init()
        packageWatts = .init()
        telemetryStart = monotonicNow()
        telemetryWarmupSec = mode.allCoreSeconds * 0.35
        telemetryMode = .allCore
        launch(.allCore(mode)) { [weak self] score in try self?.finishBenchmark(score, isRetest: isRetest) }
    }

    private func finishBenchmark(_ score: Double, isRetest: Bool) throws {
        guard let mode = state.mode, let stable else { return }
        telemetryMode = .none
        let result = AutoCoStepResult(
            co: state.candidateCO ?? 0, singleCoreScore: singleScore, allCoreScore: score,
            meanCpuTempC: temperatures.value, meanFanRPM: fanSpeeds.value, meanPackagePowerW: packageWatts.value
        )
        var next = machine
        if state.phase == .baseline {
            next.passBaseline(result)
        } else {
            if !isRetest, machine.hasThroughputRegression(result) {
                launchThroughput(mode, isRetest: true)
                return
            }
            next.passCandidate(result)
        }
        try advanceAfterStateMutation(next, mode: mode, stable: stable)
    }

    private func advanceAfterStateMutation(_ next: AutoCoStateMachine, mode: AutoCoProbeMode, stable: CpuTuningConfig) throws {
        guard next.state.status == .running else {
            beginFinish(next)
            finishIfPossible(now: monotonicNow())
            return
        }
        // Persist the new stage or candidate before the worker can change the SMU.
        try commit(next)
        switch state.phase {
        case .baseline, .singleCorePulse, .allCoreThroughput:
            let candidate = state.candidateCO
            let ccd = state.ccd
            smu.applyProbeOffset(candidate ?? 0, ccd: ccd, stable: stable) { [weak self] result in
                guard let self, isBusy, pendingFinish == nil, state.candidateCO == candidate, state.ccd == ccd else { return }
                switch result {
                case .success: launchPulse(mode)
                case .failure(let error): cancel(reason: error.localizedDescription)
                }
            }
        case .combinedVerify:
            launchCombinedVerify(mode, stable: stable)
        case .fmaxSweep:
            launchCurrentFmaxPoint(mode, stable: stable)
        case nil:
            beginFinish(next)
            finishIfPossible(now: monotonicNow())
        }
    }

    private func launchCombinedVerify(_ mode: AutoCoProbeMode, stable: CpuTuningConfig) {
        var tuning = stable
        if let offsets = state.recommendedCcdOffsets {
            tuning.ccdOffsets = offsets
        } else if let co = state.recommendedCO {
            tuning.useAllCoreCO(co)
        }
        smu.applyProbeTuning(tuning) { [weak self] result in
            guard let self, isBusy, pendingFinish == nil, state.phase == .combinedVerify else { return }
            switch result {
            case .failure(let error):
                cancel(reason: error.localizedDescription)
            case .success:
                temperatures = .init()
                fanSpeeds = .init()
                packageWatts = .init()
                telemetryStart = monotonicNow()
                telemetryWarmupSec = 0
                telemetryMode = .allCore
                launch(.combinedVerify(mode)) { [weak self] score in
                    guard let self, let currentMode = state.mode, let currentStable = self.stable else { return }
                    telemetryMode = .none
                    let stepResult = AutoCoStepResult(
                        co: state.recommendedCcdOffsets?.ccd0 ?? state.recommendedCO ?? 0,
                        singleCoreScore: nil, allCoreScore: score,
                        meanCpuTempC: temperatures.value, meanFanRPM: fanSpeeds.value, meanPackagePowerW: packageWatts.value
                    )
                    let baselineRef = [state.completedCcd0?.baseline?.allCoreScore, state.baseline?.allCoreScore]
                        .compactMap { $0 }.filter { $0.isFinite && $0 > 0 }.max()
                    let passed = baselineRef.map { score >= $0 * 0.94 } ?? true
                    var next = machine
                    next.passCombinedVerify(stepResult, passed: passed)
                    try advanceAfterStateMutation(next, mode: currentMode, stable: currentStable)
                }
            }
        }
    }

    private func launchCurrentFmaxPoint(_ mode: AutoCoProbeMode, stable: CpuTuningConfig) {
        guard let profileID = state.activeProfileID, let mhz = state.activeFmaxMHz else { return }
        var targetTuning = sweepConfigs[profileID] ?? stable
        targetTuning.biosCoTakeover = false
        if let offsets = state.recommendedCcdOffsets {
            targetTuning.ccdOffsets = offsets
        } else if let co = state.recommendedCO {
            targetTuning.useAllCoreCO(co)
        }

        let requestedBoost: Int? = mhz >= 5450 ? nil : mhz
        smu.applyProbeTuning(targetTuning) { [weak self] curveResult in
            guard let self, isBusy, pendingFinish == nil, state.phase == .fmaxSweep,
                  state.activeProfileID == profileID, state.activeFmaxMHz == mhz else { return }
            switch curveResult {
            case .failure(let error):
                cancel(reason: error.localizedDescription)
            case .success:
                fmaxTouched = true
                smu.setBoostLimit(requestedBoost) { [weak self] boostResult in
                    guard let self, isBusy, pendingFinish == nil, state.phase == .fmaxSweep,
                          state.activeProfileID == profileID, state.activeFmaxMHz == mhz else { return }
                    switch boostResult {
                    case .failure:
                        // Firmware rejected or failed to confirm this specific MHz; skip it gracefully.
                        var next = machine
                        next.skipCurrentFmaxPoint()
                        do { try advanceAfterStateMutation(next, mode: mode, stable: stable) }
                        catch { cancel(reason: error.localizedDescription) }
                    case .success:
                        singleScore = nil
                        singlePeakTemp = nil
                        singlePower = .init()
                        telemetryMode = .fmaxSingleCore
                        launch(.fmaxSingleCore(mode)) { [weak self] scScore in
                            guard let self, isBusy, pendingFinish == nil else { return }
                            singleScore = scScore
                            temperatures = .init()
                            fanSpeeds = .init()
                            packageWatts = .init()
                            telemetryStart = monotonicNow()
                            telemetryWarmupSec = mode.fmaxAllCoreSeconds * 0.40
                            telemetryMode = .fmaxAllCore
                            launch(.fmaxAllCore(mode)) { [weak self] acScore in
                                guard let self, let currentMode = state.mode, let currentStable = self.stable else { return }
                                telemetryMode = .none
                                let point = AutoFmaxPointResult(
                                    mhz: mhz,
                                    singleCoreScore: singleScore,
                                    singleCorePeakTempC: singlePeakTemp,
                                    singleCorePowerW: singlePower.value,
                                    allCoreScore: acScore,
                                    allCoreMeanTempC: temperatures.value,
                                    allCorePowerW: packageWatts.value,
                                    allCoreFanRPM: fanSpeeds.value
                                )
                                var next = machine
                                next.recordFmaxPoint(point)
                                try advanceAfterStateMutation(next, mode: currentMode, stable: currentStable)
                            }
                        }
                    }
                }
            }
        }
    }

    private func launch(_ benchmark: CoBenchmark, completion: @escaping (Double) throws -> Void) {
        let cancellation = BenchmarkCancellation()
        worker = cancellation
        DispatchQueue.global(qos: .userInitiated).async { [weak self, runBenchmark] in
            let score = runBenchmark(benchmark, cancellation)
            DispatchQueue.main.async { [weak self] in
                guard let self, worker === cancellation, !cancellation.cancelled else { return }
                worker = nil
                do {
                    guard let score else { throw IPCError.unavailable("Benchmark checksum failed") }
                    guard score.isFinite, score > 0 else { throw IPCError.unavailable("Benchmark produced no valid score") }
                    try completion(score)
                } catch {
                    cancel(reason: error.localizedDescription)
                }
            }
        }
    }
}

func currentBootSessionID() -> String? {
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

final class BenchmarkCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    var cancelled: Bool { lock.withLock { stopped } }
    func cancel() { lock.withLock { stopped = true } }
}

enum CoBenchmark: Sendable {
    case pulse(AutoCoProbeMode)
    case allCore(AutoCoProbeMode)
    case combinedVerify(AutoCoProbeMode)
    case fmaxSingleCore(AutoCoProbeMode)
    case fmaxAllCore(AutoCoProbeMode)

    private static let seeds: [UInt64] = [0x123456789ABCDEF, 0xDEADBEEF, 0xBADC0FFEE, 0xFEEDFACE]
    private static let intChecksums: [UInt64] = [0x64fdfc01516bae46, 0xb3adc3170eb5ce57, 0xce4c59f7377a2a62, 0xb5a83ef46937ab26]

    func run(_ token: BenchmarkCancellation) -> Double? {
        let lanes = max(1, ProcessInfo.processInfo.activeProcessorCount)
        switch self {
        case .pulse(let mode):
            let deadline = monotonicNow() + mode.singleCoreSeconds
            let workLens = [0.045, 0.180, 0.420]
            let idleLens = [0.055, 0.120, 0.280]
            var batches = 0
            var workTime = 0.0
            var pulse = 0
            let fpRef = Self.seeds.map(Self.fpKernel)
            let cacheRef = Self.seeds.map { Self.cacheKernel($0) }
            while monotonicNow() < deadline && !token.cancelled {
                let start = monotonicNow()
                let pattern = (pulse / lanes) % 3
                let end = min(deadline, start + workLens[pattern])
                let kind = pulse % 3
                let tag = Int32(1 + pulse % lanes)
                let count = runOnNewThread(tag: tag) {
                    switch kind {
                    case 0: return Self.crunchInt(until: end, token: token)
                    case 1: return Self.crunchFP(until: end, golden: fpRef, token: token)
                    default: return Self.crunchCache(until: end, golden: cacheRef, token: token)
                    }
                }
                guard let count else { return nil }
                batches += count
                workTime += monotonicNow() - start
                pulse += 1
                let idle = min(idleLens[pattern], deadline - monotonicNow())
                if idle > 0.005 { Thread.sleep(forTimeInterval: idle) }
            }
            return workTime > 0 ? Double(batches) / workTime : nil

        case .allCore(let mode):
            return Self.runAllCoreMixed(duration: mode.allCoreSeconds, warmupFraction: 0.35, lanes: lanes, token: token)

        case .combinedVerify(let mode):
            // Step-load transitions (1/4/16/32/0 threads) + sustained all-core tail
            let fpRef = Self.seeds.map(Self.fpKernel)
            let stepEnd = monotonicNow() + mode.stepLoadSeconds
            let counts = [1, 4, 16, lanes, 1, 0, min(8, lanes), lanes, 2, 0]
            var step = 0
            while monotonicNow() < stepEnd && !token.cancelled {
                let slice = min(0.65, stepEnd - monotonicNow())
                if slice < 0.05 { break }
                let n = counts[step % counts.count]
                if n == 0 {
                    Thread.sleep(forTimeInterval: slice)
                } else {
                    guard Self.runThreadsMixed(count: min(n, lanes), duration: slice, fpRef: fpRef, token: token) != nil else {
                        return nil
                    }
                }
                step += 1
            }
            return Self.runAllCoreMixed(duration: min(20, mode.allCoreSeconds), warmupFraction: 0.30, lanes: lanes, token: token)

        case .fmaxSingleCore(let mode):
            let fpRef = Self.seeds.map(Self.fpKernel)
            let started = monotonicNow()
            let deadline = started + mode.fmaxSingleCoreSeconds
            guard let count = Self.crunchMixed(until: deadline, fpRef: fpRef, token: token) else { return nil }
            let dur = monotonicNow() - started
            return dur > 0.2 ? Double(count) / dur : nil

        case .fmaxAllCore(let mode):
            return Self.runAllCoreMixed(duration: mode.fmaxAllCoreSeconds, warmupFraction: 0.40, lanes: lanes, token: token)
        }
    }

    private static func runAllCoreMixed(duration: TimeInterval, warmupFraction: Double, lanes: Int,
                                        token: BenchmarkCancellation) -> Double? {
        let fpRef = seeds.map(fpKernel)
        let started = monotonicNow()
        let splitAt = started + duration * warmupFraction
        let deadline = started + duration
        let lock = NSLock()
        var steadyBatches = 0
        var totalBatches = 0
        var failed = false
        DispatchQueue.concurrentPerform(iterations: lanes) { _ in
            let res = crunchMixedSplit(until: deadline, splitAt: splitAt, fpRef: fpRef, token: token)
            lock.withLock {
                if let res {
                    totalBatches += res.0 + res.1
                    steadyBatches += res.1
                } else {
                    failed = true
                }
            }
        }
        guard !failed else { return nil }
        let now = monotonicNow()
        let steadyDur = now - splitAt
        if steadyBatches > 0 && steadyDur > 0.5 {
            return Double(steadyBatches) / steadyDur
        }
        let totalDur = now - started
        return totalDur > 0.1 ? Double(totalBatches) / totalDur : nil
    }

    private static func runThreadsMixed(count: Int, duration: TimeInterval, fpRef: [UInt64],
                                        token: BenchmarkCancellation) -> Int? {
        let deadline = monotonicNow() + duration
        let lock = NSLock()
        var total = 0
        var failed = false
        DispatchQueue.concurrentPerform(iterations: count) { _ in
            let res = crunchMixed(until: deadline, fpRef: fpRef, token: token)
            lock.withLock {
                if let res { total += res }
                else { failed = true }
            }
        }
        return failed ? nil : total
    }

    private func runOnNewThread(tag: Int32, body: @escaping @Sendable () -> Int?) -> Int? {
        let done = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var batches: Int?
        Thread.detachNewThread {
            Self.setAffinityHint(tag)
            let result = body()
            lock.withLock { batches = result }
            done.signal()
        }
        done.wait()
        return lock.withLock { batches }
    }

    private static func setAffinityHint(_ tag: Int32) {
        let thread = mach_thread_self()
        defer { mach_port_deallocate(mach_task_self_, thread) }
        var policy = thread_affinity_policy_data_t(affinity_tag: tag)
        withUnsafeMutablePointer(to: &policy) {
            $0.withMemoryRebound(to: integer_t.self, capacity: 1) {
                _ = thread_policy_set(thread, thread_policy_flavor_t(THREAD_AFFINITY_POLICY), $0, 1)
            }
        }
    }

    private static func crunchInt(until deadline: TimeInterval, token: BenchmarkCancellation) -> Int? {
        var batches = 0
        while monotonicNow() < deadline && !token.cancelled {
            let idx = batches & 3
            guard intKernel(seeds[idx]) == intChecksums[idx] else { return nil }
            batches += 1
        }
        return batches
    }

    private static func crunchFP(until deadline: TimeInterval, golden: [UInt64], token: BenchmarkCancellation) -> Int? {
        var batches = 0
        while monotonicNow() < deadline && !token.cancelled {
            let idx = batches & 3
            guard fpKernel(seeds[idx]) == golden[idx] else { return nil }
            batches += 1
        }
        return batches
    }

    private static func crunchCache(until deadline: TimeInterval, golden: [UInt64], token: BenchmarkCancellation) -> Int? {
        var buf = [UInt64](repeating: 0, count: 32768)
        var batches = 0
        while monotonicNow() < deadline && !token.cancelled {
            let idx = batches & 3
            guard cacheKernel(seeds[idx], buffer: &buf) == golden[idx] else { return nil }
            batches += 1
        }
        return batches
    }

    private static func crunchMixed(until deadline: TimeInterval, fpRef: [UInt64], token: BenchmarkCancellation) -> Int? {
        var batches = 0
        while monotonicNow() < deadline && !token.cancelled {
            let idx = batches & 3
            guard intKernel(seeds[idx]) == intChecksums[idx], fpKernel(seeds[idx]) == fpRef[idx] else { return nil }
            batches += 1
        }
        return batches
    }

    private static func crunchMixedSplit(until deadline: TimeInterval, splitAt: TimeInterval, fpRef: [UInt64],
                                         token: BenchmarkCancellation) -> (Int, Int)? {
        var b1 = 0, b2 = 0, total = 0
        while !token.cancelled {
            let now = monotonicNow()
            if now >= deadline { break }
            let idx = total & 3
            guard intKernel(seeds[idx]) == intChecksums[idx], fpKernel(seeds[idx]) == fpRef[idx] else { return nil }
            total += 1
            if now >= splitAt { b2 += 1 } else { b1 += 1 }
        }
        return (b1, b2)
    }

    @inline(never)
    private static func intKernel(_ seed: UInt64) -> UInt64 {
        var value = seed
        for _ in 0..<8192 {
            value ^= value >> 29
            value = value &* 0x9E3779B185EBCA87 &+ 0xD1B54A32D192ED03
            value ^= value << 17
        }
        return value
    }

    @inline(never)
    private static func fpKernel(_ seed: UInt64) -> UInt64 {
        var a = 1.0 + Double(seed & 0xFFFF) * 1e-5
        let b = 0.999983
        let c = 0.000017
        let d = 1.000013
        for _ in 0..<4096 {
            a = a * b + c
            let e = a * d - c
            a = e > 2.0 ? (e - 1.0) : (e + 0.000007)
        }
        return a.bitPattern
    }

    @inline(never)
    private static func cacheKernel(_ seed: UInt64) -> UInt64 {
        var buf = [UInt64](repeating: 0, count: 32768)
        return cacheKernel(seed, buffer: &buf)
    }

    @inline(never)
    private static func cacheKernel(_ seed: UInt64, buffer buf: inout [UInt64]) -> UInt64 {
        var x = seed ^ 0xA5A5_5A5A_F0F0_0F0F
        var i = 0
        while i < buf.count {
            x = x &* 6364136223846793005 &+ 1442695040888963407
            buf[i] = x
            i += 8
        }
        var acc: UInt64 = 0
        var idx = 0
        for step in 0..<4096 {
            idx = (idx + 73) & (buf.count - 8)
            var v = buf[idx]
            v ^= v >> 13
            v = v &* 0xBF58476D1CE4E5B9
            buf[idx] = v
            acc ^= v &+ UInt64(step)
        }
        return acc
    }
}
