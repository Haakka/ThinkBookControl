import Foundation
import IOKit.ps
import ThinkBookShared

struct DaemonPowerMonitor {
    private(set) var powerMonitorActive = false

    mutating func read() -> PowerSourceKind {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else {
            powerMonitorActive = false
            return .unknown
        }
        powerMonitorActive = true
        switch type {
        case kIOPMACPowerKey: return .ac
        case kIOPMBatteryPowerKey: return .battery
        default: return .unknown
        }
    }
}
