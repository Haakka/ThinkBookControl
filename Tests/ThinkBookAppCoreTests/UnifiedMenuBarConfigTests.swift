import Foundation
import ThinkBookAppCore
import Testing

@Suite struct UnifiedMenuBarConfigTests {
    @Test func defaultsEnableEveryModuleInDefaultOrder() {
        let config = UnifiedMenuBarConfig()
        #expect(config.moduleOrder == [.modeIcon, .thermalPower, .frameRate, .memoryBar, .diskBar, .networkSpeed])
        #expect(config.enabledModules == Set(UnifiedMenuBarModule.allCases))
        #expect(config.needsSystemResourceMonitor)
    }

    @Test(arguments: [UnifiedMenuBarModule.memoryBar, .diskBar, .networkSpeed])
    func eachResourceModuleIndependentlyRequiresMonitoring(module: UnifiedMenuBarModule) {
        var config = UnifiedMenuBarConfig(enabledModules: [.modeIcon, .thermalPower, .frameRate])
        #expect(!config.needsSystemResourceMonitor)

        config.setModule(module, enabled: true)
        #expect(config.enabledModules == [.modeIcon, .thermalPower, .frameRate, module])
        #expect(config.needsSystemResourceMonitor)

        config.setModule(module, enabled: false)
        #expect(config.enabledModules == [.modeIcon, .thermalPower, .frameRate])
        #expect(!config.needsSystemResourceMonitor)
        #expect(config.moduleOrder == UnifiedMenuBarModule.allCases)
    }

    @Test(arguments: UnifiedMenuBarModule.allCases)
    func migrationMapsEachEnabledLegacyFlag(module: UnifiedMenuBarModule) {
        let config = UnifiedMenuBarConfig.migrate(
            showModeIcon: module == .modeIcon,
            showThermalText: module == .thermalPower,
            showFrameRate: module == .frameRate,
            legacySystemEnabled: true,
            showMemoryBar: module == .memoryBar,
            showDiskBar: module == .diskBar,
            showNetworkSpeed: module == .networkSpeed
        )

        #expect(config.enabledModules == [module])
        #expect(config.moduleOrder == UnifiedMenuBarModule.allCases)
    }

    @Test func migrationDisablesAllResourceModulesWhenLegacySystemIsDisabled() {
        let config = UnifiedMenuBarConfig.migrate(
            showModeIcon: true,
            showThermalText: false,
            showFrameRate: true,
            legacySystemEnabled: false,
            showMemoryBar: true,
            showDiskBar: true,
            showNetworkSpeed: true
        )

        #expect(config.enabledModules == [.modeIcon, .frameRate])
        #expect(config.moduleOrder == UnifiedMenuBarModule.allCases)
        #expect(!config.needsSystemResourceMonitor)
    }

    @Test func movingModulesSwapsNeighborsAndRespectsBoundaries() {
        var config = UnifiedMenuBarConfig(enabledModules: [.modeIcon])
        let originalOrder = config.moduleOrder

        config.moveModule(id: .modeIcon, direction: -1)
        config.moveModule(id: .networkSpeed, direction: 1)
        config.moveModule(id: .modeIcon, direction: 0)
        config.moveModule(id: .modeIcon, direction: Int.max)
        #expect(config.moduleOrder == originalOrder)

        config.moveModule(id: .modeIcon, direction: 1)
        #expect(config.moduleOrder == [.thermalPower, .modeIcon, .frameRate, .memoryBar, .diskBar, .networkSpeed])

        config.moveModule(id: .modeIcon, direction: -1)
        #expect(config.moduleOrder == originalOrder)
        #expect(config.enabledModules == [.modeIcon])
    }

    @Test func normalizesOrderOnInitializationAndDecoding() throws {
        let expectedOrder: [UnifiedMenuBarModule] = [
            .networkSpeed, .memoryBar, .modeIcon, .thermalPower, .frameRate, .diskBar,
        ]
        let initialized = UnifiedMenuBarConfig(moduleOrder: [.networkSpeed, .memoryBar, .networkSpeed])
        #expect(initialized.moduleOrder == expectedOrder)

        let json = Data(#"{"moduleOrder":["networkSpeed","memoryBar","networkSpeed"]}"#.utf8)
        let decoded = try JSONDecoder().decode(UnifiedMenuBarConfig.self, from: json)
        #expect(decoded.moduleOrder == expectedOrder)
        #expect(decoded.enabledModules == Set(UnifiedMenuBarModule.allCases))
    }

    @Test func partialConfigDefaultsMissingFieldsAndPreservesEmptySelection() throws {
        let decoder = JSONDecoder()
        #expect(try decoder.decode(UnifiedMenuBarConfig.self, from: Data("{}".utf8)) == .init())

        let json = Data(#"{"enabledModules":[]}"#.utf8)
        let config = try decoder.decode(UnifiedMenuBarConfig.self, from: json)
        #expect(config.moduleOrder == UnifiedMenuBarModule.allCases)
        #expect(config.enabledModules.isEmpty)
        #expect(!config.needsSystemResourceMonitor)
    }

    @Test func configRoundTripPreservesOrderAndSelection() throws {
        let config = UnifiedMenuBarConfig(moduleOrder: [.diskBar, .frameRate], enabledModules: [.frameRate])
        let encoded = try JSONEncoder().encode(config)
        #expect(try JSONDecoder().decode(UnifiedMenuBarConfig.self, from: encoded) == config)
    }
}

@Suite struct HistoryPreferencesTests {
    @Test func defaultsAndPartialJSON() throws {
        let defaults = HistoryPreferences()
        #expect(defaults.enabled)
        #expect(defaults.retentionDays == 7)
        #expect(defaults.captureProcessSnapshots)

        let decoder = JSONDecoder()
        #expect(try decoder.decode(HistoryPreferences.self, from: Data("{}".utf8)) == defaults)

        let disabled = try decoder.decode(HistoryPreferences.self, from: Data(#"{"enabled":false}"#.utf8))
        #expect(!disabled.enabled)
        #expect(disabled.retentionDays == 7)
        #expect(disabled.captureProcessSnapshots)

        let json = Data(#"{"captureProcessSnapshots":false}"#.utf8)
        let snapshotsDisabled = try decoder.decode(HistoryPreferences.self, from: json)
        #expect(snapshotsDisabled.enabled)
        #expect(snapshotsDisabled.retentionDays == 7)
        #expect(!snapshotsDisabled.captureProcessSnapshots)
    }

    @Test(arguments: [(Int.min, 7), (7, 7), (8, 14), (14, 14), (15, 30), (30, 30), (Int.max, 30)])
    func clampsRetentionOnInitializationDecodingAndAssignment(input: Int, expected: Int) throws {
        #expect(HistoryPreferences(retentionDays: input).retentionDays == expected)

        let json = Data("{\"retentionDays\":\(input)}".utf8)
        let decoded = try JSONDecoder().decode(HistoryPreferences.self, from: json)
        #expect(decoded.retentionDays == expected)

        var preferences = HistoryPreferences()
        preferences.retentionDays = input
        #expect(preferences.retentionDays == expected)
    }

    @Test func historyRoundTripPreservesPreferences() throws {
        let preferences = HistoryPreferences(enabled: false, retentionDays: 14, captureProcessSnapshots: false)
        let encoded = try JSONEncoder().encode(preferences)
        #expect(try JSONDecoder().decode(HistoryPreferences.self, from: encoded) == preferences)
    }
}
