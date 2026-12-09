public enum UnifiedMenuBarModule: String, Codable, CaseIterable, Identifiable, Sendable {
    case modeIcon
    case thermalPower
    case frameRate
    case memoryBar
    case diskBar
    case networkSpeed

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .modeIcon: "模式图标"
        case .thermalPower: "温度与功耗"
        case .frameRate: "帧率"
        case .memoryBar: "内存"
        case .diskBar: "磁盘"
        case .networkSpeed: "网速"
        }
    }

    public var symbolName: String {
        switch self {
        case .modeIcon: "slider.horizontal.3"
        case .thermalPower: "thermometer"
        case .frameRate: "speedometer"
        case .memoryBar: "memorychip"
        case .diskBar: "internaldrive"
        case .networkSpeed: "arrow.up.arrow.down"
        }
    }
}

public struct UnifiedMenuBarConfig: Codable, Equatable, Sendable {
    public var moduleOrder: [UnifiedMenuBarModule]
    public var enabledModules: Set<UnifiedMenuBarModule>

    public var needsSystemResourceMonitor: Bool {
        !enabledModules.isDisjoint(with: [.memoryBar, .diskBar, .networkSpeed])
    }

    public init(
        moduleOrder: [UnifiedMenuBarModule] = UnifiedMenuBarModule.allCases,
        enabledModules: Set<UnifiedMenuBarModule> = Set(UnifiedMenuBarModule.allCases)
    ) {
        var seen: Set<UnifiedMenuBarModule> = []
        self.moduleOrder = (moduleOrder + UnifiedMenuBarModule.allCases).filter { seen.insert($0).inserted }
        self.enabledModules = enabledModules
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            moduleOrder: try values.decodeIfPresent([UnifiedMenuBarModule].self, forKey: .moduleOrder)
                ?? UnifiedMenuBarModule.allCases,
            enabledModules: try values.decodeIfPresent(Set<UnifiedMenuBarModule>.self, forKey: .enabledModules)
                ?? Set(UnifiedMenuBarModule.allCases)
        )
    }

    public mutating func moveModule(id: UnifiedMenuBarModule, direction: Int) {
        guard direction == -1 || direction == 1,
              let index = moduleOrder.firstIndex(of: id) else { return }

        let destination = index + direction
        guard moduleOrder.indices.contains(destination) else { return }
        moduleOrder.swapAt(index, destination)
    }

    public mutating func setModule(_ module: UnifiedMenuBarModule, enabled: Bool) {
        if enabled {
            enabledModules.insert(module)
        } else {
            enabledModules.remove(module)
        }
    }

    public static func migrate(
        showModeIcon: Bool,
        showThermalText: Bool,
        showFrameRate: Bool,
        legacySystemEnabled: Bool,
        showMemoryBar: Bool,
        showDiskBar: Bool,
        showNetworkSpeed: Bool
    ) -> UnifiedMenuBarConfig {
        var config = UnifiedMenuBarConfig(enabledModules: [])
        config.setModule(.modeIcon, enabled: showModeIcon)
        config.setModule(.thermalPower, enabled: showThermalText)
        config.setModule(.frameRate, enabled: showFrameRate)
        config.setModule(.memoryBar, enabled: legacySystemEnabled && showMemoryBar)
        config.setModule(.diskBar, enabled: legacySystemEnabled && showDiskBar)
        config.setModule(.networkSpeed, enabled: legacySystemEnabled && showNetworkSpeed)
        return config
    }
}

public struct HistoryPreferences: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var retentionDays: Int {
        didSet { retentionDays = Self.clampedRetentionDays(retentionDays) }
    }
    public var captureProcessSnapshots: Bool

    public init(enabled: Bool = true, retentionDays: Int = 7, captureProcessSnapshots: Bool = true) {
        self.enabled = enabled
        self.retentionDays = Self.clampedRetentionDays(retentionDays)
        self.captureProcessSnapshots = captureProcessSnapshots
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            enabled: try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? true,
            retentionDays: try values.decodeIfPresent(Int.self, forKey: .retentionDays) ?? 7,
            captureProcessSnapshots: try values.decodeIfPresent(Bool.self, forKey: .captureProcessSnapshots) ?? true
        )
    }

    private static func clampedRetentionDays(_ days: Int) -> Int {
        if days <= 7 { return 7 }
        if days <= 14 { return 14 }
        return 30
    }
}
