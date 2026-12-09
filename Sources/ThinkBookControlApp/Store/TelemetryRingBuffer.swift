import Foundation
import ThinkBookShared

struct TelemetryHistorySample: Identifiable, Equatable, Sendable {
    let id: UUID
    let timestamp: Date
    let ecCpuC: Double?
    let ecGpuC: Double?
    let nvrmGpuC: Double?
    let effectiveGpuC: Double?
    let ecCpuSkinC: Double?
    let fan1RPM: Int?
    let fan2RPM: Int?
    let requestedFan1RPM: Int
    let requestedFan2RPM: Int
    let cpuPackagePowerW: Double?
    let cpuPackagePowerRawW: Double?
    let gpuPowerW: Double?
    let gpuPowerAvgW: Double?
    let gpuPowerLimitW: Double?
    let gpuMemoryC: Double?
    let gpuUtilPct: Int?
    let gpuMemoryUtilPct: Int?
    let gpuGraphicsClockMHz: Int?
    let gpuMemoryClockMHz: Int?
    let gpuVramUsedBytes: UInt64?
    let gpuVramTotalBytes: UInt64?
    let stapmLimitW: Int?
    let slowLimitW: Int?
    let fastLimitW: Int?
    let gpuPState: String?
    let gpuPStateLevel: Int?
    let coopEnabled: Bool
    let coopRegime: CooperativeRegime
    let coopTargetStapmW: Int?
    let coopCpuPowerShiftW: Int
    let combinedPowerW: Double?
    let combinedPowerBudgetW: Double?
    let fan1FeedforwardRPM: Int
    let fan2FeedforwardRPM: Int
    let gpuPowerFeedforwardRPM: Int
    let healthGrade: HealthGrade

    init(snapshot: TelemetrySnapshot, activeProfile: ScenarioProfile?) {
        self.id = UUID()
        self.timestamp = snapshot.timestamp
        self.ecCpuC = snapshot.ecCpuC
        self.ecGpuC = snapshot.ecGpuC
        self.nvrmGpuC = snapshot.nvrmGpuC
        self.effectiveGpuC = snapshot.effectiveGpuC
        self.ecCpuSkinC = snapshot.ecCpuSkinC
        self.fan1RPM = snapshot.fan1RPM
        self.fan2RPM = snapshot.fan2RPM
        self.requestedFan1RPM = snapshot.requestedRPM.fan1
        self.requestedFan2RPM = snapshot.requestedRPM.fan2
        self.cpuPackagePowerW = snapshot.cpuPackagePowerW
        self.cpuPackagePowerRawW = snapshot.cpuPackagePowerRawW
        self.gpuPowerW = snapshot.gpuPowerW
        self.gpuPowerAvgW = snapshot.gpuPowerAvgW
        self.gpuPowerLimitW = snapshot.gpuPowerLimitW
        self.gpuMemoryC = snapshot.gpuMemoryC
        self.gpuUtilPct = snapshot.gpuUtilPct
        self.gpuMemoryUtilPct = snapshot.gpuMemoryUtilPct
        self.gpuGraphicsClockMHz = snapshot.gpuGraphicsClockMHz
        self.gpuMemoryClockMHz = snapshot.gpuMemoryClockMHz
        self.gpuVramUsedBytes = snapshot.gpuVramUsedBytes
        self.gpuVramTotalBytes = snapshot.gpuVramTotalBytes
        let tuning = snapshot.cpuTuning ?? activeProfile?.cpuTuning
        self.stapmLimitW = tuning?.stapmW
        self.slowLimitW = tuning?.slowW
        self.fastLimitW = tuning?.fastW
        self.gpuPState = snapshot.gpuPState
        self.gpuPStateLevel = Self.parsePState(snapshot.gpuPState)
        self.coopEnabled = snapshot.cooperative.enabled
        self.coopRegime = snapshot.cooperative.regime
        self.coopTargetStapmW = snapshot.cooperative.targetCpuStapmW
        self.coopCpuPowerShiftW = snapshot.cooperative.cpuPowerShiftW
        self.combinedPowerW = snapshot.cooperative.combinedPowerW
            ?? {
                if let cpu = snapshot.cpuPackagePowerW, let gpu = snapshot.gpuPowerW { return cpu + gpu }
                return nil
            }()
        self.combinedPowerBudgetW = snapshot.cooperative.combinedPowerBudgetW
        self.fan1FeedforwardRPM = snapshot.cooperative.fan1FeedforwardRPM
        self.fan2FeedforwardRPM = snapshot.cooperative.fan2FeedforwardRPM
        self.gpuPowerFeedforwardRPM = snapshot.cooperative.gpuPowerFeedforwardRPM
        self.healthGrade = snapshot.health.grade
    }

    private static func parsePState(_ state: String?) -> Int? {
        guard let state, state.hasPrefix("P"), let level = Int(state.dropFirst()) else { return nil }
        return level
    }
}

enum TelemetryTimeWindow: String, CaseIterable, Identifiable, Sendable {
    case fiveMinutes
    case thirtyMinutes

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fiveMinutes: "5 分钟"
        case .thirtyMinutes: "30 分钟"
        }
    }

    var maxSamples: Int {
        switch self {
        case .fiveMinutes: 300
        case .thirtyMinutes: 1800
        }
    }

    var durationSeconds: TimeInterval {
        switch self {
        case .fiveMinutes: 300
        case .thirtyMinutes: 1800
        }
    }
}

struct TelemetryRingBuffer: Sendable {
    static let capacity = 1800

    private var storage: [TelemetryHistorySample?] = Array(repeating: nil, count: capacity)
    private var head = 0
    private(set) var count = 0

    mutating func append(_ sample: TelemetryHistorySample) {
        storage[head] = sample
        head = (head + 1) % Self.capacity
        if count < Self.capacity {
            count += 1
        }
    }

    mutating func clear() {
        storage = Array(repeating: nil, count: Self.capacity)
        head = 0
        count = 0
    }

    func allSamples() -> [TelemetryHistorySample] {
        guard count > 0 else { return [] }
        var ordered: [TelemetryHistorySample] = []
        ordered.reserveCapacity(count)
        let start = (head - count + Self.capacity) % Self.capacity
        for offset in 0..<count {
            let index = (start + offset) % Self.capacity
            if let sample = storage[index] {
                ordered.append(sample)
            }
        }
        return ordered
    }

    /// Slices directly from the tail of the ring buffer without copying out-of-window elements.
    /// Downsamples long windows (e.g., 30-min / 1800 frames) to `<= maxRenderPoints` using
    /// peak-preserving buckets so Swift Charts never renders >300 marks per series.
    func samples(window: TelemetryTimeWindow, maxRenderPoints: Int = 180) -> [TelemetryHistorySample] {
        let raw = rawSamples(window: window)
        guard maxRenderPoints > 2, raw.count > maxRenderPoints else {
            return raw
        }

        let bucketCount = maxRenderPoints - 1
        let usableCount = raw.count - 1
        var reduced: [TelemetryHistorySample] = []
        reduced.reserveCapacity(maxRenderPoints)

        for bucket in 0..<bucketCount {
            let start = (bucket * usableCount) / bucketCount
            let end = max(start + 1, ((bucket + 1) * usableCount) / bucketCount)
            var best = raw[start]
            var bestScore = max(best.ecCpuC ?? 0, best.effectiveGpuC ?? 0) + (best.gpuPowerW ?? 0) * 0.4 + (best.cpuPackagePowerW ?? 0) * 0.3
            if start + 1 < end {
                for idx in (start + 1)..<min(end, usableCount) {
                    let candidate = raw[idx]
                    let score = max(candidate.ecCpuC ?? 0, candidate.effectiveGpuC ?? 0)
                        + (candidate.gpuPowerW ?? 0) * 0.4 + (candidate.cpuPackagePowerW ?? 0) * 0.3
                    if score > bestScore {
                        bestScore = score
                        best = candidate
                    }
                }
            }
            reduced.append(best)
        }
        // Always preserve the newest live sample verbatim.
        if let last = raw.last {
            reduced.append(last)
        }
        return reduced
    }

    func rawSampleCount(window: TelemetryTimeWindow) -> Int {
        guard count > 0 else { return 0 }
        let newestIndex = (head - 1 + Self.capacity) % Self.capacity
        guard let latestSample = storage[newestIndex] else { return 0 }

        let cutoff = latestSample.timestamp.addingTimeInterval(-window.durationSeconds)
        let limit = min(count, window.maxSamples)
        var total = 0
        for backOffset in 0..<limit {
            let index = (newestIndex - backOffset + Self.capacity) % Self.capacity
            guard let sample = storage[index] else { continue }
            if sample.timestamp < cutoff {
                break
            }
            total += 1
        }
        return total
    }

    private func rawSamples(window: TelemetryTimeWindow) -> [TelemetryHistorySample] {
        guard count > 0 else { return [] }
        let newestIndex = (head - 1 + Self.capacity) % Self.capacity
        guard let latestSample = storage[newestIndex] else { return [] }

        let cutoff = latestSample.timestamp.addingTimeInterval(-window.durationSeconds)
        let limit = min(count, window.maxSamples)

        var reversedSlice: [TelemetryHistorySample] = []
        reversedSlice.reserveCapacity(limit)

        for backOffset in 0..<limit {
            let index = (newestIndex - backOffset + Self.capacity) % Self.capacity
            guard let sample = storage[index] else { continue }
            if sample.timestamp < cutoff {
                break
            }
            reversedSlice.append(sample)
        }
        reversedSlice.reverse()
        return reversedSlice
    }

    /// O(log N) binary-search nearest sample lookup for hover scrubbing on time-ordered samples.
    static func nearestSample(
        to timestamp: Date?,
        in samples: [TelemetryHistorySample]
    ) -> TelemetryHistorySample? {
        guard let timestamp, !samples.isEmpty else { return nil }
        if samples.count == 1 { return samples[0] }
        if timestamp <= samples[0].timestamp { return samples[0] }
        if timestamp >= samples[samples.count - 1].timestamp { return samples[samples.count - 1] }

        var low = 0
        var high = samples.count - 1
        while low < high {
            let mid = low + (high - low) / 2
            if samples[mid].timestamp < timestamp {
                low = mid + 1
            } else {
                high = mid
            }
        }

        let right = samples[low]
        guard low > 0 else { return right }
        let left = samples[low - 1]
        let leftDist = abs(timestamp.timeIntervalSince(left.timestamp))
        let rightDist = abs(right.timestamp.timeIntervalSince(timestamp))
        return leftDist <= rightDist ? left : right
    }
}
