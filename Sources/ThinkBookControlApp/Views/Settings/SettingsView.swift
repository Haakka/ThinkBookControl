import AppKit
import Carbon
import SwiftUI
import ThinkBookAppCore
import ThinkBookShared
import UniformTypeIdentifiers

private enum SettingsCategory: String, CaseIterable, Identifiable {
    case appearanceAndMenuBar
    case powerAndAutomation
    case hotkeysAndHud
    case dataAndHistory
    case aboutAndPermissions

    var id: String { rawValue }

    var title: String {
        switch self {
        case .appearanceAndMenuBar: "外观与菜单栏"
        case .powerAndAutomation: "供电与自动化"
        case .hotkeysAndHud: "快捷键与 HUD"
        case .dataAndHistory: "数据与历史"
        case .aboutAndPermissions: "关于与权限"
        }
    }

    var icon: String {
        switch self {
        case .appearanceAndMenuBar: "paintbrush.pointed.fill"
        case .powerAndAutomation: "bolt.shield.fill"
        case .hotkeysAndHud: "command.square.fill"
        case .dataAndHistory: "externaldrive.fill.badge.timemachine"
        case .aboutAndPermissions: "info.circle.fill"
        }
    }

    var subtitle: String {
        switch self {
        case .appearanceAndMenuBar: "全局主题 · 单状态栏模块排序 · 指标显示格式"
        case .powerAndAutomation: "AC/电池切档 · CPU+GPU 协作联动 · 刷新率 · 登录启动"
        case .hotkeysAndHud: "系统级热键绑定 · 屏幕轻量 HUD 提示"
        case .dataAndHistory: "SQLite WAL 保留天数 · 异常快照 · CSV/JSON 导出"
        case .aboutAndPermissions: "版本信息 · 硬件指纹 · 守护连接与系统权限"
        }
    }

    func badgeColor(_ scheme: ColorScheme) -> Color {
        switch self {
        case .appearanceAndMenuBar: TBColor.rgb(0, 122, 255)
        case .powerAndAutomation: TBSubsystem.gpu.color(scheme)
        case .hotkeysAndHud: TBSubsystem.network.color(scheme)
        case .dataAndHistory: TBSubsystem.power.color(scheme)
        case .aboutAndPermissions: TBColor.rgb(100, 116, 139)
        }
    }
}

struct SettingsView: View {
    @Bindable var store: ControlCenterStore
    @Environment(\.colorScheme) private var colorScheme

    @State private var selectedCategory: SettingsCategory = .appearanceAndMenuBar
    @State private var recordingAction: HotkeyAction?
    @State private var dbSizeBytes: UInt64 = 0
    @State private var historyActionMessage: String?
    @State private var showClearHistoryConfirm = false
    @State private var showResetDefaultsConfirm = false

    var body: some View {
        HStack(spacing: 0) {
            categorySidebar
            Rectangle()
                .fill(TBColor.border(colorScheme))
                .frame(width: 1)
            detailPane
        }
        .task {
            dbSizeBytes = await store.historyDatabaseSizeBytes()
        }
        .alert("清空所有历史数据？", isPresented: $showClearHistoryConfirm) {
            Button("取消", role: .cancel) {}
            Button("确认清空", role: .destructive) {
                Task {
                    do {
                        try await store.clearHistory()
                        dbSizeBytes = await store.historyDatabaseSizeBytes()
                        historyActionMessage = "已清空全部历史采样与事件记录。"
                    } catch {
                        historyActionMessage = "清空失败：\(error.localizedDescription)"
                    }
                }
            }
        } message: {
            Text("此操作将永久删除本地 history.db 中的 5 秒遥测采样、事件时间轴及 Top 5 进程快照，且无法恢复。")
        }
        .alert("恢复全部默认设置？", isPresented: $showResetDefaultsConfirm) {
            Button("取消", role: .cancel) {}
            Button("恢复默认", role: .destructive) {
                store.preferences.resetToDefaults()
            }
        } message: {
            Text("将重置主题外观、统一菜单栏模块排序、供电自动化策略、快捷键与历史保留配置。")
        }
    }

    // MARK: - Left Category Sidebar (188pt)

    private var categorySidebar: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("系统设置")
                .font(TBFont.sectionTitle)
                .foregroundStyle(TBColor.textPrimary(colorScheme))
                .padding(.horizontal, 12)
                .padding(.top, 18)
                .padding(.bottom, 6)

            ForEach(SettingsCategory.allCases) { category in
                let isSelected = selectedCategory == category
                Button {
                    selectedCategory = category
                } label: {
                    HStack(spacing: 10) {
                        TBIconBadge(
                            symbol: category.icon,
                            color: category.badgeColor(colorScheme),
                            size: 24,
                            cornerRadius: 6
                        )
                        Text(category.title)
                            .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(TBColor.textPrimary(colorScheme))
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        isSelected ? category.badgeColor(colorScheme).opacity(colorScheme == .dark ? 0.18 : 0.12) : Color.clear,
                        in: RoundedRectangle(cornerRadius: TBRadius.nested, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
            }

            Spacer()
        }
        .padding(.horizontal, 10)
        .frame(width: 188)
        .background(TBColor.sidebar(colorScheme))
    }

    // MARK: - Right Detail Form

    private var detailPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: TBSpacing.section) {
                TBPageHeader(
                    title: selectedCategory.title,
                    subtitle: selectedCategory.subtitle
                ) {
                    EmptyView()
                }

                switch selectedCategory {
                case .appearanceAndMenuBar:
                    appearanceAndMenuBarContent
                case .powerAndAutomation:
                    powerAndAutomationContent
                case .hotkeysAndHud:
                    hotkeysAndHudContent
                case .dataAndHistory:
                    dataAndHistoryContent
                case .aboutAndPermissions:
                    aboutAndPermissionsContent
                }
            }
            .padding(TBSpacing.page)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(TBColor.canvas(colorScheme))
    }

    // MARK: - 1. 外观与菜单栏

    @ViewBuilder
    private var appearanceAndMenuBarContent: some View {
        let appearanceColor = selectedCategory.badgeColor(colorScheme)
        let order = store.preferences.unifiedMenuBar.moduleOrder

        TBSettingsGroup(title: "外观与主题") {
            TBSettingsRow(
                icon: store.preferences.appearanceMode.icon,
                badgeColor: appearanceColor,
                title: "界面外观模式",
                subtitle: "浅色 / 暗黑 / 跟随系统，零全局模糊高帧率合成",
                showDivider: false
            ) {
                TBSegmentedPill(
                    options: AppAppearanceMode.allCases,
                    selection: $store.preferences.appearanceMode,
                    horizontalPadding: 10,
                    verticalPadding: 5
                ) { item, isSelected in
                    Label(item.shortTitle, systemImage: item.icon)
                        .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                }
                .frame(width: 240)
            }
        }

        TBSettingsGroup(title: "统一单图标菜单栏实时预览") {
            unifiedMenuBarPreviewRow
        }

        TBSettingsGroup(title: "菜单栏模块开关与排序（按需唤醒系统采样器）") {
            ForEach(Array(order.enumerated()), id: \.element.id) { index, module in
                let isEnabled = store.preferences.unifiedMenuBar.enabledModules.contains(module)
                TBSettingsRow(
                    icon: module.symbolName,
                    badgeColor: isEnabled ? TBSubsystem.cpu.color(colorScheme) : .gray,
                    title: module.displayName,
                    subtitle: moduleSubtitle(module),
                    showDivider: index < order.count - 1
                ) {
                    HStack(spacing: 8) {
                        Button {
                            store.preferences.unifiedMenuBar.moveModule(id: module, direction: -1)
                        } label: {
                            Image(systemName: "chevron.up")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(index == 0)

                        Button {
                            store.preferences.unifiedMenuBar.moveModule(id: module, direction: 1)
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(index == order.count - 1)

                        Toggle(
                            "",
                            isOn: Binding(
                                get: { store.preferences.unifiedMenuBar.enabledModules.contains(module) },
                                set: { store.preferences.unifiedMenuBar.setModule(module, enabled: $0) }
                            )
                        )
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }
                }
            }
        }

        TBSettingsGroup(title: "热工指标、帧率与网络附加项") {
            TBSettingsRow(icon: "thermometer", badgeColor: .red, title: "显示 CPU / GPU 温度") {
                HStack(spacing: 12) {
                    Toggle("CPU", isOn: $store.preferences.menuBar.showCpuTemp)
                    Toggle("GPU", isOn: $store.preferences.menuBar.showGpuTemp)
                }
                .font(TBFont.body)
            }

            TBSettingsRow(icon: "bolt.fill", badgeColor: TBSubsystem.power.color(colorScheme), title: "功耗显示格式") {
                Picker("", selection: $store.preferences.menuBar.powerFormat) {
                    ForEach(MenuBarPowerFormat.allCases) { fmt in
                        Text(fmt.title).tag(fmt)
                    }
                }
                .labelsHidden()
                .frame(width: 240)
            }

            TBSettingsRow(icon: "wind", badgeColor: TBSubsystem.disk.color(colorScheme), title: "风扇转速格式") {
                Picker("", selection: $store.preferences.menuBar.fanFormat) {
                    ForEach(MenuBarFanFormat.allCases, id: \.self) { fmt in
                        Text(fmt.title).tag(fmt)
                    }
                }
                .labelsHidden()
                .frame(width: 240)
            }

            TBSettingsRow(
                icon: "speedometer",
                badgeColor: TBSubsystem.gpu.color(colorScheme),
                title: "实时帧率模式",
                subtitle: store.preferences.menuBar.frameRateMode.shortHint
            ) {
                HStack(spacing: 8) {
                    if store.preferences.menuBar.frameRateMode == .perDisplayFps,
                       !store.frameRateState.usesSinglePanelCounter(for: store.displayState.displays),
                       !store.frameRateState.screenCapturePermissionGranted {
                        Button("授予权限") {
                            store.requestScreenCaptureForPerDisplayFps()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .tint(.orange)
                    }
                    Picker("", selection: $store.preferences.menuBar.frameRateMode) {
                        ForEach(MenuBarFrameRateMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 210)
                }
            }

            TBSettingsRow(icon: "tag.fill", badgeColor: TBSubsystem.network.color(colorScheme), title: "状态栏标签与健康告警") {
                HStack(spacing: 14) {
                    Toggle("GPU P-State", isOn: $store.preferences.menuBar.showGpuPState)
                    Toggle("协作状态", isOn: $store.preferences.menuBar.showCooperativeTag)
                    Toggle("告警图标", isOn: $store.preferences.menuBar.showHealthAlert)
                }
                .font(TBFont.body)
            }

            TBSettingsRow(
                icon: "globe",
                badgeColor: TBSubsystem.network.color(colorScheme),
                title: "网络面板显示公网 IP 与国家/地区",
                showDivider: false
            ) {
                Toggle("", isOn: $store.preferences.systemMenuBar.fetchPublicIP)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
        }
    }

    private var unifiedMenuBarPreviewRow: some View {
        let appearance = ThinkBookTheme.appearance(for: store.activeProfile)
        let enabled = store.preferences.unifiedMenuBar.enabledModules
        let showHealthWarn = store.preferences.menuBar.showHealthAlert && store.hasHealthWarning
        let thermalText = store.menuBarThermalPowerText
        let sys = store.systemResources

        return HStack(spacing: 12) {
            Text("当前预览")
                .font(TBFont.body)
                .foregroundStyle(TBColor.textSecondary(colorScheme))

            Spacer()

            HStack(spacing: 7) {
                ForEach(store.preferences.unifiedMenuBar.moduleOrder) { mod in
                    if enabled.contains(mod) {
                        switch mod {
                        case .modeIcon:
                            Image(systemName: showHealthWarn ? "exclamationmark.triangle.fill" : appearance.icon)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(showHealthWarn ? .orange : appearance.accent)
                        case .thermalPower:
                            if !thermalText.isEmpty {
                                Text(thermalText)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .monospacedDigit()
                            }
                        case .frameRate:
                            if let fps = store.frameRateState.formattedMenuBarText(
                                mode: store.preferences.menuBar.frameRateMode,
                                displayState: store.displayState
                            ) {
                                Text(fps)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .monospacedDigit()
                                    .foregroundStyle(TBColor.textSecondary(colorScheme))
                            }
                        case .memoryBar:
                            Text("MEM \(ThinkBookTheme.plainInt(sys.memory.usedPercentInt))%")
                                .font(.system(size: 10.5, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(TBSubsystem.memory.color(colorScheme))
                        case .diskBar:
                            Text("DSK \(ThinkBookTheme.plainInt(sys.disk.usedPercentInt))%")
                                .font(.system(size: 10.5, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(TBSubsystem.disk.color(colorScheme))
                        case .networkSpeed:
                            Text("↑\(SystemResourceFormatter.rate(sys.network.uploadBytesPerSec, compactZero: true)) ↓\(SystemResourceFormatter.rate(sys.network.downloadBytesPerSec, compactZero: true))")
                                .font(.system(size: 10.5, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(TBSubsystem.network.color(colorScheme))
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(TBColor.inset(colorScheme), in: Capsule(style: .continuous))
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(TBColor.border(colorScheme), lineWidth: 0.75)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    // MARK: - 2. 供电与自动化

    @ViewBuilder
    private var powerAndAutomationContent: some View {
        let display = store.displayState
        let lowRates = display.distinctRatesHz.filter { $0 <= 120 }
        let batteryRateOptions = lowRates.isEmpty ? [60, 120] : lowRates
        let highRates = display.distinctRatesHz.filter { $0 >= 120 }
        let acRateOptions = highRates.isEmpty ? [240] : highRates

        TBSettingsGroup(title: "电源状态自动切档（当前：\(store.powerSource.title)）") {
            TBSettingsRow(
                icon: store.powerSource.icon,
                badgeColor: store.powerSource == .ac ? TBSubsystem.gpu.color(colorScheme) : TBSubsystem.power.color(colorScheme),
                title: "插拔电源时自动切换场景档位",
                subtitle: "1.5 秒防抖 · 忽略伪 60W 适配器瞬态值"
            ) {
                Toggle("", isOn: $store.preferences.autoSwitchOnPowerChange)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }

            TBSettingsRow(icon: "powerplug.fill", badgeColor: TBSubsystem.gpu.color(colorScheme), title: "插电 (AC) 默认档位") {
                Picker("", selection: $store.preferences.acProfileID) {
                    ForEach(store.managedProfiles) { profile in
                        Text(ThinkBookTheme.appearance(for: profile).title).tag(profile.id)
                    }
                }
                .labelsHidden()
                .frame(width: 160)
                .disabled(!store.preferences.autoSwitchOnPowerChange)
            }

            TBSettingsRow(
                icon: "battery.75percent",
                badgeColor: TBSubsystem.power.color(colorScheme),
                title: "电池供电默认档位",
                showDivider: false
            ) {
                Picker("", selection: $store.preferences.batteryProfileID) {
                    ForEach(store.managedProfiles) { profile in
                        Text(ThinkBookTheme.appearance(for: profile).title).tag(profile.id)
                    }
                }
                .labelsHidden()
                .frame(width: 160)
                .disabled(!store.preferences.autoSwitchOnPowerChange)
            }
        }

        TBSettingsGroup(title: "CPU+GPU 协作调功联动") {
            TBSettingsRow(
                icon: "arrow.triangle.2.circlepath",
                badgeColor: TBSubsystem.network.color(colorScheme),
                title: "插拔电源自动切换协作模式"
            ) {
                Toggle("", isOn: $store.preferences.autoCooperativeOnPowerChange)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }

            TBSettingsRow(icon: "powerplug.fill", badgeColor: TBSubsystem.gpu.color(colorScheme), title: "插电 (AC) 时启用协作") {
                Toggle("", isOn: $store.preferences.acCooperativeEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .disabled(!store.preferences.autoCooperativeOnPowerChange)
            }

            TBSettingsRow(
                icon: "battery.50percent",
                badgeColor: TBSubsystem.power.color(colorScheme),
                title: "电池供电时启用协作",
                showDivider: false
            ) {
                Toggle("", isOn: $store.preferences.batteryCooperativeEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .disabled(!store.preferences.autoCooperativeOnPowerChange)
            }
        }

        TBSettingsGroup(title: "屏幕刷新率自动化（当前内建屏：\(display.resolutionLabel) @ \(ThinkBookTheme.plainInt(display.currentRoundedHz)) Hz）") {
            TBSettingsRow(
                icon: "display",
                badgeColor: TBSubsystem.disk.color(colorScheme),
                title: "离电自动降频、插电恢复高刷",
                subtitle: "CoreGraphics sameSize 同尺寸严格匹配，锁定 HiDPI 原生分辨率"
            ) {
                Toggle("", isOn: $store.preferences.autoSwitchRefreshRateOnBattery)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }

            TBSettingsRow(icon: "battery.25", badgeColor: TBSubsystem.power.color(colorScheme), title: "电池目标刷新率") {
                Picker("", selection: $store.preferences.batteryRefreshHz) {
                    ForEach(batteryRateOptions, id: \.self) { hz in
                        Text("\(ThinkBookTheme.plainInt(hz)) Hz").tag(hz)
                    }
                }
                .labelsHidden()
                .frame(width: 120)
                .disabled(!store.preferences.autoSwitchRefreshRateOnBattery)
            }

            TBSettingsRow(icon: "bolt.circle.fill", badgeColor: TBSubsystem.cpu.color(colorScheme), title: "插电恢复刷新率") {
                Picker("", selection: $store.preferences.acRefreshHz) {
                    ForEach(acRateOptions, id: \.self) { hz in
                        Text("\(ThinkBookTheme.plainInt(hz)) Hz").tag(hz)
                    }
                }
                .labelsHidden()
                .frame(width: 120)
                .disabled(!store.preferences.autoSwitchRefreshRateOnBattery)
            }

            TBSettingsRow(
                icon: "slider.horizontal.below.rectangle",
                badgeColor: TBSubsystem.disk.color(colorScheme),
                title: "内建屏手动测试切换",
                subtitle: display.lastError,
                showDivider: !display.externalDisplays.isEmpty
            ) {
                HStack(spacing: 6) {
                    ForEach(display.distinctRatesHz.isEmpty ? [60, 120, 240] : display.distinctRatesHz, id: \.self) { hz in
                        Button("\(ThinkBookTheme.plainInt(hz)) Hz") {
                            store.setDisplayRefreshRate(hz: hz, showHUD: true)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .tint(hz == display.currentRoundedHz ? .teal : .secondary)
                        .disabled(!display.builtinDisplayAvailable)
                    }
                }
            }

            ForEach(Array(display.externalDisplays.enumerated()), id: \.element.id) { index, ext in
                TBSettingsRow(
                    icon: "display.2",
                    badgeColor: TBSubsystem.disk.color(colorScheme),
                    title: "\(ext.shortName) (\(ext.resolutionLabel))",
                    subtitle: "当前 \(ThinkBookTheme.plainInt(ext.roundedHz)) Hz",
                    showDivider: index < display.externalDisplays.count - 1
                ) {
                    HStack(spacing: 6) {
                        ForEach(ext.distinctRatesHz, id: \.self) { hz in
                            Button("\(ThinkBookTheme.plainInt(hz)) Hz") {
                                store.setDisplayRefreshRate(hz: hz, displayID: ext.id, showHUD: true)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .tint(hz == ext.roundedHz ? .teal : .secondary)
                        }
                    }
                }
            }
        }

        TBSettingsGroup(title: "系统启动") {
            TBSettingsRow(
                icon: "power.circle.fill",
                badgeColor: store.loginItemStatus == .enabled ? TBSubsystem.gpu.color(colorScheme) : .gray,
                title: "登录时自动启动 ThinkBook Control",
                subtitle: store.loginItemError ?? "通过 macOS 原生 SMAppService 注册（\(store.loginItemStatus.title)）",
                showDivider: false
            ) {
                Toggle(
                    "",
                    isOn: Binding(
                        get: { store.loginItemStatus == .enabled },
                        set: { store.toggleLaunchAtLogin($0) }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
            }
        }
    }

    // MARK: - 3. 快捷键与 HUD

    @ViewBuilder
    private var hotkeysAndHudContent: some View {
        TBSettingsGroup(title: "快捷键与视觉反馈") {
            TBSettingsRow(
                icon: "keyboard.fill",
                badgeColor: selectedCategory.badgeColor(colorScheme),
                title: "启用系统级全局快捷键",
                subtitle: "注册 Carbon RegisterEventHotKey"
            ) {
                Toggle("", isOn: $store.preferences.hotkeysEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }

            TBSettingsRow(
                icon: "sparkles.rectangle.stack.fill",
                badgeColor: selectedCategory.badgeColor(colorScheme),
                title: "切档与涡轮触发时显示屏幕 HUD",
                showDivider: false
            ) {
                HStack(spacing: 8) {
                    Button("测试 HUD") {
                        store.testHUD()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("恢复默认热键") {
                        store.resetDefaultHotkeys()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Toggle("", isOn: $store.preferences.hudEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
            }
        }

        TBSettingsGroup(title: "动作按键绑定") {
            ForEach(Array(HotkeyAction.allCases.enumerated()), id: \.element.id) { index, action in
                TBSettingsRow(
                    icon: hotkeyIcon(for: action),
                    badgeColor: hotkeyTint(for: action),
                    title: action.title,
                    subtitle: store.hotkeyErrors[action],
                    showDivider: index < HotkeyAction.allCases.count - 1
                ) {
                    HotkeyRecorderButton(
                        shortcut: store.preferences.shortcut(for: action),
                        isRecording: recordingAction == action,
                        onStartRecording: { recordingAction = action },
                        onFinishRecording: { newShortcut in
                            recordingAction = nil
                            if let newShortcut {
                                store.preferences.setShortcut(newShortcut, for: action)
                            }
                        }
                    )
                    .disabled(!store.preferences.hotkeysEnabled)
                }
            }
        }
    }

    // MARK: - 4. 数据与历史

    @ViewBuilder
    private var dataAndHistoryContent: some View {
        TBSettingsGroup(title: "SQLite WAL 历史遥测引擎") {
            TBSettingsRow(
                icon: "waveform.path.ecg.rectangle.fill",
                badgeColor: selectedCategory.badgeColor(colorScheme),
                title: "开启本地历史趋势记录",
                subtitle: "每 5 秒聚合平均值、每 30 秒批量落盘，异常发生时立即冲洗"
            ) {
                Toggle("", isOn: $store.preferences.history.enabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }

            TBSettingsRow(
                icon: "calendar.badge.clock",
                badgeColor: selectedCategory.badgeColor(colorScheme),
                title: "遥测曲线保留天数",
                subtitle: "自动按小时清理过期记录并回收数据库空间"
            ) {
                Picker("", selection: $store.preferences.history.retentionDays) {
                    Text("7 天").tag(7)
                    Text("14 天").tag(14)
                    Text("30 天").tag(30)
                }
                .labelsHidden()
                .frame(width: 110)
            }

            TBSettingsRow(
                icon: "list.number",
                badgeColor: TBSubsystem.gpu.color(colorScheme),
                title: "异常时刻捕获 Top 5 进程快照",
                subtitle: "仅在高温/熔断/限频/风扇突升/内存高压瞬间按需扫描，平时零开销",
                showDivider: false
            ) {
                Toggle("", isOn: $store.preferences.history.captureProcessSnapshots)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
        }

        TBSettingsGroup(title: "存储占用与数据管理") {
            TBSettingsRow(
                icon: "internaldrive.fill",
                badgeColor: TBSubsystem.disk.color(colorScheme),
                title: "本地数据库大小",
                subtitle: "~/Library/Application Support/ThinkBookControl/history.db（含 WAL）"
            ) {
                HStack(spacing: 10) {
                    Text(SystemResourceFormatter.memorySize(dbSizeBytes))
                        .font(.system(size: 13, weight: .semibold))
                        .monospacedDigit()
                    Button("刷新") {
                        Task { dbSizeBytes = await store.historyDatabaseSizeBytes() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            TBSettingsRow(
                icon: "square.and.arrow.up.fill",
                badgeColor: TBSubsystem.cpu.color(colorScheme),
                title: "导出全部历史记录",
                subtitle: historyActionMessage
            ) {
                HStack(spacing: 8) {
                    Button("导出 CSV...") {
                        exportHistory(asJSON: false)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("导出 JSON...") {
                        exportHistory(asJSON: true)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            TBSettingsRow(
                icon: "trash.fill",
                badgeColor: .red,
                title: "清空全部历史数据",
                subtitle: "删除 5 秒遥测、异常事件与进程快照并执行 VACUUM",
                showDivider: false
            ) {
                Button("清空历史数据", role: .destructive) {
                    showClearHistoryConfirm = true
                }
                .buttonStyle(.bordered)
                .tint(.red)
                .controlSize(.small)
            }
        }
    }

    // MARK: - 5. 关于与权限

    @ViewBuilder
    private var aboutAndPermissionsContent: some View {
        TBSettingsGroup(title: "版本与硬件平台") {
            TBSettingsRow(
                icon: "macbook.gen2",
                badgeColor: TBSubsystem.cpu.color(colorScheme),
                title: "ThinkBook Control v2.0.0",
                subtitle: "Lenovo ThinkBook 16p Gen 6 · AMD Ryzen 9 9955HX · NVIDIA RTX 5060 Laptop"
            ) {
                Text("120/240Hz")
                    .font(.system(size: 11.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(TBColor.textSecondary(colorScheme))
            }

            TBSettingsRow(
                icon: "antenna.radiowaves.left.and.right",
                badgeColor: store.isConnected ? TBSubsystem.gpu.color(colorScheme) : .orange,
                title: "守护进程 thinkbook-controld",
                subtitle: store.connectionDetail,
                showDivider: false
            ) {
                HStack(spacing: 8) {
                    if !store.isConnected {
                        TBStatusPill(store.connectionState.label, color: .orange, compact: true)
                    }
                    Button("重新连接") {
                        store.reconnect()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }

        TBSettingsGroup(title: "系统权限与重置") {
            TBSettingsRow(
                icon: "rectangle.dashed.badge.record",
                badgeColor: store.frameRateState.screenCapturePermissionGranted ? TBSubsystem.gpu.color(colorScheme) : TBSubsystem.power.color(colorScheme),
                title: "屏幕录制权限（分屏 FPS 采集）",
                subtitle: store.frameRateState.screenCapturePermissionGranted
                    ? "已授权 · 支持 ScreenCaptureKit 分屏帧率监测"
                    : "未授权 · 硬件刷新率切换与全局核心功能不受影响"
            ) {
                if store.frameRateState.screenCapturePermissionGranted {
                    Text("已授权")
                        .font(TBFont.caption)
                        .foregroundStyle(TBSubsystem.gpu.color(colorScheme))
                } else {
                    Button("请求权限") {
                        store.requestScreenCaptureForPerDisplayFps()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(.orange)
                }
            }

            TBSettingsRow(
                icon: "arrow.counterclockwise.circle.fill",
                badgeColor: .red,
                title: "恢复全部默认偏好设置",
                subtitle: "不影响已记录的历史数据库文件",
                showDivider: false
            ) {
                Button("恢复默认设置", role: .destructive) {
                    showResetDefaultsConfirm = true
                }
                .buttonStyle(.bordered)
                .tint(.red)
                .controlSize(.small)
            }
        }
    }

    // MARK: - Helpers

    private func moduleSubtitle(_ module: UnifiedMenuBarModule) -> String {
        switch module {
        case .modeIcon: "当前场景档案图标（健康异常时切换为告警符号）"
        case .thermalPower: "CPU/GPU 温度、整机或分路功耗、风扇转速"
        case .frameRate: "当前硬件刷新率或屏幕录制实时 FPS"
        case .memoryBar: "实时物理内存占用柱（唤醒内存采样）"
        case .diskBar: "系统卷容量与读写吞吐（唤醒磁盘采样）"
        case .networkSpeed: "双行实时上传/下载网速（唤醒网络采样）"
        }
    }

    private func hotkeyIcon(for action: HotkeyAction) -> String {
        switch action {
        case .eco: "leaf.fill"
        case .office: "laptopcomputer"
        case .smart: "gauge.with.dots.needle.50percent"
        case .beast: "flame.fill"
        case .turboBlast: "wind"
        case .toggleCooperative: "arrow.triangle.2.circlepath"
        }
    }

    private func hotkeyTint(for action: HotkeyAction) -> Color {
        switch action {
        case .eco: .green
        case .office: .blue
        case .smart: .indigo
        case .beast: .orange
        case .turboBlast: .cyan
        case .toggleCooperative: .indigo
        }
    }

    private func exportHistory(asJSON: Bool) {
        let panel = NSSavePanel()
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        panel.nameFieldStringValue = "ThinkBook-History-\(stamp).\(asJSON ? "json" : "csv")"
        panel.allowedContentTypes = [asJSON ? .json : .commaSeparatedText]
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let from = Date(timeIntervalSince1970: 0)
        let to = Date()
        Task {
            do {
                if asJSON {
                    try await store.exportHistoryJSON(from: from, to: to, to: destination)
                } else {
                    try await store.exportHistoryCSV(from: from, to: to, to: destination)
                }
                historyActionMessage = "已导出至 \(destination.lastPathComponent)"
                dbSizeBytes = await store.historyDatabaseSizeBytes()
            } catch {
                historyActionMessage = "导出失败：\(error.localizedDescription)"
            }
        }
    }
}

// MARK: - Hotkey Recorder Button

private struct HotkeyRecorderButton: View {
    let shortcut: HotkeyShortcut
    let isRecording: Bool
    let onStartRecording: () -> Void
    let onFinishRecording: (HotkeyShortcut?) -> Void

    @State private var monitor: Any?

    var body: some View {
        Button {
            if isRecording {
                stopMonitoring(result: nil)
            } else {
                startMonitoring()
            }
        } label: {
            Text(isRecording ? "请按下组合键 (Esc 取消)" : shortcut.displayString)
                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .frame(minWidth: 110)
        }
        .buttonStyle(.bordered)
        .tint(isRecording ? .indigo : .secondary)
        .onDisappear {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }
    }

    private func startMonitoring() {
        onStartRecording()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(kVK_Escape) {
                stopMonitoring(result: nil)
                return nil
            }
            let flags = event.modifierFlags.intersection([.control, .option, .shift, .command])
            guard !flags.isEmpty else {
                NSSound.beep()
                return nil
            }
            let carbonMods = HotkeyShortcut.carbonModifiers(from: flags.rawValue)
            let recorded = HotkeyShortcut(keyCode: UInt32(event.keyCode), modifiers: carbonMods)
            stopMonitoring(result: recorded)
            return nil
        }
    }

    private func stopMonitoring(result: HotkeyShortcut?) {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        onFinishRecording(result)
    }
}
