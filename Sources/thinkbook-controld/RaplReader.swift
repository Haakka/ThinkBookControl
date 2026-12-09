import CThinkBookABI
import Darwin
import IOKit
import ThinkBookShared

final class RaplReader {
    private var connection: io_connect_t = 0
    private var retryAt: Double = 0
    private var calculator = RaplPowerCalculator()

    deinit { reset() }

    func read(now: Double) -> Double? {
        guard now >= retryAt else { return nil }
        if connection == 0 {
            guard let opened = try? openIOKitService("LocalThinkBookSMU", type: UInt32(kTBSMUConnRapl)) else {
                retryAt = now + 30
                return nil
            }
            connection = opened
        }

        var count = kTBSMURaplOutputCount
        var values = [UInt64](repeating: 0, count: Int(count))
        let result = values.withUnsafeMutableBufferPointer {
            IOConnectCallScalarMethod(connection, UInt32(kTBSMUReadRapl), nil, 0, $0.baseAddress, &count)
        }
        guard result == KERN_SUCCESS, count == kTBSMURaplOutputCount else {
            reset()
            retryAt = now + 30
            return nil
        }

        return calculator.update(.init(powerUnitRegister: values[0], packageEnergyRegister: values[1], uptimeNs: values[2]))
    }

    func reset() {
        if connection != 0 { IOServiceClose(connection) }
        connection = 0
        retryAt = 0
        calculator.reset()
    }
}
