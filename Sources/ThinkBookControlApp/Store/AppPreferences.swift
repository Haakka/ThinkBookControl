import Carbon
import Foundation
import ThinkBookAppCore
import ThinkBookShared

enum AppAppearanceMode: String, Codable, CaseIterable, Identifiable, Equatable, Sendable {
    case light
    case dark
    case system

    var id: String { rawValue }

    var title: String {
        switch self {
        case .light: "纯净浅色"
        case .dark: "深邃暗黑"
        case .system: "跟随系统"
        }
    }

    var shortTitle: String {
        switch self {
        case .light: "浅色"
        case .dark: "暗黑"
        case .system: "自动"
        }
    }

    var icon: String {
        switch self {
        case .light: "sun.max.fill"
        case .dark: "moon.stars.fill"
        case .system: "circle.lefthalf.filled"
        }
    }

    var nextMode: AppAppearanceMode {
        switch self {
        case .light: .dark
        case .dark: .system
        case .system: .light
        }
    }
}

enum MenuBarFanFormat: String, Codable, CaseIterable, Sendable {
    case hidden
    case compactMax
    case dual

    var title: String {
        switch self {
        case .hidden: "隐藏风扇转速"
        case .compactMax: "紧凑最高转速 (2.5k)"
        case .dual: "双扇独立 (CPU/GPU)"
        }
    }
}

enum MenuBarRefreshRateFormat: String, Codable, CaseIterable, Identifiable, Sendable {
    case hidden
    case parallel
    case mainOnly
    case builtinOnly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .hidden: "隐藏"
        case .parallel: "多屏并列 (240/144Hz)"
        case .mainOnly: "仅当前主屏"
        case .builtinOnly: "仅内建屏"
        }
    }
}

enum MenuBarPowerFormat: String, Codable, CaseIterable, Identifiable, Sendable {
    case hidden
    case combined
    case split
    case cpuOnly
    case gpuOnly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .hidden: "隐藏功耗"
        case .combined: "合并功耗 (CPU+GPU / 离电整机)"
        case .split: "分列功耗 (CPU/GPU)"
        case .cpuOnly: "仅 CPU (RAPL)"
        case .gpuOnly: "仅 GPU (RUSD)"
        }
    }
}

struct MenuBarPreferences: Codable, Equatable, Sendable {
    var showModeIcon: Bool = true
    var showCpuTemp: Bool = true
    var showGpuTemp: Bool = true
    var powerFormat: MenuBarPowerFormat = .combined
    var showCpuWatts: Bool = false
    var showGpuWatts: Bool = true
    var fanFormat: MenuBarFanFormat = .compactMax
    var frameRateMode: MenuBarFrameRateMode = .hardwareFps
    var refreshRateFormat: MenuBarRefreshRateFormat = .parallel
    var showGpuPState: Bool = false
    var showCooperativeTag: Bool = false
    var showHealthAlert: Bool = true

    init(
        showModeIcon: Bool = true,
        showCpuTemp: Bool = true,
        showGpuTemp: Bool = true,
        powerFormat: MenuBarPowerFormat = .combined,
        showCpuWatts: Bool = false,
        showGpuWatts: Bool = true,
        fanFormat: MenuBarFanFormat = .compactMax,
        frameRateMode: MenuBarFrameRateMode = .hardwareFps,
        refreshRateFormat: MenuBarRefreshRateFormat = .parallel,
        showGpuPState: Bool = false,
        showCooperativeTag: Bool = false,
        showHealthAlert: Bool = true
    ) {
        self.showModeIcon = showModeIcon
        self.showCpuTemp = showCpuTemp
        self.showGpuTemp = showGpuTemp
        self.powerFormat = powerFormat
        self.showCpuWatts = showCpuWatts
        self.showGpuWatts = showGpuWatts
        self.fanFormat = fanFormat
        self.frameRateMode = frameRateMode
        self.refreshRateFormat = refreshRateFormat
        self.showGpuPState = showGpuPState
        self.showCooperativeTag = showCooperativeTag
        self.showHealthAlert = showHealthAlert
    }

    private enum CodingKeys: String, CodingKey {
        case showModeIcon, showCpuTemp, showGpuTemp, powerFormat, showCpuWatts, showGpuWatts
        case fanFormat, frameRateMode, refreshRateFormat, showGpuPState
        case showCooperativeTag, showHealthAlert
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.showModeIcon = try values.decodeIfPresent(Bool.self, forKey: .showModeIcon) ?? true
        self.showCpuTemp = try values.decodeIfPresent(Bool.self, forKey: .showCpuTemp) ?? true
        self.showGpuTemp = try values.decodeIfPresent(Bool.self, forKey: .showGpuTemp) ?? true
        self.showCpuWatts = try values.decodeIfPresent(Bool.self, forKey: .showCpuWatts) ?? false
        self.showGpuWatts = try values.decodeIfPresent(Bool.self, forKey: .showGpuWatts) ?? true
        if let decodedPowerFormat = try values.decodeIfPresent(MenuBarPowerFormat.self, forKey: .powerFormat) {
            self.powerFormat = decodedPowerFormat
        } else if values.contains(.showCpuWatts) || values.contains(.showGpuWatts) {
            switch (self.showCpuWatts, self.showGpuWatts) {
            case (true, true): self.powerFormat = .split
            case (true, false): self.powerFormat = .cpuOnly
            case (false, true): self.powerFormat = .combined
            case (false, false): self.powerFormat = .hidden
            }
        } else {
            self.powerFormat = .combined
        }
        self.fanFormat = try values.decodeIfPresent(MenuBarFanFormat.self, forKey: .fanFormat) ?? .compactMax
        self.frameRateMode = try values.decodeIfPresent(MenuBarFrameRateMode.self, forKey: .frameRateMode) ?? .hardwareFps
        self.refreshRateFormat = try values.decodeIfPresent(MenuBarRefreshRateFormat.self, forKey: .refreshRateFormat) ?? .parallel
        self.showGpuPState = try values.decodeIfPresent(Bool.self, forKey: .showGpuPState) ?? false
        self.showCooperativeTag = try values.decodeIfPresent(Bool.self, forKey: .showCooperativeTag) ?? false
        self.showHealthAlert = try values.decodeIfPresent(Bool.self, forKey: .showHealthAlert) ?? true
    }

    func formattedText(
        snapshot: TelemetrySnapshot,
        profile: ScenarioProfile?,
        displayState: DisplayRefreshState = .init(),
        frameRateState: LiveFrameRateState = .init(),
        batterySystemWatts: Double? = nil
    ) -> String {
        return formattedThermalPowerText(
            snapshot: snapshot,
            profile: profile,
            displayState: displayState,
            frameRateState: frameRateState,
            batterySystemWatts: batterySystemWatts,
            includeFrameRate: true,
            includeEmptyFallback: true
        )
    }

    func formattedThermalPowerText(
        snapshot: TelemetrySnapshot,
        profile: ScenarioProfile?,
        displayState: DisplayRefreshState = .init(),
        frameRateState: LiveFrameRateState = .init(),
        batterySystemWatts: Double? = nil,
        includeFrameRate: Bool = false,
        includeEmptyFallback: Bool = false
    ) -> String {
        var leftParts: [String] = []
        if showCpuTemp {
            leftParts.append(ThinkBookTheme.compactTemp(snapshot.ecCpuC))
        }
        if showGpuTemp {
            leftParts.append(ThinkBookTheme.compactTemp(snapshot.effectiveGpuC))
        }
        switch powerFormat {
        case .hidden:
            break
        case .combined:
            if let sysW = batterySystemWatts {
                leftParts.append(ThinkBookTheme.compactWatts(sysW))
            } else {
                switch (snapshot.cpuPackagePowerW, snapshot.gpuPowerW) {
                case let (cpu?, gpu?):
                    leftParts.append(ThinkBookTheme.compactWatts(cpu + gpu))
                case let (cpu?, nil):
                    leftParts.append(ThinkBookTheme.compactWatts(cpu))
                case let (nil, gpu?):
                    leftParts.append(ThinkBookTheme.compactWatts(gpu))
                case (nil, nil):
                    break
                }
            }
        case .split:
            switch (snapshot.cpuPackagePowerW, snapshot.gpuPowerW) {
            case let (cpu?, gpu?):
                leftParts.append("\(Int(cpu.rounded()))/\(Int(gpu.rounded()))W")
            case let (cpu?, nil):
                leftParts.append(ThinkBookTheme.compactWatts(cpu))
            case let (nil, gpu?):
                leftParts.append("G\(Int(gpu.rounded()))W")
            case (nil, nil):
                leftParts.append("--W")
            }
        case .cpuOnly:
            leftParts.append(ThinkBookTheme.compactWatts(snapshot.cpuPackagePowerW))
        case .gpuOnly:
            if let gpuW = snapshot.gpuPowerW {
                leftParts.append(ThinkBookTheme.compactWatts(gpuW))
            }
        }

        var rightParts: [String] = []
        switch fanFormat {
        case .hidden:
            break
        case .compactMax:
            let maxRPM: Int?
            if let f1 = snapshot.fan1RPM, let f2 = snapshot.fan2RPM {
                maxRPM = max(f1, f2)
            } else {
                maxRPM = snapshot.fan1RPM ?? snapshot.fan2RPM
            }
            rightParts.append(ThinkBookTheme.compactRPM(maxRPM))
        case .dual:
            let f1 = ThinkBookTheme.compactRPM(snapshot.fan1RPM)
            let f2 = ThinkBookTheme.compactRPM(snapshot.fan2RPM)
            rightParts.append("\(f1)/\(f2)")
        }

        if includeFrameRate,
           let fpsText = frameRateState.formattedMenuBarText(mode: frameRateMode, displayState: displayState) {
            rightParts.append(fpsText)
        }

        if showGpuPState {
            let pState = snapshot.gpuPState ?? "--"
            rightParts.append("[\(pState)]")
        }

        if showCooperativeTag && snapshot.cooperative.enabled {
            rightParts.append("[\(ThinkBookTheme.cooperativeRegimeShortTag(snapshot.cooperative.regime))]")
        }

        let left = leftParts.joined(separator: " ")
        let right = rightParts.joined(separator: " ")
        if !left.isEmpty && !right.isEmpty {
            return "\(left) · \(right)"
        }
        if !left.isEmpty { return left }
        if !right.isEmpty { return right }
        if includeEmptyFallback {
            return showModeIcon ? "" : (profile.map { ThinkBookTheme.appearance(for: $0).title } ?? "ThinkBook")
        }
        return ""
    }
}

enum HotkeyAction: String, Codable, CaseIterable, Identifiable, Sendable {
    case eco
    case office
    case smart
    case beast
    case turboBlast
    case toggleCooperative

    var id: String { rawValue }

    var title: String {
        switch self {
        case .eco: "切换至「省电」模式"
        case .office: "切换至「办公」模式"
        case .smart: "切换至「智能」模式"
        case .beast: "切换至「野兽」模式"
        case .turboBlast: "一键强冷 60s（开/关）"
        case .toggleCooperative: "CPU+GPU 协作模式（开/关）"
        }
    }

    var carbonID: UInt32 {
        switch self {
        case .eco: 1
        case .office: 2
        case .smart: 3
        case .beast: 4
        case .turboBlast: 5
        case .toggleCooperative: 6
        }
    }

    init?(carbonID: UInt32) {
        switch carbonID {
        case 1: self = .eco
        case 2: self = .office
        case 3: self = .smart
        case 4: self = .beast
        case 5: self = .turboBlast
        case 6: self = .toggleCooperative
        default: return nil
        }
    }

    var defaultShortcut: HotkeyShortcut {
        let mods = UInt32(controlKey | optionKey | cmdKey)
        switch self {
        case .eco: return HotkeyShortcut(keyCode: UInt32(kVK_ANSI_1), modifiers: mods)
        case .office: return HotkeyShortcut(keyCode: UInt32(kVK_ANSI_2), modifiers: mods)
        case .smart: return HotkeyShortcut(keyCode: UInt32(kVK_ANSI_3), modifiers: mods)
        case .beast: return HotkeyShortcut(keyCode: UInt32(kVK_ANSI_4), modifiers: mods)
        case .turboBlast: return HotkeyShortcut(keyCode: UInt32(kVK_ANSI_0), modifiers: mods)
        case .toggleCooperative: return HotkeyShortcut(keyCode: UInt32(kVK_ANSI_C), modifiers: mods)
        }
    }
}

struct HotkeyShortcut: Codable, Equatable, Sendable {
    var keyCode: UInt32
    var modifiers: UInt32

    var displayString: String {
        var result = ""
        if modifiers & UInt32(controlKey) != 0 { result += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { result += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { result += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { result += "⌘" }
        result += Self.keyLabel(for: keyCode)
        return result
    }

    static func carbonModifiers(from flagsMask: UInt) -> UInt32 {
        var mods: UInt32 = 0
        // NSEvent.ModifierFlags raw bit checks without importing AppKit here:
        // shift = 1 << 17, control = 1 << 18, option = 1 << 19, command = 1 << 20
        if flagsMask & (1 << 18) != 0 { mods |= UInt32(controlKey) }
        if flagsMask & (1 << 19) != 0 { mods |= UInt32(optionKey) }
        if flagsMask & (1 << 17) != 0 { mods |= UInt32(shiftKey) }
        if flagsMask & (1 << 20) != 0 { mods |= UInt32(cmdKey) }
        return mods
    }

    static func keyLabel(for keyCode: UInt32) -> String {
        switch Int(keyCode) {
        case kVK_ANSI_0: "0"
        case kVK_ANSI_1: "1"
        case kVK_ANSI_2: "2"
        case kVK_ANSI_3: "3"
        case kVK_ANSI_4: "4"
        case kVK_ANSI_5: "5"
        case kVK_ANSI_6: "6"
        case kVK_ANSI_7: "7"
        case kVK_ANSI_8: "8"
        case kVK_ANSI_9: "9"
        case kVK_ANSI_A: "A"
        case kVK_ANSI_B: "B"
        case kVK_ANSI_C: "C"
        case kVK_ANSI_D: "D"
        case kVK_ANSI_E: "E"
        case kVK_ANSI_F: "F"
        case kVK_ANSI_G: "G"
        case kVK_ANSI_H: "H"
        case kVK_ANSI_I: "I"
        case kVK_ANSI_J: "J"
        case kVK_ANSI_K: "K"
        case kVK_ANSI_L: "L"
        case kVK_ANSI_M: "M"
        case kVK_ANSI_N: "N"
        case kVK_ANSI_O: "O"
        case kVK_ANSI_P: "P"
        case kVK_ANSI_Q: "Q"
        case kVK_ANSI_R: "R"
        case kVK_ANSI_S: "S"
        case kVK_ANSI_T: "T"
        case kVK_ANSI_U: "U"
        case kVK_ANSI_V: "V"
        case kVK_ANSI_W: "W"
        case kVK_ANSI_X: "X"
        case kVK_ANSI_Y: "Y"
        case kVK_ANSI_Z: "Z"
        case kVK_Space: "Space"
        case kVK_F1: "F1"
        case kVK_F2: "F2"
        case kVK_F3: "F3"
        case kVK_F4: "F4"
        case kVK_F5: "F5"
        case kVK_F6: "F6"
        case kVK_F7: "F7"
        case kVK_F8: "F8"
        case kVK_F9: "F9"
        case kVK_F10: "F10"
        case kVK_F11: "F11"
        case kVK_F12: "F12"
        default: "Key(\(keyCode))"
        }
    }
}

struct SystemMenuBarPreferences: Codable, Equatable, Sendable {
    var enabled: Bool = true
    var showMemoryBar: Bool = true
    var showDiskBar: Bool = true
    var showNetworkSpeed: Bool = true
    var fetchPublicIP: Bool = true

    init(
        enabled: Bool = true,
        showMemoryBar: Bool = true,
        showDiskBar: Bool = true,
        showNetworkSpeed: Bool = true,
        fetchPublicIP: Bool = true
    ) {
        self.enabled = enabled
        self.showMemoryBar = showMemoryBar
        self.showDiskBar = showDiskBar
        self.showNetworkSpeed = showNetworkSpeed
        self.fetchPublicIP = fetchPublicIP
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        self.showMemoryBar = try values.decodeIfPresent(Bool.self, forKey: .showMemoryBar) ?? true
        self.showDiskBar = try values.decodeIfPresent(Bool.self, forKey: .showDiskBar) ?? true
        self.showNetworkSpeed = try values.decodeIfPresent(Bool.self, forKey: .showNetworkSpeed) ?? true
        self.fetchPublicIP = try values.decodeIfPresent(Bool.self, forKey: .fetchPublicIP) ?? true
    }
}

struct AppPreferences: Codable, Equatable, Sendable {
    var appearanceMode: AppAppearanceMode = .light
    var menuBar: MenuBarPreferences = .init()
    var systemMenuBar: SystemMenuBarPreferences = .init()
    var unifiedMenuBar: UnifiedMenuBarConfig = .init()
    var history: HistoryPreferences = .init()
    var autoSwitchOnPowerChange: Bool = false
    var acProfileID: String = ScenarioProfile.smart.id
    var batteryProfileID: String = ScenarioProfile.eco.id
    var autoCooperativeOnPowerChange: Bool = false
    var acCooperativeEnabled: Bool = true
    var batteryCooperativeEnabled: Bool = false
    var autoSwitchRefreshRateOnBattery: Bool = false
    var batteryRefreshHz: Int = 60
    var acRefreshHz: Int = 240
    var hotkeysEnabled: Bool = true
    var hudEnabled: Bool = true
    var hotkeyBindings: [String: HotkeyShortcut] = Self.defaultBindings

    init() {}

    private enum CodingKeys: String, CodingKey {
        case appearanceMode
        case menuBar
        case systemMenuBar
        case unifiedMenuBar
        case history
        case autoSwitchOnPowerChange, acProfileID, batteryProfileID
        case autoCooperativeOnPowerChange, acCooperativeEnabled, batteryCooperativeEnabled
        case autoSwitchRefreshRateOnBattery, batteryRefreshHz, acRefreshHz
        case hotkeysEnabled, hudEnabled, hotkeyBindings
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.appearanceMode = try values.decodeIfPresent(AppAppearanceMode.self, forKey: .appearanceMode) ?? .light
        let decodedMenuBar = try values.decodeIfPresent(MenuBarPreferences.self, forKey: .menuBar) ?? .init()
        let decodedSystemMenuBar = try values.decodeIfPresent(SystemMenuBarPreferences.self, forKey: .systemMenuBar) ?? .init()
        self.menuBar = decodedMenuBar
        self.systemMenuBar = decodedSystemMenuBar
        if let decodedUnified = try values.decodeIfPresent(UnifiedMenuBarConfig.self, forKey: .unifiedMenuBar) {
            self.unifiedMenuBar = decodedUnified
        } else {
            let showThermalText = decodedMenuBar.showCpuTemp
                || decodedMenuBar.showGpuTemp
                || decodedMenuBar.powerFormat != .hidden
                || decodedMenuBar.fanFormat != .hidden
                || decodedMenuBar.showGpuPState
                || decodedMenuBar.showCooperativeTag
            self.unifiedMenuBar = UnifiedMenuBarConfig.migrate(
                showModeIcon: decodedMenuBar.showModeIcon,
                showThermalText: showThermalText,
                showFrameRate: decodedMenuBar.frameRateMode != .hidden,
                legacySystemEnabled: decodedSystemMenuBar.enabled,
                showMemoryBar: decodedSystemMenuBar.showMemoryBar,
                showDiskBar: decodedSystemMenuBar.showDiskBar,
                showNetworkSpeed: decodedSystemMenuBar.showNetworkSpeed
            )
        }
        self.history = try values.decodeIfPresent(HistoryPreferences.self, forKey: .history) ?? .init()
        self.autoSwitchOnPowerChange = try values.decodeIfPresent(Bool.self, forKey: .autoSwitchOnPowerChange) ?? false
        self.acProfileID = try values.decodeIfPresent(String.self, forKey: .acProfileID) ?? ScenarioProfile.smart.id
        self.batteryProfileID = try values.decodeIfPresent(String.self, forKey: .batteryProfileID) ?? ScenarioProfile.eco.id
        self.autoCooperativeOnPowerChange = try values.decodeIfPresent(Bool.self, forKey: .autoCooperativeOnPowerChange) ?? false
        self.acCooperativeEnabled = try values.decodeIfPresent(Bool.self, forKey: .acCooperativeEnabled) ?? true
        self.batteryCooperativeEnabled = try values.decodeIfPresent(Bool.self, forKey: .batteryCooperativeEnabled) ?? false
        self.autoSwitchRefreshRateOnBattery = try values.decodeIfPresent(Bool.self, forKey: .autoSwitchRefreshRateOnBattery) ?? false
        self.batteryRefreshHz = try values.decodeIfPresent(Int.self, forKey: .batteryRefreshHz) ?? 60
        self.acRefreshHz = try values.decodeIfPresent(Int.self, forKey: .acRefreshHz) ?? 240
        self.hotkeysEnabled = try values.decodeIfPresent(Bool.self, forKey: .hotkeysEnabled) ?? true
        self.hudEnabled = try values.decodeIfPresent(Bool.self, forKey: .hudEnabled) ?? true
        self.hotkeyBindings = try values.decodeIfPresent([String: HotkeyShortcut].self, forKey: .hotkeyBindings) ?? Self.defaultBindings
    }

    static let defaultBindings: [String: HotkeyShortcut] = Dictionary(
        uniqueKeysWithValues: HotkeyAction.allCases.map { ($0.rawValue, $0.defaultShortcut) }
    )

    func shortcut(for action: HotkeyAction) -> HotkeyShortcut {
        hotkeyBindings[action.rawValue] ?? action.defaultShortcut
    }

    mutating func setShortcut(_ shortcut: HotkeyShortcut, for action: HotkeyAction) {
        hotkeyBindings[action.rawValue] = shortcut
    }

    mutating func resetToDefaults() {
        self = AppPreferences()
    }

    private static let storageKey = "local.thinkbook.control.preferences.v1"

    static func load() -> AppPreferences {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(AppPreferences.self, from: data) else {
            return .init()
        }
        return decoded
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }
}
