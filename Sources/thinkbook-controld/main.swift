import CThinkBookABI
import Darwin
import Foundation
import IOKit
import IOKit.pwr_mgt
import ThinkBookShared

@MainActor
final class ControlDaemon {
    private let observe: Bool
    private let fan = IOKitFanClient()
    private let rapl = RaplReader()
    private let gpu = GpuPoller()
    private let smu = SmuController()
    private let probe: AutoCoRunner
    private var config: DaemonConfig
    private var configNeedsWrite = false
    private var thermal: ThermalController
    private var sanitizer = SensorSanitizer()
    private var cooperative = CooperativeController()
    private var power = DaemonPowerMonitor()
    private var health = DaemonHealth()
    private let startedAt = monotonicNow()
    private var lastTick: (wall: Date, monotonic: TimeInterval)?
    private var latest: TelemetrySnapshot
    private var previousSweep: UInt64?
    private var lastEC = SensorSanitizer.ECReading()
    private var ecSensorsPlausible = false
    private var lastNvrmSampleAt: TimeInterval?
    private var lastNvrmTemperature: Double?
    private var lastNvrmMemorySampleAt: TimeInterval?
    private var lastNvrmMemoryTemperature: Double?
    private var thermalSampleAt: TimeInterval?
    private var lastStaleSweepAt: TimeInterval?
    private var fanReadFailures = 0
    private var fanWriteFailures = 0
    private var reconnectRequested = false
    private var reconnectStep = 0
    private var nextReconnectAt: TimeInterval = 0
    private var smuRestorePending = false
    private var nextSmuRestoreAt: TimeInterval = 0
    private var lastSeenSmuWriteAt: TimeInterval?
    private var profileMutation = false
    private var pendingProfileRollback: (tuning: CpuTuningConfig, limitsOnly: Bool)?
    private var pendingTrialBatch: DaemonConfig?
    private var powerEpoch = 0
    private var sleeping = false
    private var stopped = false
    private var statusWriteError: String?
    private var timer: DispatchSourceTimer?
    private var signals: [DispatchSourceSignal] = []
    private var powerPort: IONotificationPortRef?
    private var powerConnection: io_connect_t = 0
    private var powerNotifier: io_object_t = 0
    private lazy var socket = SocketServer { [weak self] request in
        await self?.reply(to: request) ?? .init(id: request.id, error: .unavailable("The daemon is stopping"))
    }

    init(observe: Bool) throws {
        self.observe = observe
        try verifyConfigDirectory(allowMissing: true)
        let recovered = AtomicJSONFile.loadWithRecovery(DaemonConfig.self, from: DaemonConfig.defaultPath,
                                                        defaultValue: .init())
        config = recovered.value
        health.configRecoveredWarning = recovered.warning
        config.customProfiles = config.customProfiles.filter(\.isValidManagedProfile)
        var ids = Set(ScenarioProfile.builtIns.map(\.id))
        config.customProfiles = config.customProfiles.filter { ids.insert($0.id).inserted }
        config.profileOverrides = config.profileOverrides.filter { id, profile in
            profile.id == id && profile.isValidManagedProfile && ScenarioProfile.builtIns.contains { $0.id == id }
        }
        config.activeProfileID = config.activeProfile.id
        probe = AutoCoRunner(smu: smu)
        let profile = config.activeProfile
        thermal = ThermalController(observeOnly: observe || profile.isFactoryAuto)
        thermal.configure(profile: profile, limits: .reference)
        latest = .init(profileID: profile.id, observeOnly: observe)
        if recovered.warning != nil, !observe {
            do {
                try prepareConfigDirectory()
                try AtomicJSONFile.save(config, to: DaemonConfig.defaultPath)
            } catch { configNeedsWrite = true }
        }
    }

    func run() throws -> Never {
        try socket.start()
        if !observe { probe.reconcileAtStartup(stable: stableTuning) }
        installSignals()
        registerPowerNotifications()
        gpu.start()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .seconds(1), leeway: .milliseconds(50))
        timer.setEventHandler { [weak self] in
            guard let self, !sleeping else { return }
            tick()
            socket.publish(currentStatus())
        }
        self.timer = timer
        timer.resume()
        dispatchMain()
    }

    func runOnce(writeStatus: Bool) throws {
        defer {
            gpu.stop()
            fan.close()
            rapl.reset()
        }
        gpu.pollOnce()
        tick(readOnly: true, writeStatus: writeStatus)
        FileHandle.standardOutput.write(try legacyJSON(currentStatus()))
        FileHandle.standardOutput.write(Data([0x0a]))
    }

    private var stableTuning: CpuTuningConfig? {
        guard var tuning = config.activeProfile.cpuTuning?.clamped else { return nil }
        if probe.state.holdCOAtZero { tuning.useAllCoreCO(0) }
        return tuning
    }

    private var mayControlFans: Bool {
        !observe && !sleeping && !config.activeProfile.isFactoryAuto
    }

    private func tick(readOnly: Bool = false, writeStatus: Bool = true) {
        let now = monotonicNow()
        let wall = Date()
        if let lastTick {
            let wallDelta = wall.timeIntervalSince(lastTick.wall)
            if now - lastTick.monotonic > 10 || wallDelta > 10 || wallDelta < 0 {
                resetTelemetry()
                gpu.setPaused(false)
                smu.refreshAfterWake()
            }
        }
        lastTick = (wall, now)
        health.tickCount += 1

        let profile = config.activeProfile
        var snapshot = TelemetrySnapshot(timestamp: wall, profileID: profile.id, observeOnly: observe)
        let distinctSweep = readFans(into: &snapshot, profile: profile, now: now)
        let nvrm = gpu.read(staleAfter: profile.smoothing.staleTimeoutSec)
        readGpu(nvrm, into: &snapshot)
        snapshot.cpuPackagePowerRawW = rapl.read(now: now)
        snapshot.cpuPackagePowerW = sanitizer.sanitizeRapl(snapshot.cpuPackagePowerRawW)
        snapshot.powerSource = power.read()

        thermal.expireOverrides(now: now)
        smu.expireTrial(now: now)
        if smu.trial == nil { pendingTrialBatch = nil }
        var sample = makeThermalSample(snapshot, now: now, distinctSweep: distinctSweep)
        let coop = cooperativeDecision(snapshot: snapshot, sample: sample, now: now,
                                       gpuPowerSampleAt: nvrm.powerSampleAt, allowWrites: !readOnly)
        sample.feedforwardRPM = coop.feedforwardRPM
        sample.sharedHeatsinkDeltaOverrideRPM = coop.sharedHeatsinkDeltaOverrideRPM
        snapshot.cooperative = coop.status
        var decision = thermal.step(sample)
        if mayControlFans && !readOnly {
            if decision.action == .set {
                snapshot.lastIOReturn = fan.setTargets(decision.targets)
                switch snapshot.lastIOReturn {
                case 0:
                    fanWriteFailures = 0
                    clearReconnectBackoffIfHealthy()
                case IOKitFanClient.adminRevokedReturn:
                    fanWriteFailures = 0
                    clearReconnectBackoffIfHealthy()
                    thermal.markAdminRevoked()
                    decision.action = .observe
                    decision.targets = .init(0, 0)
                    decision.reason = "admin-revoked by operator"
                default:
                    noteFanFailure(read: false)
                    thermal.resetControlState()
                    fan.relinquishLease()
                    snapshot.driverError = "Unable to renew the fan lease"
                }
            } else if decision.action == .releaseAuto || fan.ownsLease {
                snapshot.lastIOReturn = fan.relinquishLease()
                if snapshot.lastIOReturn != 0 && snapshot.lastIOReturn != IOKitFanClient.adminRevokedReturn {
                    noteFanFailure(read: false)
                    snapshot.driverError = "Unable to relinquish the fan lease"
                }
            }
        }
        snapshot.action = decision.action
        snapshot.requestedRPM = decision.targets
        snapshot.reason = profile.isFactoryAuto && !observe ? "factory EC control" : decision.reason
        if let error = snapshot.driverError, snapshot.action == .observe { snapshot.reason = error }
        snapshot.effectiveGpuC = decision.effectiveGpuC
        snapshot.thermalFuseActive = decision.thermalFuseActive
        snapshot.faultLatched = thermal.faultLatched
        snapshot.adminRevoked = thermal.adminRevoked
        if decision.action != .set || snapshot.driverError != nil {
            snapshot.cooperative.fan1FeedforwardRPM = 0
            snapshot.cooperative.fan2FeedforwardRPM = 0
            snapshot.cooperative.effectiveSharedDeltaRPM = nil
            snapshot.cooperative.gpuPowerFeedforwardRPM = 0
        }
        if !observe && !readOnly {
            probe.update(telemetry: snapshot, ownsFanLease: fan.ownsLease, now: now)
            if smu.trial?.candidate.ccdOffsets != nil,
               !fan.ownsLease || snapshot.thermalFuseActive || snapshot.faultLatched != nil
                   || snapshot.driverError != nil || snapshot.fullSpeed || snapshot.ecCpuC == nil || snapshot.ecGpuC == nil {
                cancelActiveTrial()
            }
            serviceSmu(coop, now: now, fanControlHealthy: decision.action == .set && snapshot.driverError == nil)
            if !sleeping && !profileMutation && !probe.isBusy {
                smu.refreshBoostLimit(profile.cpuTuning?.boostLimitMHz, now: now)
                if mayControlFans { smu.probeCapabilitiesIfNeeded() }
            }
        }
        latest = snapshot
        latest.health = currentHealth(now: now)
        if writeStatus { writeLegacyStatus(currentStatus()) }
    }

    private func readGpu(_ nvrm: GpuPoller.Reading, into snapshot: inout TelemetrySnapshot) {
        if nvrm.sampleAt != lastNvrmSampleAt {
            lastNvrmTemperature = sanitizer.sanitizeNvrmGPU(nvrm.tempC)
            lastNvrmSampleAt = nvrm.sampleAt
        }
        if nvrm.memorySampleAt != lastNvrmMemorySampleAt {
            lastNvrmMemoryTemperature = sanitizer.sanitizeGpuMemoryTemperature(nvrm.memoryC)
            lastNvrmMemorySampleAt = nvrm.memorySampleAt
        }
        snapshot.nvrmGpuC = lastNvrmTemperature
        snapshot.gpuMemoryC = lastNvrmMemoryTemperature
        snapshot.gpuPState = nvrm.pState
        snapshot.gpuSampleAgeSec = nvrm.age
        snapshot.gpuPowerW = sanitizer.sanitizeGpuPower(nvrm.powerW)
        snapshot.gpuPowerAvgW = sanitizer.sanitizeGpuPower(nvrm.powerAvgW)
        snapshot.gpuPowerLimitW = sanitizer.sanitizeGpuPowerLimit(nvrm.powerLimitW)
        snapshot.gpuUtilPct = sanitizer.sanitizeGpuUtilization(nvrm.utilPct)
        snapshot.gpuMemoryUtilPct = sanitizer.sanitizeGpuUtilization(nvrm.memoryUtilPct)
        snapshot.gpuEncodeUtilPct = sanitizer.sanitizeGpuUtilization(nvrm.encodeUtilPct)
        snapshot.gpuDecodeUtilPct = sanitizer.sanitizeGpuUtilization(nvrm.decodeUtilPct)
        snapshot.gpuGraphicsClockMHz = sanitizer.sanitizeGpuClock(nvrm.graphicsClockMHz)
        snapshot.gpuGraphicsTargetClockMHz = sanitizer.sanitizeGpuClock(nvrm.graphicsTargetClockMHz)
        snapshot.gpuMemoryClockMHz = sanitizer.sanitizeGpuClock(nvrm.memoryClockMHz)
        snapshot.gpuVideoClockMHz = sanitizer.sanitizeGpuClock(nvrm.videoClockMHz)
        snapshot.gpuThrottleReasons = nvrm.throttleReasons
        let vram: (totalBytes: UInt64, usedBytes: UInt64)?
        if let total = nvrm.vramTotalBytes, let free = nvrm.vramFreeBytes {
            vram = sanitizer.sanitizeGpuVram(totalBytes: total, freeBytes: free)
        } else {
            vram = nil
        }
        snapshot.gpuVramTotalBytes = vram?.totalBytes
        snapshot.gpuVramUsedBytes = vram?.usedBytes ?? nvrm.nvaccelUsedBytes
        snapshot.gpuTgpActive = nvrm.tgpActive
        snapshot.gpuTelemetrySource = nvrm.source
    }

    private func readFans(into snapshot: inout TelemetrySnapshot, profile: ControlProfile, now: TimeInterval) -> Bool {
        thermalSampleAt = nil
        guard !reconnectRequested || now >= nextReconnectAt else {
            snapshot.driverError = "Waiting to reconnect to the fan driver"
            return false
        }
        let previouslyOwned = fan.ownsLease
        do {
            let limits: FanLimits
            if reconnectRequested {
                health.fanReconnectCount += 1
                let delays: [TimeInterval] = [2, 5, 10, 30]
                nextReconnectAt = now + delays[reconnectStep]
                reconnectStep = min(reconnectStep + 1, delays.count - 1)
                resetEC()
                thermal.resetControlState()
                limits = try fan.reconnect()
                reconnectRequested = false
            } else {
                limits = try fan.open()
            }
            let raw = try fan.snapshot()
            fanReadFailures = 0
            clearReconnectBackoffIfHealthy()
            thermal.configure(profile: profile, limits: limits)
            thermal.observeOnly = observe || profile.isFactoryAuto
            snapshot.fanLimits = limits
            snapshot.driverFlags = raw.stateFlags
            snapshot.leaseRemainingMs = raw.leaseRemainingMs
            snapshot.restoreCount = raw.restoreCount
            snapshot.restoreErrorMask = raw.restoreErrorMask
            snapshot.fullSpeed = raw.value(Int(kValFullSpeed)) == 1
                || raw.stateFlags & UInt32(kFanStateFullSpeedBlocked) != 0
            if previouslyOwned && !fan.ownsLease { thermal.resetControlState() }

            let nowNs = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            guard raw.sampleEndNs > 0, nowNs >= raw.sampleEndNs else { return false }
            let age = Double(nowNs - raw.sampleEndNs) / 1_000_000_000
            guard age <= profile.smoothing.staleTimeoutSec else {
                health.staleEcSweeps += 1
                lastStaleSweepAt = now
                return false
            }
            let distinct = raw.sampleEndNs != previousSweep
            if distinct {
                previousSweep = raw.sampleEndNs
                ecSensorsPlausible = raw.sensorsPlausible
                lastEC = raw.sanitizedSensors(using: &sanitizer)
            } else {
                health.duplicateEcSweeps += 1
            }
            snapshot.ecCpuC = lastEC.cpuC
            snapshot.ecGpuC = lastEC.gpuC
            snapshot.ecCpuSkinC = lastEC.skinC
            snapshot.fan1RPM = lastEC.fan1RPM
            snapshot.fan2RPM = lastEC.fan2RPM
            if lastEC.cpuC != nil && lastEC.gpuC != nil { thermalSampleAt = monotonicNow() - age }
            for (name, index) in Self.firmwareValues { snapshot.firmwareLimits[name] = raw.value(index) }
            // A held reading can renew an active lease but cannot count as a fresh warmup sample.
            return distinct && raw.temperature(Int(kValEcCpuTemp)) != nil && raw.temperature(Int(kValEcGpuTemp)) != nil
        } catch {
            snapshot.driverError = error.localizedDescription
            if let code = (error as? DriverError)?.code { snapshot.lastIOReturn = UInt32(bitPattern: code) }
            noteFanFailure(read: true)
            fan.relinquishLease()
            thermal.resetControlState()
            return false
        }
    }

    private func noteFanFailure(read: Bool) {
        if read { fanReadFailures += 1 }
        else { fanWriteFailures += 1 }
        if max(fanReadFailures, fanWriteFailures) >= 3 { reconnectRequested = true }
    }

    private func clearReconnectBackoffIfHealthy() {
        guard fanReadFailures == 0 && fanWriteFailures == 0 else { return }
        reconnectRequested = false
        reconnectStep = 0
        nextReconnectAt = 0
    }

    private func resetEC() {
        previousSweep = nil
        lastEC = .init()
        ecSensorsPlausible = false
        thermalSampleAt = nil
    }

    private func resetTelemetry() {
        resetEC()
        thermal.resetControlState()
        sanitizer.reset()
        cooperative.reset()
        lastSeenSmuWriteAt = nil
        lastNvrmTemperature = nil
        lastNvrmSampleAt = nil
        lastNvrmMemoryTemperature = nil
        lastNvrmMemorySampleAt = nil
        rapl.reset()
    }

    private func makeThermalSample(_ snapshot: TelemetrySnapshot, now: TimeInterval, distinctSweep: Bool) -> ThermalSample {
        .init(now: now, ecCpuC: snapshot.ecCpuC, ecGpuC: snapshot.ecGpuC, nvrmGpuC: snapshot.nvrmGpuC,
              measuredRPM: (snapshot.fan1RPM, snapshot.fan2RPM), fullSpeed: snapshot.fullSpeed,
              driverFlags: snapshot.driverFlags, countsTowardWarmup: distinctSweep)
    }

    private func cooperativeDecision(snapshot: TelemetrySnapshot, sample: ThermalSample, now: TimeInterval,
                                     gpuPowerSampleAt: TimeInterval?, allowWrites: Bool,
                                     preview: Bool = false) -> CooperativeDecision {
        var profile = config.activeProfile
        profile.cpuTuning = stableTuning
        if !preview, let lastWrite = smu.lastWriteAt, lastWrite != lastSeenSmuWriteAt {
            cooperative.noteSmuWrite(at: snapshot.timestamp.addingTimeInterval(lastWrite - now))
            lastSeenSmuWriteAt = lastWrite
        }
        let unavailable = smu.inhibited || SmuController.bootGracePending || profileMutation
            || thermal.adminRevoked || thermal.faultLatched != nil || snapshot.fullSpeed
            || sample.driverFlags & UInt32(kFanStateOffline | kFanStateRestorePending | kFanStateAdminRevoked) != 0
        var evaluation = cooperative
        let result = evaluation.step(.init(
            now: snapshot.timestamp, config: config.cooperative, profile: profile, powerSource: snapshot.powerSource,
            ecCpuC: snapshot.ecCpuC, effectiveGpuC: sample.effectiveGpuC, ecCpuSkinC: snapshot.ecCpuSkinC,
            gpuPState: snapshot.gpuPState.flatMap { Int($0.dropFirst()) }, cpuPackagePowerW: snapshot.cpuPackagePowerW,
            ecCrossSplW: snapshot.firmwareLimits["cpu_cross_spl_w"], observeOnly: observe || sleeping,
            autoCoBusy: probe.isBusy, smuTrialActive: smu.trialOwnsSmu, smuInhibited: unavailable,
            isEmergency: thermal.isEmergency(sample), isTurboBlast: thermal.turboBlast != nil,
            isManualFan: thermal.manualFan != nil, currentAppliedSmu: smu.appliedLimits?.tuning,
            gpuPowerW: snapshot.gpuPowerW, gpuPowerAvgW: snapshot.gpuPowerAvgW,
            gpuPowerLimitW: snapshot.gpuPowerLimitW, gpuUtilPct: snapshot.gpuUtilPct,
            gpuThrottleReasons: snapshot.gpuThrottleReasons, gpuPowerFresh: gpuPowerSampleAt != nil,
            gpuPowerSampleAt: gpuPowerSampleAt
        ), allowSmuWrite: allowWrites && !smu.isBusy && !smuRestorePending && !smu.cooperativeBackoff(now: now)
            && smu.appliedLimits != nil && snapshot.ecCpuC != nil && snapshot.ecGpuC != nil)
        if !preview {
            cooperative = evaluation
            if result.shouldRestoreBaseProfile { smuRestorePending = true }
        }
        return result
    }

    private func serviceSmu(_ decision: CooperativeDecision, now: TimeInterval, fanControlHealthy: Bool) {
        guard !probe.isBusy, !profileMutation, !smu.trialOwnsSmu, !smu.isBusy else { return }
        guard let base = stableTuning else {
            smuRestorePending = false
            return
        }
        if smuRestorePending, let applied = smu.appliedLimits {
            if CpuPowerLimits(base) == applied {
                smuRestorePending = false
            } else {
                guard fanControlHealthy, !smu.inhibited, !SmuController.bootGracePending, now >= nextSmuRestoreAt,
                      let limits = cooperative.restoreBaseProfile(base, from: applied.tuning, now: Date()) else { return }
                smu.applyLimits(limits) { [weak self] result in
                    guard let self else { return }
                    if case .success = result {
                        cooperative.recordSmuApply(at: Date())
                    } else {
                        nextSmuRestoreAt = monotonicNow() + 5
                    }
                }
                return
            }
        }
        if fanControlHealthy, let limits = decision.recommendedSmuLimits {
            smu.applyLimits(limits) { [weak self] result in
                if case .success = result { self?.cooperative.recordSmuApply(at: Date()) }
            }
        } else {
            smu.refresh(base, now: now, preserveEnvelope: config.cooperative.enabled && !smuRestorePending)
        }
    }

    private func currentStatus() -> TelemetrySnapshot {
        var status = latest
        status.profileID = config.activeProfile.id
        status.cpuTuning = smu.applied
        status.cpuPowerLimits = smu.appliedLimits
        status.cpuBoost = smu.boostStatus
        status.cpuTuningSupport = smu.tuningSupport
        status.cpuTuningError = smu.lastError
        status.manualFan = thermal.manualFan
        status.turboBlast = thermal.turboBlast
        status.trialMode = smu.trial
        status.autoCoProbe = probe.state
        status.faultLatched = thermal.faultLatched
        status.cooperative.lastSmuApplyAt = cooperative.lastSmuApplyAt
        status.cooperative.smuAdjustmentCount = cooperative.smuAdjustmentCount
        status.health = currentHealth(now: monotonicNow())
        return status
    }

    private func currentHealth(now: TimeInterval) -> DaemonHealth {
        var status = health
        status.uptimeSec = max(0, now - startedAt)
        status.sensorGlitchesRejected = sanitizer.sensorGlitchesRejected
        status.raplGlitchesRejected = sanitizer.raplGlitchesRejected
        status.fanConsecutiveFailures = max(fanReadFailures, fanWriteFailures)
        (status.gpuPollFailures, status.gpuConsecutiveFailures) = gpu.failures
        status.smuApplyCount = smu.applyCount
        status.smuFailureCount = smu.failureCount
        status.smuLastDurationMs = smu.lastDurationMs
        status.raplAvailable = latest.cpuPackagePowerRawW != nil
        status.powerMonitorActive = power.powerMonitorActive
        let recoveryWarnings = [status.configRecoveredWarning, probe.recoveryWarning].compactMap { $0 }
        status.configRecoveredWarning = recoveryWarnings.isEmpty ? nil : recoveryWarnings.joined(separator: "；")
        var warnings = recoveryWarnings
        if thermal.faultLatched != nil { warnings.append("风扇转速故障已锁定") }
        if status.fanConsecutiveFailures > 0 { warnings.append("风扇驱动通信失败") }
        if let lastStaleSweepAt, now - lastStaleSweepAt <= 30 { warnings.append("EC 采样过期") }
        if status.gpuConsecutiveFailures >= 5 { warnings.append("GPU 遥测连续读取失败") }
        if let lastFailure = smu.lastFailureAt, now - lastFailure <= 30 { warnings.append("SMU 设置失败") }
        if smu.cooperativeBackoff(now: now) { warnings.append("协作 SMU 调节暂时停用") }
        if smu.inhibited { warnings.append("CPU 调校已暂停") }
        if statusWriteError != nil { warnings.append("状态文件写入失败") }
        status.activeWarnings = warnings
        if thermal.faultLatched != nil || status.fanConsecutiveFailures >= 3 {
            status.grade = .faulted
        } else {
            status.grade = warnings.isEmpty ? .healthy : .degraded
        }
        return status
    }

    private func reply(to request: IPCRequest) async -> IPCResponse {
        guard let method = IPCMethod(rawValue: request.method) else {
            return .init(id: request.id, error: .init(code: -32601, message: "Method not found"))
        }
        do {
            guard !stopped else { throw IPCError.unavailable("The daemon is stopping") }
            if method == .getGpuProcesses {
                return .init(id: request.id, result: .init(status: currentStatus(), gpuProcesses: gpu.readGpuProcesses()))
            }
            if method == .getCpuTuningReadback {
                guard !observe, !sleeping, !profileMutation else {
                    throw IPCError.unavailable("CPU tuning diagnostics require an active daemon")
                }
                guard !probe.isBusy else { throw IPCError.unavailable("Cancel the Auto-CO probe first") }
                let readback = try await smu.readTuning()
                return .init(id: request.id, result: .init(status: currentStatus(), cpuTuningReadback: readback))
            }
            let read = [.getStatus, .subscribeTelemetry, .exportDiagnostics].contains(method)
            if !read && (observe || sleeping) {
                throw IPCError.unavailable(observe ? "Daemon is in observe-only mode" : "System is entering sleep")
            }
            let changesProfile: Bool = [
                .setProfile, .releaseAutoEC, .saveCustomProfile, .deleteCustomProfile, .updateProfileCurve,
                .applyCpuTuning, .setBiosCoTakeover, .applyAutoCoRecommendation, .resetCpuCoZero,
                .setCpuBoostLimit, .testCpuBoostLimit,
            ].contains(method)
            if changesProfile || method == .startAutoCoProbe || method == .confirmTrialMode || method == .setCooperativeConfig {
                guard !profileMutation else { throw IPCError.unavailable("A profile or CPU tuning change is in progress") }
            }
            if changesProfile { profileMutation = true }
            defer { if changesProfile { profileMutation = false } }
            smu.expireTrial(now: monotonicNow())
            if smu.trial == nil { pendingTrialBatch = nil }
            try await perform(method, params: request.params ?? .init())
            return .init(id: request.id, result: .init(
                status: currentStatus(),
                profiles: [.getStatus, .saveCustomProfile, .deleteCustomProfile, .updateProfileCurve,
                           .setCooperativeConfig, .applyCpuTuning, .confirmTrialMode, .cancelTrialMode,
                           .setBiosCoTakeover, .applyAutoCoRecommendation, .resetCpuCoZero, .setCpuBoostLimit].contains(method)
                    ? config.profiles : nil,
                config: [.getStatus, .exportDiagnostics, .setCooperativeConfig].contains(method) ? config : nil,
                subscribed: method == .subscribeTelemetry ? true : nil
            ))
        } catch let error as IPCError {
            return .init(id: request.id, error: method == .clearFaultLatch
                ? .init(code: error.code, message: error.message, data: currentStatus()) : error)
        } catch {
            return .init(id: request.id, error: .init(code: -32603, message: error.localizedDescription))
        }
    }

    private func perform(_ method: IPCMethod, params: IPCParameters) async throws {
        switch method {
        case .getStatus, .getGpuProcesses, .getCpuTuningReadback, .subscribeTelemetry, .exportDiagnostics:
            return

        case .setCooperativeConfig:
            guard let settings = params.cooperative else {
                throw IPCError.invalidParameters("Cooperative configuration is required")
            }
            var next = config
            next.cooperative = settings.clamped
            try persist(next)
            let now = monotonicNow()
            var snapshot = latest
            snapshot.timestamp = Date()
            let nvrm = gpu.read(staleAfter: next.activeProfile.smoothing.staleTimeoutSec)
            readGpu(nvrm, into: &snapshot)
            if lastTick.map({ now - $0.monotonic > 2 }) ?? true { snapshot.cpuPackagePowerW = nil }
            let sample = makeThermalSample(snapshot, now: now, distinctSweep: false)
            latest.cooperative = cooperativeDecision(snapshot: snapshot, sample: sample, now: now,
                                                     gpuPowerSampleAt: nvrm.powerSampleAt, allowWrites: false,
                                                     preview: true).status

        case .clearFaultLatch:
            let unsafeFlags = UInt32(kFanStateOffline | kFanStateRestorePending | kFanStateAdminRevoked)
            let sensorsHealthy = ecSensorsPlausible && latest.driverError == nil && !latest.fullSpeed
                && !thermal.adminRevoked && latest.driverFlags & unsafeFlags == 0
                && thermalSampleAt.map { monotonicNow() - $0 <= thermal.smoothing.staleTimeoutSec } == true
            guard thermal.clearFaultLatch(sensorsHealthy: sensorsHealthy) else {
                throw IPCError.unavailable("EC temperature and fan tachometer readings must be healthy")
            }

        case .setProfile:
            guard let id = params.profileID, let profile = config.profiles.first(where: { $0.id == id }) else {
                throw IPCError.invalidParameters("Unknown profile")
            }
            try await selectProfile(profile)

        case .releaseAutoEC:
            try await selectProfile(.auto)

        case .saveCustomProfile:
            guard var profile = params.profile, profile.isValidManagedProfile,
                  !ScenarioProfile.builtIns.contains(where: { $0.id == profile.id }) else {
                throw IPCError.invalidParameters("Invalid custom profile or reserved ID")
            }
            profile.cpuTuning = profile.cpuTuning?.clamped
            if let limit = profile.cpuTuning?.boostLimitMHz,
               !config.profiles.contains(where: { $0.cpuTuning?.boostLimitMHz == limit }) {
                throw IPCError.invalidParameters("Verify and save a new Fmax in CPU tuning first")
            }
            if let offsets = profile.cpuTuning?.ccdOffsets,
               !config.profiles.contains(where: { $0.cpuTuning?.ccdOffsets == offsets }) {
                throw IPCError.invalidParameters("Apply and confirm new per-CCD settings in CPU tuning first")
            }
            if profile.id == config.activeProfileID {
                try requireCpuIdle()
                guard profile.cpuTuning?.boostLimitMHz == config.activeProfile.cpuTuning?.boostLimitMHz else {
                    throw IPCError.invalidParameters("Use setCpuBoostLimit to edit Fmax on the active profile")
                }
                if var tuning = profile.cpuTuning, let stable = stableTuning {
                    tuning.biosCoTakeover = config.biosCoTakeover
                    if tuning.requiresCurveTrial(comparedWith: stable) {
                        throw IPCError.invalidParameters("Use applyCpuTuning to trial a more negative CO on the active profile")
                    }
                }
            }
            var next = config
            next.store(profile)
            try await commitProfileChange(next)

        case .deleteCustomProfile:
            guard let id = params.profileID, config.customProfiles.contains(where: { $0.id == id }) else {
                throw IPCError.invalidParameters("Unknown custom profile")
            }
            var next = config
            next.customProfiles.removeAll { $0.id == id }
            if id == next.activeProfileID {
                try requireCpuIdle()
                next.activeProfileID = ScenarioProfile.smart.id
            }
            try await commitProfileChange(next)

        case .updateProfileCurve:
            let id = params.profileID ?? config.activeProfileID
            guard var profile = config.profiles.first(where: { $0.id == id }), !profile.isFactoryAuto,
                  params.cpuCurve != nil || params.gpuCurve != nil || params.smoothing != nil else {
                throw IPCError.invalidParameters("A managed profile and at least one curve or smoothing update are required")
            }
            profile.cpuCurve = params.cpuCurve ?? profile.cpuCurve
            profile.gpuCurve = params.gpuCurve ?? profile.gpuCurve
            profile.smoothing = params.smoothing ?? profile.smoothing
            guard profile.isValidManagedProfile else { throw IPCError.invalidParameters("Invalid curve or smoothing settings") }
            var next = config
            next.store(profile)
            try await commitProfileChange(next)

        case .setManualFan:
            let limits = try requireFanControl()
            guard let fan1 = params.fan1RPM, let fan2 = params.fan2RPM,
                  (limits.minimum.fan1...limits.maximum.fan1).contains(fan1),
                  (limits.minimum.fan2...limits.maximum.fan2).contains(fan2) else {
                throw IPCError.invalidParameters("Manual RPM must be within both live fan ranges")
            }
            let seconds = try checkedDuration(params.seconds)
            thermal.cancelTurboBlast()
            thermal.setManualFan(.init(fan1, fan2), seconds: seconds, now: monotonicNow())

        case .clearManualFan:
            thermal.clearManualFan()

        case .triggerTurboBlast:
            _ = try requireFanControl()
            let seconds = try checkedDuration(params.seconds) ?? TurboBlastState.defaultDuration
            thermal.triggerTurboBlast(seconds: seconds, now: monotonicNow())

        case .cancelTurboBlast:
            thermal.cancelTurboBlast()

        case .applyCpuTuning:
            guard let tuning = params.cpuTuning else { throw IPCError.invalidParameters("CPU tuning is required") }
            try requireCpuIdle()
            try await applyCpuTuning(tuning)

        case .setCpuBoostLimit, .testCpuBoostLimit:
            if let profileID = params.profileID, profileID != config.activeProfileID {
                throw IPCError.unavailable("The active profile changed before the Fmax request")
            }
            try requireCpuIdle()
            if method == .setCpuBoostLimit, params.enabled == false, params.boostLimitMHz == nil {
                try await changeBoostLimit(nil, test: false)
            } else {
                guard let mhz = params.boostLimitMHz, CpuTuningConfig.boostLimitRange.contains(mhz),
                      params.enabled != false else {
                    throw IPCError.invalidParameters("Fmax must be in 4000...5450 MHz")
                }
                try await changeBoostLimit(mhz, test: method == .testCpuBoostLimit)
            }

        case .confirmTrialMode:
            guard let trial = smu.trial, trial.profileID == config.activeProfileID else {
                pendingTrialBatch = nil
                throw IPCError.unavailable("No active CPU tuning trial")
            }
            let batch = pendingTrialBatch
            let previousBoost = config.activeProfile.cpuTuning?.boostLimitMHz
            let desiredBoost = trial.candidate.boostLimitMHz
            let updateBoost = smu.tuningSupport.fmax.isSupported && desiredBoost != previousBoost
            if updateBoost {
                try await smu.setBoostLimit(desiredBoost)
            }
            do {
                if let batch {
                    try probe.clearRecoveryHold()
                    try persist(batch)
                    pendingTrialBatch = nil
                    if let activeFinal = batch.activeProfile.cpuTuning, activeFinal.clamped != trial.candidate.clamped {
                        try await smu.applyProfile(activeFinal)
                    }
                } else {
                    try storeTuning(trial.candidate, releaseRecoveryHold: !trial.candidate.biosCoTakeover)
                }
            } catch {
                if updateBoost { try? await smu.setBoostLimit(previousBoost) }
                throw error
            }
            smu.confirmTrial()

        case .cancelTrialMode:
            cancelActiveTrial()

        case .setBiosCoTakeover:
            guard let enabled = params.enabled else { throw IPCError.invalidParameters("enabled is required") }
            try requireCpuIdle()
            var next = config
            next.biosCoTakeover = enabled
            try await commitProfileChange(next)

        case .startAutoCoProbe:
            try requireCpuIdle()
            _ = try requireFanControl()
            guard let stableTuning, let mode = params.mode else {
                throw IPCError.invalidParameters("A managed profile and probe mode are required")
            }
            if stableTuning.ccdOffsets != nil, smu.applied?.ccdOffsets != stableTuning.ccdOffsets {
                throw IPCError.unavailable("Per-CCD Auto-CO requires confirmed offsets on the active profile")
            }
            guard latest.ecCpuC != nil, latest.ecGpuC != nil, !latest.fullSpeed, fan.ownsLease,
                  (latest.ecCpuC ?? 0) < 92, (latest.effectiveGpuC ?? 0) < 88 else {
                throw IPCError.unavailable("Auto-CO requires live fan control and cool EC sensors")
            }
            let sweepProfiles: [ScenarioProfile] = mode.sweepsAllProfiles
                ? ["eco", "office", "smart", "beast"].compactMap { id in
                    config.profiles.first { $0.id == id && $0.cpuTuning != nil }
                }
                : [config.activeProfile]
            let includeFmax = smu.tuningSupport.fmax.isSupported
            let forcePerCcd = mode == .deep && smu.tuningSupport.perCcd.isSupported
            try await probe.start(
                mode, tuning: stableTuning,
                profiles: sweepProfiles.isEmpty ? [config.activeProfile] : sweepProfiles,
                includeFmax: includeFmax, includeCombinedVerify: true, forcePerCcd: forcePerCcd
            )

        case .cancelAutoCoProbe:
            probe.cancel()

        case .applyAutoCoRecommendation:
            try requireCpuIdle()
            guard var tuning = stableTuning, !tuning.biosCoTakeover else {
                throw IPCError.unavailable("No applicable Auto-CO recommendation")
            }
            if params.applyAllProfiles == true, !probe.state.profileRecommendations.isEmpty {
                var next = config
                var updatedActive: CpuTuningConfig?
                var anyProfileNeedsTrial = false
                for rec in probe.state.profileRecommendations {
                    guard var profile = next.profiles.first(where: { $0.id == rec.profileID }),
                          let oldTuning = profile.cpuTuning else { continue }
                    var profileTuning = oldTuning
                    if let offsets = rec.recommendedCcdOffsets {
                        profileTuning.ccdOffsets = offsets
                    } else if let co = rec.recommendedCO {
                        profileTuning.useAllCoreCO(co)
                    }
                    if smu.tuningSupport.fmax.isSupported {
                        profileTuning.boostLimitMHz = rec.recommendedBoostLimitMHz
                    }
                    let clamped = profileTuning.clamped
                    let appliedForCheck = rec.profileID == config.activeProfileID ? smu.applied : oldTuning
                    if clamped.requiresCurveTrial(comparedWith: oldTuning, applied: appliedForCheck) {
                        anyProfileNeedsTrial = true
                    }
                    profile.cpuTuning = clamped
                    next.store(profile)
                    if profile.id == next.activeProfileID {
                        updatedActive = clamped
                    }
                }
                let activeToApply = updatedActive ?? tuning
                if anyProfileNeedsTrial {
                    // Trial the deepest CO across the batch so inactive profiles never persist an untested deeper offset.
                    var trialCandidate = activeToApply
                    for rec in probe.state.profileRecommendations {
                        if let offsets = rec.recommendedCcdOffsets {
                            let cur = trialCandidate.ccdOffsets ?? .init(ccd0: trialCandidate.coAll, ccd1: trialCandidate.coAll)
                            trialCandidate.ccdOffsets = .init(ccd0: min(cur.ccd0, offsets.ccd0), ccd1: min(cur.ccd1, offsets.ccd1))
                        } else if let co = rec.recommendedCO, trialCandidate.ccdOffsets == nil {
                            trialCandidate.useAllCoreCO(min(trialCandidate.coAll, co))
                        }
                    }
                    try await applyCpuTuning(trialCandidate, updateBoostLimit: true, forceTrial: true)
                    pendingTrialBatch = next
                } else {
                    try await applyAndCommit(activeToApply, prior: stableTuning) {
                        try probe.clearRecoveryHold()
                        try persist(next)
                    }
                    if smu.tuningSupport.fmax.isSupported {
                        try await smu.setBoostLimit(activeToApply.boostLimitMHz)
                    }
                }
            } else {
                let profileRec = probe.state.profileRecommendations.first { $0.profileID == config.activeProfileID }
                if let offsets = profileRec?.recommendedCcdOffsets ?? probe.state.recommendedCcdOffsets {
                    tuning.ccdOffsets = offsets
                } else if let recommendation = profileRec?.recommendedCO ?? probe.state.recommendedCO {
                    tuning.useAllCoreCO(recommendation)
                } else {
                    throw IPCError.unavailable("No applicable Auto-CO recommendation")
                }
                let updateBoost = smu.tuningSupport.fmax.isSupported && profileRec != nil
                if let profileRec, smu.tuningSupport.fmax.isSupported {
                    tuning.boostLimitMHz = profileRec.recommendedBoostLimitMHz
                }
                try await applyCpuTuning(tuning, updateBoostLimit: updateBoost)
            }

        case .dismissAutoCoResult:
            try probe.dismiss()

        case .resetCpuCoZero:
            try requireCpuIdle()
            guard !config.biosCoTakeover else { throw IPCError.unavailable("BIOS controls Curve Optimizer") }
            if var tuning = stableTuning {
                tuning.useAllCoreCO(0)
                try await applyAndStoreTuning(tuning, releaseRecoveryHold: true)
            } else { try await smu.resetCO() }
        }
    }

    private func selectProfile(_ profile: ScenarioProfile) async throws {
        if profile.isFactoryAuto {
            if probe.isBusy { probe.cancel(reason: "Factory EC control selected.") }
            cancelActiveTrial()
            thermal.clearManualFan()
            thermal.cancelTurboBlast()
            thermal.resetControlState()
            if let raw = try? fan.snapshot(), raw.stateFlags & UInt32(kFanStateAdminRevoked) != 0 {
                thermal.markAdminRevoked()
            }
            latest.lastIOReturn = 0
            do {
                _ = try fan.open()
                latest.lastIOReturn = fan.releaseAuto()
                if latest.lastIOReturn == IOKitFanClient.adminRevokedReturn { thermal.markAdminRevoked() }
                if latest.lastIOReturn == 0 {
                    fanWriteFailures = 0
                    clearReconnectBackoffIfHealthy()
                }
            } catch {
                latest.driverError = error.localizedDescription
                if let code = (error as? DriverError)?.code { latest.lastIOReturn = UInt32(bitPattern: code) }
            }
            resetEC()
            latest.action = .releaseAuto
            latest.requestedRPM = .init(0, 0)
            latest.reason = "factory EC control"
            thermal.observeOnly = true
        } else {
            try requireCpuIdle()
        }
        var next = config
        next.activeProfileID = profile.id
        do { try await commitProfileChange(next) }
        catch {
            if profile.isFactoryAuto {
                // An explicit request to release hardware control must survive a failed config write.
                config.activeProfileID = profile.id
                configNeedsWrite = true
                smu.forgetApplied()
            }
            throw error
        }
        if profile.isFactoryAuto && latest.lastIOReturn != 0 {
            throw IPCError.unavailable("Factory profile selected. Fan driver returned \(String(format: "0x%08x", latest.lastIOReturn))")
        }
    }

    private func commitProfileChange(_ next: DaemonConfig) async throws {
        let oldProfile = config.activeProfile
        let newProfile = next.activeProfile
        let priorTuning = stableTuning
        if oldProfile.cpuTuning != newProfile.cpuTuning, var tuning = newProfile.cpuTuning, !probe.isBusy {
            if probe.state.holdCOAtZero { tuning.useAllCoreCO(0) }
            if smu.inhibited || SmuController.bootGracePending {
                smu.forgetApplied()
                try persist(next)
            } else {
                let limitsOnly = priorTuning.map { tuning.hasSameCurve(as: $0) } ?? false
                try await applyAndCommit(tuning, prior: priorTuning, limitsOnly: limitsOnly, allowCurveFallback: true) {
                    try persist(next)
                }
            }
        } else {
            try persist(next)
        }
        if oldProfile.id != newProfile.id {
            thermal.clearManualFan()
            thermal.cancelTurboBlast()
        }
        thermal.observeOnly = observe || newProfile.isFactoryAuto
        thermal.configure(profile: newProfile, limits: fan.limits ?? .reference)
        if newProfile.isFactoryAuto { smu.forgetApplied() }
    }

    private func persist(_ requested: DaemonConfig) throws {
        var next = requested
        next.cooperative = next.cooperative.clamped
        if next == config && !configNeedsWrite { return }
        let encoder = IPCWire.encoder()
        let configSize = try encoder.encode(next).count
        let profilesSize = try encoder.encode(next.profiles).count
        guard configSize + profilesSize < IPCWire.maxFrameBytes - 16_384 else {
            throw IPCError.invalidParameters("Profile settings exceed the IPC frame capacity")
        }
        try prepareConfigDirectory()
        try AtomicJSONFile.save(next, to: DaemonConfig.defaultPath)
        config = next
        configNeedsWrite = false
    }

    private func requireCpuIdle() throws {
        guard !probe.isBusy else { throw IPCError.unavailable("Cancel the Auto-CO probe first") }
        guard !smu.trialOwnsSmu else {
            throw IPCError.unavailable("Confirm or cancel the active CPU tuning trial first")
        }
    }

    private func requireFanControl() throws -> FanLimits {
        guard mayControlFans, !thermal.adminRevoked, thermal.faultLatched == nil, !latest.fullSpeed,
              latest.driverError == nil, latest.ecCpuC != nil, latest.ecGpuC != nil,
              let thermalSampleAt, monotonicNow() - thermalSampleAt <= thermal.smoothing.staleTimeoutSec,
              let limits = latest.fanLimits else {
            throw IPCError.unavailable("Managed fan control is unavailable")
        }
        return limits
    }

    private func checkedDuration(_ seconds: TimeInterval?) throws -> TimeInterval? {
        if let seconds, !seconds.isFinite || seconds <= 0 || seconds > Double(Int32.max) {
            throw IPCError.invalidParameters("Duration must be positive and representable in seconds")
        }
        return seconds
    }

    private func applyCpuTuning(_ requested: CpuTuningConfig, updateBoostLimit: Bool = false,
                                forceTrial: Bool = false) async throws {
        guard let previous = stableTuning else { throw IPCError.unavailable("Select a managed profile to tune the CPU") }
        var tuning = requested.clamped
        if !updateBoostLimit {
            tuning.boostLimitMHz = previous.boostLimitMHz
        }
        tuning.biosCoTakeover = config.biosCoTakeover
        if tuning.biosCoTakeover {
            tuning.useAllCoreCO(previous.coAll)
            tuning.ccdOffsets = previous.ccdOffsets
        }
        if forceTrial || tuning.requiresCurveTrial(comparedWith: previous, applied: smu.applied) {
            if tuning.ccdOffsets != nil {
                _ = try requireFanControl()
                guard fan.ownsLease, (latest.ecCpuC ?? 92) < 92, (latest.effectiveGpuC ?? 88) < 88 else {
                    throw IPCError.unavailable("Per-CCD trials require live fan control and cool EC sensors")
                }
            }
            var rollback = previous
            if let fallback = smu.tuningSupport.allCoreFallbackCO { rollback.useAllCoreCO(fallback) }
            pendingTrialBatch = nil
            try await smu.beginTrial(profileID: config.activeProfileID, candidate: tuning, previous: rollback)
        } else {
            let limitsOnly = tuning.hasSameCurve(as: previous)
            let boostChanged = updateBoostLimit && tuning.boostLimitMHz != previous.boostLimitMHz
            if boostChanged {
                try await smu.setBoostLimit(tuning.boostLimitMHz)
            }
            do {
                try await applyAndStoreTuning(tuning, releaseRecoveryHold: !tuning.biosCoTakeover, limitsOnly: limitsOnly)
            } catch {
                if boostChanged { try? await smu.setBoostLimit(previous.boostLimitMHz) }
                throw error
            }
        }
    }

    private func changeBoostLimit(_ requested: Int?, test: Bool) async throws {
        guard var tuning = config.activeProfile.cpuTuning else {
            throw IPCError.unavailable("Select a managed profile to tune Fmax")
        }
        let previous = tuning.boostLimitMHz
        if test, requested == previous { throw IPCError.invalidParameters("Choose a different limit to test an Fmax change") }
        let epoch = powerEpoch
        do {
            try await smu.setBoostLimit(requested)
            guard epoch == powerEpoch else { throw IPCError.unavailable("Fmax change was interrupted") }
            if test {
                try await smu.setBoostLimit(previous)
            } else {
                var next = config
                var profile = next.activeProfile
                tuning.boostLimitMHz = requested
                profile.cpuTuning = tuning
                next.store(profile)
                try persist(next)
            }
        } catch {
            if epoch == powerEpoch { try? await smu.setBoostLimit(previous) }
            throw error
        }
    }

    private func applyAndStoreTuning(_ tuning: CpuTuningConfig, releaseRecoveryHold: Bool, limitsOnly: Bool = false) async throws {
        try await applyAndCommit(tuning, prior: stableTuning, limitsOnly: limitsOnly) {
            try storeTuning(tuning, releaseRecoveryHold: releaseRecoveryHold)
        }
    }

    private func applyAndCommit(_ tuning: CpuTuningConfig, prior: CpuTuningConfig?, limitsOnly: Bool = false,
                                allowCurveFallback: Bool = false,
                                commit: () throws -> Void) async throws {
        let epoch = powerEpoch
        pendingProfileRollback = prior.map { ($0, limitsOnly) }
        defer { pendingProfileRollback = nil }
        do {
            try await smu.applyProfile(tuning, limitsOnly: limitsOnly, allowCurveFallback: allowCurveFallback)
            guard epoch == powerEpoch else { throw IPCError.unavailable("CPU tuning was interrupted") }
            try commit()
        } catch {
            if epoch == powerEpoch, let prior = pendingProfileRollback {
                pendingProfileRollback = nil
                await smu.rollback(prior.tuning, limitsOnly: prior.limitsOnly)
            }
            throw error
        }
    }

    private func storeTuning(_ tuning: CpuTuningConfig, releaseRecoveryHold: Bool) throws {
        var next = config
        var profile = next.activeProfile
        profile.cpuTuning = tuning.clamped
        next.store(profile)
        let previousConfig = config
        try persist(next)
        if releaseRecoveryHold {
            do { try probe.clearRecoveryHold() }
            catch {
                try persist(previousConfig)
                throw error
            }
        }
    }

    private func installSignals() {
        for number in [SIGINT, SIGTERM] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { [weak self] in
                self?.shutdown()
            }
            source.resume()
            signals.append(source)
        }
    }

    private func registerPowerNotifications() {
        powerConnection = IORegisterForSystemPower(
            Unmanaged.passUnretained(self).toOpaque(), &powerPort,
            { context, _, message, argument in
                guard let context else { return }
                let token = Int(bitPattern: argument)
                MainActor.assumeIsolated {
                    Unmanaged<ControlDaemon>.fromOpaque(context).takeUnretainedValue()
                        .powerChanged(message, token: token)
                }
            }, &powerNotifier
        )
        if let powerPort, powerConnection != 0 { IONotificationPortSetDispatchQueue(powerPort, .main) }
    }

    private func powerChanged(_ message: UInt32, token: Int) {
        // IOMessage.h uses C macros that are not imported by Swift.
        switch message {
        case 0xe0000270: // kIOMessageCanSystemSleep
            IOAllowPowerChange(powerConnection, token)
        case 0xe0000280: // kIOMessageSystemWillSleep
            sleeping = true
            lastTick = nil
            gpu.setPaused(true)
            fan.relinquishLease()
            resetTelemetry()
            readGpu(.init(), into: &latest)
            latest.cooperative.combinedPowerW = nil
            latest.cooperative.combinedPowerHeadroomW = nil
            latest.cooperative.gpuPowerFeedforwardRPM = 0
            latest.cooperative.gpuControlSource = nil
            interruptTuning(reason: "System sleep interrupted the probe.")
            smu.afterQueuedWrites { [weak self] in
                if let self, !stopped { IOAllowPowerChange(powerConnection, token) }
            }
        case 0xe0000300: // kIOMessageSystemHasPoweredOn
            fan.close()
            resetTelemetry()
            smu.forgetApplied()
            gpu.setPaused(false)
            sleeping = false
        default:
            break
        }
    }

    private func shutdown() {
        guard !stopped else { return }
        stopped = true
        timer?.cancel()
        socket.stop()
        gpu.stop()
        fan.relinquishLease()
        fan.close()
        interruptTuning(reason: "The daemon stopped during the probe.", restoreProfileBoost: false)
        if !observe { smu.restoreBoostOnShutdown() }
        rapl.reset()
        if powerNotifier != 0 { IODeregisterForSystemPower(&powerNotifier) }
        if powerConnection != 0 { IOServiceClose(powerConnection) }
        if let powerPort { IONotificationPortDestroy(powerPort) }
        smu.afterQueuedWrites { exit(EXIT_SUCCESS) }
    }

    private func cancelActiveTrial() {
        pendingTrialBatch = nil
        smu.cancelTrial()
    }

    private func interruptTuning(reason: String, restoreProfileBoost: Bool = true) {
        powerEpoch += 1
        guard !observe else { return }
        probe.cancel(reason: reason, immediateRestore: true, restoreBoost: restoreProfileBoost)
        cancelActiveTrial()
        if let prior = pendingProfileRollback {
            pendingProfileRollback = nil
            smu.applyProfile(prior.tuning, limitsOnly: prior.limitsOnly) { _ in }
        }
    }

    private func writeLegacyStatus(_ status: TelemetrySnapshot) {
        do {
            try AtomicJSONFile.write(legacyJSON(status), to: DaemonConfig.legacyStatusPath, mode: 0o644)
            statusWriteError = nil
        } catch {
            if statusWriteError != error.localizedDescription {
                statusWriteError = error.localizedDescription
                report("Unable to update legacy status: \(error.localizedDescription)")
            }
        }
    }

    private func legacyJSON(_ status: TelemetrySnapshot) throws -> Data {
        func json<T>(_ value: T?) -> Any {
            if let value { return value }
            return NSNull()
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        let firmware = Dictionary(uniqueKeysWithValues: Self.firmwareValues.map { name, _ in
            (name, json(status.firmwareLimits[name]))
        })
        let object: [String: Any] = [
            "timestamp": formatter.string(from: status.timestamp),
            "mode": status.observeOnly || status.profileID == "auto" ? "observe" : "active",
            "profile": status.profileID,
            "action": status.action.rawValue,
            "reason": status.reason,
            "last_kr": String(format: "0x%08x", status.lastIOReturn),
            "limits": ["min_rpm": status.fanLimits?.minimum.values ?? [],
                       "max_rpm": status.fanLimits?.maximum.values ?? []],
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
            "driver": ["state_flags": status.driverFlags, "lease_remaining_ms": status.leaseRemainingMs,
                       "restore_count": status.restoreCount, "restore_error_mask": status.restoreErrorMask],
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
        return try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    }

    private static let firmwareValues: [(String, Int)] = [
        ("cpu_spl_w", Int(kValCpuSplW)), ("cpu_sppt_w", Int(kValCpuSpptW)), ("cpu_fppt_w", Int(kValCpuFpptW)),
        ("cpu_cross_spl_w", Int(kValCpuCrossSplW)), ("cpu_tlim_c", Int(kValCpuTempLimitC)),
        ("gpu_ctgp_w", Int(kValGpuCtgpW)), ("gpu_dboost_w", Int(kValGpuDynBoostW)),
    ]
}

private func report(_ message: String) {
    FileHandle.standardError.write(Data("thinkbook-controld: \(message)\n".utf8))
}

let options = Set(CommandLine.arguments.dropFirst())
let usage = "Usage: thinkbook-controld [--observe] [--once | --status-only]"
if options.contains("--help") || options.contains("-h") {
    print(usage)
    exit(EXIT_SUCCESS)
}
guard options.isSubset(of: ["--observe", "--once", "--status-only"]),
      !(options.contains("--once") && options.contains("--status-only")) else {
    report(usage)
    exit(2)
}

do {
    let statusOnly = options.contains("--status-only")
    let once = options.contains("--once")
    if !statusOnly && geteuid() != 0 {
        throw IPCError.unavailable("The daemon must run as root")
    }
    try MainActor.assumeIsolated {
        let daemon = try ControlDaemon(observe: options.contains("--observe") || statusOnly)
        if statusOnly || once {
            try daemon.runOnce(writeStatus: once)
        } else {
            try daemon.run()
        }
    }
} catch {
    report(error.localizedDescription)
    exit(EXIT_FAILURE)
}
