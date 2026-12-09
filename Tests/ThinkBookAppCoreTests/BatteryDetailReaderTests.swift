import Foundation
import Testing
import ThinkBookAppCore

@Suite struct BatteryDetailReaderTests {
    @Test func parsesChargingBatteryAndAdapter() throws {
        let snapshot = BatteryDetailReader.parse(
            smartBatteryProps: [
                "BatteryInstalled": true, "ExternalConnected": true, "IsCharging": true,
                "CurrentCapacity": 3_600, "MaxCapacity": 4_500, "DesignCapacity": 5_000,
                "CycleCount": 122, "Temperature": 2_981, "Voltage": 12_250, "Amperage": 1_200,
                "PowerTelemetryData": ["SystemLoad": 17_500],
            ],
            powerSourceDesc: ["Power Source State": "AC Power", "Is Charging": true,
                              "Time to Full Charge": 42, "Time to Empty": 200],
            adapterWatts: 65
        )

        #expect(snapshot.isPresent)
        #expect(snapshot.isPluggedIn)
        #expect(snapshot.isCharging)
        #expect(!snapshot.isFullyCharged)
        #expect(snapshot.chargePercent == 80)
        #expect(snapshot.currentCapacityMah == 3_600)
        #expect(snapshot.maxCapacityMah == 4_500)
        #expect(snapshot.designCapacityMah == 5_000)
        #expect(snapshot.healthPercent == 90)
        #expect(snapshot.cycleCount == 122)
        let temperature = try #require(snapshot.temperatureC)
        #expect(abs(temperature - 24.95) < 0.000_001)
        #expect(snapshot.voltageV == 12.25)
        #expect(snapshot.amperageMa == 1_200)
        #expect(snapshot.systemWatts == 17.5)
        #expect(snapshot.timeRemainingMinutes == 42)
        #expect(snapshot.adapterWatts == 65)
    }

    @Test(arguments: [NSNumber(value: -1_500), NSNumber(value: UInt32.max - 1_499), NSNumber(value: UInt64.max - 1_499)])
    func parsesDischargingBatteryWithSignedCurrent(_ amperage: NSNumber) {
        let snapshot = BatteryDetailReader.parse(
            smartBatteryProps: [
                "CurrentCapacity": 43, "MaxCapacity": 100, "AppleRawCurrentCapacity": 2_250,
                "NominalChargeCapacity": 4_750, "AppleRawMaxCapacity": 4_600, "DesignCapacity": 5_000,
                "Voltage": 12_000, "Amperage": amperage,
            ],
            powerSourceDesc: ["Power Source State": "Battery Power", "Time to Empty": 118,
                              "Current Capacity": 44, "Max Capacity": 100],
            adapterWatts: nil
        )

        #expect(snapshot.isPresent)
        #expect(!snapshot.isPluggedIn)
        #expect(!snapshot.isCharging)
        #expect(snapshot.chargePercent == 44)
        #expect(snapshot.currentCapacityMah == 2_250)
        #expect(snapshot.maxCapacityMah == 4_750)
        #expect(snapshot.healthPercent == 95)
        #expect(snapshot.amperageMa == -1_500)
        #expect(snapshot.systemWatts == 18)
        #expect(snapshot.timeRemainingMinutes == 118)
        #expect(snapshot.adapterWatts == nil)
    }

    @Test func readsNestedCapacityAndClampsDisplayedPercentages() {
        let snapshot = BatteryDetailReader.parse(
            smartBatteryProps: [
                "CurrentCapacity": 110, "MaxCapacity": 100, "FullyCharged": true, "ExternalConnected": true,
                "BatteryData": ["RemainingCapacity": 5_200, "AppleRawMaxCapacity": 5_100, "DesignCapacity": 5_000],
                "AdapterDetails": ["Watts": 96],
            ],
            powerSourceDesc: nil,
            adapterWatts: nil
        )

        #expect(snapshot.isPresent)
        #expect(snapshot.isFullyCharged)
        #expect(snapshot.chargePercent == 100)
        #expect(snapshot.healthPercent == 100)
        #expect(snapshot.currentCapacityMah == 5_200)
        #expect(snapshot.maxCapacityMah == 5_100)
        #expect(snapshot.adapterWatts == 96)
        #expect(snapshot.timeRemainingMinutes == nil)
    }

    @Test func missingFieldsAndUnknownTimeRemainUnavailable() {
        let empty = BatteryDetailReader.parse(smartBatteryProps: [:], powerSourceDesc: nil, adapterWatts: nil)
        #expect(!empty.isPresent)
        #expect(!empty.isPluggedIn)
        #expect(!empty.isCharging)
        #expect(!empty.isFullyCharged)
        #expect(empty.chargePercent == 0)
        #expect(empty.currentCapacityMah == nil)
        #expect(empty.maxCapacityMah == nil)
        #expect(empty.designCapacityMah == nil)
        #expect(empty.healthPercent == nil)
        #expect(empty.cycleCount == nil)
        #expect(empty.temperatureC == nil)
        #expect(empty.voltageV == nil)
        #expect(empty.amperageMa == nil)
        #expect(empty.systemWatts == nil)
        #expect(empty.timeRemainingMinutes == nil)
        #expect(empty.adapterWatts == nil)
        #expect(BatteryDetailReader.parse(smartBatteryProps: [:], powerSourceDesc: [:], adapterWatts: nil) == empty)

        let partial = BatteryDetailReader.parse(
            smartBatteryProps: ["BatteryInstalled": true, "CurrentCapacity": 50, "MaxCapacity": 100,
                                "Temperature": 0, "DesignCapacity": 0, "AvgTimeToEmpty": 65_535],
            powerSourceDesc: ["Time to Empty": -1], adapterWatts: nil
        )
        #expect(partial.isPresent)
        #expect(partial.chargePercent == 50)
        #expect(partial.currentCapacityMah == nil)
        #expect(partial.maxCapacityMah == nil)
        #expect(partial.healthPercent == nil)
        #expect(partial.temperatureC == nil)
        #expect(partial.timeRemainingMinutes == nil)
    }

    @Test func canReportACWhenBatteryIsAbsent() {
        let snapshot = BatteryDetailReader.parse(
            smartBatteryProps: ["BatteryInstalled": false, "ExternalConnected": true, "CurrentCapacity": 50],
            powerSourceDesc: nil, adapterWatts: 60
        )
        #expect(!snapshot.isPresent)
        #expect(snapshot.isPluggedIn)
        #expect(snapshot.chargePercent == 0)
        #expect(snapshot.adapterWatts == 60)
    }

    @Test func readsLivePowerSources() {
        let snapshot = BatteryDetailReader.read()
        #expect((0...100).contains(snapshot.chargePercent))
    }
}
