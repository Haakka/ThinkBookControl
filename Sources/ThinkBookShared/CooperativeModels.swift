import Foundation

public enum PowerSourceKind: String, Codable, Equatable, Sendable {
    case ac, battery, unknown
}

public enum CooperativePolicy: String, Codable, CaseIterable, Equatable, Sendable {
    case balanced, gpuPriority, cpuPriority, quietSkin

    public var displayName: String {
        switch self {
        case .balanced: "均衡协作"
        case .gpuPriority: "GPU 优先"
        case .cpuPriority: "CPU 优先"
        case .quietSkin: "静音控温"
        }
    }

    public var summary: String {
        switch self {
        case .balanced: "平衡 CPU 与 GPU 的散热余量"
        case .gpuPriority: "优先为 GPU 留出散热余量"
        case .cpuPriority: "优先保留 CPU 持续功耗"
        case .quietSkin: "优先降低机身表面温度"
        }
    }
}

public enum CooperativeRegime: String, Codable, CaseIterable, Equatable, Sendable {
    case disabled, suspended, idle, cpuHeavy, gpuHeavy, combinedLoad, thermalSaturated, battery

    public var displayName: String {
        switch self {
        case .disabled: "已关闭"
        case .suspended: "暂停让权"
        case .idle: "空闲"
        case .cpuHeavy: "CPU 重载"
        case .gpuHeavy: "GPU 重载"
        case .combinedLoad: "双烤协作"
        case .thermalSaturated: "热饱和保护"
        case .battery: "电池续航"
        }
    }
}

public enum HealthGrade: String, Codable, Equatable, Sendable {
    case healthy, degraded, faulted
}

public struct CooperativeConfig: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var policy: CooperativePolicy
    public var skinTempTargetC: Double
    public var minCpuStapmW: Int
    public var maxFanFeedforwardRPM: Int

    public init(
        enabled: Bool = false,
        policy: CooperativePolicy = .balanced,
        skinTempTargetC: Double = 46,
        minCpuStapmW: Int = 25,
        maxFanFeedforwardRPM: Int = 600
    ) {
        self.enabled = enabled
        self.policy = policy
        self.skinTempTargetC = skinTempTargetC
        self.minCpuStapmW = minCpuStapmW
        self.maxFanFeedforwardRPM = maxFanFeedforwardRPM
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self = Self(
            enabled: try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? false,
            policy: try values.decodeIfPresent(CooperativePolicy.self, forKey: .policy) ?? .balanced,
            skinTempTargetC: try values.decodeIfPresent(Double.self, forKey: .skinTempTargetC) ?? 46,
            minCpuStapmW: try values.decodeIfPresent(Int.self, forKey: .minCpuStapmW) ?? 25,
            maxFanFeedforwardRPM: try values.decodeIfPresent(Int.self, forKey: .maxFanFeedforwardRPM) ?? 600
        ).clamped
    }

    public var clamped: Self {
        Self(
            enabled: enabled, policy: policy,
            skinTempTargetC: skinTempTargetC.isFinite ? min(55, max(38, skinTempTargetC)) : 46,
            minCpuStapmW: min(65, max(15, minCpuStapmW)),
            maxFanFeedforwardRPM: min(1200, max(0, maxFanFeedforwardRPM))
        )
    }
}

public struct CooperativeStatus: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var policy: CooperativePolicy
    public var regime: CooperativeRegime
    public var reason: String
    public var baseCpuStapmW: Int?
    public var targetCpuStapmW: Int?
    public var targetCpuSlowW: Int?
    public var targetCpuFastW: Int?
    public var targetCpuTctlC: Int?
    public var cpuPowerShiftW: Int
    public var fan1FeedforwardRPM: Int
    public var fan2FeedforwardRPM: Int
    public var effectiveSharedDeltaRPM: Int?
    public var gpuThermalPressure: Double
    public var skinThermalPressure: Double
    public var cpuTempSlopeCPerSec: Double
    public var gpuTempSlopeCPerSec: Double
    public var lastSmuApplyAt: Date?
    public var smuAdjustmentCount: Int
    public var combinedPowerW: Double?
    public var combinedPowerBudgetW: Double?
    public var combinedPowerHeadroomW: Double?
    public var gpuPowerFeedforwardRPM: Int
    public var gpuControlSource: String?

    public init(
        enabled: Bool = false,
        policy: CooperativePolicy = .balanced,
        regime: CooperativeRegime = .disabled,
        reason: String = "协作模式未启用",
        baseCpuStapmW: Int? = nil,
        targetCpuStapmW: Int? = nil,
        targetCpuSlowW: Int? = nil,
        targetCpuFastW: Int? = nil,
        targetCpuTctlC: Int? = nil,
        cpuPowerShiftW: Int = 0,
        fan1FeedforwardRPM: Int = 0,
        fan2FeedforwardRPM: Int = 0,
        effectiveSharedDeltaRPM: Int? = nil,
        gpuThermalPressure: Double = 0,
        skinThermalPressure: Double = 0,
        cpuTempSlopeCPerSec: Double = 0,
        gpuTempSlopeCPerSec: Double = 0,
        lastSmuApplyAt: Date? = nil,
        smuAdjustmentCount: Int = 0,
        combinedPowerW: Double? = nil,
        combinedPowerBudgetW: Double? = nil,
        combinedPowerHeadroomW: Double? = nil,
        gpuPowerFeedforwardRPM: Int = 0,
        gpuControlSource: String? = nil
    ) {
        self.enabled = enabled
        self.policy = policy
        self.regime = regime
        self.reason = reason
        self.baseCpuStapmW = baseCpuStapmW
        self.targetCpuStapmW = targetCpuStapmW
        self.targetCpuSlowW = targetCpuSlowW
        self.targetCpuFastW = targetCpuFastW
        self.targetCpuTctlC = targetCpuTctlC
        self.cpuPowerShiftW = cpuPowerShiftW
        self.fan1FeedforwardRPM = fan1FeedforwardRPM
        self.fan2FeedforwardRPM = fan2FeedforwardRPM
        self.effectiveSharedDeltaRPM = effectiveSharedDeltaRPM
        self.gpuThermalPressure = gpuThermalPressure
        self.skinThermalPressure = skinThermalPressure
        self.cpuTempSlopeCPerSec = cpuTempSlopeCPerSec
        self.gpuTempSlopeCPerSec = gpuTempSlopeCPerSec
        self.lastSmuApplyAt = lastSmuApplyAt
        self.smuAdjustmentCount = smuAdjustmentCount
        self.combinedPowerW = combinedPowerW
        self.combinedPowerBudgetW = combinedPowerBudgetW
        self.combinedPowerHeadroomW = combinedPowerHeadroomW
        self.gpuPowerFeedforwardRPM = gpuPowerFeedforwardRPM
        self.gpuControlSource = gpuControlSource
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            enabled: try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? false,
            policy: try values.decodeIfPresent(CooperativePolicy.self, forKey: .policy) ?? .balanced,
            regime: try values.decodeIfPresent(CooperativeRegime.self, forKey: .regime) ?? .disabled,
            reason: try values.decodeIfPresent(String.self, forKey: .reason) ?? "协作模式未启用",
            baseCpuStapmW: try values.decodeIfPresent(Int.self, forKey: .baseCpuStapmW),
            targetCpuStapmW: try values.decodeIfPresent(Int.self, forKey: .targetCpuStapmW),
            targetCpuSlowW: try values.decodeIfPresent(Int.self, forKey: .targetCpuSlowW),
            targetCpuFastW: try values.decodeIfPresent(Int.self, forKey: .targetCpuFastW),
            targetCpuTctlC: try values.decodeIfPresent(Int.self, forKey: .targetCpuTctlC),
            cpuPowerShiftW: try values.decodeIfPresent(Int.self, forKey: .cpuPowerShiftW) ?? 0,
            fan1FeedforwardRPM: try values.decodeIfPresent(Int.self, forKey: .fan1FeedforwardRPM) ?? 0,
            fan2FeedforwardRPM: try values.decodeIfPresent(Int.self, forKey: .fan2FeedforwardRPM) ?? 0,
            effectiveSharedDeltaRPM: try values.decodeIfPresent(Int.self, forKey: .effectiveSharedDeltaRPM),
            gpuThermalPressure: try values.decodeIfPresent(Double.self, forKey: .gpuThermalPressure) ?? 0,
            skinThermalPressure: try values.decodeIfPresent(Double.self, forKey: .skinThermalPressure) ?? 0,
            cpuTempSlopeCPerSec: try values.decodeIfPresent(Double.self, forKey: .cpuTempSlopeCPerSec) ?? 0,
            gpuTempSlopeCPerSec: try values.decodeIfPresent(Double.self, forKey: .gpuTempSlopeCPerSec) ?? 0,
            lastSmuApplyAt: try values.decodeIfPresent(Date.self, forKey: .lastSmuApplyAt),
            smuAdjustmentCount: try values.decodeIfPresent(Int.self, forKey: .smuAdjustmentCount) ?? 0,
            combinedPowerW: try values.decodeIfPresent(Double.self, forKey: .combinedPowerW),
            combinedPowerBudgetW: try values.decodeIfPresent(Double.self, forKey: .combinedPowerBudgetW),
            combinedPowerHeadroomW: try values.decodeIfPresent(Double.self, forKey: .combinedPowerHeadroomW),
            gpuPowerFeedforwardRPM: try values.decodeIfPresent(Int.self, forKey: .gpuPowerFeedforwardRPM) ?? 0,
            gpuControlSource: try values.decodeIfPresent(String.self, forKey: .gpuControlSource)
        )
    }
}

public struct DaemonHealth: Codable, Equatable, Sendable {
    public var grade: HealthGrade
    public var uptimeSec: Double
    public var tickCount: Int
    public var sensorGlitchesRejected: Int
    public var raplGlitchesRejected: Int
    public var duplicateEcSweeps: Int
    public var staleEcSweeps: Int
    public var fanReconnectCount: Int
    public var fanConsecutiveFailures: Int
    public var gpuPollFailures: Int
    public var gpuConsecutiveFailures: Int
    public var smuApplyCount: Int
    public var smuFailureCount: Int
    public var smuLastDurationMs: Int?
    public var raplAvailable: Bool
    public var powerMonitorActive: Bool
    public var configRecoveredWarning: String?
    public var activeWarnings: [String]

    public init(
        grade: HealthGrade = .healthy,
        uptimeSec: Double = 0,
        tickCount: Int = 0,
        sensorGlitchesRejected: Int = 0,
        raplGlitchesRejected: Int = 0,
        duplicateEcSweeps: Int = 0,
        staleEcSweeps: Int = 0,
        fanReconnectCount: Int = 0,
        fanConsecutiveFailures: Int = 0,
        gpuPollFailures: Int = 0,
        gpuConsecutiveFailures: Int = 0,
        smuApplyCount: Int = 0,
        smuFailureCount: Int = 0,
        smuLastDurationMs: Int? = nil,
        raplAvailable: Bool = false,
        powerMonitorActive: Bool = false,
        configRecoveredWarning: String? = nil,
        activeWarnings: [String] = []
    ) {
        self.grade = grade
        self.uptimeSec = uptimeSec
        self.tickCount = tickCount
        self.sensorGlitchesRejected = sensorGlitchesRejected
        self.raplGlitchesRejected = raplGlitchesRejected
        self.duplicateEcSweeps = duplicateEcSweeps
        self.staleEcSweeps = staleEcSweeps
        self.fanReconnectCount = fanReconnectCount
        self.fanConsecutiveFailures = fanConsecutiveFailures
        self.gpuPollFailures = gpuPollFailures
        self.gpuConsecutiveFailures = gpuConsecutiveFailures
        self.smuApplyCount = smuApplyCount
        self.smuFailureCount = smuFailureCount
        self.smuLastDurationMs = smuLastDurationMs
        self.raplAvailable = raplAvailable
        self.powerMonitorActive = powerMonitorActive
        self.configRecoveredWarning = configRecoveredWarning
        self.activeWarnings = activeWarnings
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            grade: try values.decodeIfPresent(HealthGrade.self, forKey: .grade) ?? .healthy,
            uptimeSec: try values.decodeIfPresent(Double.self, forKey: .uptimeSec) ?? 0,
            tickCount: try values.decodeIfPresent(Int.self, forKey: .tickCount) ?? 0,
            sensorGlitchesRejected: try values.decodeIfPresent(Int.self, forKey: .sensorGlitchesRejected) ?? 0,
            raplGlitchesRejected: try values.decodeIfPresent(Int.self, forKey: .raplGlitchesRejected) ?? 0,
            duplicateEcSweeps: try values.decodeIfPresent(Int.self, forKey: .duplicateEcSweeps) ?? 0,
            staleEcSweeps: try values.decodeIfPresent(Int.self, forKey: .staleEcSweeps) ?? 0,
            fanReconnectCount: try values.decodeIfPresent(Int.self, forKey: .fanReconnectCount) ?? 0,
            fanConsecutiveFailures: try values.decodeIfPresent(Int.self, forKey: .fanConsecutiveFailures) ?? 0,
            gpuPollFailures: try values.decodeIfPresent(Int.self, forKey: .gpuPollFailures) ?? 0,
            gpuConsecutiveFailures: try values.decodeIfPresent(Int.self, forKey: .gpuConsecutiveFailures) ?? 0,
            smuApplyCount: try values.decodeIfPresent(Int.self, forKey: .smuApplyCount) ?? 0,
            smuFailureCount: try values.decodeIfPresent(Int.self, forKey: .smuFailureCount) ?? 0,
            smuLastDurationMs: try values.decodeIfPresent(Int.self, forKey: .smuLastDurationMs),
            raplAvailable: try values.decodeIfPresent(Bool.self, forKey: .raplAvailable) ?? false,
            powerMonitorActive: try values.decodeIfPresent(Bool.self, forKey: .powerMonitorActive) ?? false,
            configRecoveredWarning: try values.decodeIfPresent(String.self, forKey: .configRecoveredWarning),
            activeWarnings: try values.decodeIfPresent([String].self, forKey: .activeWarnings) ?? []
        )
    }
}
