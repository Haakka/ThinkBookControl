import Foundation

public typealias ControlProfile = ScenarioProfile
public typealias SmuLimits = CpuTuningConfig

public struct CooperativeInput: Sendable {
    public var now: Date
    public var config: CooperativeConfig
    public var profile: ControlProfile
    public var powerSource: PowerSourceKind
    public var ecCpuC: Double?
    public var effectiveGpuC: Double?
    public var ecCpuSkinC: Double?
    public var gpuPState: Int?
    public var cpuPackagePowerW: Double?
    public var gpuPowerW: Double?
    public var gpuPowerAvgW: Double?
    public var gpuPowerLimitW: Double?
    public var gpuUtilPct: Int?
    public var gpuThrottleReasons: UInt32?
    public var gpuPowerFresh: Bool
    public var gpuPowerSampleAt: TimeInterval?
    public var ecCrossSplW: Int?
    public var observeOnly: Bool
    public var autoCoBusy: Bool
    public var smuTrialActive: Bool
    public var smuInhibited: Bool
    public var isEmergency: Bool
    public var isTurboBlast: Bool
    public var isManualFan: Bool
    public var currentAppliedSmu: SmuLimits?

    public init(
        now: Date, config: CooperativeConfig, profile: ControlProfile, powerSource: PowerSourceKind = .unknown,
        ecCpuC: Double? = nil, effectiveGpuC: Double? = nil, ecCpuSkinC: Double? = nil, gpuPState: Int? = nil,
        cpuPackagePowerW: Double? = nil, ecCrossSplW: Int? = nil,
        observeOnly: Bool = false, autoCoBusy: Bool = false, smuTrialActive: Bool = false,
        smuInhibited: Bool = false, isEmergency: Bool = false, isTurboBlast: Bool = false,
        isManualFan: Bool = false, currentAppliedSmu: SmuLimits? = nil,
        gpuPowerW: Double? = nil, gpuPowerAvgW: Double? = nil, gpuPowerLimitW: Double? = nil,
        gpuUtilPct: Int? = nil, gpuThrottleReasons: UInt32? = nil, gpuPowerFresh: Bool = false,
        gpuPowerSampleAt: TimeInterval? = nil
    ) {
        self.now = now
        self.config = config
        self.profile = profile
        self.powerSource = powerSource
        self.ecCpuC = ecCpuC
        self.effectiveGpuC = effectiveGpuC
        self.ecCpuSkinC = ecCpuSkinC
        self.gpuPState = gpuPState
        self.cpuPackagePowerW = cpuPackagePowerW
        self.gpuPowerW = gpuPowerW
        self.gpuPowerAvgW = gpuPowerAvgW
        self.gpuPowerLimitW = gpuPowerLimitW
        self.gpuUtilPct = gpuUtilPct
        self.gpuThrottleReasons = gpuThrottleReasons
        self.gpuPowerFresh = gpuPowerFresh
        self.gpuPowerSampleAt = gpuPowerSampleAt
        self.ecCrossSplW = ecCrossSplW
        self.observeOnly = observeOnly
        self.autoCoBusy = autoCoBusy
        self.smuTrialActive = smuTrialActive
        self.smuInhibited = smuInhibited
        self.isEmergency = isEmergency
        self.isTurboBlast = isTurboBlast
        self.isManualFan = isManualFan
        self.currentAppliedSmu = currentAppliedSmu
    }
}

public struct CooperativeDecision: Equatable, Sendable {
    public var status: CooperativeStatus
    public var recommendedSmuLimits: SmuLimits?
    public var feedforwardRPM: FanRPM
    public var sharedHeatsinkDeltaOverrideRPM: Int?
    public var shouldRestoreBaseProfile: Bool
}

public struct CooperativeController: Sendable {
    private struct PowerBudget: Sendable {
        var lastSampleAt: TimeInterval?
        var cpuW: Double?
        var overSince: TimeInterval?
        var recoveredSince: TimeInterval?
        var cpuCapW: Int?

        mutating func clearCap() {
            overSince = nil
            recoveredSince = nil
            cpuCapW = nil
        }

        mutating func smoothCpu(_ watts: Double, sampleAt: TimeInterval) -> Bool {
            if let lastSampleAt {
                let dt = sampleAt - lastSampleAt
                guard dt != 0 else { return false }
                if let cpuW, (0...3).contains(dt) {
                    self.cpuW = cpuW + (1 - exp(-dt / 3)) * (watts - cpuW)
                    self.lastSampleAt = sampleAt
                    return true
                }
                clearCap()
            }
            cpuW = watts
            lastSampleAt = sampleAt
            return true
        }

        mutating func updateCap(at sampleAt: TimeInterval, combinedW: Double, gpuW: Double,
                                budgetW: Double, gpuActive: Bool, floorW: Int, baseW: Int) {
            let headroom = budgetW - gpuW
            let target = min(baseW, max(floorW, Int(headroom.rounded(.down))))
            if cpuCapW != nil {
                // The trim itself lowers measured CPU watts. Release on recovered GPU headroom.
                if gpuW <= 23 || headroom >= Double(baseW) {
                    if recoveredSince == nil { recoveredSince = sampleAt }
                    if let recoveredSince, sampleAt - recoveredSince >= 7 { clearCap() }
                } else {
                    recoveredSince = nil
                    cpuCapW = target
                }
            } else if gpuActive, combinedW > budgetW + 5, target < baseW {
                if overSince == nil { overSince = sampleAt }
                if let overSince, sampleAt - overSince >= 4 { cpuCapW = target }
            } else {
                overSince = nil
            }
        }
    }

    private var regime: CooperativeRegime = .disabled
    private var regimeSince: Date?
    private var cooledSince: Date?
    private var previous: (date: Date, cpu: Double?, gpu: Double?)?
    private var fanEMA = (cpu: 0.0, gpu: 0.0)
    private var gpuPowerLiftRPM = 0.0
    private var usingGpuPower = false
    private var budgetProfileID: String?
    private var powerBudget = PowerBudget()
    private var needsBudgetRestore = false
    private var lastSmuAttemptAt: Date?
    private var firstSaturatedWrite = false
    public private(set) var lastSmuApplyAt: Date?
    public private(set) var smuAdjustmentCount = 0

    public init() {}

    public mutating func reset() {
        regime = .disabled
        regimeSince = nil
        cooledSince = nil
        previous = nil
        fanEMA = (0, 0)
        gpuPowerLiftRPM = 0
        usingGpuPower = false
        budgetProfileID = nil
        powerBudget = .init()
        needsBudgetRestore = false
        lastSmuAttemptAt = nil
        firstSaturatedWrite = false
    }

    public mutating func recordSmuApply(at now: Date) {
        noteSmuWrite(at: now)
        lastSmuApplyAt = now
        smuAdjustmentCount += 1
    }

    public mutating func noteSmuWrite(at now: Date) { lastSmuAttemptAt = now }

    /// A mode handoff restores the exact profile, including a final step inside the normal deadband.
    public mutating func restoreBaseProfile(_ base: SmuLimits, from applied: SmuLimits, now: Date) -> SmuLimits? {
        var target = base.clamped
        target.useAllCoreCO(applied.coAll)
        target.ccdOffsets = applied.ccdOffsets
        target.biosCoTakeover = applied.biosCoTakeover
        return adjustment(toward: target, from: applied.clamped, now: now, exactRestore: true)
    }

    public mutating func step(_ input: CooperativeInput, allowSmuWrite: Bool = true) -> CooperativeDecision {
        let config = input.config.clamped
        let cpu = input.ecCpuC
        let gpu = input.effectiveGpuC
        let skin = input.ecCpuSkinC
        let oldRegime = regime
        let oldSample = previous
        let dt = oldSample.map { input.now.timeIntervalSince($0.date) } ?? 0
        let cpuSlope = Self.slope(cpu, oldSample?.cpu, seconds: dt)
        let gpuSlope = Self.slope(gpu, oldSample?.gpu, seconds: dt)
        previous = (input.now, cpu, gpu)
        let gpuWatts = input.gpuPowerW.flatMap {
            input.gpuPowerFresh && SensorSanitizer.gpuPowerRange.contains($0) ? $0 : nil
        }
        let sustainedGpuW = input.gpuPowerAvgW.flatMap { SensorSanitizer.gpuPowerRange.contains($0) ? $0 : nil }
            ?? gpuWatts
        let gpuLimitW = input.gpuPowerLimitW.flatMap { SensorSanitizer.gpuPowerLimitRange.contains($0) ? $0 : nil }
            ?? 115
        let powerLoad = gpuWatts.map {
            Self.gpuPowerLoad(instantW: $0, sustainedW: sustainedGpuW ?? $0, limitW: gpuLimitW,
                              input: input, wasActive: regime == .gpuHeavy || regime == .combinedLoad)
        }
        if usingGpuPower != (gpuWatts != nil) {
            usingGpuPower = gpuWatts != nil
            regimeSince = nil
        }
        if budgetProfileID != input.profile.id {
            budgetProfileID = input.profile.id
            powerBudget = .init()
        }

        var status = CooperativeStatus(enabled: config.enabled, policy: config.policy,
                                       lastSmuApplyAt: lastSmuApplyAt, smuAdjustmentCount: smuAdjustmentCount)
        let base = input.profile.cpuTuning?.clamped
        if !config.enabled {
            transition(to: .disabled, now: input.now)
        } else if input.observeOnly || input.profile.isFactoryAuto || input.autoCoBusy
                    || input.smuTrialActive || input.smuInhibited || base == nil {
            transition(to: .suspended, now: input.now)
        } else if input.powerSource == .battery {
            transition(to: .battery, now: input.now)
        } else if let base {
            classify(input, config: config, base: base, gpuSlope: gpuSlope, powerLoad: powerLoad)
        }
        status.regime = regime
        status.baseCpuStapmW = base?.stapmW
        status.cpuTempSlopeCPerSec = cpuSlope
        status.gpuTempSlopeCPerSec = gpuSlope
        if let base, case .ac = input.powerSource, regime != .disabled, regime != .suspended {
            status.combinedPowerBudgetW = min(175, Double(base.stapmW) + gpuLimitW * 0.85)
        }
        let sampleAt = input.gpuPowerSampleAt ?? input.now.timeIntervalSinceReferenceDate
        if let gpuWatts, let cpuW = input.cpuPackagePowerW, SensorSanitizer.packagePowerRange.contains(cpuW),
           sampleAt.isFinite {
            let isNewSample = powerBudget.smoothCpu(cpuW, sampleAt: sampleAt)
            let sustainedW = sustainedGpuW ?? gpuWatts
            let combinedW = (powerBudget.cpuW ?? cpuW) + sustainedW
            status.combinedPowerW = combinedW
            if let budget = status.combinedPowerBudgetW {
                status.combinedPowerHeadroomW = budget - combinedW
                if regime == .thermalSaturated || input.isEmergency {
                    powerBudget.clearCap()
                } else if isNewSample, let base {
                    powerBudget.updateCap(at: sampleAt, combinedW: combinedW, gpuW: sustainedW,
                                          budgetW: budget, gpuActive: powerLoad == true,
                                          floorW: Self.crossFloor(input, config: config, base: base),
                                          baseW: base.stapmW)
                }
            } else {
                powerBudget.clearCap()
            }
        } else {
            powerBudget = .init()
        }

        let zero = FanRPM(0, 0)
        guard let base, regime != .disabled, regime != .suspended else {
            fanEMA = (0, 0)
            gpuPowerLiftRPM = 0
            needsBudgetRestore = false
            if regime == .suspended { status.reason = "协作控制暂停，等待风扇与 CPU 调校可用" }
            let wasActive = oldRegime != .disabled && oldRegime != .suspended
            return .init(status: status, recommendedSmuLimits: nil, feedforwardRPM: zero,
                         sharedHeatsinkDeltaOverrideRPM: nil, shouldRestoreBaseProfile: wasActive)
        }

        let activePState = input.gpuPState.map { (0...3).contains($0) } ?? false
        let gpuPressure = Self.unit(((gpu ?? 58) - 58) / 27
            + (activePState && gpuWatts == nil ? 0.15 : 0) + min(0.2, max(0, gpuSlope) * 0.06))
        let skinPressure = Self.unit(((skin ?? config.skinTempTargetC - 4) - config.skinTempTargetC + 4) / 8)
        let crossFloor = Self.crossFloor(input, config: config, base: base)
        let fanCap = Double(config.maxFanFeedforwardRPM)
        // RM RUSD clock throttle reasons 5 and 6 are software and hardware thermal slowdown.
        let gpuThermallyThrottled = gpuWatts != nil && (input.gpuThrottleReasons ?? 0) & 0x60 != 0
        var target = base
        var desiredFan = (cpu: 0.0, gpu: 0.0)
        var sharedDelta: Int?

        switch regime {
        case .battery:
            target = Self.scaled(base, stapm: min(base.stapmW, 35))
            target.slowW = min(target.slowW, target.stapmW + 10)
            target.fastW = min(target.fastW, target.slowW + 15)
            status.reason = "电池供电，限制 CPU 持续与瞬时功耗"
        case .thermalSaturated:
            target = Self.scaled(base, stapm: crossFloor)
            let trim = config.policy == .quietSkin || skinPressure >= 1 ? 4 : 2
            target.tctlC = min(base.tctlC, max(72, base.tctlC - trim))
            desiredFan = (fanCap, fanCap)
            sharedDelta = 300
            status.reason = "散热接近上限，降低 CPU 功耗并加强双风扇散热"
        case .combinedLoad:
            let pressure = Self.unit(Self.gain(config.policy) * gpuPressure + 0.5 * skinPressure)
            let trim = Int((Double(base.stapmW - crossFloor) * pressure).rounded())
            target = Self.scaled(base, stapm: base.stapmW - trim)
            let cooling = max(gpuPressure, skinPressure) * fanCap
            desiredFan = (0.85 * cooling, cooling)
            sharedDelta = 300
            status.reason = "CPU 与 GPU 同时重载，按温度分配散热余量"
        case .gpuHeavy:
            if gpuWatts == nil {
                target.slowW = min(base.slowW, base.stapmW + 10)
                target.fastW = min(base.fastW, base.stapmW + 20)
            }
            if gpuSlope > 0 || (gpu ?? 0) >= 68 {
                let cooling = max(0.15, gpuPressure) * fanCap
                desiredFan = (0.7 * cooling, cooling)
            }
            status.reason = gpuWatts == nil ? "GPU 重载，收敛 CPU 瞬时功耗" : "GPU 重载，功耗前馈散热"
        case .cpuHeavy:
            if let skin, skin > config.skinTempTargetC + 1.5 {
                let trim = min(10, 5 + Int(min(5, (skin - config.skinTempTargetC - 1.5) * 2)))
                target = Self.scaled(base, stapm: min(base.stapmW, max(config.minCpuStapmW, base.stapmW - trim)))
            }
            let cooling = Self.unit(cpuSlope / 4) * fanCap * 0.35
            desiredFan = (cooling, cooling * 0.6)
            status.reason = "CPU 重载，优先保留 CPU 功耗"
        case .idle:
            status.reason = "负载较轻，使用场景默认功耗"
        case .disabled, .suspended:
            break
        }

        if let cap = powerBudget.cpuCapW, cap < target.stapmW {
            let budgetTarget = Self.scaled(base, stapm: cap)
            target.stapmW = budgetTarget.stapmW
            target.slowW = min(target.slowW, budgetTarget.slowW)
            target.fastW = min(target.fastW, budgetTarget.fastW)
            status.reason = "CPU 与 GPU 持续超出联合功耗预算，降低 CPU 功耗"
            needsBudgetRestore = true
        }

        let fan: FanRPM
        if input.isEmergency || input.isTurboBlast || input.isManualFan || regime == .battery {
            fanEMA = (0, 0)
            gpuPowerLiftRPM = 0
            fan = zero
            sharedDelta = nil
        } else {
            if let gpuWatts {
                let requestedLift = Self.unit((gpuWatts - 22) / max(1, gpuLimitW - 22)) * fanCap
                let decay = exp(-max(0, min(10, dt)) / 3)
                let lift = requestedLift + (gpuPowerLiftRPM - requestedLift) * decay
                gpuPowerLiftRPM = min(fanCap, max(requestedLift, lift))
                if gpuPowerLiftRPM < 0.5 { gpuPowerLiftRPM = 0 }
            } else {
                gpuPowerLiftRPM = 0
            }
            if gpuThermallyThrottled {
                desiredFan.cpu = max(desiredFan.cpu, fanCap * 0.14)
                desiredFan.gpu = max(desiredFan.gpu, fanCap * 0.2)
            }
            if regime == .thermalSaturated {
                fanEMA = desiredFan
            } else if regime == .idle && !gpuThermallyThrottled {
                fanEMA = (0, 0)
            } else {
                fanEMA.cpu = Self.ema(fanEMA.cpu, toward: desiredFan.cpu)
                fanEMA.gpu = Self.ema(fanEMA.gpu, toward: desiredFan.gpu)
            }
            let cpuFan = Int(min(fanCap, max(fanEMA.cpu, 0.7 * gpuPowerLiftRPM)).rounded())
            let gpuFan = Int(min(fanCap, max(fanEMA.gpu, gpuPowerLiftRPM)).rounded())
            fan = input.profile.smoothing.cpuFanIndex == 0 ? .init(cpuFan, gpuFan) : .init(gpuFan, cpuFan)
        }
        status.gpuPowerFeedforwardRPM = Int(gpuPowerLiftRPM.rounded())
        if regime != .battery { status.gpuControlSource = gpuWatts == nil ? "thermal" : "power" }
        status.targetCpuStapmW = target.stapmW
        status.targetCpuSlowW = target.slowW
        status.targetCpuFastW = target.fastW
        status.targetCpuTctlC = target.tctlC
        status.cpuPowerShiftW = target.stapmW - base.stapmW
        status.fan1FeedforwardRPM = fan.fan1
        status.fan2FeedforwardRPM = fan.fan2
        status.effectiveSharedDeltaRPM = sharedDelta.map { min($0, input.profile.smoothing.sharedHeatsinkDeltaRPM) }
        status.gpuThermalPressure = gpuPressure
        status.skinThermalPressure = skinPressure

        let applied = input.currentAppliedSmu?.clamped ?? base
        var recommendation: SmuLimits?
        if allowSmuWrite {
            if needsBudgetRestore && target == base {
                if applied.stapmW == base.stapmW && applied.slowW == base.slowW
                    && applied.fastW == base.fastW && applied.tctlC == base.tctlC {
                    needsBudgetRestore = false
                } else {
                    recommendation = restoreBaseProfile(base, from: applied, now: input.now)
                }
            } else {
                recommendation = adjustment(toward: target, from: applied, now: input.now)
            }
        }
        return .init(status: status, recommendedSmuLimits: recommendation, feedforwardRPM: fan,
                     sharedHeatsinkDeltaOverrideRPM: sharedDelta, shouldRestoreBaseProfile: false)
    }

    private mutating func classify(_ input: CooperativeInput, config: CooperativeConfig, base: SmuLimits,
                                   gpuSlope: Double, powerLoad: Bool?) {
        let now = input.now
        let cpu = input.ecCpuC ?? -.infinity
        let gpu = input.effectiveGpuC ?? -.infinity
        let skin = input.ecCpuSkinC ?? -.infinity
        let limit = Double(base.tctlC)
        let hotSkin = config.skinTempTargetC + 4
        if (cpu >= limit - 2 && gpu >= 78) || skin >= hotSkin || gpu >= 84 {
            cooledSince = nil
            transition(to: .thermalSaturated, now: now)
            return
        }
        if regime == .thermalSaturated {
            let stillHot = (cpu >= limit - 5 && gpu >= 75) || skin >= hotSkin - 3 || gpu >= 81
            if stillHot || input.ecCpuC == nil || input.effectiveGpuC == nil {
                cooledSince = nil
                return
            }
            if cooledSince == nil { cooledSince = now }
            guard let cooledSince, now.timeIntervalSince(cooledSince) >= 6 else { return }
        } else if regime != .disabled && regime != .suspended,
                  let regimeSince, now.timeIntervalSince(regimeSince) < 4 {
            return
        }

        let wasCPUActive = regime == .cpuHeavy || regime == .combinedLoad
        let wasGPUActive = regime == .gpuHeavy || regime == .combinedLoad
        let watts = input.cpuPackagePowerW ?? 0
        let cpuActive = watts >= (wasCPUActive ? 24 : 28) || cpu >= (wasCPUActive ? 68 : 70)
        let gpuHot = gpu >= (wasGPUActive ? 62 : 65)
        let gpuRising = gpuSlope >= (wasGPUActive ? 0.4 : 0.8)
        let activePState = input.gpuPState.map { (0...3).contains($0) } ?? false
        let gpuActive = powerLoad.map { $0 || gpuHot || (gpu >= 60 && gpuRising) }
            ?? (activePState || gpuHot || gpuRising)
        let next: CooperativeRegime
        if gpuActive {
            next = cpuActive ? .combinedLoad : .gpuHeavy
        } else if cpuActive {
            next = .cpuHeavy
        } else {
            next = .idle
        }
        transition(to: next, now: now)
    }

    private static func gpuPowerLoad(instantW: Double, sustainedW: Double, limitW: Double,
                                     input: CooperativeInput, wasActive: Bool) -> Bool {
        guard instantW > 22 else { return false }
        if wasActive { return sustainedW >= 23 }
        if sustainedW >= max(30, 0.25 * limitW) { return true }
        let highUtilization = input.gpuUtilPct.map { (60...100).contains($0) } ?? false
        let activePState = input.gpuPState.map { (0...3).contains($0) } ?? false
        return sustainedW >= 25 && (highUtilization || (activePState && (input.effectiveGpuC ?? 0) >= 60))
    }

    private static func crossFloor(_ input: CooperativeInput, config: CooperativeConfig, base: SmuLimits) -> Int {
        let crossSpl = input.ecCrossSplW.flatMap { (20...65).contains($0) ? $0 : nil } ?? 35
        return min(base.stapmW, max(config.minCpuStapmW, crossSpl))
    }

    private mutating func transition(to next: CooperativeRegime, now: Date) {
        guard regime != next else { return }
        regime = next
        regimeSince = now
        cooledSince = nil
        firstSaturatedWrite = next == .thermalSaturated
    }

    private mutating func adjustment(toward target: SmuLimits, from applied: SmuLimits, now: Date,
                                     exactRestore: Bool = false) -> SmuLimits? {
        let cooldown: TimeInterval = firstSaturatedWrite && !exactRestore ? 3 : 5
        if let lastSmuAttemptAt, now.timeIntervalSince(lastSmuAttemptAt) < cooldown { return nil }
        let outsideDeadband = abs(target.stapmW - applied.stapmW) >= 3 || abs(target.slowW - applied.slowW) >= 4
            || abs(target.fastW - applied.fastW) >= 5 || abs(target.tctlC - applied.tctlC) >= 2
        guard exactRestore ? target != applied : outsideDeadband else { return nil }
        func slew(_ desired: Int, _ current: Int) -> Int {
            min(current + 8, max(current - 15, desired))
        }
        var step = target
        step.stapmW = slew(target.stapmW, applied.stapmW)
        step.slowW = slew(target.slowW, applied.slowW)
        step.fastW = slew(target.fastW, applied.fastW)
        lastSmuAttemptAt = now
        if !exactRestore { firstSaturatedWrite = false }
        return step
    }

    private static func scaled(_ base: SmuLimits, stapm: Int) -> SmuLimits {
        let ratio = Double(stapm) / Double(base.stapmW)
        var tuning = base
        tuning.stapmW = stapm
        tuning.slowW = max(stapm, Int((Double(base.slowW) * ratio).rounded()))
        tuning.fastW = max(tuning.slowW, Int((Double(base.fastW) * ratio).rounded()))
        return tuning
    }

    private static func gain(_ policy: CooperativePolicy) -> Double {
        switch policy {
        case .gpuPriority: 0.90
        case .quietSkin: 0.80
        case .balanced: 0.65
        case .cpuPriority: 0.35
        }
    }

    private static func slope(_ current: Double?, _ previous: Double?, seconds: TimeInterval) -> Double {
        guard let current, let previous, current.isFinite, previous.isFinite, (0.1...10).contains(seconds)
        else { return 0 }
        return (current - previous) / seconds
    }

    private static func unit(_ value: Double) -> Double { min(1, max(0, value)) }

    private static func ema(_ old: Double, toward target: Double) -> Double {
        old + (target > old ? 0.45 : 0.12) * (target - old)
    }
}
