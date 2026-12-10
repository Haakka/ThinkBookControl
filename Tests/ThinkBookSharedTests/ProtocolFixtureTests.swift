import CThinkBookABI
import Foundation
import Testing
import ThinkBookShared

@Suite struct ProtocolFixtureTests {
    // MARK: - Fixture Container Schemas

    struct GoldenManifest: Codable, Equatable {
        let schemaVersion: Int
        let socketPath: String
        let maxFrameBytes: Int
        let methodCount: Int
        let methods: [String]
        let goldenFiles: [String]
        let replayFiles: [String]
    }

    struct GoldenIPCCases: Codable, Equatable {
        struct RequestCase: Codable, Equatable {
            let name: String
            let request: IPCRequest
        }
        struct ResponseCase: Codable, Equatable {
            let name: String
            let response: IPCResponse
        }
        struct EventCase: Codable, Equatable {
            let name: String
            let event: IPCEvent
        }
        let requests: [RequestCase]
        let responses: [ResponseCase]
        let errors: [ResponseCase]
        let events: [EventCase]
    }

    struct GoldenCLIContract: Codable, Equatable {
        struct CommandSpec: Codable, Equatable {
            let argv: [String]
            let method: String?
            let requiresLiveDaemon: Bool
            let allowsLegacyFallback: Bool
            let expectedExitCode: Int
            let notes: String
        }
        let usage: String
        let exitCodes: [String: Int]
        let profileAliases: [String: String]
        let legacyStatusPath: String
        let commands: [CommandSpec]
    }

    struct ThermalReplayFixture: Codable, Equatable {
        struct ConfigSpec: Codable, Equatable {
            let limits: FanLimits
            let profile: ScenarioProfile
            let observeOnly: Bool
        }
        struct StepEvent: Codable, Equatable {
            let action: String // "tick", "setProfile", "setManual", "clearManual", "triggerBlast", "cancelBlast", "clearFault", "markAdminRevoked", "resetSanitizer"
            let now: Double
            let profile: ScenarioProfile?
            let fan1RPM: Int?
            let fan2RPM: Int?
            let durationSec: Double?
            let rawEcCpuC: Double?
            let rawEcGpuC: Double?
            let rawEcCpuSkinC: Double?
            let rawNvrmGpuC: Double?
            let rawFan1RPM: Int?
            let rawFan2RPM: Int?
            let fullSpeed: Bool?
            let driverFlags: UInt32?
            let feedforward: FanRPM?
            let sharedHeatsinkDeltaOverrideRPM: Int?
            let countsTowardWarmup: Bool?
            let sensorsHealthy: Bool?
        }
        struct ExpectedOutput: Codable, Equatable {
            let sanitizedEcCpuC: Double?
            let sanitizedEcGpuC: Double?
            let sanitizedNvrmGpuC: Double?
            let sanitizedFan1RPM: Int?
            let sanitizedFan2RPM: Int?
            let sensorGlitchesRejected: Int
            let action: FanControlAction
            let targets: FanRPM
            let reason: String
            let effectiveCpuC: Double?
            let effectiveGpuC: Double?
            let thermalFuseActive: Bool
            let faultLatched: String?
            let adminRevoked: Bool
            let clearFaultSucceeded: Bool?
        }
        struct Step: Codable, Equatable {
            let label: String
            let event: StepEvent
            let expected: ExpectedOutput
        }
        let initial: ConfigSpec
        let steps: [Step]
    }

    struct CooperativeReplayFixture: Codable, Equatable {
        struct StepInput: Codable, Equatable {
            let label: String
            let nowMs: Int64
            let config: CooperativeConfig
            let profile: ScenarioProfile
            let powerSource: PowerSourceKind
            let ecCpuC: Double?
            let effectiveGpuC: Double?
            let ecCpuSkinC: Double?
            let gpuPState: Int?
            let cpuPackagePowerW: Double?
            let gpuPowerW: Double?
            let gpuPowerAvgW: Double?
            let gpuPowerLimitW: Double?
            let gpuUtilPct: Int?
            let gpuThrottleReasons: UInt32?
            let gpuPowerFresh: Bool
            let gpuPowerSampleAt: Double?
            let ecCrossSplW: Int?
            let observeOnly: Bool
            let autoCoBusy: Bool
            let smuTrialActive: Bool
            let smuInhibited: Bool
            let isEmergency: Bool
            let isTurboBlast: Bool
            let isManualFan: Bool
            let currentAppliedSmu: CpuTuningConfig?
            let allowSmuWrite: Bool
            let recordSmuApplyAfterStep: Bool
        }
        struct ExpectedOutput: Codable, Equatable {
            let status: CooperativeStatus
            let recommendedSmuLimits: CpuTuningConfig?
            let feedforwardRPM: FanRPM
            let sharedHeatsinkDeltaOverrideRPM: Int?
            let shouldRestoreBaseProfile: Bool
        }
        struct Step: Codable, Equatable {
            let input: StepInput
            let expected: ExpectedOutput
        }
        let steps: [Step]
    }

    struct RaplReplayFixture: Codable, Equatable {
        struct Step: Codable, Equatable {
            let label: String
            let resetBefore: Bool
            let energyCounter: UInt32
            let energyUnitExponent: Int
            let uptimeNs: UInt64
            let expectedWatts: Double?
        }
        let steps: [Step]
    }

    struct AutoCoReplayFixture: Codable, Equatable {
        struct Action: Codable, Equatable {
            let kind: String // "start", "passBaseline", "passSingleCore", "passCandidate", "passCombinedVerify", "recordFmaxPoint", "skipFmaxPoint", "abort", "recoverAfterReboot", "dismiss", "clearRecoveryHold"
            let mode: AutoCoProbeMode?
            let bootID: String?
            let perCcd: Bool?
            let fmaxTargets: [AutoFmaxProfileTarget]?
            let includeCombinedVerify: Bool?
            let stepResult: AutoCoStepResult?
            let passed: Bool?
            let fmaxPoint: AutoFmaxPointResult?
            let reason: String?
            let expectedBoolResult: Bool?
            let expectedThroughputRegression: Bool?
        }
        struct Scenario: Codable, Equatable {
            let name: String
            let initialState: AutoCoProbeState
            let actions: [Action]
            let expectedStatesAfterAction: [AutoCoProbeState]
        }
        let scenarios: [Scenario]
    }

    struct FmaxJournalSample: Codable, Equatable {
        let bootID: String
        let originalMHz: Int?
    }

    // MARK: - Path Helpers

    private static func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // ThinkBookSharedTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    private static func protocolDir() -> URL {
        repoRoot().appendingPathComponent("protocol", isDirectory: true)
    }

    private static var shouldGenerate: Bool {
        ProcessInfo.processInfo.environment["GENERATE_PROTOCOL_FIXTURES"] == "1"
    }

    // MARK: - Fixture Builders

    private static func makeSampleProfileCustom() -> ScenarioProfile {
        var tuning = CpuTuningConfig(
            stapmW: 60, slowW: 72, fastW: 85, tctlC: 85, coAll: -12,
            biosCoTakeover: false, ccdOffsets: CpuCcdOffsets(ccd0: -20, ccd1: -16), boostLimitMHz: 5250
        )
        tuning.ccdOffsets = CpuCcdOffsets(ccd0: -20, ccd1: -16)
        return ScenarioProfile(
            id: "render_silent",
            name: "静音渲染",
            cpuTuning: tuning,
            cpuCurve: [.init(45, 1600), .init(60, 2200), .init(75, 3100), .init(88, 4300), .init(94, 5500)],
            gpuCurve: [.init(45, 1600), .init(58, 2200), .init(70, 3200), .init(82, 4400), .init(90, 5500)],
            smoothing: FanSmoothingConfig(
                staleTimeoutSec: 3, emergencyTempC: 94, hysteresisC: 3, fallDelaySec: 12,
                maxRampUpRPMPerSec: 500, maxRampDownRPMPerSec: 100, sharedHeatsinkDeltaRPM: 500,
                tachMismatchRPM: 800, tachMismatchSec: 5, tachSpinupGraceSec: 6, cpuFanIndex: 0
            ),
            batteryHz: 120
        )
    }

    private static func makeRichSnapshot() -> TelemetrySnapshot {
        let t0 = Date(timeIntervalSince1970: 1_765_320_000) // 2025-12-09/2026-ish deterministic UTC ms
        var snap = TelemetrySnapshot(timestamp: t0, profileID: "smart", observeOnly: false)
        snap.action = .set
        snap.reason = "active closed-loop"
        snap.ecCpuC = 71.5
        snap.ecGpuC = 64.0
        snap.ecCpuSkinC = 43.2
        snap.nvrmGpuC = 65.5
        snap.effectiveGpuC = 65.5
        snap.gpuPState = "P0"
        snap.gpuSampleAgeSec = 0.25
        snap.cpuPackagePowerW = 54.3
        snap.cpuPackagePowerRawW = 54.8
        snap.fan1RPM = 3100
        snap.fan2RPM = 3200
        snap.requestedRPM = FanRPM(3100, 3200)
        snap.fanLimits = .reference
        snap.fullSpeed = false
        snap.thermalFuseActive = false
        snap.faultLatched = nil
        snap.adminRevoked = false
        snap.driverFlags = UInt32(kFanStateOwned)
        snap.leaseRemainingMs = 4820
        snap.restoreCount = 2
        snap.restoreErrorMask = 0
        snap.lastIOReturn = 0
        snap.driverError = nil
        snap.firmwareLimits = [
            "cpu_spl_w": 55, "cpu_sppt_w": 65, "cpu_fppt_w": 75,
            "cpu_cross_spl_w": 45, "cpu_tlim_c": 82, "gpu_ctgp_w": 100, "gpu_dboost_w": 15,
        ]
        snap.cpuTuning = CpuTuningConfig(
            stapmW: 55, slowW: 65, fastW: 75, tctlC: 82, coAll: -18,
            biosCoTakeover: false, ccdOffsets: CpuCcdOffsets(ccd0: -20, ccd1: -18), boostLimitMHz: 5250
        )
        snap.cpuPowerLimits = CpuPowerLimits(snap.cpuTuning!)
        snap.cpuBoost = CpuBoostStatus(capMHz: 5250, originalMHz: 5450, error: nil)
        var support = CpuTuningSupport()
        support.perCcd = .verified
        support.fmax = .verified
        support.allCoreFallbackCO = -18
        snap.cpuTuningSupport = support
        snap.manualFan = ManualFanOverride(fan1RPM: 3200, fan2RPM: 3200, expiresAt: t0.addingTimeInterval(120))
        snap.turboBlast = TurboBlastState(expiresAt: t0.addingTimeInterval(45))
        snap.trialMode = TrialModeState(
            profileID: "smart",
            candidate: snap.cpuTuning!,
            previous: CpuTuningConfig(stapmW: 55, slowW: 65, fastW: 75, tctlC: 82, coAll: -15),
            expiresAt: t0.addingTimeInterval(25)
        )
        snap.autoCoProbe = makeSampleProbeState()
        snap.powerSource = .ac
        snap.cooperative = CooperativeStatus(
            enabled: true, policy: .balanced, regime: .combinedLoad,
            reason: "CPU 与 GPU 同时重载，按温度分配散热余量",
            baseCpuStapmW: 55, targetCpuStapmW: 48, targetCpuSlowW: 57, targetCpuFastW: 65, targetCpuTctlC: 82,
            cpuPowerShiftW: -7, fan1FeedforwardRPM: 240, fan2FeedforwardRPM: 280,
            effectiveSharedDeltaRPM: 300, gpuThermalPressure: 0.42, skinThermalPressure: 0.35,
            cpuTempSlopeCPerSec: 0.25, gpuTempSlopeCPerSec: 0.3,
            lastSmuApplyAt: t0.addingTimeInterval(-6), smuAdjustmentCount: 3,
            combinedPowerW: 124.5, combinedPowerBudgetW: 152.75, combinedPowerHeadroomW: 28.25,
            gpuPowerFeedforwardRPM: 260, gpuControlSource: "power"
        )
        snap.health = DaemonHealth(
            grade: .healthy, uptimeSec: 3600.5, tickCount: 3600,
            sensorGlitchesRejected: 1, raplGlitchesRejected: 0,
            duplicateEcSweeps: 2, staleEcSweeps: 0,
            fanReconnectCount: 0, fanConsecutiveFailures: 0,
            gpuPollFailures: 0, gpuConsecutiveFailures: 0,
            smuApplyCount: 12, smuFailureCount: 0, smuLastDurationMs: 42,
            raplAvailable: true, powerMonitorActive: true,
            configRecoveredWarning: nil, activeWarnings: []
        )
        snap.gpuPowerW = 70.2
        snap.gpuPowerAvgW = 68.5
        snap.gpuPowerLimitW = 115.0
        snap.gpuMemoryC = 68.0
        snap.gpuUtilPct = 85
        snap.gpuMemoryUtilPct = 40
        snap.gpuEncodeUtilPct = 0
        snap.gpuDecodeUtilPct = 5
        snap.gpuGraphicsClockMHz = 2415
        snap.gpuGraphicsTargetClockMHz = 2505
        snap.gpuMemoryClockMHz = 12000
        snap.gpuVideoClockMHz = 1800
        snap.gpuThrottleReasons = 0
        snap.gpuVramTotalBytes = 8_589_934_592
        snap.gpuVramUsedBytes = 2_147_483_648
        snap.gpuTgpActive = true
        snap.gpuTelemetrySource = "nvrm-rusd-620"
        return snap
    }

    private static func makeSampleProbeState() -> AutoCoProbeState {
        var s = AutoCoProbeState()
        s.status = .completed
        s.mode = .deep
        s.bootID = "BOOT-UUID-0001"
        s.lastPassedCO = -20
        s.failedCO = -22
        s.recommendedCcdOffsets = CpuCcdOffsets(ccd0: -18, ccd1: -16)
        s.baseline = AutoCoStepResult(co: 0, singleCoreScore: 34500, allCoreScore: 950000, meanCpuTempC: 76.2, meanFanRPM: 3300, meanPackagePowerW: 65.0)
        s.steps = [
            AutoCoStepResult(co: -10, singleCoreScore: 34800, allCoreScore: 965000, meanCpuTempC: 75.5, meanFanRPM: 3300, meanPackagePowerW: 65.0),
            AutoCoStepResult(co: -15, singleCoreScore: 35050, allCoreScore: 978000, meanCpuTempC: 75.0, meanFanRPM: 3300, meanPackagePowerW: 65.0),
            AutoCoStepResult(co: -18, singleCoreScore: 35200, allCoreScore: 984000, meanCpuTempC: 74.8, meanFanRPM: 3300, meanPackagePowerW: 65.0),
        ]
        let ccd0JSON = """
        {"baseline":{"co":0,"singleCoreScore":34500,"allCoreScore":950000,"meanCpuTempC":76.2,"meanFanRPM":3300,"meanPackagePowerW":65.0},"steps":[{"co":-10,"singleCoreScore":34800,"allCoreScore":965000,"meanCpuTempC":75.5,"meanFanRPM":3300,"meanPackagePowerW":65.0},{"co":-15,"singleCoreScore":35050,"allCoreScore":978000,"meanCpuTempC":75.0,"meanFanRPM":3300,"meanPackagePowerW":65.0},{"co":-18,"singleCoreScore":35200,"allCoreScore":984000,"meanCpuTempC":74.8,"meanFanRPM":3300,"meanPackagePowerW":65.0}],"failedCO":-20,"recommendedCO":-18}
        """
        s.completedCcd0 = try? IPCWire.decoder().decode(AutoCoCcdResult.self, from: Data(ccd0JSON.utf8))
        s.combinedResult = AutoCoStepResult(co: 0, singleCoreScore: 35300, allCoreScore: 989000, meanCpuTempC: 74.5, meanFanRPM: 3350, meanPackagePowerW: 65.0)
        s.includeCombinedVerify = true
        s.fmaxTargets = [
            AutoFmaxProfileTarget(profileID: "eco", profileName: "省电", stapmW: 25),
            AutoFmaxProfileTarget(profileID: "office", profileName: "办公", stapmW: 40),
            AutoFmaxProfileTarget(profileID: "smart", profileName: "智能", stapmW: 55),
            AutoFmaxProfileTarget(profileID: "beast", profileName: "野兽", stapmW: 85),
        ]
        s.profileRecommendations = [
            AutoProfileTuningRecommendation(
                profileID: "eco", profileName: "省电",
                recommendedCO: nil, recommendedCcdOffsets: CpuCcdOffsets(ccd0: -15, ccd1: -15),
                recommendedBoostLimitMHz: 4750, clockStretchingDetected: true,
                rationale: "低功耗高频段检测到 Clock Stretching，已自动回退保守 CO 并封顶 4750 MHz。",
                fmaxPoints: [
                    AutoFmaxPointResult(mhz: 4500, singleCoreScore: 24500, singleCorePeakTempC: 67, singleCorePowerW: 25.1, allCoreScore: 305000, allCoreMeanTempC: 67, allCorePowerW: 25.0, allCoreFanRPM: 2100, clockStretched: false),
                    AutoFmaxPointResult(mhz: 4750, singleCoreScore: 24800, singleCorePeakTempC: 67, singleCorePowerW: 25.2, allCoreScore: 304700, allCoreMeanTempC: 67, allCorePowerW: 25.0, allCoreFanRPM: 2100, clockStretched: false),
                    AutoFmaxPointResult(mhz: 5450, singleCoreScore: 18700, singleCorePeakTempC: 68, singleCorePowerW: 25.2, allCoreScore: 262700, allCoreMeanTempC: 67.2, allCorePowerW: 25.1, allCoreFanRPM: 2100, clockStretched: true),
                ]
            ),
            AutoProfileTuningRecommendation(
                profileID: "smart", profileName: "智能",
                recommendedCO: nil, recommendedCcdOffsets: CpuCcdOffsets(ccd0: -18, ccd1: -16),
                recommendedBoostLimitMHz: 5250, clockStretchingDetected: false,
                rationale: "5250 MHz 保留满全核性能，同时比不限频单核省约 13 W。",
                fmaxPoints: [
                    AutoFmaxPointResult(mhz: 5250, singleCoreScore: 34954, singleCorePeakTempC: 74, singleCorePowerW: 48.1, allCoreScore: 966921, allCoreMeanTempC: 75.2, allCorePowerW: 69.9, allCoreFanRPM: 3400, clockStretched: false),
                    AutoFmaxPointResult(mhz: 5450, singleCoreScore: 36476, singleCorePeakTempC: 78, singleCorePowerW: 61.5, allCoreScore: 966778, allCoreMeanTempC: 75.3, allCorePowerW: 69.9, allCoreFanRPM: 3445, clockStretched: false),
                ]
            ),
        ]
        s.recommendedBoostLimitMHz = 5250
        return s
    }

    private static func makeFullDaemonConfig() -> DaemonConfig {
        let custom = makeSampleProfileCustom()
        var smartOverride = ScenarioProfile.smart
        smartOverride.cpuTuning = CpuTuningConfig(
            stapmW: 55, slowW: 65, fastW: 75, tctlC: 82, coAll: -18,
            biosCoTakeover: false, ccdOffsets: CpuCcdOffsets(ccd0: -20, ccd1: -18), boostLimitMHz: 5250
        )
        return DaemonConfig(
            activeProfileID: "smart",
            customProfiles: [custom],
            profileOverrides: ["smart": smartOverride],
            biosCoTakeover: false,
            cooperative: CooperativeConfig(enabled: true, policy: .balanced, skinTempTargetC: 46, minCpuStapmW: 25, maxFanFeedforwardRPM: 600)
        )
    }

    private static func makeLegacyJSONData(from status: TelemetrySnapshot) throws -> Data {
        func json(_ value: Any?) -> Any { value ?? NSNull() }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        let firmwareKeys = ["cpu_spl_w", "cpu_sppt_w", "cpu_fppt_w", "cpu_cross_spl_w", "cpu_tlim_c", "gpu_ctgp_w", "gpu_dboost_w"]
        let firmware = Dictionary(uniqueKeysWithValues: firmwareKeys.map { ($0, json(status.firmwareLimits[$0])) })
        let object: [String: Any] = [
            "timestamp": formatter.string(from: status.timestamp),
            "mode": status.observeOnly || status.profileID == "auto" ? "observe" : "active",
            "profile": status.profileID,
            "action": status.action.rawValue,
            "reason": status.reason,
            "last_kr": String(format: "0x%08x", status.lastIOReturn),
            "limits": [
                "min_rpm": status.fanLimits?.minimum.values ?? [],
                "max_rpm": status.fanLimits?.maximum.values ?? [],
            ],
            "measured": [
                "fan1_rpm": json(status.fan1RPM), "fan2_rpm": json(status.fan2RPM), "full_speed": status.fullSpeed,
                "ec_cpu_c": json(status.ecCpuC), "ec_gpu_c": json(status.ecGpuC), "ec_cpus_c": json(status.ecCpuSkinC),
                "nvrm_gpu_c": json(status.nvrmGpuC), "nvrm_pstate": json(status.gpuPState),
                "nvrm_age_s": json(status.gpuSampleAgeSec.map { ($0 * 100).rounded() / 100 }),
                "gpu_power_w": json(status.gpuPowerW),
                "gpu_power_avg_w": json(status.gpuPowerAvgW),
                "gpu_power_limit_w": json(status.gpuPowerLimitW),
                "gpu_memory_c": json(status.gpuMemoryC),
                "gpu_util_pct": json(status.gpuUtilPct),
                "gpu_memory_util_pct": json(status.gpuMemoryUtilPct),
                "gpu_encode_util_pct": json(status.gpuEncodeUtilPct),
                "gpu_decode_util_pct": json(status.gpuDecodeUtilPct),
                "gpu_graphics_clock_mhz": json(status.gpuGraphicsClockMHz),
                "gpu_graphics_target_clock_mhz": json(status.gpuGraphicsTargetClockMHz),
                "gpu_memory_clock_mhz": json(status.gpuMemoryClockMHz),
                "gpu_video_clock_mhz": json(status.gpuVideoClockMHz),
                "gpu_throttle_reasons": json(status.gpuThrottleReasons),
                "gpu_vram_total_bytes": json(status.gpuVramTotalBytes),
                "gpu_vram_used_bytes": json(status.gpuVramUsedBytes),
                "gpu_tgp_active": json(status.gpuTgpActive),
                "gpu_telemetry_source": json(status.gpuTelemetrySource),
            ],
            "firmware_limits": firmware,
            "requested_rpm": status.requestedRPM.values,
            "driver": [
                "state_flags": status.driverFlags, "lease_remaining_ms": status.leaseRemainingMs,
                "restore_count": status.restoreCount, "restore_error_mask": status.restoreErrorMask,
            ],
            "fault_latched": json(status.faultLatched),
            "admin_revoked": status.adminRevoked,
            "thermal_fuse_active": status.thermalFuseActive,
            "cpu_package_power_w": json(status.cpuPackagePowerW),
            "cpu_package_power_raw_w": json(status.cpuPackagePowerRawW),
            "combined_power_w": json(status.cooperative.combinedPowerW),
            "combined_power_budget_w": json(status.cooperative.combinedPowerBudgetW),
            "combined_power_headroom_w": json(status.cooperative.combinedPowerHeadroomW),
            "gpu_power_feedforward_rpm": status.cooperative.gpuPowerFeedforwardRPM,
            "gpu_control_source": json(status.cooperative.gpuControlSource),
            "power_source": status.powerSource.rawValue,
            "cooperative": try JSONSerialization.jsonObject(with: IPCWire.encoder().encode(status.cooperative)),
            "health": try JSONSerialization.jsonObject(with: IPCWire.encoder().encode(status.health)),
        ]
        var data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        data.append(0x0A)
        return data
    }

    private static func buildGoldenIPCCases() -> GoldenIPCCases {
        let fullConfig = makeFullDaemonConfig()
        let custom = makeSampleProfileCustom()
        let richStatus = makeRichSnapshot()
        let minimalStatus = TelemetrySnapshot(timestamp: Date(timeIntervalSince1970: 1_765_320_005), profileID: "auto", observeOnly: true)
        let readbackCoresJSON = (0..<16).map { idx in
            #"{"ccd":\#(idx / 8),"core":\#(idx % 8),"status":1,"raw":\#(0x1000 - (idx % 2 == 0 ? 18 : 16))}"#
        }.joined(separator: ",")
        let readbackJSON = #"{"cores":[\#(readbackCoresJSON)],"boost":{"status":1,"raw":5250}}"#
        let readback = try! IPCWire.decoder().decode(CpuTuningReadback.self, from: Data(readbackJSON.utf8))
        let gpuProcs = [
            GpuProcessUsage(pid: 4321, gpuUtilPct: 62, memUtilPct: 48, encUtilPct: 0, decUtilPct: 12),
            GpuProcessUsage(pid: 8810, gpuUtilPct: 8, memUtilPct: 15, encUtilPct: 24, decUtilPct: 0),
        ]

        let requests: [GoldenIPCCases.RequestCase] = [
            .init(name: "getStatus", request: IPCRequest(id: .number(1), method: .getStatus)),
            .init(name: "getGpuProcesses", request: IPCRequest(id: .string("gpu-1"), method: .getGpuProcesses)),
            .init(name: "subscribeTelemetry", request: IPCRequest(id: .number(2), method: .subscribeTelemetry)),
            .init(name: "setProfile", request: IPCRequest(id: .number(3), method: .setProfile, params: .init(profileID: "smart"))),
            .init(name: "saveCustomProfile", request: IPCRequest(id: .string("save-1"), method: .saveCustomProfile, params: .init(profile: custom))),
            .init(name: "deleteCustomProfile", request: IPCRequest(id: .number(4), method: .deleteCustomProfile, params: .init(profileID: custom.id))),
            .init(name: "setManualFan", request: IPCRequest(id: .number(5), method: .setManualFan, params: .init(fan1RPM: 2800, fan2RPM: 3000, seconds: 120))),
            .init(name: "clearManualFan", request: IPCRequest(id: .number(6), method: .clearManualFan)),
            .init(name: "triggerTurboBlast", request: IPCRequest(id: .number(7), method: .triggerTurboBlast, params: .init(seconds: 60))),
            .init(name: "cancelTurboBlast", request: IPCRequest(id: .number(8), method: .cancelTurboBlast)),
            .init(name: "updateProfileCurve", request: IPCRequest(id: .string("curve-1"), method: .updateProfileCurve, params: .init(profileID: "smart", cpuCurve: custom.cpuCurve, gpuCurve: custom.gpuCurve, smoothing: custom.smoothing))),
            .init(name: "applyCpuTuning", request: IPCRequest(id: .number(9), method: .applyCpuTuning, params: .init(cpuTuning: custom.cpuTuning))),
            .init(name: "confirmTrialMode", request: IPCRequest(id: .number(10), method: .confirmTrialMode)),
            .init(name: "cancelTrialMode", request: IPCRequest(id: .number(11), method: .cancelTrialMode)),
            .init(name: "setBiosCoTakeover", request: IPCRequest(id: .number(12), method: .setBiosCoTakeover, params: .init(enabled: true))),
            .init(name: "startAutoCoProbe", request: IPCRequest(id: .string("probe-deep"), method: .startAutoCoProbe, params: .init(mode: .deep))),
            .init(name: "cancelAutoCoProbe", request: IPCRequest(id: .number(13), method: .cancelAutoCoProbe)),
            .init(name: "applyAutoCoRecommendation", request: IPCRequest(id: .number(14), method: .applyAutoCoRecommendation, params: .init(applyAllProfiles: true))),
            .init(name: "dismissAutoCoResult", request: IPCRequest(id: .number(15), method: .dismissAutoCoResult)),
            .init(name: "releaseAutoEC", request: IPCRequest(id: .number(16), method: .releaseAutoEC)),
            .init(name: "resetCpuCoZero", request: IPCRequest(id: .number(17), method: .resetCpuCoZero)),
            .init(name: "exportDiagnostics", request: IPCRequest(id: .string("diag-1"), method: .exportDiagnostics)),
            .init(name: "setCooperativeConfig", request: IPCRequest(id: .number(18), method: .setCooperativeConfig, params: .init(cooperative: fullConfig.cooperative))),
            .init(name: "clearFaultLatch", request: IPCRequest(id: .number(19), method: .clearFaultLatch)),
            .init(name: "getCpuTuningReadback", request: IPCRequest(id: .string("rb-1"), method: .getCpuTuningReadback)),
            .init(name: "setCpuBoostLimit", request: IPCRequest(id: .number(20), method: .setCpuBoostLimit, params: .init(profileID: "smart", enabled: true, boostLimitMHz: 5250))),
            .init(name: "testCpuBoostLimit", request: IPCRequest(id: .number(21), method: .testCpuBoostLimit, params: .init(enabled: true, boostLimitMHz: 5000))),
        ]

        let responses: [GoldenIPCCases.ResponseCase] = [
            .init(name: "ack_getStatus_full", response: IPCResponse(id: .number(1), result: IPCAcknowledgement(status: richStatus, profiles: fullConfig.profiles, config: fullConfig))),
            .init(name: "ack_getGpuProcesses", response: IPCResponse(id: .string("gpu-1"), result: IPCAcknowledgement(status: richStatus, gpuProcesses: gpuProcs))),
            .init(name: "ack_subscribeTelemetry", response: IPCResponse(id: .number(2), result: IPCAcknowledgement(status: minimalStatus, subscribed: true))),
            .init(name: "ack_getCpuTuningReadback", response: IPCResponse(id: .string("rb-1"), result: IPCAcknowledgement(status: richStatus, cpuTuningReadback: readback))),
            .init(name: "ack_applyAllProfiles", response: IPCResponse(id: .number(14), result: IPCAcknowledgement(status: richStatus, profiles: fullConfig.profiles, config: fullConfig))),
        ]

        let errors: [GoldenIPCCases.ResponseCase] = [
            .init(name: "err_invalid_params", response: IPCResponse(id: .number(20), error: .invalidParameters("Fmax must be in 4000...5450 MHz"))),
            .init(name: "err_parse_null_id", response: IPCResponse(id: nil, error: IPCError(code: -32700, message: "Parse error"))),
            .init(name: "err_clear_fault_with_snapshot", response: IPCResponse(id: .number(19), error: IPCError(code: -32000, message: "Fan sensors remain unhealthy", data: minimalStatus))),
        ]

        let events: [GoldenIPCCases.EventCase] = [
            .init(name: "event_telemetry_full", event: IPCEvent(telemetry: richStatus)),
            .init(name: "event_telemetry_minimal", event: IPCEvent(telemetry: minimalStatus)),
        ]

        return GoldenIPCCases(requests: requests, responses: responses, errors: errors, events: events)
    }

    private static func buildCLIContract() -> GoldenCLIContract {
        let usage = """
        Usage: thinkbook-cli [status [--live] | json | eco | quiet | office | smart | balanced | active |
                              beast | perf | performance | auto | blast [sec] |
                              manual <f1> <f2> [sec] | co-probe [quick | deep | status | apply | apply-all | cancel] | cpu-tuning-readback |
                              co-all <offset> | co-ccd <ccd0> <ccd1> | co-trial [status | confirm | cancel] |
                              fmax [status | apply-preset | off | <MHz> | test <MHz>] |
                              coop [status | on | off | balanced | gpu | cpu | skin] | clear-fault]
        """
        return GoldenCLIContract(
            usage: usage,
            exitCodes: ["ok": 0, "failure": 1, "invalid_args": 2],
            profileAliases: [
                "eco": "eco", "quiet": "eco",
                "office": "office",
                "smart": "smart", "balanced": "smart", "active": "smart",
                "beast": "beast", "perf": "beast", "performance": "beast",
            ],
            legacyStatusPath: DaemonConfig.legacyStatusPath,
            commands: [
                .init(argv: ["--help"], method: nil, requiresLiveDaemon: false, allowsLegacyFallback: false, expectedExitCode: 0, notes: "Prints usage and exits 0"),
                .init(argv: ["status"], method: "getStatus", requiresLiveDaemon: false, allowsLegacyFallback: true, expectedExitCode: 0, notes: "Falls back to legacy status file on POSIX socket error"),
                .init(argv: ["status", "--live"], method: "getStatus", requiresLiveDaemon: true, allowsLegacyFallback: false, expectedExitCode: 0, notes: "Must NOT fall back to legacy file"),
                .init(argv: ["json"], method: "getStatus", requiresLiveDaemon: true, allowsLegacyFallback: false, expectedExitCode: 0, notes: "Pretty-printed sorted-keys TelemetrySnapshot JSON"),
                .init(argv: ["cpu-tuning-readback"], method: "getCpuTuningReadback", requiresLiveDaemon: true, allowsLegacyFallback: false, expectedExitCode: 0, notes: "Pretty-printed sorted-keys CpuTuningReadback JSON"),
                .init(argv: ["quiet"], method: "setProfile", requiresLiveDaemon: true, allowsLegacyFallback: false, expectedExitCode: 0, notes: "Alias -> profileID=eco"),
                .init(argv: ["balanced"], method: "setProfile", requiresLiveDaemon: true, allowsLegacyFallback: false, expectedExitCode: 0, notes: "Alias -> profileID=smart"),
                .init(argv: ["performance"], method: "setProfile", requiresLiveDaemon: true, allowsLegacyFallback: false, expectedExitCode: 0, notes: "Alias -> profileID=beast"),
                .init(argv: ["auto"], method: "releaseAutoEC", requiresLiveDaemon: true, allowsLegacyFallback: false, expectedExitCode: 0, notes: "Releases fan lease to factory EC"),
                .init(argv: ["blast", "45"], method: "triggerTurboBlast", requiresLiveDaemon: true, allowsLegacyFallback: false, expectedExitCode: 0, notes: "Triggers turbo blast for 45s"),
                .init(argv: ["blast", "0"], method: nil, requiresLiveDaemon: false, allowsLegacyFallback: false, expectedExitCode: 2, notes: "Non-positive seconds yields -32602 -> exit 2"),
                .init(argv: ["manual", "2800", "3000", "60"], method: "setManualFan", requiresLiveDaemon: true, allowsLegacyFallback: false, expectedExitCode: 0, notes: "Manual fan override"),
                .init(argv: ["co-all", "-15"], method: "applyCpuTuning", requiresLiveDaemon: true, allowsLegacyFallback: false, expectedExitCode: 0, notes: "Fetches getStatus then calls applyCpuTuning"),
                .init(argv: ["co-ccd", "-20", "-18"], method: "applyCpuTuning", requiresLiveDaemon: true, allowsLegacyFallback: false, expectedExitCode: 0, notes: "Fetches getStatus then sets ccdOffsets"),
                .init(argv: ["co-all", "-30"], method: nil, requiresLiveDaemon: false, allowsLegacyFallback: false, expectedExitCode: 2, notes: "Out-of-range CO yields exit 2"),
                .init(argv: ["co-trial", "confirm"], method: "confirmTrialMode", requiresLiveDaemon: true, allowsLegacyFallback: false, expectedExitCode: 0, notes: "Confirms active trial"),
                .init(argv: ["co-trial", "cancel"], method: "cancelTrialMode", requiresLiveDaemon: true, allowsLegacyFallback: false, expectedExitCode: 0, notes: "Cancels active trial"),
                .init(argv: ["fmax", "apply-preset"], method: "setCpuBoostLimit", requiresLiveDaemon: true, allowsLegacyFallback: false, expectedExitCode: 0, notes: "Reads active profile recommendation then sets Fmax"),
                .init(argv: ["fmax", "off"], method: "setCpuBoostLimit", requiresLiveDaemon: true, allowsLegacyFallback: false, expectedExitCode: 0, notes: "enabled=false"),
                .init(argv: ["fmax", "test", "5000"], method: "testCpuBoostLimit", requiresLiveDaemon: true, allowsLegacyFallback: false, expectedExitCode: 0, notes: "Tests 5000 MHz and restores prior"),
                .init(argv: ["fmax", "3500"], method: nil, requiresLiveDaemon: false, allowsLegacyFallback: false, expectedExitCode: 2, notes: "Out-of-range Fmax yields exit 2"),
                .init(argv: ["coop", "gpu"], method: "setCooperativeConfig", requiresLiveDaemon: true, allowsLegacyFallback: false, expectedExitCode: 0, notes: "Sets policy=gpuPriority"),
                .init(argv: ["co-probe", "apply-all"], method: "applyAutoCoRecommendation", requiresLiveDaemon: true, allowsLegacyFallback: false, expectedExitCode: 0, notes: "applyAllProfiles=true"),
                .init(argv: ["clear-fault"], method: "clearFaultLatch", requiresLiveDaemon: true, allowsLegacyFallback: false, expectedExitCode: 0, notes: "Clears fault latch"),
                .init(argv: ["unknown-cmd"], method: nil, requiresLiveDaemon: false, allowsLegacyFallback: false, expectedExitCode: 2, notes: "Invalid args -> exit 2"),
            ]
        )
    }

    // MARK: - Replay Simulation Engines (Driven by Actual Swift Implementations)

    private static func thermalEvents() -> [ThermalReplayFixture.StepEvent] {
        func tick(
            _ now: Double, cpu: Double?, gpu: Double?, nvrm: Double? = nil,
            f1: Int? = 2200, f2: Int? = 2200, fullSpeed: Bool = false, flags: UInt32 = 0,
            ff: FanRPM = .init(0, 0), delta: Int? = nil, warmup: Bool = true
        ) -> ThermalReplayFixture.StepEvent {
            .init(
                action: "tick", now: now, profile: nil, fan1RPM: nil, fan2RPM: nil, durationSec: nil,
                rawEcCpuC: cpu, rawEcGpuC: gpu, rawEcCpuSkinC: 40, rawNvrmGpuC: nvrm,
                rawFan1RPM: f1, rawFan2RPM: f2, fullSpeed: fullSpeed, driverFlags: flags,
                feedforward: ff, sharedHeatsinkDeltaOverrideRPM: delta, countsTowardWarmup: warmup,
                sensorsHealthy: nil
            )
        }
        func cmd(_ action: String, now: Double, profile: ScenarioProfile? = nil, f1: Int? = nil, f2: Int? = nil, dur: Double? = nil, healthy: Bool? = nil) -> ThermalReplayFixture.StepEvent {
            .init(
                action: action, now: now, profile: profile, fan1RPM: f1, fan2RPM: f2, durationSec: dur,
                rawEcCpuC: nil, rawEcGpuC: nil, rawEcCpuSkinC: nil, rawNvrmGpuC: nil,
                rawFan1RPM: nil, rawFan2RPM: nil, fullSpeed: nil, driverFlags: nil,
                feedforward: nil, sharedHeatsinkDeltaOverrideRPM: nil, countsTowardWarmup: nil,
                sensorsHealthy: healthy
            )
        }

        return [
            // Warmup 3 samples + glitch rejection
            tick(1, cpu: 60, gpu: 55, f1: 2300, f2: 2300),
            tick(2, cpu: 99, gpu: 55, f1: 2300, f2: 2300), // single-tick +39C spike rejected (held at 60)
            tick(3, cpu: 62, gpu: 56, f1: 2300, f2: 2300), // warmup 3/3 reached -> active ramp
            // Active curve + shared heatsink floor + ramp up/down + hysteresis & fall delay
            tick(4, cpu: 78, gpu: 58, f1: 2700, f2: 2500),
            tick(5, cpu: 78, gpu: 58, f1: 3300, f2: 2800),
            tick(6, cpu: 70, gpu: 55, f1: 3500, f2: 2900), // drop > hysteresisC (3C): starts fallDelay (10s in smart)
            tick(15, cpu: 70, gpu: 55, f1: 3500, f2: 2900), // 9s elapsed -> still held
            tick(16, cpu: 70, gpu: 55, f1: 3500, f2: 2900), // 10s elapsed -> starts ramping down
            // Manual fan + thermal fuse (>=92 CPU or >=88 GPU)
            cmd("setManual", now: 17, f1: 2200, f2: 2200, dur: 15),
            tick(18, cpu: 72, gpu: 60, f1: 2200, f2: 2200),
            tick(19, cpu: 92, gpu: 60, f1: 2200, f2: 2200), // CPU 92C triggers manual thermal fuse (90% of 5500 -> 5000)
            tick(20, cpu: 85, gpu: 88, f1: 5000, f2: 5000), // GPU 88C also keeps thermal fuse
            // Emergency threshold (smart emergencyTempC = 96, GPU emergency = min(94, 96) = 94)
            tick(21, cpu: 85, gpu: 94, f1: 5000, f2: 5000),
            cmd("clearManual", now: 22),
            tick(22, cpu: 96, gpu: 70, f1: 5500, f2: 5500),
            // Lower user emergencyTempC check (custom profile emergencyTempC=94)
            cmd("setProfile", now: 23, profile: makeSampleProfileCustom()),
            tick(24, cpu: 94, gpu: 70, f1: 5500, f2: 5500),
            // Turbo blast + expiry back to curve
            cmd("setProfile", now: 25, profile: .smart),
            cmd("triggerBlast", now: 25, dur: 4),
            tick(26, cpu: 65, gpu: 55, f1: 5500, f2: 5500),
            tick(29, cpu: 65, gpu: 55, f1: 5500, f2: 5500), // blast expires at 29 -> immediate directCooldown ramp down
            // Missing sensor -> releaseAuto
            tick(30, cpu: nil, gpu: 55, f1: 5400, f2: 5400),
            // Recover warmup, then tach mismatch fault latch (current 5400 vs measured 2000 for 5s after grace 6s)
            tick(31, cpu: 70, gpu: 60, f1: 3000, f2: 3000),
            tick(32, cpu: 70, gpu: 60, f1: 3000, f2: 3000),
            tick(33, cpu: 70, gpu: 60, f1: 3000, f2: 3000),
            tick(40, cpu: 70, gpu: 60, f1: 1500, f2: 3000), // mismatch starts at t=40
            tick(44, cpu: 70, gpu: 60, f1: 1500, f2: 3000), // 4s < 5s
            tick(45, cpu: 70, gpu: 60, f1: 1500, f2: 3000), // 5s >= 5s -> faultLatched + releaseAuto
            cmd("clearFault", now: 46, healthy: false),
            cmd("clearFault", now: 47, healthy: true),
            tick(48, cpu: 65, gpu: 55, f1: 2700, f2: 2700),
            // Factory auto EC release
            cmd("setProfile", now: 49, profile: .auto),
            tick(50, cpu: 65, gpu: 55, f1: 2700, f2: 2700),
        ]
    }

    private static func runThermalSimulation(events: [ThermalReplayFixture.StepEvent]) -> ThermalReplayFixture {
        let initialProfile = ScenarioProfile.smart
        var sanitizer = SensorSanitizer()
        var controller = ThermalController(limits: .reference, smoothing: initialProfile.smoothing, observeOnly: false)
        controller.configure(profile: initialProfile, limits: .reference)

        var steps: [ThermalReplayFixture.Step] = []
        for (idx, ev) in events.enumerated() {
            let date = Date(timeIntervalSince1970: 1_765_320_000 + ev.now)
            var clearResult: Bool?
            var decision: ThermalDecision?
            var sanitizedEC = SensorSanitizer.ECReading()
            var sanitizedNvrm: Double?

            switch ev.action {
            case "tick":
                sanitizedEC = sanitizer.sanitizeEC(.init(
                    cpuC: ev.rawEcCpuC, gpuC: ev.rawEcGpuC, skinC: ev.rawEcCpuSkinC,
                    fan1RPM: ev.rawFan1RPM, fan2RPM: ev.rawFan2RPM
                ))
                sanitizedNvrm = sanitizer.sanitizeNvrmGPU(ev.rawNvrmGpuC)
                let sample = ThermalSample(
                    now: ev.now,
                    ecCpuC: sanitizedEC.cpuC,
                    ecGpuC: sanitizedEC.gpuC,
                    nvrmGpuC: sanitizedNvrm,
                    measuredRPM: (sanitizedEC.fan1RPM, sanitizedEC.fan2RPM),
                    fullSpeed: ev.fullSpeed ?? false,
                    driverFlags: ev.driverFlags ?? 0,
                    feedforwardRPM: ev.feedforward ?? .init(0, 0),
                    sharedHeatsinkDeltaOverrideRPM: ev.sharedHeatsinkDeltaOverrideRPM,
                    countsTowardWarmup: ev.countsTowardWarmup ?? true
                )
                decision = controller.step(sample)
            case "setProfile":
                if let p = ev.profile {
                    controller.configure(profile: p, limits: .reference)
                }
            case "setManual":
                controller.setManualFan(.init(ev.fan1RPM ?? 2500, ev.fan2RPM ?? 2500), seconds: ev.durationSec, now: ev.now, date: date)
            case "clearManual":
                controller.clearManualFan()
            case "triggerBlast":
                controller.triggerTurboBlast(seconds: ev.durationSec ?? TurboBlastState.defaultDuration, now: ev.now, date: date)
            case "cancelBlast":
                controller.cancelTurboBlast()
            case "clearFault":
                clearResult = controller.clearFaultLatch(sensorsHealthy: ev.sensorsHealthy ?? true)
            case "markAdminRevoked":
                controller.markAdminRevoked()
            case "resetSanitizer":
                sanitizer.reset()
            default:
                break
            }

            steps.append(.init(
                label: "step-\(idx)-\(ev.action)",
                event: ev,
                expected: .init(
                    sanitizedEcCpuC: sanitizedEC.cpuC,
                    sanitizedEcGpuC: sanitizedEC.gpuC,
                    sanitizedNvrmGpuC: sanitizedNvrm,
                    sanitizedFan1RPM: sanitizedEC.fan1RPM,
                    sanitizedFan2RPM: sanitizedEC.fan2RPM,
                    sensorGlitchesRejected: sanitizer.sensorGlitchesRejected,
                    action: decision?.action ?? .observe,
                    targets: decision?.targets ?? .init(0, 0),
                    reason: decision?.reason ?? "command",
                    effectiveCpuC: decision?.effectiveCpuC,
                    effectiveGpuC: decision?.effectiveGpuC,
                    thermalFuseActive: decision?.thermalFuseActive ?? false,
                    faultLatched: controller.faultLatched,
                    adminRevoked: controller.adminRevoked,
                    clearFaultSucceeded: clearResult
                )
            ))
        }

        return ThermalReplayFixture(
            initial: .init(limits: .reference, profile: initialProfile, observeOnly: false),
            steps: steps
        )
    }

    private static func cooperativeInputs() -> [CooperativeReplayFixture.StepInput] {
        let baseMs: Int64 = 1_765_320_000_000
        let cfgEnabled = CooperativeConfig(enabled: true, policy: .balanced, skinTempTargetC: 46, minCpuStapmW: 25, maxFanFeedforwardRPM: 600)
        let cfgDisabled = CooperativeConfig(enabled: false, policy: .balanced, skinTempTargetC: 46, minCpuStapmW: 25, maxFanFeedforwardRPM: 600)
        let cfgGpu = CooperativeConfig(enabled: true, policy: .gpuPriority, skinTempTargetC: 45, minCpuStapmW: 25, maxFanFeedforwardRPM: 800)

        func makeInput(
            _ label: String, offsetSec: Double, cfg: CooperativeConfig = cfgEnabled,
            profile: ScenarioProfile = .smart, power: PowerSourceKind = .ac,
            cpuC: Double? = 60, gpuC: Double? = 55, skinC: Double? = 39, pstate: Int? = 8,
            cpuW: Double? = 18, gpuW: Double? = 10, gpuAvgW: Double? = 10, gpuLimitW: Double? = 115,
            gpuUtil: Int? = 5, throttle: UInt32? = 0, gpuFresh: Bool = true,
            crossW: Int? = 45, observe: Bool = false, allowWrite: Bool = true, applyAfter: Bool = false,
            applied: CpuTuningConfig? = nil
        ) -> CooperativeReplayFixture.StepInput {
            .init(
                label: label,
                nowMs: baseMs + Int64((offsetSec * 1000).rounded()),
                config: cfg, profile: profile, powerSource: power,
                ecCpuC: cpuC, effectiveGpuC: gpuC, ecCpuSkinC: skinC, gpuPState: pstate,
                cpuPackagePowerW: cpuW, gpuPowerW: gpuW, gpuPowerAvgW: gpuAvgW, gpuPowerLimitW: gpuLimitW,
                gpuUtilPct: gpuUtil, gpuThrottleReasons: throttle, gpuPowerFresh: gpuFresh,
                gpuPowerSampleAt: gpuFresh ? offsetSec : nil, ecCrossSplW: crossW,
                observeOnly: observe, autoCoBusy: false, smuTrialActive: false, smuInhibited: false,
                isEmergency: false, isTurboBlast: false, isManualFan: false,
                currentAppliedSmu: applied, allowSmuWrite: allowWrite, recordSmuApplyAfterStep: applyAfter
            )
        }

        return [
            makeInput("disabled", offsetSec: 0, cfg: cfgDisabled),
            makeInput("ac-idle", offsetSec: 1),
            makeInput("ac-cpu-heavy", offsetSec: 6, cpuC: 74, cpuW: 48),
            makeInput("ac-combined-load", offsetSec: 12, cfg: cfgGpu, cpuC: 79, gpuC: 73, skinC: 44, pstate: 0, cpuW: 52, gpuW: 95, gpuAvgW: 92, gpuUtil: 96, applyAfter: true),
            // Hold combined over budget > 4s to trigger powerBudget cap
            makeInput("ac-combined-budget-1", offsetSec: 14, cfg: cfgGpu, cpuC: 79, gpuC: 74, skinC: 44.5, pstate: 0, cpuW: 65, gpuW: 105, gpuAvgW: 105, gpuUtil: 98),
            makeInput("ac-combined-budget-2", offsetSec: 17, cfg: cfgGpu, cpuC: 80, gpuC: 75, skinC: 45, pstate: 0, cpuW: 65, gpuW: 105, gpuAvgW: 105, gpuUtil: 99),
            makeInput("ac-combined-budget-3", offsetSec: 19, cfg: cfgGpu, cpuC: 80, gpuC: 76, skinC: 45, pstate: 0, cpuW: 65, gpuW: 105, gpuAvgW: 105, gpuUtil: 99, applyAfter: true),
            // Thermal saturated
            makeInput("thermal-saturated", offsetSec: 25, cfg: cfgGpu, cpuC: 83, gpuC: 85, skinC: 49.5, pstate: 0, cpuW: 50, gpuW: 98, gpuAvgW: 98, gpuUtil: 98, throttle: 0x20, applyAfter: true),
            // Cooling down < 6s still saturated
            makeInput("cooling-wait", offsetSec: 28, cfg: cfgGpu, cpuC: 72, gpuC: 75, skinC: 43, pstate: 5, cpuW: 20, gpuW: 15, gpuAvgW: 15, gpuUtil: 10),
            // Cooled >= 6s -> exit saturated
            makeInput("cooled-exit", offsetSec: 35, cfg: cfgGpu, cpuC: 62, gpuC: 60, skinC: 41, pstate: 8, cpuW: 14, gpuW: 10, gpuAvgW: 10, gpuUtil: 5),
            // Stale GPU power -> thermal fallback
            makeInput("stale-gpu-power", offsetSec: 41, cpuC: 64, gpuC: 70, skinC: 42, pstate: 0, cpuW: 18, gpuW: nil, gpuAvgW: nil, gpuUtil: nil, gpuFresh: false),
            // Battery transition
            makeInput("battery-mode", offsetSec: 47, power: .battery, cpuC: 60, gpuC: 52, cpuW: 22),
            // Suspended -> observeOnly
            makeInput("suspended-observe", offsetSec: 52, power: .ac, observe: true),
        ]
    }

    private static func runCooperativeSimulation(inputs: [CooperativeReplayFixture.StepInput]) -> CooperativeReplayFixture {
        var controller = CooperativeController()
        var steps: [CooperativeReplayFixture.Step] = []
        for item in inputs {
            let now = Date(timeIntervalSince1970: Double(item.nowMs) / 1000.0)
            let input = CooperativeInput(
                now: now, config: item.config, profile: item.profile, powerSource: item.powerSource,
                ecCpuC: item.ecCpuC, effectiveGpuC: item.effectiveGpuC, ecCpuSkinC: item.ecCpuSkinC,
                gpuPState: item.gpuPState, cpuPackagePowerW: item.cpuPackagePowerW,
                ecCrossSplW: item.ecCrossSplW, observeOnly: item.observeOnly,
                autoCoBusy: item.autoCoBusy, smuTrialActive: item.smuTrialActive, smuInhibited: item.smuInhibited,
                isEmergency: item.isEmergency, isTurboBlast: item.isTurboBlast, isManualFan: item.isManualFan,
                currentAppliedSmu: item.currentAppliedSmu, gpuPowerW: item.gpuPowerW,
                gpuPowerAvgW: item.gpuPowerAvgW, gpuPowerLimitW: item.gpuPowerLimitW,
                gpuUtilPct: item.gpuUtilPct, gpuThrottleReasons: item.gpuThrottleReasons,
                gpuPowerFresh: item.gpuPowerFresh, gpuPowerSampleAt: item.gpuPowerSampleAt
            )
            let decision = controller.step(input, allowSmuWrite: item.allowSmuWrite)
            if item.recordSmuApplyAfterStep && decision.recommendedSmuLimits != nil {
                controller.recordSmuApply(at: now)
            }
            steps.append(.init(
                input: item,
                expected: .init(
                    status: decision.status,
                    recommendedSmuLimits: decision.recommendedSmuLimits,
                    feedforwardRPM: decision.feedforwardRPM,
                    sharedHeatsinkDeltaOverrideRPM: decision.sharedHeatsinkDeltaOverrideRPM,
                    shouldRestoreBaseProfile: decision.shouldRestoreBaseProfile
                )
            ))
        }
        return CooperativeReplayFixture(steps: steps)
    }

    private static func raplRawSamples() -> [(label: String, resetBefore: Bool, counter: UInt32, exp: Int, uptimeNs: UInt64)] {
        [
            ("first", false, 0xFFFF_FF00, 10, 1_000_000_000),
            ("wraparound-1w", false, 0x0000_0300, 10, 2_000_000_000),
            ("dt-too-short", false, 0x0000_0400, 10, 2_199_999_999),
            ("dt-too-long", false, 0x0000_0500, 10, 12_200_000_000),
            ("exponent-mismatch", false, 0x0000_0900, 14, 13_200_000_000),
            ("reseed", true, 0, 10, 1_000_000_000),
            ("max-250w", false, 256_000, 10, 2_000_000_000),
            ("exact-10s-0w", false, 256_000, 10, 12_000_000_000),
            ("over-250w-rejected", false, 600_000, 10, 13_000_000_000),
        ]
    }

    private static func runRaplSimulation() -> RaplReplayFixture {
        var calc = RaplPowerCalculator()
        var steps: [RaplReplayFixture.Step] = []
        for s in raplRawSamples() {
            if s.resetBefore { calc.reset() }
            let watts = calc.update(.init(energyCounter: s.counter, energyUnitExponent: s.exp, uptimeNs: s.uptimeNs))
            steps.append(.init(
                label: s.label, resetBefore: s.resetBefore,
                energyCounter: s.counter, energyUnitExponent: s.exp,
                uptimeNs: s.uptimeNs, expectedWatts: watts
            ))
        }
        return RaplReplayFixture(steps: steps)
    }

    private static func buildAutoCoScenarios() -> [(name: String, initial: AutoCoProbeState, actions: [AutoCoReplayFixture.Action])] {
        let targets = [
            AutoFmaxProfileTarget(profileID: "eco", profileName: "省电", stapmW: 25),
            AutoFmaxProfileTarget(profileID: "office", profileName: "办公", stapmW: 40),
            AutoFmaxProfileTarget(profileID: "smart", profileName: "智能", stapmW: 60),
            AutoFmaxProfileTarget(profileID: "beast", profileName: "野兽", stapmW: 85),
        ]
        func act(_ kind: String, mode: AutoCoProbeMode? = nil, boot: String? = nil, perCcd: Bool? = nil,
                 targets: [AutoFmaxProfileTarget]? = nil, combined: Bool? = nil,
                 step: AutoCoStepResult? = nil, passed: Bool? = nil, fmax: AutoFmaxPointResult? = nil,
                 reason: String? = nil) -> AutoCoReplayFixture.Action {
            .init(kind: kind, mode: mode, bootID: boot, perCcd: perCcd, fmaxTargets: targets,
                  includeCombinedVerify: combined, stepResult: step, passed: passed,
                  fmaxPoint: fmax, reason: reason, expectedBoolResult: nil, expectedThroughputRegression: nil)
        }

        // Scenario 1: quick all-core with regression + retest pass + late cancel rejection
        let s1: [AutoCoReplayFixture.Action] = [
            act("start", mode: .quick, boot: "boot-a", perCcd: false, targets: [], combined: false),
            act("passBaseline", step: .init(co: 0, allCoreScore: 1000)),
            act("passSingleCore"),
            act("passCandidate", step: .init(co: -10, allCoreScore: 951)), // recovers >95%
            act("passSingleCore"),
            act("passCandidate", step: .init(co: -15, allCoreScore: 1250)),
            act("passSingleCore"),
            act("passCandidate", step: .init(co: -18, allCoreScore: 1170, meanPackagePowerW: 50)), // <= 95% -> stops
            // Late result after completed must be no-op
            act("passCandidate", step: .init(co: -20, allCoreScore: 1300)),
        ]

        // Scenario 2: deep per-CCD + plateau + failed combinedVerify + 4-profile Fmax sweep
        var s2: [AutoCoReplayFixture.Action] = [
            act("start", mode: .deep, boot: "boot-b", perCcd: true, targets: targets, combined: true),
            act("passBaseline", step: .init(co: 0, allCoreScore: 1000)),
            act("passSingleCore"),
            act("passCandidate", step: .init(co: -10, allCoreScore: 1040)),
            act("passSingleCore"),
            act("passCandidate", step: .init(co: -15, allCoreScore: 970)), // CCD0 fails -> transitions to CCD1
            act("passBaseline", step: .init(co: 0, allCoreScore: 980)),
        ]
        for (co, score) in zip(AutoCoProbeMode.deep.candidates, [1000.0, 1020.0, 1030.0, 1040.0, 1041.0]) {
            s2.append(act("passSingleCore"))
            s2.append(act("passCandidate", step: .init(co: co, allCoreScore: score)))
        }
        // combinedVerify fails -> +2 safety backoff (-8/-18 -> -6/-16)
        s2.append(act("passCombinedVerify", step: .init(co: 0, allCoreScore: 980), passed: false))
        // 4-profile Fmax sweep (5 points each: 4500, 4750, 5000, 5250, 5450)
        let ecoPts: [AutoFmaxPointResult] = [
            .init(mhz: 4500, singleCoreScore: 24541, singleCorePeakTempC: 67, singleCorePowerW: 25.2, allCoreScore: 305084, allCoreMeanTempC: 67, allCorePowerW: 25.1, allCoreFanRPM: 2100),
            .init(mhz: 4750, singleCoreScore: 24426, singleCorePeakTempC: 67, singleCorePowerW: 25.1, allCoreScore: 304707, allCoreMeanTempC: 67, allCorePowerW: 25.1, allCoreFanRPM: 2100),
            .init(mhz: 5000, singleCoreScore: 24899, singleCorePeakTempC: 67, singleCorePowerW: 25.2, allCoreScore: 302044, allCoreMeanTempC: 67, allCorePowerW: 25.1, allCoreFanRPM: 2100),
            .init(mhz: 5250, singleCoreScore: 24749, singleCorePeakTempC: 67, singleCorePowerW: 25.2, allCoreScore: 298429, allCoreMeanTempC: 67, allCorePowerW: 25.1, allCoreFanRPM: 2100),
            .init(mhz: 5450, singleCoreScore: 18739, singleCorePeakTempC: 68, singleCorePowerW: 25.2, allCoreScore: 262702, allCoreMeanTempC: 67.2, allCorePowerW: 25.1, allCoreFanRPM: 2100),
        ]
        let officePts: [AutoFmaxPointResult] = [
            .init(mhz: 4500, singleCoreScore: 28000, singleCorePeakTempC: 70, singleCorePowerW: 30, allCoreScore: 710000, allCoreMeanTempC: 70, allCorePowerW: 40, allCoreFanRPM: 2800),
            .init(mhz: 4750, singleCoreScore: 29500, singleCorePeakTempC: 71, singleCorePowerW: 32, allCoreScore: 735000, allCoreMeanTempC: 71, allCorePowerW: 40, allCoreFanRPM: 2900),
            .init(mhz: 5000, singleCoreScore: 31000, singleCorePeakTempC: 72, singleCorePowerW: 35, allCoreScore: 736000, allCoreMeanTempC: 71, allCorePowerW: 40, allCoreFanRPM: 2950),
            .init(mhz: 5250, singleCoreScore: 31200, singleCorePeakTempC: 76, singleCorePowerW: 44, allCoreScore: 736500, allCoreMeanTempC: 71.2, allCorePowerW: 40, allCoreFanRPM: 3000),
            .init(mhz: 5450, singleCoreScore: 31400, singleCorePeakTempC: 79, singleCorePowerW: 52, allCoreScore: 736400, allCoreMeanTempC: 71.3, allCorePowerW: 40, allCoreFanRPM: 3050),
        ]
        let smartPts: [AutoFmaxPointResult] = [
            .init(mhz: 4500, singleCoreScore: 30095, singleCorePeakTempC: 75, singleCorePowerW: 33.3, allCoreScore: 912344, allCoreMeanTempC: 70.7, allCorePowerW: 60.3, allCoreFanRPM: 3130),
            .init(mhz: 4750, singleCoreScore: 31790, singleCorePeakTempC: 71, singleCorePowerW: 34.9, allCoreScore: 957584, allCoreMeanTempC: 74.8, allCorePowerW: 70.8, allCoreFanRPM: 3285),
            .init(mhz: 5000, singleCoreScore: 33629, singleCorePeakTempC: 74, singleCorePowerW: 39.0, allCoreScore: 964555, allCoreMeanTempC: 75.3, allCorePowerW: 69.9, allCoreFanRPM: 3350),
            .init(mhz: 5250, singleCoreScore: 34954, singleCorePeakTempC: 74, singleCorePowerW: 48.1, allCoreScore: 966921, allCoreMeanTempC: 75.2, allCorePowerW: 69.9, allCoreFanRPM: 3400),
            .init(mhz: 5450, singleCoreScore: 36476, singleCorePeakTempC: 78, singleCorePowerW: 61.5, allCoreScore: 966778, allCoreMeanTempC: 75.3, allCorePowerW: 69.9, allCoreFanRPM: 3445),
        ]
        let beastPts: [AutoFmaxPointResult] = [
            .init(mhz: 4500, singleCoreScore: 30200, singleCorePeakTempC: 67, singleCorePowerW: 33, allCoreScore: 930000, allCoreMeanTempC: 68, allCorePowerW: 75, allCoreFanRPM: 3600),
            .init(mhz: 4750, singleCoreScore: 31900, singleCorePeakTempC: 68, singleCorePowerW: 35, allCoreScore: 980000, allCoreMeanTempC: 71, allCorePowerW: 80, allCoreFanRPM: 3800),
            .init(mhz: 5000, singleCoreScore: 33421, singleCorePeakTempC: 69, singleCorePowerW: 36.9, allCoreScore: 1015470, allCoreMeanTempC: 73.9, allCorePowerW: 83.2, allCoreFanRPM: 4023),
            .init(mhz: 5250, singleCoreScore: 35171, singleCorePeakTempC: 74, singleCorePowerW: 45.7, allCoreScore: 1050226, allCoreMeanTempC: 81.5, allCorePowerW: 100.4, allCoreFanRPM: 4637),
            .init(mhz: 5450, singleCoreScore: 36724, singleCorePeakTempC: 79, singleCorePowerW: 59.5, allCoreScore: 1051563, allCoreMeanTempC: 81.3, allCorePowerW: 99.8, allCoreFanRPM: 4650),
        ]
        for pt in ecoPts + officePts + smartPts + beastPts {
            s2.append(act("recordFmaxPoint", fmax: pt))
        }

        // Scenario 3: reboot recovery & abort / dismiss / clearRecoveryHold
        let s3: [AutoCoReplayFixture.Action] = [
            act("start", mode: .quick, boot: "boot-1", perCcd: true, targets: [], combined: true),
            act("passBaseline", step: .init(co: 0, allCoreScore: 1000)),
            act("passSingleCore"),
            act("passCandidate", step: .init(co: -10, allCoreScore: 1050)),
            act("recoverAfterReboot", boot: "boot-1"), // same boot -> false
            act("recoverAfterReboot", boot: "boot-2"), // reboot -> true
            act("dismiss"),
            act("clearRecoveryHold"),
        ]

        return [
            ("quick-regression-and-retest", AutoCoProbeState(), s1),
            ("deep-per-ccd-combined-and-fmax", AutoCoProbeState(), s2),
            ("reboot-recovery-and-dismiss", AutoCoProbeState(), s3),
        ]
    }

    private static func executeAutoCoAction(_ action: AutoCoReplayFixture.Action, machine: inout AutoCoStateMachine) -> (boolResult: Bool?, regression: Bool?) {
        switch action.kind {
        case "start":
            let ok = machine.start(
                action.mode ?? .quick, bootID: action.bootID ?? "",
                perCcd: action.perCcd ?? false,
                fmaxTargets: action.fmaxTargets ?? [],
                includeCombinedVerify: action.includeCombinedVerify ?? false
            )
            return (ok, nil)
        case "passBaseline":
            if let r = action.stepResult { machine.passBaseline(r) }
            return (nil, nil)
        case "passSingleCore":
            machine.passSingleCore()
            return (nil, nil)
        case "passCandidate":
            guard let r = action.stepResult else { return (nil, nil) }
            let reg = machine.hasThroughputRegression(r)
            machine.passCandidate(r)
            return (nil, reg)
        case "passCombinedVerify":
            if let r = action.stepResult { machine.passCombinedVerify(r, passed: action.passed ?? false) }
            return (nil, nil)
        case "recordFmaxPoint":
            if let p = action.fmaxPoint { machine.recordFmaxPoint(p) }
            return (nil, nil)
        case "skipFmaxPoint":
            machine.skipCurrentFmaxPoint()
            return (nil, nil)
        case "abort":
            machine.abort(reason: action.reason ?? "aborted")
            return (nil, nil)
        case "recoverAfterReboot":
            return (machine.recoverAfterReboot(bootID: action.bootID ?? ""), nil)
        case "dismiss":
            machine.dismiss()
            return (nil, nil)
        case "clearRecoveryHold":
            machine.clearRecoveryHold()
            return (nil, nil)
        default:
            return (nil, nil)
        }
    }

    private static func runAutoCoSimulation() -> AutoCoReplayFixture {
        var scenarios: [AutoCoReplayFixture.Scenario] = []
        for (name, initial, rawActions) in buildAutoCoScenarios() {
            var machine = AutoCoStateMachine(state: initial)
            var recordedActions: [AutoCoReplayFixture.Action] = []
            var states: [AutoCoProbeState] = []
            for raw in rawActions {
                let (b, reg) = executeAutoCoAction(raw, machine: &machine)
                recordedActions.append(.init(
                    kind: raw.kind, mode: raw.mode, bootID: raw.bootID, perCcd: raw.perCcd,
                    fmaxTargets: raw.fmaxTargets, includeCombinedVerify: raw.includeCombinedVerify,
                    stepResult: raw.stepResult, passed: raw.passed, fmaxPoint: raw.fmaxPoint,
                    reason: raw.reason, expectedBoolResult: b, expectedThroughputRegression: reg
                ))
                states.append(machine.state)
            }
            scenarios.append(.init(name: name, initialState: initial, actions: recordedActions, expectedStatesAfterAction: states))
        }
        return AutoCoReplayFixture(scenarios: scenarios)
    }

    // MARK: - Tests (Generate or Validate)

    private static func prettyEncoder() -> JSONEncoder {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .millisecondsSince1970
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return enc
    }

    @Test func testGenerateOrVerifyProtocolFixtures() throws {
        let root = Self.protocolDir()
        let goldenDir = root.appendingPathComponent("golden", isDirectory: true)
        let configsDir = goldenDir.appendingPathComponent("configs", isDirectory: true)
        let replayDir = root.appendingPathComponent("replay", isDirectory: true)

        if Self.shouldGenerate {
            try FileManager.default.createDirectory(at: configsDir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: replayDir, withIntermediateDirectories: true)

            let enc = Self.prettyEncoder()
            func writePretty(_ value: some Encodable, to url: URL) throws {
                var data = try enc.encode(value)
                data.append(0x0A)
                try data.write(to: url)
            }

            let manifest = GoldenManifest(
                schemaVersion: 1,
                socketPath: IPCWire.socketPath,
                maxFrameBytes: IPCWire.maxFrameBytes,
                methodCount: IPCMethod.allCases.count,
                methods: IPCMethod.allCases.map(\.rawValue),
                goldenFiles: [
                    "golden/manifest.json",
                    "golden/ipc_cases.json",
                    "golden/ipc_wire_frames.jsonl",
                    "golden/cli_contract.json",
                    "golden/configs/control-config-full.json",
                    "golden/configs/control-config-legacy-minimal.json",
                    "golden/configs/legacy-status.json",
                    "golden/configs/co-probe-state-sample.json",
                    "golden/configs/fmax-restore-sample.json",
                ],
                replayFiles: [
                    "replay/thermal_safety_replay.json",
                    "replay/cooperative_replay.json",
                    "replay/rapl_replay.json",
                    "replay/autoco_replay.json",
                ]
            )
            try writePretty(manifest, to: goldenDir.appendingPathComponent("manifest.json"))

            let cases = Self.buildGoldenIPCCases()
            try writePretty(cases, to: goldenDir.appendingPathComponent("ipc_cases.json"))

            var wireLines = Data()
            for r in cases.requests { wireLines.append(try IPCWire.line(r.request)) }
            for r in cases.responses { wireLines.append(try IPCWire.line(r.response)) }
            for e in cases.errors { wireLines.append(try IPCWire.line(e.response)) }
            for ev in cases.events { wireLines.append(try IPCWire.line(ev.event)) }
            try wireLines.write(to: goldenDir.appendingPathComponent("ipc_wire_frames.jsonl"))

            try writePretty(Self.buildCLIContract(), to: goldenDir.appendingPathComponent("cli_contract.json"))

            try writePretty(Self.makeFullDaemonConfig(), to: configsDir.appendingPathComponent("control-config-full.json"))
            let legacyMinimalConfig = #"""
            {
              "activeProfileID": "office",
              "customProfiles": [
                {
                  "cpuCurve": [
                    { "rpm": 1800, "tempC": 50 },
                    { "rpm": 4500, "tempC": 90 }
                  ],
                  "cpuTuning": {
                    "coAll": -12,
                    "fastW": 65,
                    "slowW": 55,
                    "stapmW": 45,
                    "tctlC": 80
                  },
                  "gpuCurve": [
                    { "rpm": 1800, "tempC": 50 },
                    { "rpm": 4500, "tempC": 90 }
                  ],
                  "id": "legacy_custom",
                  "name": "旧版配置",
                  "smoothing": {
                    "cpuFanIndex": 0,
                    "emergencyTempC": 90,
                    "fallDelaySec": 15,
                    "hysteresisC": 3,
                    "maxRampDownRPMPerSec": 100,
                    "maxRampUpRPMPerSec": 600,
                    "sharedHeatsinkDeltaRPM": 600,
                    "staleTimeoutSec": 3,
                    "startupFreshSamples": 3,
                    "tachMismatchRPM": 800,
                    "tachMismatchSec": 5,
                    "tachSpinupGraceSec": 6
                  }
                }
              ]
            }

            """#
            try Data(legacyMinimalConfig.utf8).write(to: configsDir.appendingPathComponent("control-config-legacy-minimal.json"))
            try Self.makeLegacyJSONData(from: Self.makeRichSnapshot())
                .write(to: configsDir.appendingPathComponent("legacy-status.json"))
            try writePretty(Self.makeSampleProbeState(), to: configsDir.appendingPathComponent("co-probe-state-sample.json"))
            try writePretty(FmaxJournalSample(bootID: "BOOT-UUID-0001", originalMHz: 5450),
                            to: configsDir.appendingPathComponent("fmax-restore-sample.json"))

            try writePretty(Self.runThermalSimulation(events: Self.thermalEvents()),
                            to: replayDir.appendingPathComponent("thermal_safety_replay.json"))
            try writePretty(Self.runCooperativeSimulation(inputs: Self.cooperativeInputs()),
                            to: replayDir.appendingPathComponent("cooperative_replay.json"))
            try writePretty(Self.runRaplSimulation(),
                            to: replayDir.appendingPathComponent("rapl_replay.json"))
            try writePretty(Self.runAutoCoSimulation(),
                            to: replayDir.appendingPathComponent("autoco_replay.json"))
        }

        // Strict verification (runs both after generation and in normal `./scripts/test.sh`)
        let dec = IPCWire.decoder()
        let manifest = try dec.decode(GoldenManifest.self, from: Data(contentsOf: goldenDir.appendingPathComponent("manifest.json")))
        #expect(manifest.methodCount == 27)
        #expect(manifest.methods == IPCMethod.allCases.map(\.rawValue))
        #expect(manifest.maxFrameBytes == IPCWire.maxFrameBytes)
        #expect(manifest.socketPath == IPCWire.socketPath)

        let cases = try dec.decode(GoldenIPCCases.self, from: Data(contentsOf: goldenDir.appendingPathComponent("ipc_cases.json")))
        let reqMethods = Set(cases.requests.map(\.request.method))
        #expect(reqMethods == Set(IPCMethod.allCases.map(\.rawValue)))

        let wireRaw = try String(contentsOf: goldenDir.appendingPathComponent("ipc_wire_frames.jsonl"), encoding: .utf8)
        let lines = wireRaw.split(separator: "\n", omittingEmptySubsequences: false).dropLast()
        #expect(lines.count == cases.requests.count + cases.responses.count + cases.errors.count + cases.events.count)
        for line in lines {
            #expect(line.utf8.count + 1 <= IPCWire.maxFrameBytes)
        }
        var lineIdx = 0
        for r in cases.requests {
            let expectedLine = try String(decoding: IPCWire.line(r.request), as: UTF8.self).dropLast()
            #expect(lines[lineIdx] == expectedLine)
            #expect(try dec.decode(IPCRequest.self, from: Data(lines[lineIdx].utf8)) == r.request)
            lineIdx += 1
        }
        for r in cases.responses + cases.errors {
            let expectedLine = try String(decoding: IPCWire.line(r.response), as: UTF8.self).dropLast()
            #expect(lines[lineIdx] == expectedLine)
            #expect(try dec.decode(IPCResponse.self, from: Data(lines[lineIdx].utf8)) == r.response)
            lineIdx += 1
        }
        for ev in cases.events {
            let expectedLine = try String(decoding: IPCWire.line(ev.event), as: UTF8.self).dropLast()
            #expect(lines[lineIdx] == expectedLine)
            #expect(try dec.decode(IPCEvent.self, from: Data(lines[lineIdx].utf8)) == ev.event)
            lineIdx += 1
        }

        let fullCfg = try dec.decode(DaemonConfig.self, from: Data(contentsOf: configsDir.appendingPathComponent("control-config-full.json")))
        #expect(fullCfg.activeProfileID == "smart")
        #expect(fullCfg.customProfiles.count == 1)

        let legacyCfg = try dec.decode(DaemonConfig.self, from: Data(contentsOf: configsDir.appendingPathComponent("control-config-legacy-minimal.json")))
        #expect(legacyCfg.activeProfileID == "office")
        #expect(legacyCfg.biosCoTakeover == false)
        #expect(legacyCfg.cooperative == CooperativeConfig())
        #expect(legacyCfg.customProfiles.first?.cpuTuning?.ccdOffsets == nil)
        #expect(legacyCfg.customProfiles.first?.cpuTuning?.boostLimitMHz == nil)

        let probeSample = try dec.decode(AutoCoProbeState.self, from: Data(contentsOf: configsDir.appendingPathComponent("co-probe-state-sample.json")))
        #expect(probeSample.status == .completed)
        #expect(probeSample.profileRecommendations.count == 2)

        let fmaxSample = try dec.decode(FmaxJournalSample.self, from: Data(contentsOf: configsDir.appendingPathComponent("fmax-restore-sample.json")))
        #expect(fmaxSample.bootID == "BOOT-UUID-0001")
        #expect(fmaxSample.originalMHz == 5450)

        let cliContract = try dec.decode(GoldenCLIContract.self, from: Data(contentsOf: goldenDir.appendingPathComponent("cli_contract.json")))
        #expect(cliContract.exitCodes == ["ok": 0, "failure": 1, "invalid_args": 2])

        // Verify all 4 replay timelines reproduce identically through Swift controllers
        let savedThermal = try dec.decode(ThermalReplayFixture.self, from: Data(contentsOf: replayDir.appendingPathComponent("thermal_safety_replay.json")))
        let rerunThermal = Self.runThermalSimulation(events: savedThermal.steps.map(\.event))
        #expect(rerunThermal == savedThermal)

        let savedCoop = try dec.decode(CooperativeReplayFixture.self, from: Data(contentsOf: replayDir.appendingPathComponent("cooperative_replay.json")))
        let rerunCoop = Self.runCooperativeSimulation(inputs: savedCoop.steps.map(\.input))
        #expect(rerunCoop == savedCoop)

        let savedRapl = try dec.decode(RaplReplayFixture.self, from: Data(contentsOf: replayDir.appendingPathComponent("rapl_replay.json")))
        let rerunRapl = Self.runRaplSimulation()
        #expect(rerunRapl == savedRapl)

        let savedAutoCo = try dec.decode(AutoCoReplayFixture.self, from: Data(contentsOf: replayDir.appendingPathComponent("autoco_replay.json")))
        let rerunAutoCo = Self.runAutoCoSimulation()
        #expect(rerunAutoCo == savedAutoCo)
    }
}
