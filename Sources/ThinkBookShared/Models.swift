import Foundation

public struct FanCurvePoint: Codable, Equatable, Sendable {
    public var tempC: Double
    public var rpm: Int

    public init(_ tempC: Double, _ rpm: Int) {
        self.tempC = tempC
        self.rpm = rpm
    }
}

public struct FanSmoothingConfig: Codable, Equatable, Sendable {
    public var startupFreshSamples: Int
    public var staleTimeoutSec: Double
    public var emergencyTempC: Double
    public var hysteresisC: Double
    public var fallDelaySec: Double
    public var maxRampUpRPMPerSec: Double
    public var maxRampDownRPMPerSec: Double
    public var sharedHeatsinkDeltaRPM: Int
    public var tachMismatchRPM: Int
    public var tachMismatchSec: Double
    public var tachSpinupGraceSec: Double
    public var cpuFanIndex: Int

    public init(
        startupFreshSamples: Int = 3, staleTimeoutSec: Double = 3, emergencyTempC: Double = 90,
        hysteresisC: Double = 3, fallDelaySec: Double = 15, maxRampUpRPMPerSec: Double = 600,
        maxRampDownRPMPerSec: Double = 100, sharedHeatsinkDeltaRPM: Int = 600,
        tachMismatchRPM: Int = 800, tachMismatchSec: Double = 5, tachSpinupGraceSec: Double = 6,
        cpuFanIndex: Int = 0
    ) {
        self.startupFreshSamples = startupFreshSamples
        self.staleTimeoutSec = staleTimeoutSec
        self.emergencyTempC = emergencyTempC
        self.hysteresisC = hysteresisC
        self.fallDelaySec = fallDelaySec
        self.maxRampUpRPMPerSec = maxRampUpRPMPerSec
        self.maxRampDownRPMPerSec = maxRampDownRPMPerSec
        self.sharedHeatsinkDeltaRPM = sharedHeatsinkDeltaRPM
        self.tachMismatchRPM = tachMismatchRPM
        self.tachMismatchSec = tachMismatchSec
        self.tachSpinupGraceSec = tachSpinupGraceSec
        self.cpuFanIndex = cpuFanIndex
    }

    public var isValid: Bool {
        startupFreshSamples == 3 && (1...10).contains(staleTimeoutSec)
            && (1...96).contains(emergencyTempC)
            && (0...30).contains(hysteresisC) && (0...120).contains(fallDelaySec)
            && (1...8_000).contains(maxRampUpRPMPerSec) && (1...8_000).contains(maxRampDownRPMPerSec)
            && (0...8_000).contains(sharedHeatsinkDeltaRPM) && (1...8_000).contains(tachMismatchRPM)
            && (1...60).contains(tachMismatchSec) && (0...60).contains(tachSpinupGraceSec)
            && (0...1).contains(cpuFanIndex)
    }
}

public struct CpuTuningConfig: Codable, Equatable, Sendable {
    public var stapmW: Int
    public var slowW: Int
    public var fastW: Int
    public var tctlC: Int
    public var biosCoTakeover: Bool
    private var offset: Int

    public var coAll: Int {
        get { offset }
        set { offset = max(-25, min(0, newValue)) }
    }

    public init(stapmW: Int, slowW: Int, fastW: Int, tctlC: Int, coAll: Int = -15, biosCoTakeover: Bool = false) {
        self.stapmW = stapmW
        self.slowW = slowW
        self.fastW = fastW
        self.tctlC = tctlC
        self.offset = max(-25, min(0, coAll))
        self.biosCoTakeover = biosCoTakeover
    }

    public var clamped: Self {
        let stapm = max(15, min(85, stapmW))
        let slow = max(stapm, min(105, slowW))
        return Self(
            stapmW: stapm, slowW: slow, fastW: max(slow, min(120, fastW)),
            tctlC: max(60, min(95, tctlC)), coAll: coAll, biosCoTakeover: biosCoTakeover
        )
    }

    private enum CodingKeys: String, CodingKey { case stapmW, slowW, fastW, tctlC, coAll, biosCoTakeover }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            stapmW: try values.decode(Int.self, forKey: .stapmW),
            slowW: try values.decode(Int.self, forKey: .slowW),
            fastW: try values.decode(Int.self, forKey: .fastW),
            tctlC: try values.decode(Int.self, forKey: .tctlC),
            coAll: try values.decodeIfPresent(Int.self, forKey: .coAll) ?? -15,
            biosCoTakeover: try values.decodeIfPresent(Bool.self, forKey: .biosCoTakeover) ?? false
        )
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(stapmW, forKey: .stapmW)
        try values.encode(slowW, forKey: .slowW)
        try values.encode(fastW, forKey: .fastW)
        try values.encode(tctlC, forKey: .tctlC)
        try values.encode(coAll, forKey: .coAll)
        try values.encode(biosCoTakeover, forKey: .biosCoTakeover)
    }
}

public struct ScenarioProfile: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var cpuTuning: CpuTuningConfig?
    public var cpuCurve: [FanCurvePoint]
    public var gpuCurve: [FanCurvePoint]
    public var smoothing: FanSmoothingConfig
    public var batteryHz: Int?

    public var isFactoryAuto: Bool { id == Self.auto.id }

    public init(
        id: String, name: String, cpuTuning: CpuTuningConfig?, cpuCurve: [FanCurvePoint],
        gpuCurve: [FanCurvePoint], smoothing: FanSmoothingConfig, batteryHz: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.cpuTuning = cpuTuning
        self.cpuCurve = cpuCurve
        self.gpuCurve = gpuCurve
        self.smoothing = smoothing
        self.batteryHz = batteryHz
    }

    public static func isValidCurve(_ points: [FanCurvePoint]) -> Bool {
        (2...64).contains(points.count)
            && points.allSatisfy { (0...110).contains($0.tempC) && (0...8_000).contains($0.rpm) }
            && zip(points, points.dropFirst()).allSatisfy { $0.tempC < $1.tempC }
    }

    public var isValidManagedProfile: Bool {
        !isFactoryAuto && (1...64).contains(id.utf8.count)
            && id.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
            }
            && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 80
            && cpuTuning != nil && Self.isValidCurve(cpuCurve) && Self.isValidCurve(gpuCurve)
            && smoothing.isValid && (batteryHz.map { [60, 120, 240].contains($0) } ?? true)
    }

    public static let eco = Self(
        id: "eco", name: "省电", cpuTuning: .init(stapmW: 25, slowW: 35, fastW: 45, tctlC: 72),
        cpuCurve: [.init(50, 1500), .init(62, 1800), .init(72, 2200), .init(80, 2800),
                   .init(87, 3600), .init(93, 4500), .init(96, 5500)],
        gpuCurve: [.init(50, 1500), .init(58, 1800), .init(66, 2200), .init(74, 2800),
                   .init(81, 3600), .init(87, 4500), .init(96, 5500)],
        smoothing: .init(emergencyTempC: 96, hysteresisC: 4, fallDelaySec: 12, maxRampUpRPMPerSec: 400),
        batteryHz: 60
    )

    public static let office = Self(
        id: "office", name: "办公", cpuTuning: .init(stapmW: 40, slowW: 50, fastW: 60, tctlC: 78),
        cpuCurve: [.init(52, 1800), .init(64, 2200), .init(74, 2700), .init(82, 3300),
                   .init(88, 3900), .init(93, 4500), .init(96, 5500)],
        gpuCurve: [.init(48, 1800), .init(58, 2200), .init(66, 2800), .init(73, 3400),
                   .init(80, 4000), .init(86, 4600), .init(92, 5500)],
        smoothing: .init(emergencyTempC: 96, hysteresisC: 4, fallDelaySec: 12, maxRampUpRPMPerSec: 400),
        batteryHz: 240
    )

    public static let smart = Self(
        id: "smart", name: "智能", cpuTuning: .init(stapmW: 55, slowW: 65, fastW: 75, tctlC: 82),
        cpuCurve: [.init(50, 1900), .init(60, 2300), .init(70, 2900), .init(78, 3500),
                   .init(85, 4100), .init(91, 4700), .init(96, 5500)],
        gpuCurve: [.init(45, 1900), .init(55, 2400), .init(63, 3000), .init(70, 3600),
                   .init(76, 4200), .init(83, 4800), .init(90, 5500)],
        smoothing: .init(emergencyTempC: 96, fallDelaySec: 10), batteryHz: 240
    )

    public static let beast = Self(
        id: "beast", name: "野兽", cpuTuning: .init(stapmW: 85, slowW: 105, fastW: 120, tctlC: 92),
        cpuCurve: [.init(45, 2400), .init(55, 2900), .init(65, 3600), .init(74, 4300),
                   .init(82, 4800), .init(88, 5200), .init(92, 5500)],
        gpuCurve: [.init(45, 2400), .init(52, 2900), .init(60, 3600), .init(68, 4300),
                   .init(75, 4800), .init(82, 5200), .init(92, 5500)],
        smoothing: .init(emergencyTempC: 96, sharedHeatsinkDeltaRPM: 500), batteryHz: 240
    )

    public static let auto = Self(
        id: "auto", name: "原厂托管", cpuTuning: nil, cpuCurve: [], gpuCurve: [],
        smoothing: .init(emergencyTempC: 96)
    )
    public static let builtIns = [eco, office, smart, beast, auto]
}

public struct ManualFanOverride: Codable, Equatable, Sendable {
    public let fan1RPM: Int
    public let fan2RPM: Int
    public let expiresAt: Date?

    public init(fan1RPM: Int, fan2RPM: Int, expiresAt: Date? = nil) {
        self.fan1RPM = fan1RPM
        self.fan2RPM = fan2RPM
        self.expiresAt = expiresAt
    }
}

public struct TurboBlastState: Codable, Equatable, Sendable {
    public static let defaultDuration: TimeInterval = 60
    public let expiresAt: Date

    public init(expiresAt: Date) {
        self.expiresAt = expiresAt
    }
}

public struct TrialModeState: Codable, Equatable, Sendable {
    public static let duration: TimeInterval = 30
    public let profileID: String
    public let candidate: CpuTuningConfig
    public let previous: CpuTuningConfig
    public let expiresAt: Date

    public init(profileID: String, candidate: CpuTuningConfig, previous: CpuTuningConfig, expiresAt: Date) {
        self.profileID = profileID
        self.candidate = candidate
        self.previous = previous
        self.expiresAt = expiresAt
    }
}

public enum AutoCoProbeMode: String, Codable, CaseIterable, Sendable {
    case quick, deep

    public var candidates: [Int] {
        switch self {
        case .quick: [-10, -15, -20, -25]
        case .deep: [-5, -10, -15, -18, -20, -22, -25]
        }
    }

    public var margin: Int { self == .quick ? 5 : 3 }
    public var singleCoreSeconds: TimeInterval { self == .quick ? 20 : 45 }
    public var allCoreSeconds: TimeInterval { self == .quick ? 25 : 40 }
}

public enum AutoCoProbeStatus: String, Codable, Sendable {
    case idle, running, completed, recoveredAfterReboot, aborted
}

public enum AutoCoProbePhase: String, Codable, Sendable {
    case baseline, singleCorePulse, allCoreThroughput
}

public struct AutoCoStepResult: Codable, Equatable, Sendable {
    public var co: Int
    public var singleCoreScore: Double?
    public var allCoreScore: Double?
    public var meanCpuTempC: Double?
    public var meanFanRPM: Double?
    public var meanPackagePowerW: Double?
    public var performancePerWatt: Double? {
        guard let allCoreScore, let meanPackagePowerW, meanPackagePowerW > 0 else { return nil }
        return allCoreScore / meanPackagePowerW
    }

    public init(
        co: Int, singleCoreScore: Double? = nil, allCoreScore: Double? = nil,
        meanCpuTempC: Double? = nil, meanFanRPM: Double? = nil, meanPackagePowerW: Double? = nil
    ) {
        self.co = co
        self.singleCoreScore = singleCoreScore
        self.allCoreScore = allCoreScore
        self.meanCpuTempC = meanCpuTempC
        self.meanFanRPM = meanFanRPM
        self.meanPackagePowerW = meanPackagePowerW
    }
}

public struct AutoCoProbeState: Codable, Equatable, Sendable {
    public var status: AutoCoProbeStatus = .idle
    public var mode: AutoCoProbeMode?
    public var bootID: String?
    public var phase: AutoCoProbePhase?
    public var candidateCO: Int?
    public var lastPassedCO: Int = 0
    public var failedCO: Int?
    public var recommendedCO: Int?
    public var baseline: AutoCoStepResult?
    public var steps: [AutoCoStepResult] = []
    public var reason: String?
    public var holdCOAtZero: Bool = false

    public init() {}
}

public struct FanRPM: Codable, Equatable, Sendable {
    public var fan1: Int
    public var fan2: Int
    public var values: [Int] { [fan1, fan2] }

    public init(_ fan1: Int, _ fan2: Int) {
        self.fan1 = fan1
        self.fan2 = fan2
    }
}

public struct FanLimits: Codable, Equatable, Sendable {
    public var minimum: FanRPM
    public var maximum: FanRPM

    public init(minimum: FanRPM, maximum: FanRPM) {
        self.minimum = minimum
        self.maximum = maximum
    }

    public static let reference = Self(minimum: .init(1500, 1500), maximum: .init(5500, 5500))
}

public enum FanControlAction: String, Codable, Sendable {
    case set, releaseAuto = "release_auto", observe
}

public struct GpuProcessUsage: Codable, Equatable, Identifiable, Sendable {
    public var id: Int32 { pid }
    public var pid: Int32
    public var gpuUtilPct: Int
    public var memUtilPct: Int
    public var encUtilPct: Int
    public var decUtilPct: Int
    public var maxUtilPct: Int { max(gpuUtilPct, max(memUtilPct, max(encUtilPct, decUtilPct))) }

    public init(pid: Int32, gpuUtilPct: Int, memUtilPct: Int, encUtilPct: Int, decUtilPct: Int) {
        self.pid = pid
        self.gpuUtilPct = gpuUtilPct
        self.memUtilPct = memUtilPct
        self.encUtilPct = encUtilPct
        self.decUtilPct = decUtilPct
    }
}

public struct TelemetrySnapshot: Codable, Equatable, Sendable {
    public var timestamp: Date
    public var profileID: String
    public var observeOnly: Bool
    public var action: FanControlAction = .observe
    public var reason: String = "waiting for first sample"
    public var ecCpuC: Double?
    public var ecGpuC: Double?
    public var ecCpuSkinC: Double?
    public var nvrmGpuC: Double?
    public var effectiveGpuC: Double?
    public var gpuPState: String?
    public var gpuSampleAgeSec: Double?
    public var cpuPackagePowerW: Double?
    public var fan1RPM: Int?
    public var fan2RPM: Int?
    public var requestedRPM: FanRPM = .init(0, 0)
    public var fanLimits: FanLimits?
    public var fullSpeed: Bool = false
    public var thermalFuseActive: Bool = false
    public var faultLatched: String?
    public var adminRevoked: Bool = false
    public var driverFlags: UInt32 = 0
    public var leaseRemainingMs: UInt32 = 0
    public var restoreCount: UInt64 = 0
    public var restoreErrorMask: UInt32 = 0
    public var lastIOReturn: UInt32 = 0
    public var driverError: String?
    public var firmwareLimits: [String: Int] = [:]
    public var cpuTuning: CpuTuningConfig?
    public var cpuTuningError: String?
    public var manualFan: ManualFanOverride?
    public var turboBlast: TurboBlastState?
    public var trialMode: TrialModeState?
    public var autoCoProbe: AutoCoProbeState = .init()
    public var powerSource: PowerSourceKind = .unknown
    public var cooperative: CooperativeStatus = .init()
    public var health: DaemonHealth = .init()
    public var cpuPackagePowerRawW: Double? = nil
    public var gpuPowerW: Double? = nil
    public var gpuPowerAvgW: Double? = nil
    public var gpuPowerLimitW: Double? = nil
    public var gpuMemoryC: Double? = nil
    public var gpuUtilPct: Int? = nil
    public var gpuMemoryUtilPct: Int? = nil
    public var gpuEncodeUtilPct: Int? = nil
    public var gpuDecodeUtilPct: Int? = nil
    public var gpuGraphicsClockMHz: Int? = nil
    public var gpuGraphicsTargetClockMHz: Int? = nil
    public var gpuMemoryClockMHz: Int? = nil
    public var gpuVideoClockMHz: Int? = nil
    public var gpuThrottleReasons: UInt32? = nil
    public var gpuVramTotalBytes: UInt64? = nil
    public var gpuVramUsedBytes: UInt64? = nil
    public var gpuTgpActive: Bool? = nil
    public var gpuTelemetrySource: String? = nil

    public init(timestamp: Date = Date(), profileID: String, observeOnly: Bool) {
        self.timestamp = timestamp
        self.profileID = profileID
        self.observeOnly = observeOnly
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        timestamp = try values.decode(Date.self, forKey: .timestamp)
        profileID = try values.decode(String.self, forKey: .profileID)
        observeOnly = try values.decode(Bool.self, forKey: .observeOnly)
        action = try values.decodeIfPresent(FanControlAction.self, forKey: .action) ?? .observe
        reason = try values.decodeIfPresent(String.self, forKey: .reason) ?? "waiting for first sample"
        ecCpuC = try values.decodeIfPresent(Double.self, forKey: .ecCpuC)
        ecGpuC = try values.decodeIfPresent(Double.self, forKey: .ecGpuC)
        ecCpuSkinC = try values.decodeIfPresent(Double.self, forKey: .ecCpuSkinC)
        nvrmGpuC = try values.decodeIfPresent(Double.self, forKey: .nvrmGpuC)
        effectiveGpuC = try values.decodeIfPresent(Double.self, forKey: .effectiveGpuC)
        gpuPState = try values.decodeIfPresent(String.self, forKey: .gpuPState)
        gpuSampleAgeSec = try values.decodeIfPresent(Double.self, forKey: .gpuSampleAgeSec)
        cpuPackagePowerW = try values.decodeIfPresent(Double.self, forKey: .cpuPackagePowerW)
        fan1RPM = try values.decodeIfPresent(Int.self, forKey: .fan1RPM)
        fan2RPM = try values.decodeIfPresent(Int.self, forKey: .fan2RPM)
        requestedRPM = try values.decodeIfPresent(FanRPM.self, forKey: .requestedRPM) ?? .init(0, 0)
        fanLimits = try values.decodeIfPresent(FanLimits.self, forKey: .fanLimits)
        fullSpeed = try values.decodeIfPresent(Bool.self, forKey: .fullSpeed) ?? false
        thermalFuseActive = try values.decodeIfPresent(Bool.self, forKey: .thermalFuseActive) ?? false
        faultLatched = try values.decodeIfPresent(String.self, forKey: .faultLatched)
        adminRevoked = try values.decodeIfPresent(Bool.self, forKey: .adminRevoked) ?? false
        driverFlags = try values.decodeIfPresent(UInt32.self, forKey: .driverFlags) ?? 0
        leaseRemainingMs = try values.decodeIfPresent(UInt32.self, forKey: .leaseRemainingMs) ?? 0
        restoreCount = try values.decodeIfPresent(UInt64.self, forKey: .restoreCount) ?? 0
        restoreErrorMask = try values.decodeIfPresent(UInt32.self, forKey: .restoreErrorMask) ?? 0
        lastIOReturn = try values.decodeIfPresent(UInt32.self, forKey: .lastIOReturn) ?? 0
        driverError = try values.decodeIfPresent(String.self, forKey: .driverError)
        firmwareLimits = try values.decodeIfPresent([String: Int].self, forKey: .firmwareLimits) ?? [:]
        cpuTuning = try values.decodeIfPresent(CpuTuningConfig.self, forKey: .cpuTuning)
        cpuTuningError = try values.decodeIfPresent(String.self, forKey: .cpuTuningError)
        manualFan = try values.decodeIfPresent(ManualFanOverride.self, forKey: .manualFan)
        turboBlast = try values.decodeIfPresent(TurboBlastState.self, forKey: .turboBlast)
        trialMode = try values.decodeIfPresent(TrialModeState.self, forKey: .trialMode)
        autoCoProbe = try values.decodeIfPresent(AutoCoProbeState.self, forKey: .autoCoProbe) ?? .init()
        powerSource = try values.decodeIfPresent(PowerSourceKind.self, forKey: .powerSource) ?? .unknown
        cooperative = try values.decodeIfPresent(CooperativeStatus.self, forKey: .cooperative) ?? .init()
        health = try values.decodeIfPresent(DaemonHealth.self, forKey: .health) ?? .init()
        cpuPackagePowerRawW = try values.decodeIfPresent(Double.self, forKey: .cpuPackagePowerRawW)
        gpuPowerW = try values.decodeIfPresent(Double.self, forKey: .gpuPowerW)
        gpuPowerAvgW = try values.decodeIfPresent(Double.self, forKey: .gpuPowerAvgW)
        gpuPowerLimitW = try values.decodeIfPresent(Double.self, forKey: .gpuPowerLimitW)
        gpuMemoryC = try values.decodeIfPresent(Double.self, forKey: .gpuMemoryC)
        gpuUtilPct = try values.decodeIfPresent(Int.self, forKey: .gpuUtilPct)
        gpuMemoryUtilPct = try values.decodeIfPresent(Int.self, forKey: .gpuMemoryUtilPct)
        gpuEncodeUtilPct = try values.decodeIfPresent(Int.self, forKey: .gpuEncodeUtilPct)
        gpuDecodeUtilPct = try values.decodeIfPresent(Int.self, forKey: .gpuDecodeUtilPct)
        gpuGraphicsClockMHz = try values.decodeIfPresent(Int.self, forKey: .gpuGraphicsClockMHz)
        gpuGraphicsTargetClockMHz = try values.decodeIfPresent(Int.self, forKey: .gpuGraphicsTargetClockMHz)
        gpuMemoryClockMHz = try values.decodeIfPresent(Int.self, forKey: .gpuMemoryClockMHz)
        gpuVideoClockMHz = try values.decodeIfPresent(Int.self, forKey: .gpuVideoClockMHz)
        gpuThrottleReasons = try values.decodeIfPresent(UInt32.self, forKey: .gpuThrottleReasons)
        gpuVramTotalBytes = try values.decodeIfPresent(UInt64.self, forKey: .gpuVramTotalBytes)
        gpuVramUsedBytes = try values.decodeIfPresent(UInt64.self, forKey: .gpuVramUsedBytes)
        gpuTgpActive = try values.decodeIfPresent(Bool.self, forKey: .gpuTgpActive)
        gpuTelemetrySource = try values.decodeIfPresent(String.self, forKey: .gpuTelemetrySource)
    }
}

public struct DaemonConfig: Codable, Equatable, Sendable {
    public static let directory = "/Library/Application Support/ThinkBookThermal"
    public static let defaultPath = directory + "/control-config.json"
    public static let legacyStatusPath = "/tmp/thinkbook-thermald-status.json"

    public var activeProfileID: String
    public var customProfiles: [ScenarioProfile]
    public var profileOverrides: [String: ScenarioProfile]
    public var biosCoTakeover: Bool
    public var cooperative: CooperativeConfig

    public init(
        activeProfileID: String = ScenarioProfile.smart.id, customProfiles: [ScenarioProfile] = [],
        profileOverrides: [String: ScenarioProfile] = [:], biosCoTakeover: Bool = false,
        cooperative: CooperativeConfig = .init()
    ) {
        self.activeProfileID = activeProfileID
        self.customProfiles = customProfiles
        self.profileOverrides = profileOverrides
        self.biosCoTakeover = biosCoTakeover
        self.cooperative = cooperative.clamped
    }

    public var profiles: [ScenarioProfile] {
        (ScenarioProfile.builtIns.map { profileOverrides[$0.id] ?? $0 } + customProfiles).map {
            var profile = $0
            profile.cpuTuning?.biosCoTakeover = biosCoTakeover
            return profile
        }
    }

    public var activeProfile: ScenarioProfile {
        profiles.first { $0.id == activeProfileID } ?? .smart
    }

    public mutating func store(_ profile: ScenarioProfile) {
        if ScenarioProfile.builtIns.contains(where: { $0.id == profile.id }) {
            profileOverrides[profile.id] = profile
        } else if let index = customProfiles.firstIndex(where: { $0.id == profile.id }) {
            customProfiles[index] = profile
        } else {
            customProfiles.append(profile)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case activeProfileID, customProfiles, profileOverrides, biosCoTakeover, cooperative
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(activeProfileID, forKey: .activeProfileID)
        try values.encode(customProfiles, forKey: .customProfiles)
        try values.encode(profileOverrides, forKey: .profileOverrides)
        try values.encode(biosCoTakeover, forKey: .biosCoTakeover)
        try values.encode(cooperative.clamped, forKey: .cooperative)
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            activeProfileID: try values.decodeIfPresent(String.self, forKey: .activeProfileID) ?? ScenarioProfile.smart.id,
            customProfiles: try values.decodeIfPresent([ScenarioProfile].self, forKey: .customProfiles) ?? [],
            profileOverrides: try values.decodeIfPresent([String: ScenarioProfile].self, forKey: .profileOverrides) ?? [:],
            biosCoTakeover: try values.decodeIfPresent(Bool.self, forKey: .biosCoTakeover) ?? false,
            cooperative: try values.decodeIfPresent(CooperativeConfig.self, forKey: .cooperative) ?? .init()
        )
    }
}
