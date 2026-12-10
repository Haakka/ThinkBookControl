import Darwin
import Foundation
import ThinkBookShared

@MainActor
final class SmuController {
    nonisolated static let skipPath = "/tmp/skip-cpu-tune"
    nonisolated static let bootGrace: TimeInterval = 15
    private static let refreshInterval: TimeInterval = 30
    private nonisolated static let unsupportedExit: Int32 = 6

    private struct Curve: Equatable {
        var offset: Int
        var biosTakeover = false
        var ccdOffsets: CpuCcdOffsets?

        init(offset: Int, biosTakeover: Bool = false) {
            self.offset = CpuTuningConfig.clampCO(offset)
            self.biosTakeover = biosTakeover
        }

        init(_ tuning: CpuTuningConfig) {
            let tuning = tuning.clamped
            self.init(offset: tuning.coAll, biosTakeover: tuning.biosCoTakeover)
            ccdOffsets = tuning.ccdOffsets
        }
    }

    private struct WriteResult {
        var attempted = false
        var failedAttempt = false
        var verifiedWrite = false
        var exitStatus: Int32?
        var error: Error?
    }

    private struct CurveOutcome {
        var result: WriteResult
        var applied: Curve? = nil
        var fallbackCO: Int? = nil
        var evidence: SmuCapability? = nil
    }

    // Accessed only on smuQueue, including when a rollback was enqueued before the trial write finished.
    private final class CurveTracking: @unchecked Sendable {
        var requiresVerifiedAllCore = false
    }

    nonisolated static var bootGracePending: Bool {
        Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000_000 < bootGrace
    }

    private let smuQueue = DispatchQueue(label: "thinkbook.smu", qos: .utility)
    private let curveTracking = CurveTracking()
    private let prepareWrite: @Sendable () throws -> Void
    private let runHelper: @Sendable ([String]) throws -> HelperOutput
    private let boostLimit: SmuBoostLimit
    private var outstanding = 0
    private var appliedGeneration = 0
    private var trialDeadline: TimeInterval?
    private var startingTrialPrevious: CpuTuningConfig?
    private var trialRollbackPending = false
    private(set) var trial: TrialModeState?
    private var limitsRefreshAt: TimeInterval = 0
    private var curveRefreshAt: TimeInterval = 0
    private var boostRefreshAt: TimeInterval = 0
    private var lastBoostRequest: Int?
    private var appliedCurve: Curve?
    private var probedCapabilities = false
    private(set) var tuningSupport = CpuTuningSupport()
    private(set) var appliedLimits: CpuPowerLimits?
    private(set) var boostStatus: CpuBoostStatus?
    private(set) var applyCount = 0
    private(set) var failureCount = 0
    private(set) var lastDurationMs: Int?
    private(set) var lastFailureAt: TimeInterval?
    private(set) var lastWriteAt: TimeInterval?
    private var consecutiveFailures = 0
    private var circuitOpenUntil: TimeInterval = 0

    var isBusy: Bool { outstanding > 0 }
    var trialOwnsSmu: Bool { trial != nil || startingTrialPrevious != nil || trialRollbackPending }
    var inhibited: Bool { Self.isInhibited }

    var applied: SmuLimits? {
        guard var tuning = appliedLimits?.tuning, let appliedCurve else { return nil }
        tuning.coAll = appliedCurve.offset
        tuning.ccdOffsets = appliedCurve.ccdOffsets
        tuning.biosCoTakeover = appliedCurve.biosTakeover
        return tuning
    }

    var lastError: String? {
        if inhibited { return "CPU tuning paused by \(Self.skipPath)" }
        let errors = [tuningSupport.limitsError, tuningSupport.curveError].compactMap { $0 }
        return errors.isEmpty ? nil : errors.joined(separator: " · ")
    }

    init(prepareWrite: @escaping @Sendable () throws -> Void = { try SmuController.ensureReady() },
         runHelper: @escaping @Sendable ([String]) throws -> HelperOutput = { try runInstalledHelper("ryzenadj", args: $0) },
         boostLimit: SmuBoostLimit = .init()) {
        self.prepareWrite = prepareWrite
        self.runHelper = runHelper
        self.boostLimit = boostLimit
    }

    private nonisolated static var isInhibited: Bool {
        var info = stat()
        return lstat(skipPath, &info) == 0
    }

    func cooperativeBackoff(now: TimeInterval) -> Bool { now < circuitOpenUntil }

    nonisolated static func ensureReady() throws {
        guard geteuid() == 0 else { throw IPCError.unavailable("CPU tuning requires root") }
        guard !isInhibited else { throw IPCError.unavailable("CPU tuning paused by \(skipPath)") }
        guard !bootGracePending else {
            throw IPCError.unavailable("CPU tuning is waiting for the 15-second boot grace period")
        }
    }

    func requireReady() throws { try prepareWrite() }

    func applyProfile(_ requested: CpuTuningConfig, limitsOnly: Bool = false, allowCurveFallback: Bool = false) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            applyProfile(requested, limitsOnly: limitsOnly, allowCurveFallback: allowCurveFallback) {
                continuation.resume(with: $0)
            }
        }
    }

    func applyProfile(_ requested: CpuTuningConfig, limitsOnly: Bool = false, allowCurveFallback: Bool = false,
                      completion: @escaping (Result<Void, Error>) -> Void) {
        enqueue(limits: CpuPowerLimits(requested), curve: limitsOnly ? nil : Curve(requested),
                allowCurveFallback: allowCurveFallback, completion: completion)
    }

    func applyLimits(_ requested: SmuLimits, completion: @escaping (Result<Void, Error>) -> Void) {
        enqueue(limits: CpuPowerLimits(requested), completion: completion)
    }

    // Probe offsets are sent directly to the SMU after the baseline applies its full profile.
    func applyProbeOffset(_ offset: Int, ccd: AutoCoProbeCCD?, stable: CpuTuningConfig,
                          completion: @escaping (Result<Void, Error>) -> Void) {
        guard !stable.biosCoTakeover else {
            completion(.failure(IPCError.unavailable("BIOS controls Curve Optimizer")))
            return
        }
        var requested = stable
        requested.useAllCoreCO(ccd == nil ? offset : 0)
        requested.ccdOffsets = ccd?.offsets(for: offset)
        enqueue(curve: Curve(requested), completion: completion)
    }

    func applyProbeTuning(_ requested: CpuTuningConfig, completion: @escaping (Result<Void, Error>) -> Void) {
        guard !requested.biosCoTakeover else {
            completion(.failure(IPCError.unavailable("BIOS controls Curve Optimizer")))
            return
        }
        enqueue(limits: CpuPowerLimits(requested), curve: Curve(requested), completion: completion)
    }

    func requireVerifiedAllCore() {
        smuQueue.async { [curveTracking] in curveTracking.requiresVerifiedAllCore = true }
    }

    func refresh(_ tuning: CpuTuningConfig?, now: TimeInterval, preserveEnvelope: Bool = false) {
        guard let tuning, !isBusy, !trialOwnsSmu, !inhibited, !Self.bootGracePending else { return }
        let expectedCurve = Curve(tuning)
        let curveDue = now >= curveRefreshAt && (!preserveEnvelope || appliedCurve != expectedCurve)
        let limits: CpuPowerLimits? = now >= limitsRefreshAt
            ? (preserveEnvelope ? appliedLimits ?? CpuPowerLimits(tuning) : CpuPowerLimits(tuning)) : nil
        guard limits != nil || (curveDue && appliedLimits != nil) else { return }
        enqueue(limits: limits, curve: curveDue ? expectedCurve : nil, allowCurveFallback: true) { _ in }
    }

    func resetCO() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            resetCO { continuation.resume(with: $0) }
        }
    }

    func resetCO(completion: @escaping (Result<Void, Error>) -> Void) {
        enqueue(curve: Curve(offset: 0), completion: completion)
    }

    func forgetApplied() {
        appliedGeneration += 1
        appliedLimits = nil
        appliedCurve = nil
        boostStatus?.capMHz = nil
        tuningSupport.limitsError = nil
        tuningSupport.curveError = nil
        tuningSupport.allCoreFallbackCO = nil
        refreshAfterWake()
    }

    func refreshAfterWake() {
        limitsRefreshAt = 0
        curveRefreshAt = 0
        boostRefreshAt = 0
    }

    func refreshBoostLimit(_ profileLimit: Int?, now: TimeInterval) {
        let requested = tuningSupport.fmax == .unsupported ? nil : profileLimit
        guard !isBusy, !trialOwnsSmu, !inhibited, !Self.bootGracePending,
              requested != lastBoostRequest || now >= boostRefreshAt else { return }
        guard requested != nil || boostStatus == nil || boostStatus?.originalMHz != nil || boostStatus?.error != nil else {
            return
        }
        enqueueBoostLimit(requested) { _ in }
    }

    func setBoostLimit(_ requested: Int?) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            enqueueBoostLimit(requested) { continuation.resume(with: $0) }
        }
    }

    func setBoostLimit(_ requested: Int?, completion: @escaping (Result<Void, Error>) -> Void) {
        enqueueBoostLimit(requested, completion: completion)
    }

    func restoreBoostOnShutdown() {
        enqueueBoostLimit(nil) { _ in }
    }

    private func enqueueBoostLimit(_ requested: Int?, completion: @escaping (Result<Void, Error>) -> Void) {
        outstanding += 1
        smuQueue.async { [boostLimit, prepareWrite, runHelper] in
            var evidence: SmuCapability?
            let result = Result {
                try boostLimit.apply(requested) { args in
                    try prepareWrite()
                    let output = try runHelper(args)
                    if output.status == Self.unsupportedExit {
                        evidence = .unsupported
                    } else if output.status == 0 {
                        let lines = output.text.split(whereSeparator: \.isNewline)
                        if lines.contains("Verified Fmax write") { evidence = .verified }
                        else if evidence == nil, lines.contains(where: { $0.hasPrefix("Verified Fmax ") }) {
                            evidence = .readable
                        }
                    }
                    return output
                }
            }
            DispatchQueue.main.async { [self, evidence] in
                outstanding -= 1
                lastBoostRequest = requested
                boostRefreshAt = monotonicNow() + Self.refreshInterval
                switch result {
                case .success(let status):
                    boostStatus = status
                    if let evidence, evidence != .readable || tuningSupport.fmax == .unknown { tuningSupport.fmax = evidence }
                case .failure(let error):
                    if evidence == .unsupported { tuningSupport.fmax = .unsupported }
                    boostStatus = .init(originalMHz: boostStatus?.originalMHz, error: error.localizedDescription)
                }
                completion(result.map { _ in () })
            }
        }
    }

    func beginTrial(profileID: String, candidate: CpuTuningConfig, previous: CpuTuningConfig) async throws {
        startingTrialPrevious = previous
        do {
            try await applyProfile(candidate)
        } catch {
            if startingTrialPrevious != nil {
                startingTrialPrevious = nil
                await rollback(previous)
            }
            throw error
        }
        guard startingTrialPrevious != nil else { throw IPCError.unavailable("CPU tuning trial was interrupted") }
        startingTrialPrevious = nil
        trialDeadline = monotonicNow() + TrialModeState.duration
        trial = .init(profileID: profileID, candidate: candidate.clamped, previous: previous.clamped,
                      expiresAt: Date().addingTimeInterval(TrialModeState.duration))
    }

    func confirmTrial() {
        trial = nil
        trialDeadline = nil
    }

    func expireTrial(now: TimeInterval) {
        if let trialDeadline, now >= trialDeadline { cancelTrial() }
    }

    func cancelTrial() {
        guard let previous = trial?.previous ?? startingTrialPrevious else { return }
        startingTrialPrevious = nil
        confirmTrial()
        trialRollbackPending = true
        applyProfile(previous) { [weak self] result in
            guard let self else { return }
            trialRollbackPending = false
            if case .failure = result { refreshAfterWake() }
        }
    }

    func rollback(_ tuning: CpuTuningConfig, limitsOnly: Bool = false) async {
        do { try await applyProfile(tuning, limitsOnly: limitsOnly) }
        catch { refreshAfterWake() }
    }

    func afterQueuedWrites(_ completion: @escaping () -> Void) {
        smuQueue.async { DispatchQueue.main.async { completion() } }
    }

    func readTuning() async throws -> CpuTuningReadback {
        guard !isBusy else { throw IPCError.unavailable("A CPU tuning operation is in progress") }
        return try await withCheckedThrowingContinuation { continuation in
            enqueueReadback { continuation.resume(with: $0) }
        }
    }

    func probeCapabilitiesIfNeeded() {
        guard !probedCapabilities, !isBusy, !trialOwnsSmu, !inhibited, !Self.bootGracePending else { return }
        enqueueReadback { _ in }
    }

    private func enqueueReadback(_ completion: @escaping (Result<CpuTuningReadback, Error>) -> Void) {
        probedCapabilities = true
        outstanding += 1
        smuQueue.async { [prepareWrite, runHelper] in
            let result = Result {
                try prepareWrite()
                let output = try runHelper(["--thinkbook-cpu-tuning-status"])
                try Self.checkHelperOutput(output)
                let readback = try IPCWire.decoder().decode(CpuTuningReadback.self, from: Data(output.text.utf8))
                guard readback.hasExpectedCoreLayout else {
                    throw IPCError.unavailable("RyzenAdj returned an incomplete 9955HX selector list")
                }
                return readback
            }
            DispatchQueue.main.async { [self] in
                outstanding -= 1
                if case .success(let readback) = result { recordReadback(readback) }
                completion(result)
            }
        }
    }

    private func recordReadback(_ readback: CpuTuningReadback) {
        if readback.cores.contains(where: { $0.status == 0xfe }) { tuningSupport.perCcd = .unsupported }
        else if tuningSupport.perCcd == .unknown,
                readback.cores.allSatisfy({ $0.status == 1 && (-50...50).contains(Int32(bitPattern: $0.raw)) }) {
            tuningSupport.perCcd = .readable
        }
        if readback.boost.status == 0xfe { tuningSupport.fmax = .unsupported }
        else if readback.boost.status == 1,
                (3_000...UInt32(CpuTuningConfig.boostLimitRange.upperBound)).contains(readback.boost.raw) {
            if tuningSupport.fmax == .unknown { tuningSupport.fmax = .readable }
            // Startup restoration still needs to run when no boost status has been produced yet.
            boostStatus?.capMHz = Int(readback.boost.raw)
        }
    }

    private func enqueue(
        limits: CpuPowerLimits? = nil, curve: Curve? = nil, allowCurveFallback: Bool = false,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        outstanding += 1
        let generation = appliedGeneration
        let skipUnsupportedCcd = allowCurveFallback && tuningSupport.perCcd == .unsupported
        smuQueue.async { [prepareWrite, runHelper, curveTracking] in
            let start = monotonicNow()
            func write(_ arguments: [String], stage: String, verifyCurve: Bool = false) -> WriteResult {
                var result = WriteResult()
                do {
                    try prepareWrite()
                    result.attempted = true
                    let output = try runHelper(arguments)
                    result.exitStatus = output.status
                    try Self.checkHelperOutput(output)
                    if verifyCurve && !output.text.split(whereSeparator: \.isNewline).contains("Verified Curve Optimizer offsets") {
                        throw IPCError.unavailable("RyzenAdj did not confirm the Curve Optimizer readback")
                    }
                    result.verifiedWrite = verifyCurve && output.text.split(whereSeparator: \.isNewline).contains("Verified per-CCD write")
                } catch {
                    result.failedAttempt = result.attempted
                    result.error = IPCError.unavailable("\(stage): \(error.localizedDescription)")
                }
                return result
            }

            func writeAllCore(_ offset: Int) -> WriteResult {
                if curveTracking.requiresVerifiedAllCore {
                    let result = write(["--thinkbook-set-verified-all-co=\(offset)"], stage: "Curve Optimizer", verifyCurve: true)
                    if result.error == nil { curveTracking.requiresVerifiedAllCore = false }
                    return result
                }
                return write([Self.coOption(offset)], stage: "Curve Optimizer")
            }

            func writeCurve(_ request: Curve) -> CurveOutcome {
                if request.biosTakeover { return .init(result: .init(), applied: request) }
                guard let offsets = request.ccdOffsets else {
                    let result = writeAllCore(request.offset)
                    return .init(result: result, applied: result.error == nil ? request : nil)
                }

                let result = skipUnsupportedCcd
                    ? WriteResult(error: IPCError.unavailable("Firmware per-CCD control is unsupported"))
                    : write(["--thinkbook-set-ccd-co=\(offsets.ccd0),\(offsets.ccd1)"],
                            stage: "Per-CCD Curve Optimizer", verifyCurve: true)
                guard let error = result.error else {
                    curveTracking.requiresVerifiedAllCore = true
                    return .init(result: result, applied: request, evidence: result.verifiedWrite ? .verified : .readable)
                }
                if result.attempted, result.exitStatus == nil || result.exitStatus == 5 || result.exitStatus == 0 {
                    curveTracking.requiresVerifiedAllCore = true
                }
                let evidence: SmuCapability? = result.exitStatus == Self.unsupportedExit ? .unsupported : nil
                guard allowCurveFallback, result.attempted || skipUnsupportedCcd else {
                    return .init(result: result, evidence: evidence)
                }

                let fallback = writeAllCore(request.offset)
                var failure = result
                failure.attempted = result.attempted || fallback.attempted
                failure.failedAttempt = result.failedAttempt || fallback.failedAttempt
                if let fallbackError = fallback.error {
                    failure.error = IPCError.unavailable("\(error.localizedDescription) · \(fallbackError.localizedDescription)")
                    return .init(result: failure, evidence: evidence)
                }
                return .init(result: failure, applied: Curve(offset: request.offset), fallbackCO: request.offset, evidence: evidence)
            }
            let limitWrite = limits.map { write(Self.limitOptions($0), stage: "CPU power and temperature limits") }
            let curveWrite = limitWrite?.error == nil ? curve.map(writeCurve) : nil
            let end = monotonicNow()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                outstanding -= 1
                if limitWrite?.attempted == true || curveWrite?.result.attempted == true {
                    applyCount += 1
                    lastDurationMs = Int(((end - start) * 1000).rounded())
                    lastWriteAt = end
                    if limitWrite?.failedAttempt == true || curveWrite?.result.failedAttempt == true {
                        failureCount += 1
                        lastFailureAt = end
                    }
                }
                if appliedGeneration == generation {
                    if let limitWrite { recordLimits(limits, result: limitWrite, at: end) }
                    if let curveWrite { recordCurve(curveWrite, at: end) }
                }
                let curveFallbackConfirmed = allowCurveFallback && curve?.ccdOffsets != nil && curveWrite?.applied != nil
                let error = limitWrite?.error ?? (curveFallbackConfirmed ? nil : curveWrite?.result.error)
                if let error { completion(.failure(error)) }
                else { completion(.success(())) }
            }
        }
    }

    private func recordLimits(_ limits: CpuPowerLimits?, result: WriteResult, at now: TimeInterval) {
        tuningSupport.limitsError = result.error?.localizedDescription
        guard result.attempted else { return }
        limitsRefreshAt = now + Self.refreshInterval
        if result.error == nil {
            appliedLimits = limits
            consecutiveFailures = 0
        } else {
            // A failed helper may have written a subset of the limits.
            appliedLimits = nil
            consecutiveFailures += 1
            if consecutiveFailures >= 3 { circuitOpenUntil = now + Self.refreshInterval }
        }
    }

    private func recordCurve(_ outcome: CurveOutcome, at now: TimeInterval) {
        if let evidence = outcome.evidence, evidence != .readable || tuningSupport.perCcd == .unknown {
            tuningSupport.perCcd = evidence
        }
        tuningSupport.curveError = outcome.result.error?.localizedDescription
        curveRefreshAt = now + Self.refreshInterval
        if let curve = outcome.applied {
            appliedCurve = curve
            tuningSupport.allCoreFallbackCO = outcome.fallbackCO
        } else if outcome.result.attempted {
            appliedCurve = nil
            tuningSupport.allCoreFallbackCO = nil
        }
    }

    private nonisolated static func checkHelperOutput(_ output: HelperOutput) throws {
        let lines = output.text.split(whereSeparator: \.isNewline)
        let failure = lines.last { line in
            line.hasPrefix("Failed to set") || line.hasPrefix("Unable to init ryzenadj")
                || (line.hasPrefix("set_") && (line.contains("is rejected by SMU") || line.contains("is not supported")))
        }
        if let failure { throw IPCError.unavailable(String(failure)) }
        if output.status != 0 {
            let detail = lines.last.map { " \($0)" } ?? ""
            throw IPCError.unavailable("ryzenadj exited \(output.status)\(detail)")
        }
    }

    private nonisolated static func limitOptions(_ tuning: CpuPowerLimits) -> [String] {
        [
            "--stapm-limit=\(tuning.stapmW * 1000)",
            "--slow-limit=\(tuning.slowW * 1000)",
            "--fast-limit=\(tuning.fastW * 1000)",
            "--tctl-temp=\(tuning.tctlC)",
        ]
    }

    private nonisolated static func coOption(_ offset: Int) -> String {
        let argument = offset == 0 ? "0" : String(format: "0x%X", 0x100000 + offset)
        return "--set-coall=\(argument)"
    }
}
