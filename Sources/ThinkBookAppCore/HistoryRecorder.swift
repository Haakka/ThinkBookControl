import Foundation
import ThinkBookShared

private struct HistoryBucket {
    let ts: Int64
    var readings: [HistorySampleRecord] = []
    var dirty = true

    private func average(_ key: KeyPath<HistorySampleRecord, Int?>) -> Int? {
        mean(readings.compactMap { $0[keyPath: key].map(Double.init) }).map { Int($0.rounded()) }
    }

    private func average(_ key: KeyPath<HistorySampleRecord, Double?>) -> Double? {
        mean(readings.compactMap { $0[keyPath: key] })
    }

    private func mean(_ values: [Double]) -> Double? {
        values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    private func latest(_ key: KeyPath<HistorySampleRecord, String?>) -> String? {
        readings.reversed().lazy.compactMap { $0[keyPath: key] }.first { !$0.isEmpty }
    }

    private func latest(_ key: KeyPath<HistorySampleRecord, String>) -> String {
        readings.reversed().lazy.map { $0[keyPath: key] }.first { !$0.isEmpty } ?? ""
    }

    var sample: HistorySampleRecord {
        .init(
            ts: ts,
            cpuC: average(\.cpuC),
            gpuC: average(\.gpuC),
            gpuMemC: average(\.gpuMemC),
            cpuW: average(\.cpuW),
            gpuW: average(\.gpuW),
            fan1RPM: average(\.fan1RPM),
            fan2RPM: average(\.fan2RPM),
            cpuUtilPct: average(\.cpuUtilPct),
            gpuUtilPct: average(\.gpuUtilPct),
            gpuPState: latest(\.gpuPState),
            memUsedMB: average(\.memUsedMB),
            memPressure: latest(\.memPressure),
            diskRWMbps: average(\.diskRWMbps),
            netRWMbps: average(\.netRWMbps),
            profileID: latest(\.profileID),
            coopRegime: latest(\.coopRegime),
            powerSource: latest(\.powerSource)
        )
    }
}

private struct Detection {
    let kind: HistoryEventKind
    let severity: HistoryEventSeverity
    let detail: String
}

private struct EventDetector {
    var fuse = false
    var fault: String?
    var fanHigh = false
    var hotTicks = 0
    var pressure: HistoryEventSeverity?
    var profile: String?
    var regime: CooperativeRegime?
    var power: PowerSourceKind?
    var lastEvent: [HistoryEventKind: Date] = [:]

    mutating func detect(_ input: HistoryIngestInput, sample: HistorySampleRecord) -> [Detection] {
        let s = input.snapshot
        var events: [Detection] = []
        func anomaly(_ kind: HistoryEventKind, _ active: Bool, _ severity: HistoryEventSeverity,
                     _ cooldown: TimeInterval, _ detail: @autoclosure () -> String) {
            guard active else { return }
            if let last = lastEvent[kind], input.timestamp.timeIntervalSince(last) < cooldown { return }
            lastEvent[kind] = input.timestamp
            events.append(.init(kind: kind, severity: severity, detail: detail()))
        }

        anomaly(.thermalFuse, s.thermalFuseActive && !fuse, .critical, 120, s.reason)
        fuse = s.thermalFuseActive
        anomaly(.faultLatch, s.faultLatched != nil && s.faultLatched != fault, .critical, 120, s.faultLatched ?? "")
        fault = s.faultLatched
        let reasons = s.gpuThrottleReasons ?? 0
        anomaly(.gpuThrottle, reasons & 0xEC != 0, .warning, 120, String(format: "GPU 限频标志 0x%08X", reasons))
        let hot = (sample.cpuC ?? 0) >= 90 || (sample.gpuC ?? 0) >= 84
        hotTicks = hot ? min(hotTicks + 1, 3) : 0
        anomaly(.highTempSpike, hotTicks == 3, .warning, 180,
                "持续高温 \(max(sample.cpuC ?? 0, sample.gpuC ?? 0)) °C")
        let rpm = max(s.fan1RPM ?? 0, s.fan2RPM ?? 0)
        anomaly(.fanSpike, rpm >= 4800 && !fanHigh, .warning, 180, "风扇转速 \(rpm) RPM")
        fanHigh = rpm >= 4800

        if let value = input.memPressure?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !value.isEmpty {
            let level: HistoryEventSeverity? = switch value {
            case "warn", "warning": .warning
            case "critical": .critical
            default: nil
            }
            if let level { anomaly(.memPressure, level != pressure, level, 180, "内存压力 \(value)") }
            pressure = level
        }

        func transition(_ kind: HistoryEventKind, _ old: String?, _ new: String) {
            if let old, old != new { events.append(.init(kind: kind, severity: .info, detail: "\(old) → \(new)")) }
        }
        if !s.profileID.isEmpty {
            transition(.profileSwitch, profile, s.profileID)
            profile = s.profileID
        }
        transition(.coopShift, regime?.rawValue, s.cooperative.regime.rawValue)
        regime = s.cooperative.regime
        if s.powerSource != .unknown {
            transition(.powerSwitch, power?.rawValue, s.powerSource.rawValue)
            power = s.powerSource
        }
        return events
    }
}

public actor HistoryRecorder {
    private let database: HistoryDatabase
    private var preferences: HistoryPreferences
    private let bucketSeconds: Int64
    private let flushIntervalSeconds: TimeInterval
    private let pruneIntervalSeconds: TimeInterval
    private let snapshotProvider: @Sendable () async -> [HistoryProcessSnapshotRecord]
    private var open: HistoryBucket?
    private var pendingSamples: [HistorySampleRecord] = []
    private var pendingEvents: [(ts: Int64, event: Detection, snapshots: [HistoryProcessSnapshotRecord])] = []
    private var detector = EventDetector()
    private var lastInput: Date?
    private var lastFlush: Date?
    private var lastPrune: Date?
    private var generation: UInt64 = 0

    public init(database: HistoryDatabase, preferences: HistoryPreferences = .init(), bucketSeconds: Int64 = 5,
                flushIntervalSeconds: TimeInterval = 30, pruneIntervalSeconds: TimeInterval = 3600,
                snapshotProvider: @Sendable @escaping () async -> [HistoryProcessSnapshotRecord] = { [] }) {
        self.database = database
        self.preferences = preferences
        self.bucketSeconds = max(1, bucketSeconds)
        self.flushIntervalSeconds = flushIntervalSeconds
        self.pruneIntervalSeconds = pruneIntervalSeconds
        self.snapshotProvider = snapshotProvider
    }

    public func updatePreferences(_ next: HistoryPreferences) async {
        if preferences.enabled && !next.enabled {
            try? flushIncludingOpen()
            detector = EventDetector()
        }
        preferences = next
    }

    public func ingest(_ input: HistoryIngestInput) async {
        guard preferences.enabled else { return }
        lastInput = input.timestamp
        let ts = Int64(input.timestamp.timeIntervalSince1970.rounded(.down))
        let start = ts / bucketSeconds * bucketSeconds
        let s = input.snapshot
        let sample = HistorySampleRecord(
            ts: start, cpuC: s.ecCpuC, gpuC: s.effectiveGpuC ?? s.nvrmGpuC ?? s.ecGpuC, gpuMemC: s.gpuMemoryC,
            cpuW: s.cpuPackagePowerW, gpuW: s.gpuPowerW, fan1RPM: s.fan1RPM, fan2RPM: s.fan2RPM,
            cpuUtilPct: input.cpuUtilPct, gpuUtilPct: s.gpuUtilPct, gpuPState: s.gpuPState, memUsedMB: input.memUsedMB,
            memPressure: input.memPressure, diskRWMbps: input.diskRWMbps, netRWMbps: input.netRWMbps,
            profileID: s.profileID, coopRegime: s.cooperative.regime.rawValue, powerSource: s.powerSource.rawValue
        )
        if open?.ts != start {
            stageOpen()
            open = HistoryBucket(ts: start)
        }
        open?.readings.append(sample)
        open?.dirty = true
        let detections = detector.detect(input, sample: sample)
        let anomalies = detections.filter { $0.severity != .info }
        if lastFlush == nil { lastFlush = input.timestamp }
        if !anomalies.isEmpty { stageOpen() }
        if !anomalies.isEmpty || pendingSamples.count >= 6 ||
            input.timestamp.timeIntervalSince(lastFlush ?? input.timestamp) >= flushIntervalSeconds {
            if (try? writePending()) != nil { lastFlush = input.timestamp }
        }
        for event in detections where event.severity == .info {
            store(event, ts: ts, snapshots: [])
        }
        if lastPrune.map({ input.timestamp.timeIntervalSince($0) >= pruneIntervalSeconds }) ?? true {
            try? database.prune(olderThanDays: preferences.retentionDays, eventRetentionDays: 90, now: input.timestamp)
            lastPrune = input.timestamp
        }
        let version = generation
        for event in anomalies {
            var snapshots: [HistoryProcessSnapshotRecord] = []
            if preferences.captureProcessSnapshots {
                let processes = await snapshotProvider()
                // clearAll can run while a process scan is suspended.
                guard version == generation else { return }
                var ranks = Set<Int>()
                snapshots = Array(processes.sorted { $0.rank < $1.rank }
                    .filter { ranks.insert($0.rank).inserted }.prefix(5))
            }
            store(event, ts: ts, snapshots: snapshots)
        }
    }

    private func store(_ event: Detection, ts: Int64, snapshots: [HistoryProcessSnapshotRecord]) {
        pendingEvents.append((ts, event, snapshots))
        try? writeEvents()
    }

    private func writeEvents() throws {
        var committed = 0
        defer { pendingEvents.removeFirst(committed) }
        for (ts, event, snapshots) in pendingEvents {
            try database.insertEvent(ts: ts, kind: event.kind, severity: event.severity, title: event.kind.title,
                                     detail: event.detail, snapshots: snapshots)
            committed += 1
        }
    }

    // Keep this bucket's raw readings until rollover. A query or anomaly may
    // persist a partial bucket, then the next tick must update its full mean.
    private func stageOpen() {
        guard let bucket = open, bucket.dirty else { return }
        pendingSamples.append(bucket.sample)
        open?.dirty = false
    }

    private func writePending() throws {
        try database.insertSamples(pendingSamples)
        pendingSamples.removeAll(keepingCapacity: true)
        try writeEvents()
    }

    private func flushIncludingOpen() throws {
        stageOpen()
        try writePending()
        lastFlush = lastInput
        try database.checkpoint()
    }

    public func flushNow() async {
        try? flushIncludingOpen()
    }

    public func query(from: Date, to: Date, maxPoints: Int = 360) async throws -> HistoryQueryResult {
        try flushIncludingOpen()
        return try database.query(from: Int64(from.timeIntervalSince1970.rounded(.up)),
                                  to: Int64(to.timeIntervalSince1970.rounded(.down)), maxPoints: maxPoints)
    }

    public func databaseSizeBytes() -> UInt64 { database.databaseSizeBytes() }

    public func clearAll() throws {
        try database.clearAll()
        generation &+= 1
        open = nil
        pendingSamples.removeAll()
        pendingEvents.removeAll()
        detector = EventDetector()
        lastInput = nil
        lastFlush = nil
        lastPrune = nil
    }

    public func exportCSV(from: Date, to: Date, to url: URL) async throws {
        try flushIncludingOpen()
        try database.exportCSV(from: Int64(from.timeIntervalSince1970.rounded(.up)),
                               to: Int64(to.timeIntervalSince1970.rounded(.down)), to: url)
    }

    public func exportJSON(from: Date, to: Date, to url: URL) async throws {
        try flushIncludingOpen()
        try database.exportJSON(from: Int64(from.timeIntervalSince1970.rounded(.up)),
                                to: Int64(to.timeIntervalSince1970.rounded(.down)), to: url)
    }
}
