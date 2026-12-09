import AppKit
import CoreGraphics
import Foundation

struct DisplayModeOption: Identifiable, Equatable, Sendable {
    let ioDisplayModeID: Int32
    let width: Int
    let height: Int
    let pixelWidth: Int
    let pixelHeight: Int
    let refreshRate: Double

    var id: Int32 { ioDisplayModeID }
    var roundedHz: Int { Int(refreshRate.rounded()) }
}

struct DisplayInfo: Identifiable, Equatable, Sendable {
    let id: UInt32
    let name: String
    let isBuiltin: Bool
    let isMain: Bool
    let width: Int
    let height: Int
    let pixelWidth: Int
    let pixelHeight: Int
    let currentHz: Double
    let availableModes: [DisplayModeOption]

    var roundedHz: Int { Int(currentHz.rounded()) }

    var resolutionLabel: String {
        "\(pixelWidth)×\(pixelHeight)"
    }

    var shortName: String {
        if isBuiltin { return "内建屏" }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "外接屏" : trimmed
    }

    var distinctRatesHz: [Int] {
        var seen = Set<Int>()
        return availableModes
            .map(\.roundedHz)
            .filter { $0 > 0 && seen.insert($0).inserted }
            .sorted()
    }
}

struct DisplayRefreshState: Equatable, Sendable {
    var builtinDisplayAvailable: Bool = false
    var width: Int = 0
    var height: Int = 0
    var pixelWidth: Int = 0
    var pixelHeight: Int = 0
    var currentHz: Double = 0
    var availableModes: [DisplayModeOption] = []
    var displays: [DisplayInfo] = []
    var lastError: String?

    var currentRoundedHz: Int { Int(currentHz.rounded()) }

    var builtinDisplay: DisplayInfo? {
        displays.first(where: \.isBuiltin)
    }

    var externalDisplays: [DisplayInfo] {
        displays.filter { !$0.isBuiltin }
    }

    var mainDisplay: DisplayInfo? {
        displays.first(where: \.isMain) ?? displays.first
    }

    var hasExternalDisplay: Bool {
        !externalDisplays.isEmpty
    }

    var resolutionLabel: String {
        if builtinDisplayAvailable {
            return "\(pixelWidth)×\(pixelHeight)"
        }
        if let main = mainDisplay {
            return "\(main.shortName) \(main.resolutionLabel)"
        }
        return "未检测到在线显示器"
    }

    var primaryDisplaySummaryHz: Int {
        if builtinDisplayAvailable && currentRoundedHz > 0 {
            return currentRoundedHz
        }
        return mainDisplay?.roundedHz ?? currentRoundedHz
    }

    var parallelHzString: String? {
        let rates = displays.map(\.roundedHz).filter { $0 > 0 }
        if !rates.isEmpty {
            return rates.map(String.init).joined(separator: "/") + "Hz"
        }
        return currentRoundedHz > 0 ? "\(currentRoundedHz)Hz" : nil
    }

    func formattedMenuBarRefreshRate(_ format: MenuBarRefreshRateFormat) -> String? {
        switch format {
        case .hidden:
            return nil
        case .parallel:
            return parallelHzString
        case .mainOnly:
            if let hz = mainDisplay?.roundedHz, hz > 0 {
                return "\(hz)Hz"
            }
            return currentRoundedHz > 0 ? "\(currentRoundedHz)Hz" : nil
        case .builtinOnly:
            if let hz = builtinDisplay?.roundedHz, hz > 0 {
                return "\(hz)Hz"
            }
            return builtinDisplayAvailable && currentRoundedHz > 0 ? "\(currentRoundedHz)Hz" : nil
        }
    }

    var tooltipSummary: String? {
        let items = displays.compactMap { display -> String? in
            guard display.roundedHz > 0 else { return nil }
            let role = display.isBuiltin ? "内建" : display.shortName
            return "\(role) \(display.roundedHz)Hz"
        }
        return items.isEmpty ? nil : items.joined(separator: " / ")
    }

    var distinctRatesHz: [Int] {
        var seen = Set<Int>()
        return availableModes
            .map(\.roundedHz)
            .filter { $0 > 0 && seen.insert($0).inserted }
            .sorted()
    }
}

final class DisplayRefreshController {
    private static let reconfigurationCallback: CGDisplayReconfigurationCallBack = { _, flags, userInfo in
        guard let userInfo else { return }
        let relevant: CGDisplayChangeSummaryFlags = [
            .setModeFlag, .addFlag, .removeFlag, .enabledFlag, .disabledFlag,
            .desktopShapeChangedFlag, .beginConfigurationFlag
        ]
        // Ignore beginConfigurationFlag alone; refresh once configuration commits.
        let commitFlags = flags.subtracting(.beginConfigurationFlag)
        guard !commitFlags.intersection(relevant).isEmpty else { return }
        let controller = Unmanaged<DisplayRefreshController>.fromOpaque(userInfo).takeUnretainedValue()
        DispatchQueue.main.async {
            controller.onStateChanged(controller.queryCurrentState())
        }
    }

    private var callbackRegistered = false
    private var screenObserver: NSObjectProtocol?
    private let onStateChanged: (DisplayRefreshState) -> Void

    init(onStateChanged: @escaping (DisplayRefreshState) -> Void) {
        self.onStateChanged = onStateChanged
    }

    deinit {
        stop()
    }

    func start() -> DisplayRefreshState {
        if !callbackRegistered {
            let ctx = Unmanaged.passUnretained(self).toOpaque()
            let err = CGDisplayRegisterReconfigurationCallback(Self.reconfigurationCallback, ctx)
            if err == .success {
                callbackRegistered = true
            }
        }
        if screenObserver == nil {
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                self.onStateChanged(self.queryCurrentState())
            }
        }
        let state = queryCurrentState()
        onStateChanged(state)
        return state
    }

    func stop() {
        if callbackRegistered {
            let ctx = Unmanaged.passUnretained(self).toOpaque()
            CGDisplayRemoveReconfigurationCallback(Self.reconfigurationCallback, ctx)
            callbackRegistered = false
        }
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
    }

    func queryCurrentState() -> DisplayRefreshState {
        var displayIDs = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &displayIDs, &count) == .success else {
            return DisplayRefreshState(lastError: "无法获取在线显示器列表")
        }

        let screenInfo = screenInfoMap()
        var displays: [DisplayInfo] = []
        var externalIndex = 0

        for index in 0..<Int(count) {
            let display = displayIDs[index]
            // Skip inactive mirrors or disabled placeholders when an active target exists.
            guard CGDisplayIsActive(display) != 0 || CGDisplayIsBuiltin(display) != 0 else { continue }
            guard let current = CGDisplayCopyDisplayMode(display) else { continue }

            let isBuiltin = CGDisplayIsBuiltin(display) != 0
            let isMain = CGDisplayIsMain(display) != 0
            if !isBuiltin { externalIndex += 1 }

            let fallbackName = isBuiltin ? "内建视网膜屏" : "外接显示器 \(externalIndex)"
            let info = screenInfo[display]
            let displayName = info?.name ?? fallbackName
            let resolvedHz = resolveRefreshRate(mode: current, fallbackMaxFPS: info?.maxFPS)
            let modes = copyMatchingModes(for: display, matching: current)
            let options = modes.map { mode in
                DisplayModeOption(
                    ioDisplayModeID: mode.ioDisplayModeID,
                    width: mode.width,
                    height: mode.height,
                    pixelWidth: mode.pixelWidth,
                    pixelHeight: mode.pixelHeight,
                    refreshRate: mode.refreshRate > 0.1 ? mode.refreshRate : resolvedHz
                )
            }
            .sorted { $0.refreshRate < $1.refreshRate }

            displays.append(
                DisplayInfo(
                    id: display,
                    name: displayName,
                    isBuiltin: isBuiltin,
                    isMain: isMain,
                    width: current.width,
                    height: current.height,
                    pixelWidth: current.pixelWidth,
                    pixelHeight: current.pixelHeight,
                    currentHz: resolvedHz,
                    availableModes: options
                )
            )
        }

        // Stable ordering: built-in first, then main external, then remaining externals by ID.
        displays.sort { lhs, rhs in
            if lhs.isBuiltin != rhs.isBuiltin { return lhs.isBuiltin }
            if lhs.isMain != rhs.isMain { return lhs.isMain }
            return lhs.id < rhs.id
        }

        if let builtin = displays.first(where: \.isBuiltin) {
            return DisplayRefreshState(
                builtinDisplayAvailable: true,
                width: builtin.width,
                height: builtin.height,
                pixelWidth: builtin.pixelWidth,
                pixelHeight: builtin.pixelHeight,
                currentHz: builtin.currentHz,
                availableModes: builtin.availableModes,
                displays: displays,
                lastError: nil
            )
        }

        if let primary = displays.first {
            return DisplayRefreshState(
                builtinDisplayAvailable: false,
                width: primary.width,
                height: primary.height,
                pixelWidth: primary.pixelWidth,
                pixelHeight: primary.pixelHeight,
                currentHz: primary.currentHz,
                availableModes: primary.availableModes,
                displays: displays,
                lastError: nil
            )
        }

        return DisplayRefreshState(builtinDisplayAvailable: false, displays: [], lastError: "当前无在线显示器")
    }

    @discardableResult
    func setRefreshRate(hz targetHz: Int, displayID targetDisplayID: CGDirectDisplayID? = nil) -> DisplayRefreshState {
        var displayIDs = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &displayIDs, &count) == .success else {
            var state = queryCurrentState()
            state.lastError = "无法获取在线显示器列表"
            onStateChanged(state)
            return state
        }

        let online = Array(displayIDs.prefix(Int(count)))
        let display: CGDirectDisplayID? = if let targetDisplayID {
            online.first(where: { $0 == targetDisplayID })
        } else {
            online.first(where: { CGDisplayIsBuiltin($0) != 0 })
        }

        guard let display else {
            var state = queryCurrentState()
            state.lastError = targetDisplayID == nil ? "未找到内建显示器" : "未找到目标显示器"
            onStateChanged(state)
            return state
        }

        guard let current = CGDisplayCopyDisplayMode(display) else {
            var state = queryCurrentState()
            state.lastError = "无法读取当前显示模式"
            onStateChanged(state)
            return state
        }

        let screenInfo = screenInfoMap()
        let currentRate = resolveRefreshRate(mode: current, fallbackMaxFPS: screenInfo[display]?.maxFPS)
        if abs(currentRate - Double(targetHz)) < 0.2 {
            let state = queryCurrentState()
            onStateChanged(state)
            return state
        }

        let matchingModes = copyMatchingModes(for: display, matching: current)
        guard let selected = matchingModes.min(by: { lhs, rhs in
            abs(lhs.refreshRate - Double(targetHz)) < abs(rhs.refreshRate - Double(targetHz))
        }), abs(selected.refreshRate - Double(targetHz)) < 1.5 else {
            var state = queryCurrentState()
            state.lastError = "当前分辨率下不支持 \(targetHz)Hz 模式"
            onStateChanged(state)
            return state
        }

        var config: CGDisplayConfigRef?
        var error = CGBeginDisplayConfiguration(&config)
        if error == .success, let config {
            error = CGConfigureDisplayWithDisplayMode(config, display, selected, nil)
            if error == .success {
                error = CGCompleteDisplayConfiguration(config, .forSession)
            } else {
                CGCancelDisplayConfiguration(config)
            }
        }

        var state = queryCurrentState()
        if error != .success {
            state.lastError = "切换刷新率失败 (CGError \(error.rawValue))"
        }
        onStateChanged(state)
        return state
    }

    private func screenInfoMap() -> [CGDirectDisplayID: (name: String, maxFPS: Int)] {
        guard Thread.isMainThread else { return [:] }
        var map: [CGDirectDisplayID: (name: String, maxFPS: Int)] = [:]
        for screen in NSScreen.screens {
            if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                map[CGDirectDisplayID(num.uint32Value)] = (screen.localizedName, screen.maximumFramesPerSecond)
            }
        }
        return map
    }

    private func resolveRefreshRate(mode: CGDisplayMode, fallbackMaxFPS: Int?) -> Double {
        if mode.refreshRate > 0.1 {
            return mode.refreshRate
        }
        if let maxFPS = fallbackMaxFPS, maxFPS > 0 {
            return Double(maxFPS)
        }
        return 0
    }

    private func sameSize(_ a: CGDisplayMode, _ b: CGDisplayMode) -> Bool {
        a.width == b.width
            && a.height == b.height
            && a.pixelWidth == b.pixelWidth
            && a.pixelHeight == b.pixelHeight
    }

    private func copyMatchingModes(for display: CGDirectDisplayID, matching current: CGDisplayMode) -> [CGDisplayMode] {
        let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue as Any] as CFDictionary
        guard let rawModes = CGDisplayCopyAllDisplayModes(display, options) as? [CGDisplayMode] else {
            return []
        }
        return rawModes.filter { mode in
            sameSize(mode, current) && mode.isUsableForDesktopGUI()
        }
    }
}
