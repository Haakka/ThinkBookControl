public struct SensorSanitizer: Sendable {
    public static let dieTemperatureRange = 5.0...125.0
    public static let skinTemperatureRange = 5.0...90.0
    public static let fanRPMRange = 0...8000
    public static let packagePowerRange = 0.0...180.0
    public static let gpuPowerRange = 0.0...180.0
    public static let gpuPowerLimitRange = 1.0...250.0
    public static let gpuUtilizationRange = 0...100
    public static let gpuClockRangeMHz = 0...50_000

    public struct ECReading: Equatable, Sendable {
        public var cpuC: Double?
        public var gpuC: Double?
        public var skinC: Double?
        public var fan1RPM: Int?
        public var fan2RPM: Int?

        public init(cpuC: Double? = nil, gpuC: Double? = nil, skinC: Double? = nil,
                    fan1RPM: Int? = nil, fan2RPM: Int? = nil) {
            self.cpuC = cpuC
            self.gpuC = gpuC
            self.skinC = skinC
            self.fan1RPM = fan1RPM
            self.fan2RPM = fan2RPM
        }
    }

    private struct Channel: Sendable {
        private var clean: [Double] = []
        private var pending: Double?
        private var previousOutOfRange = false

        mutating func filter(_ value: Double?, range: ClosedRange<Double>, jump: Double, holdOutOfRange: Bool = false)
            -> (value: Double?, rejected: Bool) {
            guard let value else {
                pending = nil
                previousOutOfRange = false
                return (nil, false)
            }
            guard range.contains(value) else {
                pending = nil
                let held = holdOutOfRange && !previousOutOfRange ? clean.last : nil
                previousOutOfRange = true
                return (held, true)
            }
            previousOutOfRange = false

            if let last = clean.last {
                let median = clean.sorted()[clean.count / 2]
                let delta = value - last
                if abs(delta) > jump && abs(value - median) > jump {
                    let sameDirection = pending.map { ($0 > last) == (value > last) } ?? false
                    if !sameDirection {
                        pending = value
                        return (last, true)
                    }
                    // The second fresh reading confirms the step. Seed the new window at that level.
                    clean.removeAll(keepingCapacity: true)
                }
            }
            pending = nil
            clean.append(value)
            if clean.count > 3 { clean.removeFirst() }
            return (value, false)
        }
    }

    public private(set) var sensorGlitchesRejected = 0
    public private(set) var raplGlitchesRejected = 0

    private var cpu = Channel()
    private var ecGPU = Channel()
    private var skin = Channel()
    private var fan1 = Channel()
    private var fan2 = Channel()
    private var nvrmGPU = Channel()
    private var gpuMemory = Channel()
    private var rapl = Channel()

    public init() {}

    /// Clear pre-wake histories and pending spikes while keeping lifetime diagnostics.
    public mutating func reset() {
        cpu = Channel()
        ecGPU = Channel()
        skin = Channel()
        fan1 = Channel()
        fan2 = Channel()
        nvrmGPU = Channel()
        gpuMemory = Channel()
        rapl = Channel()
    }

    /// Pass each distinct EC sweep once, so a cached sample cannot confirm a spike.
    public mutating func sanitizeEC(_ reading: ECReading) -> ECReading {
        let cpu = cpu.filter(reading.cpuC, range: Self.dieTemperatureRange, jump: 18, holdOutOfRange: true)
        let gpu = ecGPU.filter(reading.gpuC, range: Self.dieTemperatureRange, jump: 18, holdOutOfRange: true)
        let skin = skin.filter(reading.skinC, range: Self.skinTemperatureRange, jump: 18, holdOutOfRange: true)
        let fanRange = Double(Self.fanRPMRange.lowerBound)...Double(Self.fanRPMRange.upperBound)
        let fan1 = fan1.filter(reading.fan1RPM.map(Double.init), range: fanRange, jump: 1800, holdOutOfRange: true)
        let fan2 = fan2.filter(reading.fan2RPM.map(Double.init), range: fanRange, jump: 1800, holdOutOfRange: true)
        sensorGlitchesRejected += [cpu.rejected, gpu.rejected, skin.rejected, fan1.rejected, fan2.rejected]
            .count(where: { $0 })
        return .init(cpuC: cpu.value, gpuC: gpu.value, skinC: skin.value,
                     fan1RPM: fan1.value.map(Int.init), fan2RPM: fan2.value.map(Int.init))
    }

    public mutating func sanitizeNvrmGPU(_ value: Double?) -> Double? {
        let filtered = nvrmGPU.filter(value, range: Self.dieTemperatureRange, jump: 18)
        if filtered.rejected { sensorGlitchesRejected += 1 }
        return filtered.value
    }

    public mutating func sanitizeGpuPower(_ watts: Double?) -> Double? {
        validated(watts, in: Self.gpuPowerRange)
    }

    public mutating func sanitizeGpuPowerLimit(_ watts: Double?) -> Double? {
        validated(watts, in: Self.gpuPowerLimitRange)
    }

    /// Pass each distinct RUSD memory-temperature sample once.
    public mutating func sanitizeGpuMemoryTemperature(_ value: Double?) -> Double? {
        let filtered = gpuMemory.filter(value, range: Self.dieTemperatureRange, jump: 18)
        if filtered.rejected { sensorGlitchesRejected += 1 }
        return filtered.value
    }

    public mutating func sanitizeGpuUtilization(_ percent: Int?) -> Int? {
        validated(percent, in: Self.gpuUtilizationRange)
    }

    public mutating func sanitizeGpuClock(_ mhz: Int?) -> Int? {
        validated(mhz, in: Self.gpuClockRangeMHz)
    }

    public mutating func sanitizeGpuVram(totalBytes: UInt64, freeBytes: UInt64)
        -> (totalBytes: UInt64, usedBytes: UInt64)? {
        guard totalBytes > 0, freeBytes <= totalBytes else {
            sensorGlitchesRejected += 1
            return nil
        }
        return (totalBytes, totalBytes - freeBytes)
    }

    public mutating func sanitizeRapl(_ watts: Double?) -> Double? {
        let filtered = rapl.filter(watts, range: Self.packagePowerRange, jump: 75)
        if filtered.rejected { raplGlitchesRejected += 1 }
        return filtered.value
    }

    private mutating func validated<T: Comparable>(_ value: T?, in range: ClosedRange<T>) -> T? {
        guard let value else { return nil }
        guard range.contains(value) else {
            sensorGlitchesRejected += 1
            return nil
        }
        return value
    }
}
