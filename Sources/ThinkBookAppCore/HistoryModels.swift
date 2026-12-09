import Foundation
import ThinkBookShared

public struct HistorySampleRecord: Codable, Equatable, Sendable, Identifiable {
    public var id: Int64 { ts }
    public let ts: Int64
    public var cpuC: Double?
    public var gpuC: Double?
    public var gpuMemC: Double?
    public var cpuW: Double?
    public var gpuW: Double?
    public var fan1RPM: Int?
    public var fan2RPM: Int?
    public var cpuUtilPct: Double?
    public var gpuUtilPct: Int?
    public var gpuPState: String?
    public var memUsedMB: Int?
    public var memPressure: String?
    public var diskRWMbps: Double?
    public var netRWMbps: Double?
    public var profileID: String
    public var coopRegime: String
    public var powerSource: String

    public init(
        ts: Int64,
        cpuC: Double? = nil,
        gpuC: Double? = nil,
        gpuMemC: Double? = nil,
        cpuW: Double? = nil,
        gpuW: Double? = nil,
        fan1RPM: Int? = nil,
        fan2RPM: Int? = nil,
        cpuUtilPct: Double? = nil,
        gpuUtilPct: Int? = nil,
        gpuPState: String? = nil,
        memUsedMB: Int? = nil,
        memPressure: String? = nil,
        diskRWMbps: Double? = nil,
        netRWMbps: Double? = nil,
        profileID: String = "",
        coopRegime: String = "",
        powerSource: String = ""
    ) {
        self.ts = ts
        self.cpuC = cpuC
        self.gpuC = gpuC
        self.gpuMemC = gpuMemC
        self.cpuW = cpuW
        self.gpuW = gpuW
        self.fan1RPM = fan1RPM
        self.fan2RPM = fan2RPM
        self.cpuUtilPct = cpuUtilPct
        self.gpuUtilPct = gpuUtilPct
        self.gpuPState = gpuPState
        self.memUsedMB = memUsedMB
        self.memPressure = memPressure
        self.diskRWMbps = diskRWMbps
        self.netRWMbps = netRWMbps
        self.profileID = profileID
        self.coopRegime = coopRegime
        self.powerSource = powerSource
    }
}

public enum HistoryEventCategory: String, Codable, CaseIterable, Sendable {
    case thermal, throttle, profile, coopPower
}

public enum HistoryEventKind: String, Codable, CaseIterable, Sendable {
    case thermalFuse, faultLatch, gpuThrottle, highTempSpike, fanSpike, memPressure
    case profileSwitch, coopShift, powerSwitch

    public var title: String {
        switch self {
        case .thermalFuse: "温控熔断"
        case .faultLatch: "故障锁定"
        case .gpuThrottle: "GPU 限频"
        case .highTempSpike: "持续高温"
        case .fanSpike: "风扇转速突升"
        case .memPressure: "内存压力"
        case .profileSwitch: "模式切换"
        case .coopShift: "协作调权"
        case .powerSwitch: "电源切换"
        }
    }

    public var category: HistoryEventCategory {
        switch self {
        case .thermalFuse, .faultLatch, .highTempSpike, .fanSpike, .memPressure: .thermal
        case .gpuThrottle: .throttle
        case .profileSwitch: .profile
        case .coopShift, .powerSwitch: .coopPower
        }
    }
}

public enum HistoryEventSeverity: String, Codable, CaseIterable, Sendable {
    case info, warning, critical
}

public struct HistoryProcessSnapshotRecord: Codable, Equatable, Sendable, Identifiable {
    public var id: Int { rank }
    public let rank: Int
    public let pid: Int32
    public let name: String
    public let cpuPct: Double
    public let memMB: Int
    public let gpuUtilPct: Int

    public init(
        rank: Int,
        pid: Int32,
        name: String,
        cpuPct: Double,
        memMB: Int,
        gpuUtilPct: Int
    ) {
        self.rank = rank
        self.pid = pid
        self.name = name
        self.cpuPct = cpuPct
        self.memMB = memMB
        self.gpuUtilPct = gpuUtilPct
    }
}

public struct HistoryEventRecord: Codable, Equatable, Sendable, Identifiable {
    public let id: Int64
    public let ts: Int64
    public let kind: HistoryEventKind
    public let severity: HistoryEventSeverity
    public let title: String
    public let detail: String
    public var snapshots: [HistoryProcessSnapshotRecord]

    public init(
        id: Int64,
        ts: Int64,
        kind: HistoryEventKind,
        severity: HistoryEventSeverity,
        title: String,
        detail: String,
        snapshots: [HistoryProcessSnapshotRecord] = []
    ) {
        self.id = id
        self.ts = ts
        self.kind = kind
        self.severity = severity
        self.title = title
        self.detail = detail
        self.snapshots = snapshots
    }
}

public struct HistorySummaryStats: Codable, Equatable, Sendable {
    public let sampleCount: Int
    public let maxCpuC: Double?
    public let maxGpuC: Double?
    public let avgTotalPowerW: Double?
    public let avgFanRPM: Int?
    public let eventCount: Int

    public init(
        sampleCount: Int,
        maxCpuC: Double? = nil,
        maxGpuC: Double? = nil,
        avgTotalPowerW: Double? = nil,
        avgFanRPM: Int? = nil,
        eventCount: Int
    ) {
        self.sampleCount = sampleCount
        self.maxCpuC = maxCpuC
        self.maxGpuC = maxGpuC
        self.avgTotalPowerW = avgTotalPowerW
        self.avgFanRPM = avgFanRPM
        self.eventCount = eventCount
    }

    public static let empty = Self(sampleCount: 0, eventCount: 0)
}

public struct HistoryQueryResult: Codable, Equatable, Sendable {
    public let samples: [HistorySampleRecord]
    public let events: [HistoryEventRecord]
    public let stats: HistorySummaryStats

    public init(
        samples: [HistorySampleRecord],
        events: [HistoryEventRecord],
        stats: HistorySummaryStats
    ) {
        self.samples = samples
        self.events = events
        self.stats = stats
    }

    public static let empty = Self(samples: [], events: [], stats: .empty)
}

public struct HistoryIngestInput: Sendable {
    public let timestamp: Date
    public let snapshot: TelemetrySnapshot
    public let cpuUtilPct: Double?
    public let memUsedMB: Int?
    public let memPressure: String?
    public let diskRWMbps: Double?
    public let netRWMbps: Double?

    public init(
        timestamp: Date,
        snapshot: TelemetrySnapshot,
        cpuUtilPct: Double? = nil,
        memUsedMB: Int? = nil,
        memPressure: String? = nil,
        diskRWMbps: Double? = nil,
        netRWMbps: Double? = nil
    ) {
        self.timestamp = timestamp
        self.snapshot = snapshot
        self.cpuUtilPct = cpuUtilPct
        self.memUsedMB = memUsedMB
        self.memPressure = memPressure
        self.diskRWMbps = diskRWMbps
        self.netRWMbps = netRWMbps
    }
}
