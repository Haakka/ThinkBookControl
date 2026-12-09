import Foundation
import IOKit
import IOKit.ps
import ThinkBookShared

extension PowerSourceKind {

    var title: String {
        switch self {
        case .ac: "交流电 AC"
        case .battery: "电池供电"
        case .unknown: "未知供电"
        }
    }

    var shortTitle: String {
        switch self {
        case .ac: "AC 插电"
        case .battery: "电池"
        case .unknown: "未知"
        }
    }

    var icon: String {
        switch self {
        case .ac: "bolt.fill"
        case .battery: "battery.75percent"
        case .unknown: "powerplug"
        }
    }
}

final class PowerSourceMonitor {
    private var runLoopSource: CFRunLoopSource?
    private var debounceWork: DispatchWorkItem?
    private var lastSettled: PowerSourceKind = .unknown
    private let onPowerSourceChanged: (PowerSourceKind) -> Void

    init(onPowerSourceChanged: @escaping (PowerSourceKind) -> Void) {
        self.onPowerSourceChanged = onPowerSourceChanged
    }

    deinit {
        stop()
    }

    func start() -> PowerSourceKind {
        let initial = Self.readCurrentPowerSource()
        lastSettled = initial

        guard runLoopSource == nil else { return initial }
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            let monitor = Unmanaged<PowerSourceMonitor>.fromOpaque(ctx).takeUnretainedValue()
            monitor.scheduleDebouncedCheck()
        }, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
            runLoopSource = source
        }
        return initial
    }

    func stop() {
        debounceWork?.cancel()
        debounceWork = nil
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
            runLoopSource = nil
        }
    }

    func refreshNow() -> PowerSourceKind {
        let current = Self.readCurrentPowerSource()
        lastSettled = current
        return current
    }

    private func scheduleDebouncedCheck() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.debounceWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                let next = Self.readCurrentPowerSource()
                guard next != .unknown, next != self.lastSettled else { return }
                self.lastSettled = next
                self.onPowerSourceChanged(next)
            }
            self.debounceWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
        }
    }

    /// Detects AC vs Battery strictly via IOPSPowerSources state/providing-type.
    /// Deliberately ignores adapter wattage because Hackintosh SMCBatteryManager often reports a placeholder 60W.
    static func readCurrentPowerSource() -> PowerSourceKind {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else {
            return .unknown
        }
        if let providing = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? {
            if providing == kIOPMACPowerKey { return .ac }
            if providing == kIOPMBatteryPowerKey { return .battery }
        }
        guard let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else {
            return .unknown
        }
        for item in list {
            guard let desc = IOPSGetPowerSourceDescription(info, item)?.takeUnretainedValue() as? [String: Any],
                  let state = desc[kIOPSPowerSourceStateKey] as? String else {
                continue
            }
            if state == kIOPSACPowerValue { return .ac }
            if state == kIOPSBatteryPowerValue { return .battery }
        }
        return .unknown
    }

    /// Reads real whole-system battery discharge wattage (V * |I|) when running unplugged on battery.
    /// Returns nil on AC (ThinkBook EC / SMCBatteryManager does not expose real AC wall-power current).
    static func readBatteryDischargeWatts() -> Double? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        var propsRef: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let props = propsRef?.takeRetainedValue() as? [String: Any] else {
            return nil
        }
        if let external = props["ExternalConnected"] as? Bool, external {
            return nil
        }
        guard let voltageMv = (props["Voltage"] as? NSNumber)?.int64Value,
              let instantMa = (props["InstantAmperage"] as? NSNumber)?.int64Value,
              voltageMv > 5_000, instantMa < 0 else {
            return nil
        }
        let watts = (Double(voltageMv) * Double(-instantMa)) / 1_000_000.0
        guard watts.isFinite, (1.0...250.0).contains(watts) else { return nil }
        return watts
    }
}
