import CThinkBookABI
import Darwin
import Foundation
import IOKit
import ThinkBookShared

struct DriverError: LocalizedError {
    let operation: String
    var code: kern_return_t?
    var errorDescription: String? {
        guard let code else { return operation }
        return "\(operation) failed (\(String(format: "0x%08x", UInt32(bitPattern: code))))"
    }
}

func openIOKitService(_ name: String, type: UInt32) throws -> io_connect_t {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(name))
    guard service != 0 else { throw DriverError(operation: "\(name) service unavailable") }
    defer { IOObjectRelease(service) }
    var connection: io_connect_t = 0
    let result = IOServiceOpen(service, mach_task_self_, type, &connection)
    guard result == KERN_SUCCESS, connection != 0 else {
        if connection != 0 { IOServiceClose(connection) }
        throw DriverError(operation: "Open \(name)", code: result)
    }
    return connection
}

final class IOKitFanClient {
    static let adminRevokedReturn = UInt32(bitPattern: kIOReturnAborted)
    private var connection: io_connect_t = 0
    private(set) var limits: FanLimits?
    private(set) var ownsLease = false

    deinit { close() }

    func open() throws -> FanLimits {
        if connection != 0, let limits { return limits }
        connection = try openIOKitService("LocalThinkBookFan", type: THINKBOOK_FAN_CONN_V2)
        do {
            let raw = try read(UInt32(kThinkBookSelGetLimits), into: ThinkBookLimitsV2())
            let minimum = FanRPM(Int(raw.minRPM.0), Int(raw.minRPM.1))
            let maximum = FanRPM(Int(raw.maxRPM.0), Int(raw.maxRPM.1))
            guard raw.abiVersion == THINKBOOK_FAN_ABI_VERSION,
                  raw.structBytes == MemoryLayout<ThinkBookLimitsV2>.size,
                  raw.presentMask & 3 == 3,
                  zip(minimum.values, maximum.values).allSatisfy({ $0 > 0 && $0 <= $1 && $1 <= 8000 }) else {
                throw DriverError(operation: "Invalid v2 fan limits")
            }
            let limits = FanLimits(minimum: minimum, maximum: maximum)
            self.limits = limits
            return limits
        } catch {
            close()
            throw error
        }
    }

    func snapshot() throws -> ThinkBookSnapshotV2 {
        let raw = try read(UInt32(kThinkBookSelGetSnapshot), into: ThinkBookSnapshotV2())
        guard raw.abiVersion == THINKBOOK_FAN_ABI_VERSION,
              raw.structBytes == MemoryLayout<ThinkBookSnapshotV2>.size else {
            throw DriverError(operation: "Invalid v2 fan snapshot")
        }
        if raw.stateFlags & UInt32(kFanStateOwned) == 0 || raw.stateFlags & UInt32(kFanStateAdminRevoked) != 0 {
            ownsLease = false
        }
        return raw
    }

    func reconnect() throws -> FanLimits {
        close()
        return try open()
    }

    @discardableResult
    func setTargets(_ rpm: FanRPM) -> UInt32 {
        guard connection != 0 else { return UInt32(bitPattern: kIOReturnNotOpen) }
        var input = ThinkBookSetTargetsV2(fan1RPM: UInt32(rpm.fan1), fan2RPM: UInt32(rpm.fan2),
                                         leaseMs: 5000, reserved: 0)
        let result = IOConnectCallStructMethod(connection, UInt32(kThinkBookSelSetFanTargets), &input,
                                              MemoryLayout<ThinkBookSetTargetsV2>.size, nil, nil)
        if result == KERN_SUCCESS {
            ownsLease = rpm.fan1 != 0 || rpm.fan2 != 0
        }
        return UInt32(bitPattern: result)
    }

    @discardableResult
    func relinquishLease() -> UInt32 {
        guard ownsLease else { return 0 }
        let result = setTargets(.init(0, 0))
        if result != 0 { close() }
        return result
    }

    @discardableResult
    func releaseAuto() -> UInt32 {
        guard connection != 0 else { return UInt32(bitPattern: kIOReturnNotOpen) }
        let result = IOConnectCallStructMethod(connection, UInt32(kThinkBookSelReleaseAuto), nil, 0, nil, nil)
        close()
        return UInt32(bitPattern: result)
    }

    func close() {
        if connection != 0 { IOServiceClose(connection) }
        connection = 0
        ownsLease = false
        limits = nil
    }

    private func read<T>(_ selector: UInt32, into initial: T) throws -> T {
        var output = initial
        var count = MemoryLayout<T>.size
        let result = withUnsafeMutableBytes(of: &output) {
            IOConnectCallStructMethod(connection, selector, nil, 0, $0.baseAddress, &count)
        }
        guard result == KERN_SUCCESS, count == MemoryLayout<T>.size else {
            throw DriverError(operation: "Fan method \(selector), \(count) bytes", code: result)
        }
        return output
    }
}

extension ThinkBookSnapshotV2 {
    func value(_ index: Int) -> Int? {
        guard (0..<min(UInt32.bitWidth, MemoryLayout.size(ofValue: values) / 4)).contains(index),
              validMask & (UInt32(1) << index) != 0 else { return nil }
        return withUnsafeBytes(of: values) { Int($0.loadUnaligned(fromByteOffset: index * 4, as: UInt32.self)) }
    }

    func temperature(_ index: Int) -> Double? {
        let range = index == Int(kValEcCpuSkinTemp)
            ? SensorSanitizer.skinTemperatureRange : SensorSanitizer.dieTemperatureRange
        guard let celsius = value(index).map(Double.init), range.contains(celsius) else { return nil }
        return celsius
    }

    func rpm(_ index: Int) -> Int? {
        guard let rpm = value(index), SensorSanitizer.fanRPMRange.contains(rpm) else { return nil }
        return rpm
    }

    var sensorsPlausible: Bool {
        temperature(Int(kValEcCpuTemp)) != nil && temperature(Int(kValEcGpuTemp)) != nil
            && rpm(Int(kValFan1Rpm)) != nil && rpm(Int(kValFan2Rpm)) != nil
    }

    func sanitizedSensors(using sanitizer: inout SensorSanitizer) -> SensorSanitizer.ECReading {
        // Pass raw values so range failures are counted by the same filter as transient spikes.
        sanitizer.sanitizeEC(.init(
            cpuC: value(Int(kValEcCpuTemp)).map(Double.init), gpuC: value(Int(kValEcGpuTemp)).map(Double.init),
            skinC: value(Int(kValEcCpuSkinTemp)).map(Double.init),
            fan1RPM: value(Int(kValFan1Rpm)), fan2RPM: value(Int(kValFan2Rpm))
        ))
    }
}
