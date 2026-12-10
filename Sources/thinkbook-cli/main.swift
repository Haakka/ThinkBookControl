import Darwin
import Foundation
import ThinkBookShared

private let usage = """
Usage: thinkbook-cli [status [--live] | json | eco | quiet | office | smart | balanced | active |
                      beast | perf | performance | auto | blast [sec] |
                      manual <f1> <f2> [sec] | co-probe [quick | deep | status | apply | apply-all | cancel] | cpu-tuning-readback |
                      co-all <offset> | co-ccd <ccd0> <ccd1> | co-trial [status | confirm | cancel] |
                      fmax [status | apply-preset | off | <MHz> | test <MHz>] |
                      coop [status | on | off | balanced | gpu | cpu | skin] | clear-fault]
"""

private func socketError() -> POSIXError {
    POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
}

private func call(_ method: IPCMethod, params: IPCParameters? = nil) throws -> IPCAcknowledgement {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw socketError() }
    defer { close(fd) }

    var noSigpipe: Int32 = 1
    var timeout = timeval(tv_sec: 10, tv_usec: 0)
    guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigpipe, socklen_t(MemoryLayout<Int32>.size)) == 0,
          setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0,
          setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0 else {
        throw socketError()
    }
    guard try IPCWire.withSocketAddress({ connect(fd, $0, $1) }) == 0 else { throw socketError() }
    try IPCWire.verifyDaemonPeer(fd)

    let id = IPCID.number(1)
    let request = try IPCWire.line(IPCRequest(id: id, method: method, params: params))
    try request.withUnsafeBytes { bytes in
        guard let base = bytes.baseAddress else { return }
        var offset = 0
        while offset < bytes.count {
            let sent = send(fd, base.advanced(by: offset), bytes.count - offset, 0)
            if sent < 0 && errno == EINTR { continue }
            guard sent > 0 else { throw socketError() }
            offset += sent
        }
    }

    var frame = Data()
    var buffer = [UInt8](repeating: 0, count: 8192)
    while frame.count < IPCWire.maxFrameBytes {
        let count = buffer.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
        if count < 0 && errno == EINTR { continue }
        if count < 0 { throw socketError() }
        guard count > 0 else { throw POSIXError(.ECONNRESET) }
        frame.append(contentsOf: buffer.prefix(count))
        if let end = frame.firstIndex(of: 0x0a), end < IPCWire.maxFrameBytes {
            let response = try IPCWire.decoder().decode(IPCResponse.self, from: Data(frame[..<end]))
            guard response.jsonrpc == "2.0", response.id == id || response.id == nil,
                  (response.result == nil) != (response.error == nil) else {
                throw IPCError.unavailable("Invalid response from thinkbook-controld")
            }
            if let error = response.error { throw error }
            guard response.id == id, let result = response.result else {
                throw IPCError.unavailable("Missing result from thinkbook-controld")
            }
            return result
        }
    }
    throw IPCError.unavailable("Response exceeded the IPC frame limit")
}

private func showStatus(_ status: TelemetrySnapshot) {
    func value<T>(_ value: T?) -> String { value.map { String(describing: $0) } ?? "—" }
    print("ThinkBook 16p Thermal & Scheduling Dashboard")
    print("Profile: \(status.profileID)\(status.observeOnly ? " (observe)" : "")")
    print("Fans:    \(value(status.fan1RPM)) / \(value(status.fan2RPM)) RPM")
    print("Temps:   CPU \(value(status.ecCpuC)) °C · GPU \(value(status.effectiveGpuC)) °C \(value(status.gpuPState))")
    if let watts = status.cpuPackagePowerW { print(String(format: "CPU:     %.1f W", watts)) }
    showGPUStatus(power: status.gpuPowerW, limit: status.gpuPowerLimitW, utilization: status.gpuUtilPct,
                  graphics: status.gpuGraphicsClockMHz, target: status.gpuGraphicsTargetClockMHz,
                  memory: status.gpuMemoryClockMHz, video: status.gpuVideoClockMHz,
                  used: status.gpuVramUsedBytes, total: status.gpuVramTotalBytes)
    if let limits = status.cpuPowerLimits ?? status.cpuTuning.map(CpuPowerLimits.init) {
        let co = status.cpuTuning.map(curveSummary) ?? "CO unconfirmed"
        print("Tuning:  \(limits.stapmW)/\(limits.slowW)/\(limits.fastW) W · \(limits.tctlC) °C · \(co)")
    }
    print("Daemon:  \(status.action.rawValue) · \(status.reason)")
    showCooperative(status.cooperative, powerSource: status.powerSource)
    showHealth(status.health)
    if status.thermalFuseActive { print("Manual thermal fuse active") }
    if let fault = status.faultLatched { print("Fan fault: \(fault)") }
    if let error = status.cpuTuningError { print("CPU tuning: \(error)") }
    if let support = status.cpuTuningSupport {
        print("SMU support: per-CCD \(support.perCcd.rawValue) · Fmax \(support.fmax.rawValue)")
        if let fallback = support.allCoreFallbackCO { print("CO fallback: all-core \(fallback)") }
    }
    if let boost = status.cpuBoost { showBoost(boost) }
    if let trial = status.trialMode {
        let remaining = Int(max(0, trial.expiresAt.timeIntervalSinceNow).rounded(.up))
        print("Trial:   \(curveSummary(trial.candidate)) · \(remaining)s remaining")
    }
    if status.autoCoProbe.status != .idle { showProbe(status.autoCoProbe) }
}

private func showBoost(_ boost: CpuBoostStatus) {
    if let mhz = boost.capMHz { print("Fmax:    \(mhz) MHz") }
    if let error = boost.error { print("Fmax:    \(error)") }
}

private func curveSummary(_ tuning: CpuTuningConfig) -> String {
    if tuning.biosCoTakeover { return "BIOS CO" }
    if let offsets = tuning.ccdOffsets { return "CCD0 CO \(offsets.ccd0) · CCD1 CO \(offsets.ccd1)" }
    return "CO \(tuning.coAll)"
}

private func showGPUStatus(power: Double?, limit: Double?, utilization: Int?,
                           graphics: Int?, target: Int?, memory: Int?, video: Int?,
                           used: UInt64?, total: UInt64?) {
    var metrics: [String] = []
    if let power { metrics.append(String(format: "%.1f W", power)) }
    if let limit { metrics.append(String(format: "%.1f W TGP", limit)) }
    if let utilization { metrics.append("\(utilization)% busy") }
    if !metrics.isEmpty { print("GPU:     " + metrics.joined(separator: " · ")) }

    var clocks: [String] = []
    if let graphics { clocks.append("graphics \(graphics) MHz") }
    if let target { clocks.append("target \(target) MHz") }
    if let memory { clocks.append("memory \(memory) MHz") }
    if let video { clocks.append("video \(video) MHz") }
    if !clocks.isEmpty { print("Clocks:  " + clocks.joined(separator: " · ")) }

    if used != nil || total != nil {
        func gib(_ bytes: UInt64?) -> String {
            bytes.map { String(format: "%.2f", Double($0) / 1_073_741_824) } ?? "—"
        }
        print("VRAM:    \(gib(used)) / \(gib(total)) GiB used")
    }
}

private func showCombinedPower(_ watts: Double?, budget: Double?) {
    guard let watts else { return }
    let limit = budget.map { String(format: " / %.1f W budget", $0) } ?? ""
    print(String(format: "CPU+GPU: %.1f W", watts) + limit)
}

private func showCooperative(_ status: CooperativeStatus, powerSource: PowerSourceKind) {
    showCombinedPower(status.combinedPowerW, budget: status.combinedPowerBudgetW)
    print("Coop:    \(status.regime.displayName) · \(status.policy.displayName) · \(powerSource.rawValue)")
    print("         \(status.reason)")
    if let stapm = status.targetCpuStapmW, let slow = status.targetCpuSlowW, let fast = status.targetCpuFastW {
        print("         \(stapm)/\(slow)/\(fast) W · Fan +\(status.fan1FeedforwardRPM)/+\(status.fan2FeedforwardRPM) RPM")
    }
}

private func showHealth(_ health: DaemonHealth) {
    print("Health:  \(health.grade.rawValue)")
    for warning in health.activeWarnings { print("         \(warning)") }
}

private func showLegacyStatus() throws {
    guard let data = try IPCWire.readDaemonFile(at: DaemonConfig.legacyStatusPath) else {
        throw CocoaError(.fileReadNoSuchFile)
    }
    guard let status = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw IPCError.unavailable("Invalid legacy status file")
    }
    func label(_ value: Any?) -> String {
        guard let value, !(value is NSNull) else { return "—" }
        return String(describing: value)
    }
    let measured = status["measured"] as? [String: Any] ?? [:]
    print("ThinkBook 16p Thermal & Scheduling Dashboard")
    print("Cached status: \(label(status["timestamp"]))")
    print("Profile: \(label(status["profile"] ?? status["mode"]))")
    print("Fans:    \(label(measured["fan1_rpm"])) / \(label(measured["fan2_rpm"])) RPM")
    print("Temps:   CPU \(label(measured["ec_cpu_c"])) °C · GPU \(label(measured["ec_gpu_c"])) °C \(label(measured["nvrm_pstate"]))")
    showGPUStatus(power: measured["gpu_power_w"] as? Double, limit: measured["gpu_power_limit_w"] as? Double,
                  utilization: measured["gpu_util_pct"] as? Int, graphics: measured["gpu_graphics_clock_mhz"] as? Int,
                  target: measured["gpu_graphics_target_clock_mhz"] as? Int,
                  memory: measured["gpu_memory_clock_mhz"] as? Int, video: measured["gpu_video_clock_mhz"] as? Int,
                  used: measured["gpu_vram_used_bytes"] as? UInt64, total: measured["gpu_vram_total_bytes"] as? UInt64)
    print("Daemon:  \(label(status["action"])) · \(label(status["reason"]))")
    let source = (status["power_source"] as? String).flatMap(PowerSourceKind.init(rawValue:)) ?? .unknown
    if let cooperative = status["cooperative"] as? [String: Any] {
        showCooperative(try IPCWire.decoder().decode(CooperativeStatus.self,
            from: JSONSerialization.data(withJSONObject: cooperative)), powerSource: source)
    } else {
        showCombinedPower(status["combined_power_w"] as? Double, budget: status["combined_power_budget_w"] as? Double)
    }
    if let health = status["health"] as? [String: Any] {
        showHealth(try IPCWire.decoder().decode(DaemonHealth.self,
            from: JSONSerialization.data(withJSONObject: health)))
    }
    if let fault = status["fault_latched"] as? String { print("Fan fault: \(fault)") }
}

private func showProbe(_ state: AutoCoProbeState) {
    var summary = "Auto-Tune: \(state.status.rawValue)"
    if let mode = state.mode { summary += " (\(mode.rawValue))" }
    if let phase = state.phase { summary += " · \(phase.rawValue)" }
    if state.phase == .fmaxSweep {
        if let profileID = state.activeProfileID { summary += " · \(profileID)" }
        if let mhz = state.activeFmaxMHz { summary += " \(mhz) MHz" }
    } else {
        if let ccd = state.ccd { summary += " · \(ccd.rawValue.uppercased())" }
        if let candidate = state.candidateCO { summary += " · CO \(candidate)" }
    }
    if let failed = state.failedCO {
        summary += state.status == .recoveredAfterReboot ? " · reboot during CO \(failed)" : " · throughput drop at CO \(failed)"
    }
    if let recommended = state.recommendedCO { summary += " · recommended CO \(recommended)" }
    if let recommended = state.recommendedCcdOffsets {
        summary += " · recommended CCD0 CO \(recommended.ccd0) · CCD1 CO \(recommended.ccd1)"
    }
    if let boost = state.recommendedBoostLimitMHz {
        summary += " · Fmax \(boost) MHz"
    }
    print(summary)
    for rec in state.profileRecommendations {
        let coLabel: String = {
            if let offsets = rec.recommendedCcdOffsets { return "CCD0 \(offsets.ccd0) / CCD1 \(offsets.ccd1)" }
            if let co = rec.recommendedCO { return "CO \(co)" }
            return "—"
        }()
        let fmaxLabel = rec.recommendedBoostLimitMHz.map { "\($0) MHz" } ?? "firmware (5450 MHz)"
        let flag = rec.clockStretchingDetected ? " [CS-safe]" : ""
        print("  [\(rec.profileID)] \(coLabel) · Fmax \(fmaxLabel)\(flag) — \(rec.rationale)")
    }
    if let reason = state.reason { print(reason) }
}

private func duration(_ value: String?) throws -> Double? {
    guard let value else { return nil }
    guard let seconds = Double(value), seconds.isFinite, seconds > 0 else {
        throw IPCError.invalidParameters("Duration must be a positive number of seconds")
    }
    return seconds
}

private func run(_ arguments: [String]) throws {
    let command = arguments.first ?? "status"
    let rest = Array(arguments.dropFirst())
    let profiles = ["eco": "eco", "quiet": "eco", "office": "office", "smart": "smart",
                    "balanced": "smart", "active": "smart", "beast": "beast", "perf": "beast",
                    "performance": "beast"]
    if let id = profiles[command], rest.isEmpty {
        showStatus(try call(.setProfile, params: .init(profileID: id)).status)
        return
    }

    switch command {
    case "-h", "--help":
        print(usage)
    case "status" where rest == ["--live"]:
        showStatus(try call(.getStatus).status)
    case "status" where rest.isEmpty:
        do { showStatus(try call(.getStatus).status) }
        catch let connectionError as POSIXError {
            do { try showLegacyStatus() }
            catch {
                throw IPCError.unavailable("Socket unavailable (\(connectionError.localizedDescription)). Legacy status unavailable (\(error.localizedDescription)).")
            }
        }
    case "json" where rest.isEmpty:
        let status = try call(.getStatus).status
        let encoder = IPCWire.encoder()
        encoder.outputFormatting.insert(.prettyPrinted)
        FileHandle.standardOutput.write(try encoder.encode(status))
        FileHandle.standardOutput.write(Data([0x0a]))
    case "cpu-tuning-readback" where rest.isEmpty:
        guard let readback = try call(.getCpuTuningReadback).cpuTuningReadback else {
            throw IPCError.unavailable("The daemon did not return CPU tuning readback")
        }
        let encoder = IPCWire.encoder()
        encoder.outputFormatting.insert(.prettyPrinted)
        FileHandle.standardOutput.write(try encoder.encode(readback))
        FileHandle.standardOutput.write(Data([0x0a]))
    case "co-all", "co-ccd":
        let offsets = rest.compactMap(Int.init)
        let count = command == "co-all" ? 1 : 2
        guard rest.count == count, offsets.count == count, offsets.allSatisfy(CpuTuningConfig.coRange.contains) else {
            throw IPCError.invalidParameters("Provide \(count) CO offset(s) in -25...0")
        }
        guard var tuning = try call(.getStatus).config?.activeProfile.cpuTuning, !tuning.biosCoTakeover else {
            throw IPCError.unavailable("Select a managed profile with software Curve Optimizer")
        }
        if command == "co-all" {
            tuning.useAllCoreCO(offsets[0])
        } else {
            tuning.ccdOffsets = .init(ccd0: offsets[0], ccd1: offsets[1])
        }
        showStatus(try call(.applyCpuTuning, params: .init(cpuTuning: tuning)).status)
    case "co-trial" where rest.count <= 1:
        let method: IPCMethod
        switch rest.first ?? "status" {
        case "status": method = .getStatus
        case "confirm": method = .confirmTrialMode
        case "cancel": method = .cancelTrialMode
        default: throw IPCError.invalidParameters(usage)
        }
        showStatus(try call(method).status)
    case "fmax" where rest.count <= 2:
        if rest.isEmpty || rest == ["status"] {
            let current = try call(.getStatus)
            if let profile = current.config?.activeProfile {
                let configured = profile.cpuTuning?.boostLimitMHz.map { "\($0) MHz" } ?? "firmware control"
                print("Fmax setting (\(profile.id)): \(configured)")
                if let recommendation = profile.boostRecommendation {
                    let suggested = recommendation.limitMHz.map { "\($0) MHz" } ?? "firmware control"
                    print("Preset recommendation: \(suggested)")
                }
            }
            if let boost = current.status.cpuBoost, boost.capMHz != nil || boost.error != nil { showBoost(boost) }
        } else if rest == ["apply-preset"] {
            guard let profile = try call(.getStatus).config?.activeProfile,
                  let recommendation = profile.boostRecommendation else {
                throw IPCError.unavailable("The active profile has no Fmax recommendation")
            }
            let mhz = recommendation.limitMHz
            let result = try call(.setCpuBoostLimit,
                                  params: .init(profileID: profile.id, enabled: mhz != nil, boostLimitMHz: mhz))
            print("Fmax setting (\(profile.id)): \(mhz.map { "\($0) MHz" } ?? "firmware control")")
            if let boost = result.status.cpuBoost { showBoost(boost) }
        } else if rest == ["off"] {
            let result = try call(.setCpuBoostLimit, params: .init(enabled: false))
            if let boost = result.status.cpuBoost { showBoost(boost) }
        } else {
            let test = rest.count == 2 && rest.first == "test"
            guard rest.count == 1 || test, let mhz = rest.last.flatMap(Int.init),
                  CpuTuningConfig.boostLimitRange.contains(mhz) else {
                throw IPCError.invalidParameters("Fmax must be in 4000...5450 MHz")
            }
            let result = try call(test ? .testCpuBoostLimit : .setCpuBoostLimit,
                                  params: .init(enabled: true, boostLimitMHz: mhz))
            if test { print("Verified \(mhz) MHz and restored the prior Fmax setting.") }
            if let boost = result.status.cpuBoost { showBoost(boost) }
        }
    case "auto" where rest.isEmpty:
        showStatus(try call(.releaseAutoEC).status)
    case "blast" where rest.count <= 1:
        showStatus(try call(.triggerTurboBlast, params: .init(seconds: duration(rest.first))).status)
    case "manual" where (2...3).contains(rest.count):
        guard let first = Int(rest[0]), let second = Int(rest[1]), first > 0, second > 0 else {
            throw IPCError.invalidParameters("Both fan RPM values must be positive integers")
        }
        let seconds = try duration(rest.count == 3 ? rest[2] : nil)
        showStatus(try call(.setManualFan, params: .init(fan1RPM: first, fan2RPM: second, seconds: seconds)).status)
    case "coop" where rest.count <= 1:
        let command = rest.first ?? "status"
        if command == "status" {
            let status = try call(.getStatus).status
            showCooperative(status.cooperative, powerSource: status.powerSource)
            return
        }
        let policies: [String: CooperativePolicy] = ["balanced": .balanced, "gpu": .gpuPriority,
                                                     "cpu": .cpuPriority, "skin": .quietSkin]
        guard command == "on" || command == "off" || policies[command] != nil else {
            throw IPCError.invalidParameters(usage)
        }
        guard var settings = try call(.getStatus).config?.cooperative else {
            throw IPCError.unavailable("The daemon did not return cooperative settings")
        }
        if let policy = policies[command] { settings.policy = policy }
        else { settings.enabled = command == "on" }
        let status = try call(.setCooperativeConfig, params: .init(cooperative: settings)).status
        showCooperative(status.cooperative, powerSource: status.powerSource)
    case "clear-fault" where rest.isEmpty:
        do { showStatus(try call(.clearFaultLatch).status) }
        catch let error as IPCError {
            if let status = error.data { showStatus(status) }
            throw error
        }
    case "co-probe" where rest.count <= 1:
        let result: IPCAcknowledgement
        switch rest.first ?? "quick" {
        case "quick": result = try call(.startAutoCoProbe, params: .init(mode: .quick))
        case "deep": result = try call(.startAutoCoProbe, params: .init(mode: .deep))
        case "status": result = try call(.getStatus)
        case "apply": result = try call(.applyAutoCoRecommendation, params: .init(applyAllProfiles: false))
        case "apply-all": result = try call(.applyAutoCoRecommendation, params: .init(applyAllProfiles: true))
        case "cancel": result = try call(.cancelAutoCoProbe)
        default: throw IPCError.invalidParameters(usage)
        }
        showProbe(result.status.autoCoProbe)
    default:
        throw IPCError.invalidParameters(usage)
    }
}

do {
    try run(Array(CommandLine.arguments.dropFirst()))
} catch {
    FileHandle.standardError.write(Data("thinkbook-cli: \(error.localizedDescription)\n".utf8))
    exit((error as? IPCError)?.code == -32602 ? 2 : EXIT_FAILURE)
}
