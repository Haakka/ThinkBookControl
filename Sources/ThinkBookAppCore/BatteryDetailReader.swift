import Foundation
import IOKit.ps

public struct BatteryDetailSnapshot: Equatable, Sendable {
    public let isPresent: Bool
    public let isPluggedIn: Bool
    public let isCharging: Bool
    public let isFullyCharged: Bool
    public let chargePercent: Int
    public let currentCapacityMah: Int?
    public let maxCapacityMah: Int?
    public let designCapacityMah: Int?
    public let healthPercent: Double?
    public let cycleCount: Int?
    public let temperatureC: Double?
    public let voltageV: Double?
    public let amperageMa: Int?
    public let systemWatts: Double?
    public let timeRemainingMinutes: Int?
    public let adapterWatts: Int?
}

public enum BatteryDetailReader {
    public static func read() -> BatteryDetailSnapshot {
        let props = readSmartBatteryProperties()
        let powerInfo = IOPSCopyPowerSourcesInfo()?.takeRetainedValue()
        var description: [String: Any]?
        if let powerInfo,
           let sources = IOPSCopyPowerSourcesList(powerInfo)?.takeRetainedValue() as? [CFTypeRef] {
            for source in sources {
                guard let candidate = IOPSGetPowerSourceDescription(powerInfo, source)?.takeUnretainedValue()
                    as? [String: Any], candidate[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
                description = candidate
                if candidate[kIOPSIsPresentKey] as? Bool != false { break }
            }
        }

        let adapter = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any]
        var batteryProps = props
        if batteryProps["ExternalConnected"] == nil, let powerInfo,
           let source = IOPSGetProvidingPowerSourceType(powerInfo)?.takeUnretainedValue() {
            batteryProps["ExternalConnected"] = (source as String) == kIOPSACPowerValue
        }
        return parse(smartBatteryProps: batteryProps, powerSourceDesc: description,
                     adapterWatts: adapter?[kIOPSPowerAdapterWattsKey] as? Int)
    }

    public static func parse(
        smartBatteryProps: [String: Any], powerSourceDesc: [String: Any]?, adapterWatts: Int?
    ) -> BatteryDetailSnapshot {
        let props = smartBatteryProps
        let description = powerSourceDesc ?? [:]
        let batteryData = props["BatteryData"] as? [String: Any] ?? [:]
        let telemetry = props["PowerTelemetryData"] as? [String: Any] ?? [:]
        let adapterDetails = props["AdapterDetails"] as? [String: Any] ?? [:]

        func batteryInt(_ key: String) -> Int? { props[key] as? Int ?? batteryData[key] as? Int }

        let batteryKeys = ["CurrentCapacity", "MaxCapacity", "DesignCapacity", "CycleCount", "Voltage",
                           "Amperage", "Temperature", "IsCharging", "FullyCharged", "AppleRawMaxCapacity",
                           "NominalChargeCapacity", "AppleRawCurrentCapacity"]
        let hasBatteryData = !batteryData.isEmpty || batteryKeys.contains { props[$0] != nil }
        let isPresent = description[kIOPSIsPresentKey] as? Bool ?? props["BatteryInstalled"] as? Bool
            ?? (!description.isEmpty || hasBatteryData)
        let powerSource = description[kIOPSPowerSourceStateKey] as? String
        let isPluggedIn = props["ExternalConnected"] as? Bool
            ?? powerSource.map { $0 == kIOPSACPowerValue } ?? (adapterWatts.map { $0 > 0 } ?? false)
        let reportedMax = batteryInt("MaxCapacity")
        let reportedCurrent = batteryInt("CurrentCapacity")
        // Apple Silicon can report CurrentCapacity and MaxCapacity on a 0–100 scale.
        let maxMah = positive(batteryInt("NominalChargeCapacity")) ?? positive(batteryInt("AppleRawMaxCapacity"))
            ?? positive(batteryInt("FullChargeCapacity")) ?? reportedMax.flatMap { $0 > 100 ? $0 : nil }
        let currentMah = nonnegative(batteryInt("AppleRawCurrentCapacity")) ?? nonnegative(batteryInt("RemainingCapacity"))
            ?? ((reportedMax ?? 0) > 100 ? nonnegative(reportedCurrent) : nil)
        let designMah = positive(batteryInt("DesignCapacity"))
        let charge = percent(description[kIOPSCurrentCapacityKey] as? Int, of: description[kIOPSMaxCapacityKey] as? Int)
            ?? percent(reportedCurrent, of: reportedMax) ?? percent(currentMah, of: maxMah) ?? 0
        let isCharging = isPresent && (description[kIOPSIsChargingKey] as? Bool ?? props["IsCharging"] as? Bool ?? false)
        let isFullyCharged = isPresent && (description[kIOPSIsChargedKey] as? Bool ?? props["FullyCharged"] as? Bool
            ?? (charge >= 100 && !isCharging))
        let voltage = (positive(batteryInt("Voltage")) ?? positive(description[kIOPSVoltageKey] as? Int))
            .map { Double($0) / 1_000 }
        // IOKit may publish negative current as an unsigned, two's-complement number.
        let amperage = (props["Amperage"] as? NSNumber ?? batteryData["Amperage"] as? NSNumber
            ?? description[kIOPSCurrentKey] as? NSNumber).map { Int($0.int32Value) }
        let temperature = positive(batteryInt("Temperature")).map { Double($0) / 10 - 273.15 }
        var systemWatts = nonnegative(telemetry["SystemLoad"] as? Int).map { Double($0) / 1_000 }
        if systemWatts == nil, !isPluggedIn, let voltage, let amperage, amperage < 0 {
            systemWatts = voltage * -Double(amperage) / 1_000
        }

        let timeRemaining: Int?
        if isCharging {
            timeRemaining = minutes(description[kIOPSTimeToFullChargeKey] as? Int) ?? minutes(batteryInt("AvgTimeToFull"))
        } else if !isPluggedIn || powerSource == kIOPSBatteryPowerValue {
            timeRemaining = minutes(description[kIOPSTimeToEmptyKey] as? Int)
                ?? minutes(batteryInt("AvgTimeToEmpty")) ?? minutes(batteryInt("TimeRemaining"))
        } else {
            timeRemaining = nil
        }

        return BatteryDetailSnapshot(
            isPresent: isPresent, isPluggedIn: isPluggedIn, isCharging: isCharging, isFullyCharged: isFullyCharged,
            chargePercent: isPresent ? Int(charge.rounded()) : 0,
            currentCapacityMah: isPresent ? currentMah : nil,
            maxCapacityMah: isPresent ? maxMah : nil,
            designCapacityMah: isPresent ? designMah : nil,
            healthPercent: isPresent ? percent(maxMah, of: designMah) : nil,
            cycleCount: isPresent ? nonnegative(batteryInt("CycleCount")) : nil,
            temperatureC: isPresent ? temperature : nil,
            voltageV: isPresent ? voltage : nil,
            amperageMa: isPresent ? amperage : nil,
            systemWatts: systemWatts,
            timeRemainingMinutes: isPresent ? timeRemaining : nil,
            adapterWatts: isPluggedIn ? positive(adapterWatts) ?? positive(adapterDetails[kIOPSPowerAdapterWattsKey] as? Int) : nil
        )
    }

    private static func positive(_ value: Int?) -> Int? { value.flatMap { $0 > 0 ? $0 : nil } }
    private static func nonnegative(_ value: Int?) -> Int? { value.flatMap { $0 >= 0 ? $0 : nil } }
    private static func minutes(_ value: Int?) -> Int? { nonnegative(value).flatMap { $0 < 65_535 ? $0 : nil } }

    private static func percent(_ current: Int?, of maximum: Int?) -> Double? {
        guard let current = nonnegative(current), let maximum = positive(maximum) else { return nil }
        return min(100, Double(current) / Double(maximum) * 100)
    }

    private static func readSmartBatteryProperties() -> [String: Any] {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != IO_OBJECT_NULL else { return [:] }
        defer { IOObjectRelease(service) }

        var properties: Unmanaged<CFMutableDictionary>?
        let status = IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0)
        let retainedProperties = properties?.takeRetainedValue()
        guard status == KERN_SUCCESS else { return [:] }
        return retainedProperties as? [String: Any] ?? [:]
    }
}
