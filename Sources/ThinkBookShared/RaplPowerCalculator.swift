import Foundation

public struct RaplSample: Equatable, Sendable {
    public var energyCounter: UInt32
    public var energyUnitExponent: Int
    public var uptimeNs: UInt64

    public init(energyCounter: UInt32, energyUnitExponent: Int, uptimeNs: UInt64) {
        self.energyCounter = energyCounter
        self.energyUnitExponent = energyUnitExponent
        self.uptimeNs = uptimeNs
    }

    public init(powerUnitRegister: UInt64, packageEnergyRegister: UInt64, uptimeNs: UInt64) {
        self.init(energyCounter: UInt32(truncatingIfNeeded: packageEnergyRegister),
                  energyUnitExponent: Int((powerUnitRegister >> 8) & 0x1F), uptimeNs: uptimeNs)
    }
}

public struct RaplPowerCalculator: Sendable {
    private var previous: RaplSample?

    public init() {}

    public mutating func reset() { previous = nil }

    public mutating func update(_ sample: RaplSample) -> Double? {
        defer { previous = sample }
        guard let previous, sample.uptimeNs >= previous.uptimeNs,
              sample.energyUnitExponent == previous.energyUnitExponent,
              (0...31).contains(sample.energyUnitExponent) else { return nil }
        let dt = Double(sample.uptimeNs - previous.uptimeNs) / 1_000_000_000
        guard (0.2...10).contains(dt) else { return nil }
        let delta = sample.energyCounter &- previous.energyCounter
        let watts = Double(delta) * pow(2, -Double(sample.energyUnitExponent)) / dt
        return (0...250).contains(watts) ? watts : nil
    }
}
