import Foundation
import ThinkBookShared
import Testing

@Suite struct CooperativeCodableTests {
    @Test func oldSnapshotAndCooperativeStatusDefaultNewFields() throws {
        let json = Data("""
        {"timestamp":1000,"profileID":"smart","observeOnly":false,"cooperative":{"enabled":true,"cpuPowerShiftW":-3}}
        """.utf8)
        let snapshot = try IPCWire.decoder().decode(TelemetrySnapshot.self, from: json)
        #expect(snapshot.gpuPowerW == nil)
        #expect(snapshot.gpuPowerAvgW == nil)
        #expect(snapshot.gpuPowerLimitW == nil)
        #expect(snapshot.gpuMemoryC == nil)
        #expect(snapshot.gpuUtilPct == nil)
        #expect(snapshot.gpuMemoryUtilPct == nil)
        #expect(snapshot.gpuEncodeUtilPct == nil)
        #expect(snapshot.gpuDecodeUtilPct == nil)
        #expect(snapshot.gpuGraphicsClockMHz == nil)
        #expect(snapshot.gpuGraphicsTargetClockMHz == nil)
        #expect(snapshot.gpuMemoryClockMHz == nil)
        #expect(snapshot.gpuVideoClockMHz == nil)
        #expect(snapshot.gpuThrottleReasons == nil)
        #expect(snapshot.gpuVramTotalBytes == nil)
        #expect(snapshot.gpuVramUsedBytes == nil)
        #expect(snapshot.gpuTgpActive == nil)
        #expect(snapshot.gpuTelemetrySource == nil)
        #expect(snapshot.cooperative.enabled)
        #expect(snapshot.cooperative.cpuPowerShiftW == -3)
        #expect(snapshot.cooperative.combinedPowerW == nil)
        #expect(snapshot.cooperative.combinedPowerBudgetW == nil)
        #expect(snapshot.cooperative.combinedPowerHeadroomW == nil)
        #expect(snapshot.cooperative.gpuPowerFeedforwardRPM == 0)
        #expect(snapshot.cooperative.gpuControlSource == nil)
    }

    @Test func newGpuTelemetryAndCooperativeFieldsRoundTrip() throws {
        var snapshot = TelemetrySnapshot(timestamp: Date(timeIntervalSince1970: 1), profileID: "smart", observeOnly: false)
        snapshot.gpuPowerW = 16.228
        snapshot.gpuPowerAvgW = 15.561
        snapshot.gpuPowerLimitW = 115
        snapshot.gpuMemoryC = 62.25
        snapshot.gpuUtilPct = 25
        snapshot.gpuMemoryUtilPct = 10
        snapshot.gpuEncodeUtilPct = 0
        snapshot.gpuDecodeUtilPct = 40
        snapshot.gpuGraphicsClockMHz = 1605
        snapshot.gpuGraphicsTargetClockMHz = 1800
        snapshot.gpuMemoryClockMHz = 6750
        snapshot.gpuVideoClockMHz = 1350
        snapshot.gpuThrottleReasons = 0x8000_0040
        snapshot.gpuVramTotalBytes = 8_589_934_592
        snapshot.gpuVramUsedBytes = 4_294_967_296
        snapshot.gpuTgpActive = false
        snapshot.gpuTelemetrySource = "rusd"
        snapshot.cooperative = .init(enabled: true, combinedPowerW: 164, combinedPowerBudgetW: 152.75,
                                     combinedPowerHeadroomW: -11.25, gpuPowerFeedforwardRPM: 318,
                                     gpuControlSource: "power")
        let encoded = try IPCWire.encoder().encode(snapshot)
        #expect(try IPCWire.decoder().decode(TelemetrySnapshot.self, from: encoded) == snapshot)
    }

    private func roundTrip<T: Codable>(_ value: T) throws -> T {
        try IPCWire.decoder().decode(T.self, from: IPCWire.encoder().encode(value))
    }

    @Test func legacyConfigAndSnapshotDecodeWithSafeDefaults() throws {
        let config = try IPCWire.decoder().decode(DaemonConfig.self, from: Data("""
        {"activeProfileID":"office","customProfiles":[],"profileOverrides":{},"biosCoTakeover":true}
        """.utf8))
        #expect(config.activeProfileID == "office")
        #expect(config.biosCoTakeover)
        #expect(config.cooperative == .init())

        let legacy = Data("""
        {"timestamp":12000,"profileID":"office","observeOnly":true,"action":"observe",
         "reason":"legacy","ecCpuC":61,"fan1RPM":2100,"cpuPackagePowerW":27,"requestedRPM":{"fan1":0,"fan2":0},
         "firmwareLimits":{"cpu_cross_spl_w":35}}
        """.utf8)
        let snapshot = try IPCWire.decoder().decode(TelemetrySnapshot.self, from: legacy)
        #expect(snapshot.timestamp == Date(timeIntervalSince1970: 12))
        #expect(snapshot.profileID == "office" && snapshot.observeOnly)
        #expect(snapshot.ecCpuC == 61 && snapshot.cpuPackagePowerW == 27)
        #expect(snapshot.firmwareLimits["cpu_cross_spl_w"] == 35)
        #expect(snapshot.powerSource == .unknown)
        #expect(snapshot.cooperative == .init())
        #expect(snapshot.health == .init())
        #expect(snapshot.cpuPackagePowerRawW == nil)
    }

    @Test func partialObjectsUseDefaultsAndConfigClampsOnLoadAndSave() throws {
        let defaults = Data("{}".utf8)
        #expect(try IPCWire.decoder().decode(CooperativeConfig.self, from: defaults) == .init())
        #expect(try IPCWire.decoder().decode(CooperativeStatus.self, from: defaults) == .init())
        #expect(try IPCWire.decoder().decode(DaemonHealth.self, from: defaults) == .init())
        #expect(try IPCWire.decoder().decode(IPCParameters.self, from: defaults) == .init())

        let incoming = Data("""
        {"cooperative":{"enabled":true,"skinTempTargetC":90,"minCpuStapmW":5,"maxFanFeedforwardRPM":1600}}
        """.utf8)
        let config = try IPCWire.decoder().decode(DaemonConfig.self, from: incoming)
        #expect(config.cooperative == .init(enabled: true, skinTempTargetC: 55, minCpuStapmW: 15, maxFanFeedforwardRPM: 1200))
        var outgoing = DaemonConfig()
        outgoing.cooperative = .init(skinTempTargetC: .nan, minCpuStapmW: 85, maxFanFeedforwardRPM: -200)
        #expect(try roundTrip(outgoing).cooperative == .init(skinTempTargetC: 46, minCpuStapmW: 65, maxFanFeedforwardRPM: 0))
    }

    @Test func cooperativeContractAndHealthRoundTrip() throws {
        let config = CooperativeConfig(enabled: true, policy: .quietSkin, skinTempTargetC: 42,
                                       minCpuStapmW: 30, maxFanFeedforwardRPM: 415)
        let status = CooperativeStatus(
            enabled: true, policy: .quietSkin, regime: .thermalSaturated, reason: "热饱和",
            baseCpuStapmW: 85, targetCpuStapmW: 35, targetCpuSlowW: 42, targetCpuFastW: 50, targetCpuTctlC: 88,
            cpuPowerShiftW: -50, fan1FeedforwardRPM: 415, fan2FeedforwardRPM: 415, effectiveSharedDeltaRPM: 300,
            gpuThermalPressure: 0.95, skinThermalPressure: 1, cpuTempSlopeCPerSec: 2.5, gpuTempSlopeCPerSec: 0.5,
            lastSmuApplyAt: Date(timeIntervalSince1970: 200), smuAdjustmentCount: 4)
        let health = DaemonHealth(
            grade: .degraded, uptimeSec: 50.5, tickCount: 50, sensorGlitchesRejected: 4, raplGlitchesRejected: 2,
            duplicateEcSweeps: 12, staleEcSweeps: 1, fanReconnectCount: 1, fanConsecutiveFailures: 2,
            gpuPollFailures: 5, gpuConsecutiveFailures: 5, smuApplyCount: 12, smuFailureCount: 2,
            smuLastDurationMs: 24, raplAvailable: true, powerMonitorActive: true,
            configRecoveredWarning: "已恢复配置", activeWarnings: ["GPU 遥测读取失败"])
        #expect(try roundTrip(config) == config)
        #expect(try roundTrip(status) == status)
        #expect(try roundTrip(health) == health)
        var snapshot = TelemetrySnapshot(timestamp: Date(timeIntervalSince1970: 250), profileID: "beast", observeOnly: false)
        snapshot.powerSource = .ac
        snapshot.cooperative = status
        snapshot.health = health
        snapshot.cpuPackagePowerW = 80
        snapshot.cpuPackagePowerRawW = 240
        #expect(try roundTrip(snapshot) == snapshot)
    }

    @Test func cooperativeAndClearFaultMethodsRoundTripWithAcknowledgmentOrErrorSnapshot() throws {
        let config = DaemonConfig(cooperative: .init(enabled: true, policy: .gpuPriority))
        let request = IPCRequest(id: .number(1), method: .setCooperativeConfig, params: .init(cooperative: config.cooperative))
        #expect(try roundTrip(request) == request && request.method == "setCooperativeConfig")
        let clear = IPCRequest(id: .number(2), method: .clearFaultLatch)
        #expect(try roundTrip(clear) == clear && clear.method == "clearFaultLatch")
        #expect(try roundTrip(IPCMethod.setCooperativeConfig) == .setCooperativeConfig)
        #expect(try roundTrip(IPCMethod.clearFaultLatch) == .clearFaultLatch)

        var snapshot = TelemetrySnapshot(timestamp: Date(timeIntervalSince1970: 50), profileID: "smart", observeOnly: false)
        let success = IPCResponse(id: request.id, result: .init(status: snapshot, profiles: config.profiles, config: config))
        #expect(try roundTrip(success).result?.config == config)
        snapshot.faultLatched = "fan1 tach"
        let rejected = IPCResponse(id: clear.id, error: .init(code: -32000, message: "EC unavailable", data: snapshot))
        let decoded = try roundTrip(rejected)
        #expect(decoded.result == nil && decoded.error?.data == snapshot)
    }
}
