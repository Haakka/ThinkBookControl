import Darwin
import Foundation
import ThinkBookShared
import Testing

@Suite struct SharedProtocolTests {
    @Test func testRaplWraparoundAndPowerBounds() {
        var calculator = RaplPowerCalculator()
        #expect(calculator.update(.init(energyCounter: 0xFFFF_FF00, energyUnitExponent: 10, uptimeNs: 1_000_000_000)) == nil)
        #expect(calculator.update(.init(energyCounter: 0x300, energyUnitExponent: 10, uptimeNs: 2_000_000_000)) == 1)
        #expect(calculator.update(.init(energyCounter: 0x400, energyUnitExponent: 10, uptimeNs: 2_199_999_999)) == nil)
        #expect(calculator.update(.init(energyCounter: 0x500, energyUnitExponent: 10, uptimeNs: 12_200_000_000)) == nil)
        #expect(calculator.update(.init(energyCounter: 0xFFF0_0000, energyUnitExponent: 10, uptimeNs: 13_200_000_000)) == nil)
        #expect(calculator.update(.init(energyCounter: 0, energyUnitExponent: 10, uptimeNs: 1_000_000_000)) == nil)
        #expect(calculator.update(.init(energyCounter: 256_000, energyUnitExponent: 10, uptimeNs: 2_000_000_000)) == 250)
        #expect(calculator.update(.init(energyCounter: 256_000, energyUnitExponent: 10, uptimeNs: 12_000_000_000)) == 0)
        #expect(calculator.update(.init(energyCounter: 256_000, energyUnitExponent: 10, uptimeNs: 12_200_000_000)) == 0)
    }

    @Test func testAutoCoRestartsFromDurableStepAndRecommendsDeepMargin() throws {
        var machine = AutoCoStateMachine()
        let started = machine.start(.deep, bootID: "boot1")
        #expect(started)
        machine.passBaseline(.init(co: 0))
        #expect(machine.state.phase == .singleCorePulse)
        for offset in [-5, -10, -15, -18, -20] {
            #expect(machine.state.candidateCO == offset)
            machine.passSingleCore()
            machine.passCandidate(.init(co: offset))
        }
        #expect(machine.state.candidateCO == -22)
        let saved = try IPCWire.encoder().encode(machine.state)
        var restored = try AutoCoStateMachine(state: IPCWire.decoder().decode(AutoCoProbeState.self, from: saved))
        let sameBoot = restored.recoverAfterReboot(bootID: "boot1")
        #expect(!sameBoot)
        let rebooted = restored.recoverAfterReboot(bootID: "boot2")
        #expect(rebooted)
        #expect(restored.state.status == .recoveredAfterReboot)
        #expect(restored.state.failedCO == -22)
        #expect(restored.state.lastPassedCO == -20)
        #expect(restored.state.recommendedCO == -17)
        #expect(restored.state.holdCOAtZero)
        restored.dismiss()
        #expect(restored.state.status == .idle)
        #expect(restored.state.holdCOAtZero)
    }

    @Test func testAutoCoQuickFirstCandidateCrashAndCompletedRun() {
        var machine = AutoCoStateMachine()
        let started = machine.start(.quick, bootID: "first")
        #expect(started)
        machine.passBaseline(.init(co: 0))
        let rebooted = machine.recoverAfterReboot(bootID: "second")
        #expect(rebooted)
        #expect(machine.state.failedCO == -10)
        #expect(machine.state.recommendedCO == 0)

        let restarted = machine.start(.quick, bootID: "second")
        #expect(restarted)
        machine.passBaseline(.init(co: 0))
        for offset in [-10, -15, -20, -25] {
            #expect(machine.state.candidateCO == offset)
            machine.passSingleCore()
            machine.passCandidate(.init(co: offset, allCoreScore: 1200, meanPackagePowerW: 60))
        }
        #expect(machine.state.status == .completed)
        #expect(machine.state.recommendedCO == -20)
        #expect(machine.state.steps.last?.performancePerWatt == 20)
        #expect(machine.state.candidateCO == nil)
    }

    @Test func testProfilesAndDefaultsMatchRequestedScenarios() throws {
        let config = DaemonConfig()
        #expect(config.activeProfile.id == "smart")
        #expect(config.profiles.map(\.name) == ["省电", "办公", "智能", "野兽", "原厂托管"])
        #expect(config.profiles.compactMap(\.cpuTuning).map(\.stapmW) == [25, 40, 55, 85])
        #expect(config.profiles.compactMap(\.cpuTuning).map(\.slowW) == [35, 50, 65, 105])
        #expect(config.profiles.compactMap(\.cpuTuning).map(\.fastW) == [45, 60, 75, 120])
        #expect(config.profiles.compactMap(\.cpuTuning).map(\.tctlC) == [72, 78, 82, 92])
        #expect(config.profiles.compactMap(\.cpuTuning).map(\.coAll) == [-15, -15, -15, -15])
        #expect(config.profiles.compactMap(\.batteryHz) == [60, 240, 240, 240])
        #expect(ScenarioProfile.smart.cpuCurve.map(\.rpm) == [1900, 2300, 2900, 3500, 4100, 4700, 5500])
        #expect(ScenarioProfile.smart.gpuCurve.map(\.tempC) == [45, 55, 63, 70, 76, 83, 90])
        let json = Data(#"{"stapmW":55,"slowW":65,"fastW":75,"tctlC":82,"coAll":-100}"#.utf8)
        var decoded = try IPCWire.decoder().decode(CpuTuningConfig.self, from: json)
        #expect(decoded.coAll == -25)
        decoded.coAll = 42
        #expect(decoded.coAll == 0)
    }

    @Test func testJSONRPCRoundTripForRequestsResponseErrorAndTelemetryEvent() throws {
        let parameters = IPCParameters(
            profileID: "bench", profile: .smart, fan1RPM: 2000, fan2RPM: 2500, seconds: 60,
            cpuCurve: ScenarioProfile.eco.cpuCurve, gpuCurve: ScenarioProfile.eco.gpuCurve,
            smoothing: ScenarioProfile.eco.smoothing, cpuTuning: ScenarioProfile.eco.cpuTuning,
            enabled: true, mode: .deep
        )
        for method in IPCMethod.allCases {
            let request = IPCRequest(id: .string("request"), method: method, params: parameters)
            let line = try IPCWire.line(request)
            #expect(line.last == 0x0a)
            #expect(line.filter { $0 == 0x0a }.count == 1)
            #expect(try IPCWire.decoder().decode(IPCRequest.self, from: line) == request)
        }
        var status = TelemetrySnapshot(timestamp: Date(timeIntervalSince1970: 42), profileID: "smart", observeOnly: false)
        status.thermalFuseActive = true
        status.cpuPackagePowerW = 43.5
        status.fan2RPM = 3800
        status.manualFan = .init(fan1RPM: 2000, fan2RPM: 2300, expiresAt: Date(timeIntervalSince1970: 102))
        let response = IPCResponse(id: .number(7), result: .init(status: status, subscribed: true))
        #expect(try IPCWire.decoder().decode(IPCResponse.self, from: IPCWire.line(response)) == response)

        let error = IPCResponse(id: nil, error: .init(code: -32700, message: "Parse error"))
        let errorLine = try IPCWire.line(error)
        #expect(String(decoding: errorLine, as: UTF8.self).contains(#""id":null"#))
        #expect(try IPCWire.decoder().decode(IPCResponse.self, from: errorLine) == error)

        let event = IPCEvent(telemetry: status)
        #expect(try IPCWire.decoder().decode(IPCEvent.self, from: IPCWire.line(event)) == event)
    }

    @Test func testGetGpuProcessesRoundTrip() throws {
        let request = IPCRequest(id: .number(8), method: .getGpuProcesses)
        let decoded = try IPCWire.decoder().decode(IPCRequest.self, from: IPCWire.line(request))
        #expect(decoded == request)
        #expect(decoded.method == "getGpuProcesses")
        #expect(decoded.params == nil)

        let status = TelemetrySnapshot(timestamp: Date(timeIntervalSince1970: 42), profileID: "smart", observeOnly: true)
        let process = GpuProcessUsage(pid: 17, gpuUtilPct: 7, memUtilPct: 88, encUtilPct: 4, decUtilPct: 6)
        #expect(process.id == 17)
        #expect(process.maxUtilPct == 88)
        for processes: [GpuProcessUsage]? in [nil, [], [process]] {
            let response = IPCResponse(id: decoded.id, result: .init(status: status, gpuProcesses: processes))
            let frame = try IPCWire.line(response)
            #expect(try IPCWire.decoder().decode(IPCResponse.self, from: frame) == response)
            let object = try #require(JSONSerialization.jsonObject(with: frame) as? [String: Any])
            let result = try #require(object["result"] as? [String: Any])
            #expect(result.keys.contains("gpuProcesses") == (processes != nil))
            if processes == [process] {
                let entries = try #require(result["gpuProcesses"] as? [[String: Int]])
                #expect(entries == [["pid": 17, "gpuUtilPct": 7, "memUtilPct": 88, "encUtilPct": 4, "decUtilPct": 6]])
            }
        }
    }

    @Test func testJSONRPCControlCenterFieldNames() throws {
        let cases: [(IPCMethod, IPCParameters?, Set<String>)] = [
            (.exportDiagnostics, nil, []),
            (.applyCpuTuning, .init(cpuTuning: ScenarioProfile.smart.cpuTuning), ["cpuTuning"]),
            (.startAutoCoProbe, .init(mode: .deep), ["mode"]),
            (.updateProfileCurve, .init(profileID: "smart", cpuCurve: ScenarioProfile.smart.cpuCurve,
                                      gpuCurve: ScenarioProfile.smart.gpuCurve, smoothing: ScenarioProfile.smart.smoothing),
             ["profileID", "cpuCurve", "gpuCurve", "smoothing"]),
            (.saveCustomProfile, .init(profile: .smart), ["profile"]),
        ]
        for (method, params, fields) in cases {
            let data = try IPCWire.line(IPCRequest(id: .number(42), method: method, params: params))
            let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(json["method"] as? String == method.rawValue)
            let payload = json["params"] as? [String: Any] ?? [:]
            #expect(Set(payload.keys) == fields)
        }
        let acknowledgement = IPCAcknowledgement(status: .init(profileID: "smart", observeOnly: true), config: .init())
        let data = try IPCWire.line(IPCResponse(id: .number(42), result: acknowledgement))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let result = try #require(json["result"] as? [String: Any])
        #expect(Set(result.keys) == ["status", "config"])
    }

    @Test func testFrameLimitIncludesDelimiter() throws {
        let maximumString = String(repeating: "x", count: IPCWire.maxFrameBytes - 3)
        #expect(try IPCWire.line(maximumString).count == IPCWire.maxFrameBytes)
        #expect(throws: IPCError.self) { try IPCWire.line(maximumString + "x") }
    }

    @Test func testDaemonPeerChecksKernelUID() throws {
        var descriptors = [Int32](repeating: -1, count: 2)
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors) == 0)
        defer { descriptors.forEach { _ = close($0) } }
        if geteuid() == 0 {
            try IPCWire.verifyDaemonPeer(descriptors[0])
        } else {
            #expect(throws: IPCError.self) { try IPCWire.verifyDaemonPeer(descriptors[0]) }
        }
    }

    @Test func testDaemonFileRejectsSymlinksAndNamedPipes() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let target = directory.appendingPathComponent("state")
        let link = directory.appendingPathComponent("link")
        let fifo = directory.appendingPathComponent("fifo")
        #expect(try IPCWire.readDaemonFile(at: target.path) == nil)
        let data = Data("{}".utf8)
        try data.write(to: target)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        try #require(mkfifo(fifo.path, 0o600) == 0)
        #expect(throws: POSIXError.self) { try IPCWire.readDaemonFile(at: link.path) }
        #expect(throws: IPCError.self) { try IPCWire.readDaemonFile(at: fifo.path) }
        if geteuid() == 0 {
            #expect(try IPCWire.readDaemonFile(at: target.path) == data)
        } else {
            #expect(throws: IPCError.self) { try IPCWire.readDaemonFile(at: target.path) }
        }
    }

    @Test func testProbeWithUnknownPreviousBootHoldsZeroAndBoundsRecommendation() {
        var state = AutoCoProbeState()
        state.status = .running
        state.candidateCO = -20
        state.lastPassedCO = Int.max
        var machine = AutoCoStateMachine(state: state)
        let recovered = machine.recoverAfterReboot(bootID: "known-boot")
        #expect(recovered)
        #expect(machine.state.holdCOAtZero)
        #expect(machine.state.candidateCO == nil)
        #expect(machine.state.failedCO == -20)
        #expect(machine.state.recommendedCO == 0)
    }
}
