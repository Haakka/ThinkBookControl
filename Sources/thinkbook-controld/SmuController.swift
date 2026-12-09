import Darwin
import Foundation
import ThinkBookShared

@MainActor
final class SmuController {
    nonisolated static let skipPath = "/tmp/skip-cpu-tune"
    nonisolated static let bootGrace: TimeInterval = 15
    private static let refreshInterval: TimeInterval = 30

    nonisolated static var bootGracePending: Bool {
        Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000_000 < bootGrace
    }

    private let smuQueue = DispatchQueue(label: "thinkbook.smu", qos: .utility)
    private var outstanding = 0
    private var appliedGeneration = 0
    private var trialDeadline: TimeInterval?
    private var startingTrialPrevious: CpuTuningConfig?
    private var trialRollbackPending = false
    private(set) var trial: TrialModeState?
    private var refreshAt: TimeInterval = 0
    private(set) var applied: SmuLimits?
    private(set) var lastError: String?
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

    func applyProfile(_ requested: CpuTuningConfig) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            applyProfile(requested) { continuation.resume(with: $0) }
        }
    }

    func applyProfile(_ requested: CpuTuningConfig, completion: @escaping (Result<Void, Error>) -> Void) {
        let tuning = requested.clamped
        var options = Self.limitOptions(tuning)
        if !tuning.biosCoTakeover { options.append(Self.coOption(tuning.coAll)) }
        enqueue(options, appliedOnSuccess: { _ in tuning }, completion: completion)
    }

    func applyLimits(_ requested: SmuLimits, completion: @escaping (Result<Void, Error>) -> Void) {
        let tuning = requested.clamped
        enqueue(Self.limitOptions(tuning), appliedOnSuccess: { applied in
            guard let applied else { return nil }
            var limits = tuning
            limits.coAll = applied.coAll
            limits.biosCoTakeover = applied.biosCoTakeover
            return limits
        }, completion: completion)
    }

    // Probe offsets are sent directly to the SMU after the baseline applies its full profile.
    func applyProbeOffset(_ offset: Int, stable: CpuTuningConfig, completion: @escaping (Result<Void, Error>) -> Void) {
        guard !stable.biosCoTakeover else {
            completion(.failure(IPCError.unavailable("BIOS controls Curve Optimizer")))
            return
        }
        enqueue([Self.coOption(offset)], appliedOnSuccess: { applied in
            var limits = applied
            limits?.coAll = offset
            return limits
        }, completion: completion)
    }

    func refresh(_ tuning: CpuTuningConfig?, now: TimeInterval, preserveEnvelope: Bool = false) {
        guard let tuning, !isBusy, !trialOwnsSmu, now >= refreshAt else { return }
        if inhibited || Self.bootGracePending {
            if inhibited { lastError = "CPU tuning paused by \(Self.skipPath)" }
            refreshAt = now + 1
            return
        }
        if preserveEnvelope, let applied, applied.coAll == tuning.coAll,
           applied.biosCoTakeover == tuning.biosCoTakeover {
            applyLimits(applied) { _ in }
        } else {
            applyProfile(tuning) { _ in }
        }
    }

    func resetCO() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            resetCO { continuation.resume(with: $0) }
        }
    }

    func resetCO(completion: @escaping (Result<Void, Error>) -> Void) {
        enqueue([Self.coOption(0)], appliedOnSuccess: { applied in
            var tuning = applied
            tuning?.coAll = 0
            return tuning
        }, completion: completion)
    }

    func forgetApplied() {
        appliedGeneration += 1
        applied = nil
        refreshAt = 0
    }

    func refreshAfterWake() { refreshAt = 0 }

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
            if case .failure = result { forgetApplied() }
        }
    }

    func rollback(_ tuning: CpuTuningConfig) async {
        do { try await applyProfile(tuning) }
        catch { forgetApplied() }
    }

    func afterQueuedWrites(_ completion: @escaping () -> Void) {
        smuQueue.async { DispatchQueue.main.async { completion() } }
    }

    private func enqueue(
        _ arguments: [String], appliedOnSuccess: @escaping (SmuLimits?) -> SmuLimits?,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        outstanding += 1
        let generation = appliedGeneration
        smuQueue.async {
            let start = monotonicNow()
            var attempted = false
            let result = Result {
                try Self.ensureReady()
                attempted = true
                let output = try runInstalledHelper("ryzenadj", args: arguments)
                guard output.status == 0 else {
                    let line = output.text.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
                    throw IPCError.unavailable("ryzenadj exited \(output.status) \(line)")
                }
            }
            let end = monotonicNow()
            DispatchQueue.main.async { [weak self, attempted] in
                guard let self else { return }
                outstanding -= 1
                if attempted {
                    applyCount += 1
                    lastDurationMs = Int(((end - start) * 1000).rounded())
                    lastWriteAt = end
                    refreshAt = end + Self.refreshInterval
                }
                switch result {
                case .success:
                    consecutiveFailures = 0
                    if appliedGeneration == generation { applied = appliedOnSuccess(applied) }
                    lastError = nil
                case .failure(let error):
                    if attempted {
                        failureCount += 1
                        consecutiveFailures += 1
                        lastFailureAt = end
                        if consecutiveFailures >= 3 { circuitOpenUntil = end + 30 }
                    }
                    lastError = error.localizedDescription
                }
                completion(result)
            }
        }
    }

    private static func limitOptions(_ tuning: SmuLimits) -> [String] {
        [
            "--stapm-limit=\(tuning.stapmW * 1000)",
            "--slow-limit=\(tuning.slowW * 1000)",
            "--fast-limit=\(tuning.fastW * 1000)",
            "--tctl-temp=\(tuning.tctlC)",
        ]
    }

    private static func coOption(_ offset: Int) -> String {
        let clamped = max(-25, min(0, offset))
        let argument = clamped == 0 ? "0" : String(format: "0x%X", 0x100000 + clamped)
        return "--set-coall=\(argument)"
    }
}
