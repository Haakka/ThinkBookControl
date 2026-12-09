import Foundation
import ThinkBookShared

enum LegacyStatusParser {
    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return formatter
    }()

    static func parse(from path: String = DaemonConfig.legacyStatusPath) throws -> TelemetrySnapshot {
        guard let data = try IPCWire.readDaemonFile(at: path) else { throw CocoaError(.fileReadNoSuchFile) }
        return try parse(data: data)
    }

    static func parse(data: Data) throws -> TelemetrySnapshot {
        guard let raw = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw IPCError.unavailable("Invalid legacy JSON payload")
        }

        let mode = raw["mode"] as? String
        let explicitProfile = raw["profile"] as? String
        let observeOnly = (mode == "observe") || (explicitProfile == ScenarioProfile.auto.id)
        let profileID = explicitProfile ?? (observeOnly ? ScenarioProfile.auto.id : ScenarioProfile.smart.id)

        let timestamp: Date
        if let ts = raw["timestamp"] as? String, let parsed = timestampFormatter.date(from: ts) {
            timestamp = parsed
        } else if let ms = raw["timestamp"] as? Double {
            timestamp = Date(timeIntervalSince1970: ms / 1000.0)
        } else {
            timestamp = Date()
        }

        var snapshot = TelemetrySnapshot(timestamp: timestamp, profileID: profileID, observeOnly: observeOnly)
        if let actionRaw = raw["action"] as? String, let action = FanControlAction(rawValue: actionRaw) {
            snapshot.action = action
        }
        if let reason = raw["reason"] as? String {
            snapshot.reason = reason
        }
        if let lastKr = raw["last_kr"] as? String {
            snapshot.lastIOReturn = parseHexUInt32(lastKr) ?? 0
        }

        if let limits = raw["limits"] as? [String: Any] {
            let minArr = intArray(limits["min_rpm"])
            let maxArr = intArray(limits["max_rpm"])
            if minArr.count >= 2 && maxArr.count >= 2 {
                snapshot.fanLimits = FanLimits(
                    minimum: FanRPM(minArr[0], minArr[1]),
                    maximum: FanRPM(maxArr[0], maxArr[1])
                )
            }
        }

        if let measured = raw["measured"] as? [String: Any] {
            snapshot.fan1RPM = intValue(measured["fan1_rpm"])
            snapshot.fan2RPM = intValue(measured["fan2_rpm"])
            snapshot.fullSpeed = boolValue(measured["full_speed"]) ?? false
            snapshot.ecCpuC = doubleValue(measured["ec_cpu_c"])
            snapshot.ecGpuC = doubleValue(measured["ec_gpu_c"])
            snapshot.ecCpuSkinC = doubleValue(measured["ec_cpus_c"])
            snapshot.nvrmGpuC = doubleValue(measured["nvrm_gpu_c"])
            snapshot.gpuPState = measured["nvrm_pstate"] as? String
            snapshot.gpuSampleAgeSec = doubleValue(measured["nvrm_age_s"])
            snapshot.gpuPowerW = doubleValue(measured["gpu_power_w"])
            snapshot.gpuPowerAvgW = doubleValue(measured["gpu_power_avg_w"])
            snapshot.gpuPowerLimitW = doubleValue(measured["gpu_power_limit_w"])
            snapshot.gpuMemoryC = doubleValue(measured["gpu_memory_c"])
            snapshot.gpuUtilPct = intValue(measured["gpu_util_pct"])
            snapshot.gpuMemoryUtilPct = intValue(measured["gpu_memory_util_pct"])
            snapshot.gpuEncodeUtilPct = intValue(measured["gpu_encode_util_pct"])
            snapshot.gpuDecodeUtilPct = intValue(measured["gpu_decode_util_pct"])
            snapshot.gpuGraphicsClockMHz = intValue(measured["gpu_graphics_clock_mhz"])
            snapshot.gpuGraphicsTargetClockMHz = intValue(measured["gpu_graphics_target_clock_mhz"])
            snapshot.gpuMemoryClockMHz = intValue(measured["gpu_memory_clock_mhz"])
            snapshot.gpuVideoClockMHz = intValue(measured["gpu_video_clock_mhz"])
            snapshot.gpuThrottleReasons = uint32Value(measured["gpu_throttle_reasons"])
            snapshot.gpuVramTotalBytes = uint64Value(measured["gpu_vram_total_bytes"])
            snapshot.gpuVramUsedBytes = uint64Value(measured["gpu_vram_used_bytes"])
            snapshot.gpuTgpActive = boolValue(measured["gpu_tgp_active"])
            snapshot.gpuTelemetrySource = measured["gpu_telemetry_source"] as? String

            if let ecGpu = snapshot.ecGpuC, let nvrmGpu = snapshot.nvrmGpuC {
                snapshot.effectiveGpuC = max(ecGpu, nvrmGpu)
            } else {
                snapshot.effectiveGpuC = snapshot.ecGpuC ?? snapshot.nvrmGpuC
            }
        }

        if let firmware = raw["firmware_limits"] as? [String: Any] {
            var limitsMap: [String: Int] = [:]
            for (key, value) in firmware {
                if let intVal = intValue(value) {
                    limitsMap[key] = intVal
                }
            }
            snapshot.firmwareLimits = limitsMap
        }

        let requested = intArray(raw["requested_rpm"])
        if requested.count >= 2 {
            snapshot.requestedRPM = FanRPM(requested[0], requested[1])
        }

        if let driver = raw["driver"] as? [String: Any] {
            snapshot.driverFlags = uint32Value(driver["state_flags"]) ?? 0
            snapshot.leaseRemainingMs = uint32Value(driver["lease_remaining_ms"]) ?? 0
            snapshot.restoreCount = uint64Value(driver["restore_count"]) ?? 0
            snapshot.restoreErrorMask = uint32Value(driver["restore_error_mask"]) ?? 0
        }

        snapshot.faultLatched = raw["fault_latched"] as? String
        snapshot.adminRevoked = boolValue(raw["admin_revoked"]) ?? false
        snapshot.thermalFuseActive = boolValue(raw["thermal_fuse_active"]) ?? false
        snapshot.cpuPackagePowerW = doubleValue(raw["cpu_package_power_w"])
        snapshot.cpuPackagePowerRawW = doubleValue(raw["cpu_package_power_raw_w"])
        if let powerRaw = raw["power_source"] as? String, let power = PowerSourceKind(rawValue: powerRaw) {
            snapshot.powerSource = power
        }
        if let coopObj = raw["cooperative"],
           let coopData = try? JSONSerialization.data(withJSONObject: coopObj),
           let decodedCoop = try? IPCWire.decoder().decode(CooperativeStatus.self, from: coopData) {
            snapshot.cooperative = decodedCoop
        }
        if let healthObj = raw["health"],
           let healthData = try? JSONSerialization.data(withJSONObject: healthObj),
           let decodedHealth = try? IPCWire.decoder().decode(DaemonHealth.self, from: healthData) {
            snapshot.health = decodedHealth
        }

        return snapshot
    }

    private static func parseHexUInt32(_ text: String) -> UInt32? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("0x") || trimmed.hasPrefix("0X") {
            return UInt32(trimmed.dropFirst(2), radix: 16)
        }
        return UInt32(trimmed)
    }

    private static func doubleValue(_ value: Any?) -> Double? {
        if let d = value as? Double { return d }
        if let i = value as? Int { return Double(i) }
        if let n = value as? NSNumber { return n.doubleValue }
        return nil
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let d = value as? Double { return Int(exactly: d.rounded()) }
        return nil
    }

    private static func uint32Value(_ value: Any?) -> UInt32? {
        if let u = value as? UInt32 { return u }
        if let i = value as? Int { return UInt32(exactly: i) }
        return nil
    }

    private static func uint64Value(_ value: Any?) -> UInt64? {
        if let u = value as? UInt64 { return u }
        if let i = value as? Int { return UInt64(exactly: i) }
        return nil
    }

    private static func boolValue(_ value: Any?) -> Bool? {
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber { return n.boolValue }
        return nil
    }

    private static func intArray(_ value: Any?) -> [Int] {
        guard let arr = value as? [Any] else { return [] }
        return arr.compactMap(intValue)
    }
}
