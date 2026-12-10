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
        for offset in [-10, -15, -18, -20] {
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
        #expect(restored.state.recommendedCO == -18)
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
        let scores: [Double] = [1100, 1140, 1165, 1185, 1200]
        for (offset, score) in zip(AutoCoProbeMode.quick.candidates, scores) {
            #expect(machine.state.candidateCO == offset)
            machine.passSingleCore()
            machine.passCandidate(.init(co: offset, allCoreScore: score, meanPackagePowerW: 60))
        }
        #expect(machine.state.status == .completed)
        #expect(machine.state.recommendedCO == -20)
        #expect(machine.state.steps.last?.performancePerWatt == 20)
        #expect(machine.state.candidateCO == nil)
    }

    @Test func testAutoCoStopsAtFirstCandidateWhenThroughputRemainsBelowBaseline() {
        var machine = AutoCoStateMachine()
        _ = machine.start(.quick, bootID: "boot")
        machine.passBaseline(.init(co: 0, allCoreScore: 1000))
        machine.passSingleCore()

        let result = AutoCoStepResult(co: -10, allCoreScore: 950)
        #expect(machine.hasThroughputRegression(result))
        #expect(machine.state.candidateCO == -10)
        #expect(machine.state.steps.isEmpty)
        machine.passCandidate(result)

        #expect(machine.state.status == .completed)
        #expect(machine.state.failedCO == -10)
        #expect(machine.state.lastPassedCO == 0)
        #expect(machine.state.recommendedCO == 0)
        #expect(machine.state.candidateCO == nil)
        #expect(machine.state.steps == [result])
        #expect(!machine.state.holdCOAtZero)
    }

    @Test func testAutoCoDetectsLossAgainstPreviousCandidateAboveBaseline() throws {
        var machine = AutoCoStateMachine()
        _ = machine.start(.quick, bootID: "boot")
        machine.passBaseline(.init(co: 0, allCoreScore: 1000))
        machine.passSingleCore()
        machine.passCandidate(.init(co: -10, allCoreScore: 1200))
        machine.passSingleCore()
        machine.passCandidate(.init(co: -15, allCoreScore: 1250))
        machine.passSingleCore()
        machine.passCandidate(.init(co: -18, allCoreScore: 1170, meanPackagePowerW: 50))

        let saved = try IPCWire.encoder().encode(machine.state)
        let restored = try IPCWire.decoder().decode(AutoCoProbeState.self, from: saved)
        #expect(restored.status == .completed)
        #expect(restored.failedCO == -18)
        #expect(restored.lastPassedCO == -15)
        #expect(restored.recommendedCO == -13)
        #expect(restored.steps.last?.performancePerWatt == 23.4)
    }

    @Test func testAutoCoContinuesWhenThroughputRecoversOnRetest() {
        var machine = AutoCoStateMachine()
        _ = machine.start(.quick, bootID: "boot")
        machine.passBaseline(.init(co: 0, allCoreScore: 1000))
        machine.passSingleCore()

        #expect(machine.hasThroughputRegression(.init(co: -10, allCoreScore: 920)))
        let retest = AutoCoStepResult(co: -10, allCoreScore: 951)
        machine.passCandidate(retest)

        #expect(machine.state.status == .running)
        #expect(machine.state.failedCO == nil)
        #expect(machine.state.lastPassedCO == -10)
        #expect(machine.state.candidateCO == -15)
        #expect(machine.state.steps == [retest])
    }

    @Test func testPerCcdProbeResetsBaselineAndCarriesOnlyItsOwnRecommendation() {
        var machine = AutoCoStateMachine()
        _ = machine.start(.quick, bootID: "boot", perCcd: true)
        #expect(machine.state.ccd == .ccd0)
        #expect(machine.state.ccd?.offsets(for: -10) == .init(ccd0: -10, ccd1: 0))
        machine.passBaseline(.init(co: 0, allCoreScore: 1000))
        machine.passSingleCore()
        machine.passCandidate(.init(co: -10, allCoreScore: 1040))
        machine.passSingleCore()
        machine.passCandidate(.init(co: -15, allCoreScore: 970))

        #expect(machine.state.ccd == .ccd1)
        #expect(machine.state.phase == .baseline)
        #expect(machine.state.completedCcd0?.failedCO == -15)
        #expect(machine.state.completedCcd0?.recommendedCO == -8)
        #expect(machine.state.baseline == nil)
        #expect(machine.state.lastPassedCO == 0)
        #expect(machine.state.ccd?.offsets(for: -10) == .init(ccd0: 0, ccd1: -10))

        machine.passBaseline(.init(co: 0, allCoreScore: 980))
        let ccd1Scores: [Double] = [1000, 1020, 1030, 1040, 1041]
        for (offset, score) in zip(AutoCoProbeMode.quick.candidates, ccd1Scores) {
            machine.passSingleCore()
            machine.passCandidate(.init(co: offset, allCoreScore: score))
        }
        #expect(machine.state.status == .completed)
        #expect(machine.state.recommendedCO == nil)
        // CCD1 flattened between -20 and -22 (<0.25% gain), so it recommends -18 instead of -20.
        #expect(machine.state.recommendedCcdOffsets == .init(ccd0: -8, ccd1: -18))
    }

    @Test func testPerCcdProbeCanRecoverFromSerializedSecondStage() throws {
        var machine = AutoCoStateMachine()
        _ = machine.start(.quick, bootID: "first", perCcd: true)
        machine.passBaseline(.init(co: 0, allCoreScore: 1000))
        machine.passSingleCore()
        machine.passCandidate(.init(co: -10, allCoreScore: 1050))
        machine.passSingleCore()
        machine.passCandidate(.init(co: -15, allCoreScore: 950))
        machine.passBaseline(.init(co: 0, allCoreScore: 950))

        let bytes = try IPCWire.encoder().encode(machine.state)
        var restored = try AutoCoStateMachine(state: IPCWire.decoder().decode(AutoCoProbeState.self, from: bytes))
        let recovered = restored.recoverAfterReboot(bootID: "second")
        #expect(recovered)
        #expect(restored.state.holdCOAtZero)
        #expect(restored.state.ccd == .ccd1)
        #expect(restored.state.failedCO == -10)
        #expect(restored.state.recommendedCcdOffsets == .init(ccd0: -8, ccd1: 0))
    }

    @Test func testAutoTuningRecommenderMatchesEmpiricalFmaxAndClockStretching() {
        let baseCcd = CpuCcdOffsets(ccd0: -20, ccd1: -18)

        // eco 25W with Clock Stretching at 5450 MHz -> falls back to -15/-15 and caps at 4750 MHz
        let ecoPoints: [AutoFmaxPointResult] = [
            .init(mhz: 4500, singleCoreScore: 24541, singleCorePeakTempC: 67, singleCorePowerW: 25.2, allCoreScore: 305084, allCoreMeanTempC: 67, allCorePowerW: 25.1, allCoreFanRPM: 2100),
            .init(mhz: 4750, singleCoreScore: 24426, singleCorePeakTempC: 67, singleCorePowerW: 25.1, allCoreScore: 304707, allCoreMeanTempC: 67, allCorePowerW: 25.1, allCoreFanRPM: 2100),
            .init(mhz: 5000, singleCoreScore: 24899, singleCorePeakTempC: 67, singleCorePowerW: 25.2, allCoreScore: 302044, allCoreMeanTempC: 67, allCorePowerW: 25.1, allCoreFanRPM: 2100),
            .init(mhz: 5250, singleCoreScore: 24749, singleCorePeakTempC: 67, singleCorePowerW: 25.2, allCoreScore: 298429, allCoreMeanTempC: 67, allCorePowerW: 25.1, allCoreFanRPM: 2100),
            .init(mhz: 5450, singleCoreScore: 18739, singleCorePeakTempC: 68, singleCorePowerW: 25.2, allCoreScore: 262702, allCoreMeanTempC: 67.2, allCorePowerW: 25.1, allCoreFanRPM: 2100),
        ]
        let ecoRec = AutoTuningRecommender.recommend(
            target: .init(profileID: "eco", profileName: "省电", stapmW: 25),
            points: ecoPoints, baseCO: nil, baseCcdOffsets: baseCcd
        )
        #expect(ecoRec.clockStretchingDetected)
        #expect(ecoRec.recommendedCcdOffsets == .init(ccd0: -15, ccd1: -15))
        #expect(ecoRec.recommendedBoostLimitMHz == 4500 || ecoRec.recommendedBoostLimitMHz == 4750)
        #expect(ecoRec.fmaxPoints.last?.clockStretched == true)

        // smart 60W -> 5250 MHz stops before +13.4W / +4.5C wall at 5450 MHz
        let smartPoints: [AutoFmaxPointResult] = [
            .init(mhz: 4500, singleCoreScore: 30095, singleCorePeakTempC: 75, singleCorePowerW: 33.3, allCoreScore: 912344, allCoreMeanTempC: 70.7, allCorePowerW: 60.3, allCoreFanRPM: 3130),
            .init(mhz: 4750, singleCoreScore: 31790, singleCorePeakTempC: 71, singleCorePowerW: 34.9, allCoreScore: 957584, allCoreMeanTempC: 74.8, allCorePowerW: 70.8, allCoreFanRPM: 3285),
            .init(mhz: 5000, singleCoreScore: 33629, singleCorePeakTempC: 74, singleCorePowerW: 39.0, allCoreScore: 964555, allCoreMeanTempC: 75.3, allCorePowerW: 69.9, allCoreFanRPM: 3350),
            .init(mhz: 5250, singleCoreScore: 34954, singleCorePeakTempC: 74, singleCorePowerW: 48.1, allCoreScore: 966921, allCoreMeanTempC: 75.2, allCorePowerW: 69.9, allCoreFanRPM: 3400),
            .init(mhz: 5450, singleCoreScore: 36476, singleCorePeakTempC: 78, singleCorePowerW: 61.5, allCoreScore: 966778, allCoreMeanTempC: 75.3, allCorePowerW: 69.9, allCoreFanRPM: 3445),
        ]
        let smartRec = AutoTuningRecommender.recommend(
            target: .init(profileID: "smart", profileName: "智能", stapmW: 60),
            points: smartPoints, baseCO: nil, baseCcdOffsets: baseCcd
        )
        #expect(!smartRec.clockStretchingDetected)
        #expect(smartRec.recommendedCcdOffsets == baseCcd)
        #expect(smartRec.recommendedBoostLimitMHz == 5250)

        // beast 85W cool at 81.3C -> firmware control (nil)
        let beastPoints: [AutoFmaxPointResult] = [
            .init(mhz: 5000, singleCoreScore: 33421, singleCorePeakTempC: 69, singleCorePowerW: 36.9, allCoreScore: 1015470, allCoreMeanTempC: 73.9, allCorePowerW: 83.2, allCoreFanRPM: 4023),
            .init(mhz: 5250, singleCoreScore: 35171, singleCorePeakTempC: 74, singleCorePowerW: 45.7, allCoreScore: 1050226, allCoreMeanTempC: 81.5, allCorePowerW: 100.4, allCoreFanRPM: 4637),
            .init(mhz: 5450, singleCoreScore: 36724, singleCorePeakTempC: 79, singleCorePowerW: 59.5, allCoreScore: 1051563, allCoreMeanTempC: 81.3, allCorePowerW: 99.8, allCoreFanRPM: 4650),
        ]
        let beastRec = AutoTuningRecommender.recommend(
            target: .init(profileID: "beast", profileName: "野兽", stapmW: 85),
            points: beastPoints, baseCO: nil, baseCcdOffsets: baseCcd
        )
        #expect(beastRec.recommendedBoostLimitMHz == nil)
    }

    @Test func testSmuCapabilitySupportFlagExcludesUnknownAndUnsupported() {
        #expect(!SmuCapability.unknown.isSupported)
        #expect(!SmuCapability.unsupported.isSupported)
        #expect(SmuCapability.readable.isSupported)
        #expect(SmuCapability.verified.isSupported)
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

    @Test func testCcdOffsetsKeepAConservativeLegacyFallbackAndRequireTrials() throws {
        let allCore = try #require(ScenarioProfile.office.cpuTuning)
        var perCcd = allCore
        perCcd.ccdOffsets = .init(ccd0: -35, ccd1: -9)
        #expect(perCcd.ccdOffsets == .init(ccd0: -25, ccd1: -9))
        #expect(perCcd.coAll == -9)
        #expect(perCcd.requiresCurveTrial(comparedWith: allCore))
        #expect(allCore.requiresCurveTrial(comparedWith: perCcd))

        let encoded = try IPCWire.encoder().encode(perCcd)
        #expect(try IPCWire.decoder().decode(CpuTuningConfig.self, from: encoded) == perCcd)
        perCcd.useAllCoreCO(0)
        #expect(perCcd.ccdOffsets == nil)
        #expect(perCcd.coAll == 0)
    }

    @Test func testFmaxRecommendationsAreSeparateFromSavedProfileLimits() {
        #expect(ScenarioProfile.eco.boostRecommendation == .limit(4750))
        #expect(ScenarioProfile.office.boostRecommendation == .limit(5000))
        #expect(ScenarioProfile.smart.boostRecommendation == .limit(5250))
        #expect(ScenarioProfile.beast.boostRecommendation == .firmware)
        #expect(ScenarioProfile.auto.boostRecommendation == nil)
        #expect(ScenarioProfile.builtIns.allSatisfy { $0.cpuTuning?.boostLimitMHz == nil })

        var custom = ScenarioProfile.smart
        custom.id = "my-profile"
        custom.cpuTuning?.boostLimitMHz = 4900
        #expect(custom.boostRecommendation == nil)
        #expect(custom.cpuTuning?.boostLimitMHz == 4900)
    }

    @Test func testChangingAnOfflineCcdCurveIsComparedAgainstTheAppliedFallback() {
        var saved = CpuTuningConfig(stapmW: 25, slowW: 35, fastW: 45, tctlC: 72, coAll: -10)
        saved.ccdOffsets = .init(ccd0: -20, ccd1: -18)
        var draft = saved
        draft.ccdOffsets = .init(ccd0: -19, ccd1: -17)
        var fallback = saved
        fallback.useAllCoreCO(-10)

        #expect(!draft.requiresCurveTrial(comparedWith: saved, applied: saved))
        #expect(draft.requiresCurveTrial(comparedWith: saved, applied: fallback))
        #expect(draft.requiresCurveTrial(comparedWith: saved, applied: nil))
        #expect(!saved.requiresCurveTrial(comparedWith: saved, applied: fallback))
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
