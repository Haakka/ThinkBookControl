public struct AutoCoStateMachine: Sendable {
    public private(set) var state: AutoCoProbeState

    public init(state: AutoCoProbeState = .init()) {
        self.state = state
    }

    @discardableResult
    public mutating func start(_ mode: AutoCoProbeMode, bootID: String) -> Bool {
        guard state.status != .running, !bootID.isEmpty else { return false }
        let hold = state.holdCOAtZero
        state = .init()
        state.status = .running
        state.mode = mode
        state.bootID = bootID
        state.phase = .baseline
        state.holdCOAtZero = hold
        return true
    }

    public mutating func passBaseline(_ result: AutoCoStepResult) {
        guard state.status == .running, state.phase == .baseline, result.co == 0 else { return }
        state.baseline = result
        advance()
    }

    public mutating func passSingleCore() {
        guard state.status == .running, state.phase == .singleCorePulse else { return }
        state.phase = .allCoreThroughput
    }

    public mutating func passCandidate(_ result: AutoCoStepResult) {
        guard state.status == .running, state.phase == .allCoreThroughput, state.candidateCO == result.co else { return }
        state.steps.append(result)
        state.lastPassedCO = result.co
        advance()
    }

    public mutating func abort(reason: String) {
        guard state.status == .running else { return }
        state.status = .aborted
        state.phase = nil
        state.candidateCO = nil
        state.reason = reason
    }

    @discardableResult
    public mutating func recoverAfterReboot(bootID: String) -> Bool {
        guard state.status == .running, !bootID.isEmpty, state.bootID != bootID else { return false }
        state.status = .recoveredAfterReboot
        state.failedCO = state.candidateCO
        state.recommendedCO = Self.recommendation(lastPassedCO: state.lastPassedCO, mode: state.mode ?? .quick)
        state.phase = nil
        state.candidateCO = nil
        state.reason = state.bootID == nil ? "The probe's previous boot could not be identified."
            : "The system rebooted during the probe."
        state.holdCOAtZero = true
        return true
    }

    public mutating func dismiss() {
        guard state.status != .running else { return }
        let hold = state.holdCOAtZero
        state = .init()
        state.holdCOAtZero = hold
    }

    public mutating func clearRecoveryHold() { state.holdCOAtZero = false }

    public static func recommendation(lastPassedCO: Int, mode: AutoCoProbeMode) -> Int {
        min(0, max(-25, min(0, lastPassedCO)) + mode.margin)
    }

    private mutating func advance() {
        guard let mode = state.mode else { return }
        let index = state.steps.count
        if index < mode.candidates.count {
            state.candidateCO = mode.candidates[index]
            state.phase = .singleCorePulse
        } else {
            state.status = .completed
            state.phase = nil
            state.candidateCO = nil
            state.recommendedCO = Self.recommendation(lastPassedCO: state.lastPassedCO, mode: mode)
        }
    }
}
