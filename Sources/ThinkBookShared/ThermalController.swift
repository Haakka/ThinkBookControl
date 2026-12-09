import CThinkBookABI
import Foundation

public struct ThermalSample: Sendable {
    public var now: TimeInterval
    public var ecCpuC: Double?
    public var ecGpuC: Double?
    public var nvrmGpuC: Double?
    public var measuredRPM: (Int?, Int?)
    public var fullSpeed: Bool
    public var driverFlags: UInt32
    public var feedforwardRPM: FanRPM
    public var sharedHeatsinkDeltaOverrideRPM: Int?
    public var countsTowardWarmup: Bool

    public init(now: TimeInterval, ecCpuC: Double?, ecGpuC: Double?, nvrmGpuC: Double? = nil,
                measuredRPM: (Int?, Int?) = (nil, nil), fullSpeed: Bool = false, driverFlags: UInt32 = 0,
                feedforwardRPM: FanRPM = .init(0, 0), sharedHeatsinkDeltaOverrideRPM: Int? = nil,
                countsTowardWarmup: Bool = true) {
        self.now = now
        self.ecCpuC = ecCpuC
        self.ecGpuC = ecGpuC
        self.nvrmGpuC = nvrmGpuC
        self.measuredRPM = measuredRPM
        self.fullSpeed = fullSpeed
        self.driverFlags = driverFlags
        self.feedforwardRPM = feedforwardRPM
        self.sharedHeatsinkDeltaOverrideRPM = sharedHeatsinkDeltaOverrideRPM
        self.countsTowardWarmup = countsTowardWarmup
    }

    public var effectiveGpuC: Double? {
        if let ecGpuC, let nvrmGpuC { return max(ecGpuC, nvrmGpuC) }
        return ecGpuC ?? nvrmGpuC
    }
}

public struct ThermalDecision: Equatable, Sendable {
    public var action: FanControlAction
    public var targets: FanRPM
    public var reason: String
    public var effectiveCpuC: Double?
    public var effectiveGpuC: Double?
    public var thermalFuseActive: Bool
}

public struct ThermalController: Sendable {
    private static let originalCPU: [FanCurvePoint] = [
        .init(45, 2000), .init(55, 2300), .init(65, 2900), .init(72, 3500),
        .init(78, 4100), .init(84, 4700), .init(90, 5500),
    ]
    private static let originalGPU: [FanCurvePoint] = [
        .init(45, 2000), .init(55, 2300), .init(65, 3000), .init(72, 3700),
        .init(78, 4300), .init(84, 4900), .init(90, 5500),
    ]

    public private(set) var limits: FanLimits
    public private(set) var smoothing: FanSmoothingConfig
    public private(set) var faultLatched: String?
    public private(set) var adminRevoked = false
    public var observeOnly: Bool
    private var isFactoryAuto = false

    private var cpuCurve: [FanCurvePoint]
    private var gpuCurve: [FanCurvePoint]
    private var freshStreak = 0
    private var currentTargets: [Int]?
    private var lastTick: TimeInterval?
    private var belowHysteresisSince: [TimeInterval?] = [nil, nil]
    private var peakTempForTarget = [0.0, 0.0]
    private var lastIncrease = [0.0, 0.0]
    private var mismatchSince: [TimeInterval?] = [nil, nil]
    private var manualDeadline: TimeInterval?
    private var turboDeadline: TimeInterval?
    public private(set) var manualFan: ManualFanOverride?
    public private(set) var turboBlast: TurboBlastState?
    private var fixedCoolingWasActive = false
    private var directCooldown = [false, false]
    private var lastFeedforward = FanRPM(0, 0)
    private var lastSharedDelta: Int?
    private var rampCredit = [0.0, 0.0]

    public init(limits: FanLimits = .reference, smoothing: FanSmoothingConfig = .init(), observeOnly: Bool = false) {
        self.limits = limits
        self.smoothing = smoothing
        self.observeOnly = observeOnly
        self.cpuCurve = Self.originalCPU
        self.gpuCurve = Self.originalGPU
    }

    public mutating func configure(profile: ScenarioProfile, limits: FanLimits) {
        let needsWarmup = self.limits != limits || smoothing.cpuFanIndex != profile.smoothing.cpuFanIndex
        let newCpuCurve = profile.cpuCurve.sorted { $0.tempC < $1.tempC }
        let newGpuCurve = profile.gpuCurve.sorted { $0.tempC < $1.tempC }
        let curveChanged = cpuCurve != newCpuCurve || gpuCurve != newGpuCurve
        self.limits = limits
        smoothing = profile.smoothing
        isFactoryAuto = profile.isFactoryAuto
        cpuCurve = newCpuCurve
        gpuCurve = newGpuCurve
        if needsWarmup {
            resetControlState()
        } else if curveChanged && currentTargets != nil {
            // An explicit curve change can lower RPM at a steady temperature.
            directCooldown = [true, true]
            belowHysteresisSince = [nil, nil]
        }
    }

    public mutating func resetControlState() {
        freshStreak = 0
        currentTargets = nil
        lastTick = nil
        belowHysteresisSince = [nil, nil]
        peakTempForTarget = [0, 0]
        mismatchSince = [nil, nil]
        lastIncrease = [0, 0]
        fixedCoolingWasActive = false
        directCooldown = [false, false]
        lastFeedforward = .init(0, 0)
        lastSharedDelta = nil
        rampCredit = [0, 0]
    }

    @discardableResult
    public mutating func clearFaultLatch(sensorsHealthy: Bool) -> Bool {
        guard sensorsHealthy else { return faultLatched == nil }
        faultLatched = nil
        mismatchSince = [nil, nil]
        return true
    }

    public func isEmergency(_ sample: ThermalSample) -> Bool {
        (sample.ecCpuC ?? -.infinity) >= min(96, smoothing.emergencyTempC)
            || (sample.effectiveGpuC ?? -.infinity) >= min(94, smoothing.emergencyTempC)
    }

    public mutating func markAdminRevoked() {
        adminRevoked = true
        resetControlState()
    }

    public mutating func setManualFan(_ rpm: FanRPM, seconds: TimeInterval? = nil,
                                      now: TimeInterval, date: Date = Date()) {
        manualDeadline = seconds.map { now + $0 }
        manualFan = .init(fan1RPM: rpm.fan1, fan2RPM: rpm.fan2, expiresAt: seconds.map { date.addingTimeInterval($0) })
    }

    public mutating func clearManualFan() {
        manualFan = nil
        manualDeadline = nil
    }

    public mutating func triggerTurboBlast(seconds: TimeInterval = TurboBlastState.defaultDuration,
                                           now: TimeInterval, date: Date = Date()) {
        turboDeadline = now + seconds
        turboBlast = .init(expiresAt: date.addingTimeInterval(seconds))
    }

    public mutating func cancelTurboBlast() {
        turboBlast = nil
        turboDeadline = nil
    }

    public mutating func expireOverrides(now: TimeInterval) {
        if let manualDeadline, now >= manualDeadline { clearManualFan() }
        if let turboDeadline, now >= turboDeadline { cancelTurboBlast() }
    }

    public mutating func step(_ sample: ThermalSample) -> ThermalDecision {
        let now = sample.now
        let dt = lastTick.map { max(0.1, min(5, now - $0)) } ?? 1
        lastTick = now
        expireOverrides(now: now)

        let measured = [sample.measuredRPM.0, sample.measuredRPM.1]
        let effectiveGPU = sample.effectiveGpuC
        let manual = manualFan
        let fuse = manual != nil && ((sample.ecCpuC ?? -.infinity) >= 92 || (effectiveGPU ?? -.infinity) >= 88)
        func decision(_ action: FanControlAction, _ reason: String, _ targets: [Int] = [0, 0],
                      ecGPUOnly: Bool = false) -> ThermalDecision {
            .init(action: action, targets: .init(targets[0], targets[1]), reason: reason,
                  effectiveCpuC: sample.ecCpuC, effectiveGpuC: ecGPUOnly ? sample.ecGpuC : effectiveGPU,
                  thermalFuseActive: fuse)
        }

        if observeOnly { return decision(.observe, "observe-only mode") }
        if isFactoryAuto { return decision(.observe, "factory EC control") }
        if adminRevoked || sample.driverFlags & UInt32(kFanStateAdminRevoked) != 0 {
            markAdminRevoked()
            return decision(.observe, "admin-revoked sticky auto", ecGPUOnly: true)
        }
        if let faultLatched {
            resetControlState()
            return decision(.observe, "fault latched: \(faultLatched)", ecGPUOnly: true)
        }
        if sample.fullSpeed || sample.driverFlags & UInt32(kFanStateFullSpeedBlocked) != 0 {
            resetControlState()
            return decision(.releaseAuto, "firmware full-speed active", ecGPUOnly: true)
        }
        if sample.driverFlags & UInt32(kFanStateOffline | kFanStateRestorePending) != 0 {
            resetControlState()
            return decision(.observe, "driver offline or restore pending", ecGPUOnly: true)
        }
        guard let cpu = sample.ecCpuC, sample.ecGpuC != nil, let gpu = effectiveGPU else {
            resetControlState()
            return decision(.releaseAuto, "missing EC primary temp sensor", ecGPUOnly: true)
        }
        if sample.countsTowardWarmup {
            freshStreak = min(smoothing.startupFreshSamples, freshStreak + 1)
        }
        let isEmergency = isEmergency(sample)
        if !isEmergency && freshStreak < smoothing.startupFreshSamples {
            return decision(.observe, "warming up samples (\(freshStreak)/\(smoothing.startupFreshSamples))")
        }

        if let currentTargets {
            for index in 0..<2 {
                guard let rpm = measured[index] else {
                    mismatchSince[index] = nil
                    continue
                }
                if rpm + smoothing.tachMismatchRPM < currentTargets[index] {
                    guard now - lastIncrease[index] >= smoothing.tachSpinupGraceSec else { continue }
                    if let started = mismatchSince[index] {
                        if now - started >= smoothing.tachMismatchSec {
                            let duration = String(format: "%.0f", smoothing.tachMismatchSec)
                            let fault = "fan\(index + 1) tach \(rpm) < target \(currentTargets[index]) for \(duration)s"
                            faultLatched = fault
                            resetControlState()
                            return decision(.releaseAuto, fault)
                        }
                    } else { mismatchSince[index] = now }
                } else { mismatchSince[index] = nil }
            }
        }

        let maximum = limits.maximum.values
        let hot = max(cpu, gpu)
        if isEmergency {
            for index in maximum.indices where maximum[index] > (currentTargets?[index] ?? 0) {
                lastIncrease[index] = now
            }
            currentTargets = maximum
            peakTempForTarget = [hot, hot]
            belowHysteresisSince = [nil, nil]
            directCooldown = [false, false]
            rampCredit = [0, 0]
            return decision(.set, "emergency max RPM", maximum)
        }

        var fixedTargets: [Int]?
        var fixedReason = "turbo blast"
        if turboBlast != nil {
            fixedTargets = maximum
        } else if let manual {
            let requested = [manual.fan1RPM, manual.fan2RPM]
            fixedTargets = requested.indices.map { index in
                let fastCoolingFloor = quantize(Double(maximum[index]) * 0.90, at: index)
                let requestedRPM = quantize(Double(requested[index]), at: index)
                return fuse ? max(requestedRPM, fastCoolingFloor, currentTargets?[index] ?? 0) : requestedRPM
            }
            fixedReason = fuse ? "manual thermal fuse" : "manual fixed RPM"
        }
        if let targets = fixedTargets {
            for index in targets.indices where targets[index] > (currentTargets?[index] ?? measured[index] ?? 0) {
                lastIncrease[index] = now
            }
            currentTargets = targets
            fixedCoolingWasActive = true
            rampCredit = [0, 0]
            return decision(.set, fixedReason, targets)
        }

        let cpuIndex = smoothing.cpuFanIndex
        let gpuIndex = 1 - cpuIndex
        var raw = [0.0, 0.0]
        let feedforward = sample.feedforwardRPM.values
        raw[cpuIndex] = interpolate(cpu, curve: cpuCurve, at: cpuIndex) + Double(max(0, feedforward[cpuIndex]))
        raw[gpuIndex] = interpolate(gpu, curve: gpuCurve, at: gpuIndex) + Double(max(0, feedforward[gpuIndex]))
        raw = raw.indices.map { min(raw[$0], Double(maximum[$0])) }
        let own = raw
        let sharedDelta = min(smoothing.sharedHeatsinkDeltaRPM, max(0, sample.sharedHeatsinkDeltaOverrideRPM
            ?? smoothing.sharedHeatsinkDeltaRPM))
        let delta = Double(sharedDelta)
        raw[0] = max(raw[0], raw[1] - delta)
        raw[1] = max(raw[1], raw[0] - delta)
        let desired = raw.indices.map { quantize(raw[$0], at: $0) }
        let governor = raw.indices.map { index in raw[index] > own[index] ? hot : (index == cpuIndex ? cpu : gpu) }

        let feedforwardReduced = zip(feedforward, lastFeedforward.values).contains { $0 < $1 }
        let sharedDeltaRelaxed = lastSharedDelta.map { sharedDelta > $0 } ?? false
        if feedforwardReduced || sharedDeltaRelaxed {
            // Let a cooperative RPM boost ramp away even when temperatures stay flat.
            directCooldown = [true, true]
        }
        lastFeedforward = sample.feedforwardRPM
        lastSharedDelta = sharedDelta

        let returningFromOverride = fixedCoolingWasActive
        if returningFromOverride {
            fixedCoolingWasActive = false
            // Expiry requests a return to the curve. Allow cooldown to start immediately
            // from the last commanded RPM while preserving the normal per-tick down limit.
            directCooldown = [true, true]
            belowHysteresisSince = [nil, nil]
            mismatchSince = [nil, nil]
        }

        guard let currentTargets else {
            let maxUp = smoothing.maxRampUpRPMPerSec * dt
            var targets = desired
            for index in desired.indices {
                let base = measured[index] ?? desired[index]
                if desired[index] > base {
                    let ceiling = Double(base) + maxUp
                    if ceiling < Double(desired[index]) {
                        targets[index] = quantize(floor(ceiling / 100) * 100, at: index)
                    }
                    lastIncrease[index] = now
                }
                peakTempForTarget[index] = governor[index]
            }
            self.currentTargets = targets
            return decision(.set, "initial active ramp", targets)
        }

        var next = currentTargets
        for index in next.indices {
            let current = currentTargets[index]
            let target = desired[index]
            let temp = governor[index]
            if target > current {
                // Keep the first curve step on expiry of a fixed override.
                let elapsed = returningFromOverride && feedforward[index] == 0
                    ? max(dt, 100 / smoothing.maxRampUpRPMPerSec) : dt
                next[index] = ramp(from: current, to: target, dt: elapsed, at: index)
                peakTempForTarget[index] = max(peakTempForTarget[index], temp)
                belowHysteresisSince[index] = nil
                if next[index] > current { lastIncrease[index] = now }
                directCooldown[index] = false
            } else if target < current
                        && (directCooldown[index] || temp <= peakTempForTarget[index] - smoothing.hysteresisC) {
                let belowSince = belowHysteresisSince[index] ?? now
                if directCooldown[index]
                    || (belowHysteresisSince[index] != nil && now - belowSince >= smoothing.fallDelaySec) {
                    next[index] = ramp(from: current, to: target, dt: dt, at: index)
                    if next[index] <= target {
                        peakTempForTarget[index] = temp
                        belowHysteresisSince[index] = nil
                        directCooldown[index] = false
                    }
                } else {
                    belowHysteresisSince[index] = belowSince
                    rampCredit[index] = 0
                }
            } else {
                belowHysteresisSince[index] = nil
                directCooldown[index] = false
                rampCredit[index] = 0
            }
        }
        self.currentTargets = next
        return decision(.set, "active closed-loop", next)
    }

    private mutating func ramp(from current: Int, to target: Int, dt: TimeInterval, at index: Int) -> Int {
        let rising = target > current
        let rate = rising ? smoothing.maxRampUpRPMPerSec : smoothing.maxRampDownRPMPerSec
        let credit = rising ? max(0, rampCredit[index]) : max(0, -rampCredit[index])
        let allowance = rate * dt + credit
        let next: Int
        if Double(abs(target - current)) <= allowance {
            next = target
        } else if rising {
            next = max(current, Int(floor((Double(current) + allowance) / 100)) * 100)
        } else {
            next = min(current, Int(ceil((Double(current) - allowance) / 100)) * 100)
        }
        // Carry time only when a ramp limit is too small to issue a whole hardware step.
        rampCredit[index] = next == current ? (rising ? allowance : -allowance) : 0
        return next
    }

    private func quantize(_ rpm: Double, at index: Int) -> Int {
        let rounded = Int(floor((rpm + 50) / 100) * 100)
        return max(limits.minimum.values[index], min(limits.maximum.values[index], rounded))
    }

    private func interpolate(_ temp: Double, curve: [FanCurvePoint], at index: Int) -> Double {
        let minimum = Double(limits.minimum.values[index])
        let maximum = Double(limits.maximum.values[index])
        guard let first = curve.first, let last = curve.last else { return minimum }
        var rpm = Double(last.rpm)
        if temp <= first.tempC {
            rpm = Double(first.rpm)
        } else if temp < last.tempC {
            for (lower, upper) in zip(curve, curve.dropFirst()) where lower.tempC <= temp && temp <= upper.tempC {
                let fraction = (temp - lower.tempC) / max(1, upper.tempC - lower.tempC)
                rpm = Double(lower.rpm) + fraction * Double(upper.rpm - lower.rpm)
                break
            }
        }
        return max(minimum, min(maximum, rpm))
    }
}
