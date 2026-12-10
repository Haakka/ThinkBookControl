public struct AutoCoStateMachine: Sendable {
    private static let throughputFloor = 0.95
    private static let plateauGainThreshold = 0.0025

    public private(set) var state: AutoCoProbeState

    public init(state: AutoCoProbeState = .init()) {
        self.state = state
    }

    @discardableResult
    public mutating func start(
        _ mode: AutoCoProbeMode, bootID: String, perCcd: Bool = false,
        fmaxTargets: [AutoFmaxProfileTarget] = [], includeCombinedVerify: Bool = false
    ) -> Bool {
        guard state.status != .running, !bootID.isEmpty else { return false }
        let hold = state.holdCOAtZero
        state = .init()
        state.status = .running
        state.mode = mode
        state.bootID = bootID
        state.phase = .baseline
        state.holdCOAtZero = hold
        state.includeCombinedVerify = includeCombinedVerify
        state.fmaxTargets = fmaxTargets
        if perCcd { state.ccd = .ccd0 }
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

    public func hasThroughputRegression(_ result: AutoCoStepResult) -> Bool {
        guard let score = result.allCoreScore, score.isFinite, score > 0 else { return false }
        let references = [state.baseline?.allCoreScore, state.steps.last?.allCoreScore]
        guard let reference = references.compactMap({ $0 }).filter({ $0.isFinite && $0 > 0 }).max() else { return false }
        return score <= reference * Self.throughputFloor
    }

    public mutating func passCandidate(_ result: AutoCoStepResult) {
        guard state.status == .running, state.phase == .allCoreThroughput, state.candidateCO == result.co,
              let mode = state.mode else { return }
        let regressed = hasThroughputRegression(result)
        state.steps.append(result)
        if regressed {
            state.failedCO = result.co
            state.reason = "All-core throughput dropped by at least 5% versus baseline or the previous candidate."
            finishCoStage(mode)
        } else {
            state.lastPassedCO = result.co
            advance()
        }
    }

    public mutating func passCombinedVerify(_ result: AutoCoStepResult, passed: Bool) {
        guard state.status == .running, state.phase == .combinedVerify, let mode = state.mode else { return }
        state.combinedResult = result
        if !passed {
            if let offsets = state.recommendedCcdOffsets {
                state.recommendedCcdOffsets = .init(
                    ccd0: offsets.ccd0 < 0 ? min(0, offsets.ccd0 + 2) : 0,
                    ccd1: offsets.ccd1 < 0 ? min(0, offsets.ccd1 + 2) : 0
                )
            } else if let co = state.recommendedCO, co < 0 {
                state.recommendedCO = min(0, co + 2)
            }
            state.reason = "双 CCD 联合复核出现波动，已自动回退 2 档安全余量。"
        }
        startFmaxOrFinish(mode)
    }

    public mutating func recordFmaxPoint(_ point: AutoFmaxPointResult) {
        guard state.status == .running, state.phase == .fmaxSweep, let mode = state.mode else { return }
        state.currentFmaxPoints.append(point)
        advanceFmax(mode)
    }

    public mutating func skipCurrentFmaxPoint() {
        guard state.status == .running, state.phase == .fmaxSweep, let mode = state.mode else { return }
        advanceFmax(mode)
    }

    public mutating func abort(reason: String) {
        guard state.status == .running else { return }
        state.status = .aborted
        state.phase = nil
        state.candidateCO = nil
        state.activeProfileID = nil
        state.activeFmaxMHz = nil
        state.reason = reason
    }

    @discardableResult
    public mutating func recoverAfterReboot(bootID: String) -> Bool {
        guard state.status == .running, !bootID.isEmpty, state.bootID != bootID else { return false }
        state.status = .recoveredAfterReboot
        if state.phase == .combinedVerify {
            if let offsets = state.recommendedCcdOffsets {
                state.recommendedCcdOffsets = .init(
                    ccd0: offsets.ccd0 < 0 ? min(0, offsets.ccd0 + 2) : 0,
                    ccd1: offsets.ccd1 < 0 ? min(0, offsets.ccd1 + 2) : 0
                )
            }
        } else if state.phase != .fmaxSweep {
            state.failedCO = state.candidateCO
            storeRecommendation(Self.recommendation(lastPassedCO: state.lastPassedCO, mode: state.mode ?? .quick))
        }
        state.phase = nil
        state.candidateCO = nil
        state.activeProfileID = nil
        state.activeFmaxMHz = nil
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

    /// Detects if the last step flattened (< 0.25% gain vs prior step) so weaker CCDs keep extra margin.
    public static func recommendation(steps: [AutoCoStepResult], lastPassedCO: Int, mode: AutoCoProbeMode) -> Int {
        let base = recommendation(lastPassedCO: lastPassedCO, mode: mode)
        guard lastPassedCO <= -20, steps.count >= 2 else { return base }
        let last = steps[steps.count - 1]
        let prev = steps[steps.count - 2]
        if last.co == lastPassedCO,
           let sLast = last.allCoreScore, let sPrev = prev.allCoreScore,
           sPrev > 0, (sLast - sPrev) / sPrev < Self.plateauGainThreshold {
            return min(0, max(base, prev.co + mode.margin))
        }
        return base
    }

    private mutating func advance() {
        guard let mode = state.mode else { return }
        let index = state.steps.count
        if index < mode.candidates.count {
            state.candidateCO = mode.candidates[index]
            state.phase = .singleCorePulse
        } else {
            finishCoStage(mode)
        }
    }

    private mutating func finishCoStage(_ mode: AutoCoProbeMode) {
        let recommendation = state.failedCO == nil
            ? Self.recommendation(steps: state.steps, lastPassedCO: state.lastPassedCO, mode: mode)
            : Self.recommendation(lastPassedCO: state.lastPassedCO, mode: mode)
        if state.ccd == .ccd0 {
            state.completedCcd0 = .init(baseline: state.baseline, steps: state.steps,
                                        failedCO: state.failedCO, recommendedCO: recommendation)
            state.ccd = .ccd1
            state.phase = .baseline
            state.candidateCO = nil
            state.lastPassedCO = 0
            state.failedCO = nil
            state.baseline = nil
            state.steps = []
            state.reason = nil
            return
        }
        storeRecommendation(recommendation)
        state.candidateCO = nil

        let hasNegativeCurve = (state.recommendedCcdOffsets.map { $0.ccd0 < 0 || $0.ccd1 < 0 } ?? false)
            || ((state.recommendedCO ?? 0) < 0)
        if state.includeCombinedVerify && state.ccd == .ccd1 && hasNegativeCurve {
            state.phase = .combinedVerify
            return
        }
        startFmaxOrFinish(mode)
    }

    private mutating func startFmaxOrFinish(_ mode: AutoCoProbeMode) {
        guard !state.fmaxTargets.isEmpty, let firstMHz = mode.fmaxCandidates.first else {
            finishAll()
            return
        }
        state.fmaxProfileIndex = 0
        state.fmaxCandidateIndex = 0
        state.currentFmaxPoints = []
        state.phase = .fmaxSweep
        state.activeProfileID = state.fmaxTargets[0].profileID
        state.activeFmaxMHz = firstMHz
    }

    private mutating func advanceFmax(_ mode: AutoCoProbeMode) {
        state.fmaxCandidateIndex += 1
        if state.fmaxCandidateIndex < mode.fmaxCandidates.count {
            state.activeFmaxMHz = mode.fmaxCandidates[state.fmaxCandidateIndex]
            return
        }
        // Finalize current profile's Fmax recommendation
        if state.fmaxProfileIndex < state.fmaxTargets.count {
            let target = state.fmaxTargets[state.fmaxProfileIndex]
            let rec = AutoTuningRecommender.recommend(
                target: target,
                points: state.currentFmaxPoints,
                baseCO: state.recommendedCO,
                baseCcdOffsets: state.recommendedCcdOffsets
            )
            state.profileRecommendations.append(rec)
            if state.recommendedBoostLimitMHz == nil && state.fmaxTargets.count == 1 {
                state.recommendedBoostLimitMHz = rec.recommendedBoostLimitMHz
            }
        }
        state.currentFmaxPoints = []
        state.fmaxProfileIndex += 1
        if state.fmaxProfileIndex < state.fmaxTargets.count, let firstMHz = mode.fmaxCandidates.first {
            state.fmaxCandidateIndex = 0
            state.activeProfileID = state.fmaxTargets[state.fmaxProfileIndex].profileID
            state.activeFmaxMHz = firstMHz
        } else {
            finishAll()
        }
    }

    private mutating func finishAll() {
        state.status = .completed
        state.phase = nil
        state.candidateCO = nil
        state.activeProfileID = nil
        state.activeFmaxMHz = nil
    }

    private mutating func storeRecommendation(_ value: Int) {
        switch state.ccd {
        case nil: state.recommendedCO = value
        case .ccd0: state.recommendedCcdOffsets = .init(ccd0: value, ccd1: 0)
        case .ccd1: state.recommendedCcdOffsets = .init(ccd0: state.completedCcd0?.recommendedCO ?? 0, ccd1: value)
        }
    }
}

public enum AutoTuningRecommender {
    /// Evaluates swept Fmax points for one profile, flags Clock Stretching, and picks the optimal Fmax knee.
    public static func recommend(
        target: AutoFmaxProfileTarget,
        points: [AutoFmaxPointResult],
        baseCO: Int?,
        baseCcdOffsets: CpuCcdOffsets?
    ) -> AutoProfileTuningRecommendation {
        let sorted = points.sorted { $0.mhz < $1.mhz }
        guard !sorted.isEmpty else {
            return .init(
                profileID: target.profileID, profileName: target.profileName,
                recommendedCO: baseCO, recommendedCcdOffsets: baseCcdOffsets,
                recommendedBoostLimitMHz: nil, clockStretchingDetected: false,
                rationale: "未采集到有效频点，保持当前固件策略。", fmaxPoints: []
            )
        }

        let bestSC = sorted.compactMap(\.singleCoreScore).filter { $0 > 0 }.max() ?? 0
        let bestSCMHz = sorted.max { ($0.singleCoreScore ?? 0) < ($1.singleCoreScore ?? 0) }?.mhz ?? 4500
        let bestAC = sorted.compactMap(\.allCoreScore).filter { $0 > 0 }.max() ?? 0
        let bestACMHz = sorted.max { ($0.allCoreScore ?? 0) < ($1.allCoreScore ?? 0) }?.mhz ?? 4500

        var annotated: [AutoFmaxPointResult] = []
        var anyStretched = false
        for var pt in sorted {
            let scDropAtHigherMHz = bestSC > 0 && pt.mhz > bestSCMHz && (pt.singleCoreScore ?? bestSC) < bestSC * 0.88
            let acDropAtHigherMHz = bestAC > 0 && pt.mhz > bestACMHz && (pt.allCoreScore ?? bestAC) < bestAC * 0.90
            if scDropAtHigherMHz || acDropAtHigherMHz {
                pt.clockStretched = true
                anyStretched = true
            }
            annotated.append(pt)
        }

        let valid = annotated.filter { !$0.clockStretched }
        let pool = valid.isEmpty ? annotated : valid
        let poolMaxAC = pool.compactMap(\.allCoreScore).filter { $0 > 0 }.max() ?? 0

        // Low-power profiles (e.g. eco <= 30W) with Clock Stretching under deep CO fall back to safe -15.
        let isLowPower = target.stapmW <= 30
        var finalCO = baseCO
        var finalCcd = baseCcdOffsets
        if isLowPower && anyStretched {
            if let ccd = baseCcdOffsets, (ccd.ccd0 < -15 || ccd.ccd1 < -15) {
                finalCcd = .init(ccd0: max(-15, ccd.ccd0), ccd1: max(-15, ccd.ccd1))
            } else if let co = baseCO, co < -15 {
                finalCO = -15
            }
        }

        let chosen: AutoFmaxPointResult
        let rationale: String

        if isLowPower {
            // Power-starved: pick highest SC among points retaining >= 98.5% of max all-core, preferring lower MHz.
            let nearPeak = pool.filter { ($0.allCoreScore ?? 0) >= poolMaxAC * 0.985 }
            let best = (nearPeak.isEmpty ? pool : nearPeak).max { a, b in
                let sa = a.singleCoreScore ?? 0, sb = b.singleCoreScore ?? 0
                if abs(sa - sb) > bestSC * 0.015 { return sa < sb }
                return a.mhz > b.mhz
            } ?? pool[0]
            chosen = best
            rationale = anyStretched
                ? "低功耗高频段检测到 Clock Stretching，已自动回退保守 CO 并封顶 \(chosen.mhz) MHz。"
                : "\(chosen.mhz) MHz 兼顾低功耗全核能效与单核响应，避免高频虚耗。"
        } else if target.stapmW >= 80 {
            // High-power (beast): prefer firmware control (5450 MHz) unless thermal/stretched or zero gain.
            if let top = pool.last, top.mhz >= 5450, (top.allCoreMeanTempC ?? 0) < 88 {
                chosen = top
                rationale = "散热余量充足（稳态约 \(Int((top.allCoreMeanTempC ?? 0).rounded())) °C），建议跟随固件释放满血频率。"
            } else {
                chosen = pool.max { ($0.allCoreScore ?? 0) < ($1.allCoreScore ?? 0) } ?? pool.last!
                rationale = "\(chosen.mhz) MHz 在满载温度与性能间最均衡。"
            }
        } else {
            // Mid-power (office / smart): retain >= 98.5% all-core and stop before steep single-core voltage wall.
            let eligible = pool.filter { ($0.allCoreScore ?? 0) >= poolMaxAC * 0.985 }
            let candidates = eligible.isEmpty ? pool : eligible
            var picked = candidates[0]
            let powerWallW: Double = target.stapmW <= 45 ? 7.5 : 10.0
            for next in candidates.dropFirst() {
                let scGain: Double = {
                    guard let cur = picked.singleCoreScore, let nxt = next.singleCoreScore, cur > 0 else { return 0 }
                    return (nxt - cur) / cur
                }()
                let acGain: Double = {
                    guard let cur = picked.allCoreScore, let nxt = next.allCoreScore, cur > 0 else { return 0 }
                    return (nxt - cur) / cur
                }()
                let scPowerDelta = (next.singleCorePowerW ?? 0) - (picked.singleCorePowerW ?? 0)
                let scTempDelta = (next.singleCorePeakTempC ?? 0) - (picked.singleCorePeakTempC ?? 0)

                let hitsVoltageWall = (scPowerDelta >= powerWallW && scGain < 0.05 && acGain < 0.01)
                    || (scTempDelta >= 3.5 && acGain < 0.005)
                if hitsVoltageWall {
                    break
                }
                picked = next
            }
            chosen = picked
            if let uncapped = pool.last, uncapped.mhz > chosen.mhz,
               let savedW = uncapped.singleCorePowerW.flatMap({ u in chosen.singleCorePowerW.map { u - $0 } }),
               savedW >= 5 {
                rationale = "\(chosen.mhz) MHz 保留满全核性能，同时比不限频单核省约 \(Int(savedW.rounded())) W。"
            } else {
                rationale = "\(chosen.mhz) MHz 为该功耗墙下的单/全核能效拐点。"
            }
        }

        let boostLimitMHz: Int? = chosen.mhz >= 5450 ? nil : chosen.mhz
        return .init(
            profileID: target.profileID, profileName: target.profileName,
            recommendedCO: finalCO, recommendedCcdOffsets: finalCcd,
            recommendedBoostLimitMHz: boostLimitMHz,
            clockStretchingDetected: anyStretched,
            rationale: rationale,
            fmaxPoints: annotated
        )
    }
}
