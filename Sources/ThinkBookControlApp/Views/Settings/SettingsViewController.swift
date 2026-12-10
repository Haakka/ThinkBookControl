import AppKit
import Carbon
import ThinkBookAppCore
import ThinkBookShared

private enum TBSettingsCategory: Int, CaseIterable {
    case appearanceAndMenuBar = 0
    case powerAndAutomation
    case hotkeysAndHud
    case aboutAndPermissions

    var title: String {
        switch self {
        case .appearanceAndMenuBar: return "外观与菜单栏"
        case .powerAndAutomation: return "供电与自动化"
        case .hotkeysAndHud: return "快捷键与 HUD"
        case .aboutAndPermissions: return "关于与权限"
        }
    }

    var icon: String {
        switch self {
        case .appearanceAndMenuBar: return "paintbrush.pointed.fill"
        case .powerAndAutomation: return "bolt.shield.fill"
        case .hotkeysAndHud: return "command.square.fill"
        case .aboutAndPermissions: return "info.circle.fill"
        }
    }

    var subtitle: String {
        switch self {
        case .appearanceAndMenuBar: return "全局主题 · 单状态栏模块排序 · 指标显示格式"
        case .powerAndAutomation: return "AC/电池切档 · CPU+GPU 协作联动 · 刷新率 · 登录启动"
        case .hotkeysAndHud: return "系统级热键绑定 · 屏幕轻量 HUD 提示"
        case .aboutAndPermissions: return "版本信息 · 硬件指纹 · 守护连接与系统权限"
        }
    }

    var badgeColor: NSColor {
        switch self {
        case .appearanceAndMenuBar: return TBAppKitColor.rgb(0, 122, 255)
        case .powerAndAutomation: return TBAppKitColor.gpuAccent
        case .hotkeysAndHud: return TBAppKitColor.indigo
        case .aboutAndPermissions: return TBAppKitColor.rgb(100, 116, 139)
        }
    }
}

@MainActor
final class SettingsViewController: NSViewController {
    private let store: ControlCenterStore
    private var selectedCategory: TBSettingsCategory = .appearanceAndMenuBar
    private var recordingAction: HotkeyAction?

    private let rootView = TBAppearanceRootView()
    private let sidebarView = NSView()
    private let dividerView = NSView()
    private let detailScrollView = NSScrollView()
    private let detailDocView = TBFlippedView()
    private let detailContentStack = NSStackView()
    private var liveScrollGuard: TBLiveScrollGuard?

    private var sidebarRows: [TBSettingsCategory: TBSettingsSidebarItemView] = [:]
    private let pageTitleLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.pageTitle)
    private let pageSubtitleLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.pageSubtitle, color: TBAppKitColor.textSecondary)
    private let categoryBodyStack = NSStackView()

    private struct SettingsStructureKey: Equatable {
        let category: TBSettingsCategory
        let preferences: AppPreferences
        let powerSource: PowerSourceKind?
        let displayState: DisplayRefreshState?
        let loginItemStatus: LoginItemStatusKind?
        let loginItemError: String?
        let profileCount: Int
        let hotkeyErrors: [HotkeyAction: String]
        let recordingAction: HotkeyAction?
        let connectionState: DaemonConnectionState?
        let connectionDetail: String?
        let screenCaptureGranted: Bool
    }

    private var lastRenderedStructureKey: SettingsStructureKey?
    private weak var livePreviewRowStack: NSStackView?
    private var previewModeIconView: NSImageView?
    private var previewThermalLabel: NSTextField?
    private var previewFpsLabel: NSTextField?
    private var previewMemLabel: NSTextField?
    private var previewDiskLabel: NSTextField?
    private var previewNetLabel: NSTextField?
    private var lastPreviewModeIconKey: String = ""
    private var lastPreviewContentKey: String = ""

    init(store: ControlCenterStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        rootView.wantsLayer = true
        rootView.onAppearanceChanged = { [weak self] in
            self?.refreshAppearance()
        }
        view = rootView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        buildUI()
        refreshAppearance()
        rebuildDetailPane(force: true)
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        store.addObserver(self) { [weak self] in
            self?.rebuildDetailPane(force: false)
        }
        rebuildDetailPane(force: false)
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        store.removeObserver(self)
    }

    private func buildUI() {
        sidebarView.wantsLayer = true
        sidebarView.translatesAutoresizingMaskIntoConstraints = false
        dividerView.wantsLayer = true
        dividerView.translatesAutoresizingMaskIntoConstraints = false
        TBAppKitTheme.configureSmoothScrollView(detailScrollView, documentView: detailDocView)
        liveScrollGuard = TBLiveScrollGuard(scrollView: detailScrollView) { [weak self] in
            self?.rebuildDetailPane(force: false)
        }

        view.addSubview(sidebarView)
        view.addSubview(dividerView)
        view.addSubview(detailScrollView)

        NSLayoutConstraint.activate([
            sidebarView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            sidebarView.topAnchor.constraint(equalTo: view.topAnchor),
            sidebarView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            sidebarView.widthAnchor.constraint(equalToConstant: 188),

            dividerView.leadingAnchor.constraint(equalTo: sidebarView.trailingAnchor),
            dividerView.topAnchor.constraint(equalTo: view.topAnchor),
            dividerView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            dividerView.widthAnchor.constraint(equalToConstant: 1),

            detailScrollView.leadingAnchor.constraint(equalTo: dividerView.trailingAnchor),
            detailScrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            detailScrollView.topAnchor.constraint(equalTo: view.topAnchor),
            detailScrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            detailDocView.widthAnchor.constraint(equalTo: detailScrollView.contentView.widthAnchor),
        ])

        // Sidebar
        let sideStack = NSStackView()
        sideStack.orientation = .vertical
        sideStack.alignment = .leading
        sideStack.spacing = 6
        sideStack.translatesAutoresizingMaskIntoConstraints = false
        sidebarView.addSubview(sideStack)
        NSLayoutConstraint.activate([
            sideStack.leadingAnchor.constraint(equalTo: sidebarView.leadingAnchor, constant: 10),
            sideStack.trailingAnchor.constraint(equalTo: sidebarView.trailingAnchor, constant: -10),
            sideStack.topAnchor.constraint(equalTo: sidebarView.topAnchor, constant: 18),
        ])

        let sTitle = TBAppKitTheme.makeLabel("系统设置", font: TBAppKitFont.sectionTitle)
        let titleWrap = NSView()
        titleWrap.translatesAutoresizingMaskIntoConstraints = false
        titleWrap.addSubview(sTitle)
        NSLayoutConstraint.activate([
            sTitle.leadingAnchor.constraint(equalTo: titleWrap.leadingAnchor, constant: 8),
            sTitle.topAnchor.constraint(equalTo: titleWrap.topAnchor),
            sTitle.bottomAnchor.constraint(equalTo: titleWrap.bottomAnchor, constant: -6),
        ])
        sideStack.addArrangedSubview(titleWrap)

        for cat in TBSettingsCategory.allCases {
            let item = TBSettingsSidebarItemView(category: cat) { [weak self] in
                self?.selectedCategory = cat
                self?.recordingAction = nil
                self?.refreshSidebarSelection()
                self?.rebuildDetailPane(force: true)
            }
            sidebarRows[cat] = item
            sideStack.addArrangedSubview(item)
            item.widthAnchor.constraint(equalTo: sideStack.widthAnchor).isActive = true
        }
        refreshSidebarSelection()

        // Detail Stack
        detailContentStack.orientation = .vertical
        detailContentStack.alignment = .leading
        detailContentStack.spacing = TBAppKitSpacing.section
        detailContentStack.translatesAutoresizingMaskIntoConstraints = false
        detailDocView.addSubview(detailContentStack)
        NSLayoutConstraint.activate([
            detailContentStack.leadingAnchor.constraint(equalTo: detailDocView.leadingAnchor, constant: TBAppKitSpacing.page),
            detailContentStack.trailingAnchor.constraint(equalTo: detailDocView.trailingAnchor, constant: -TBAppKitSpacing.page),
            detailContentStack.topAnchor.constraint(equalTo: detailDocView.topAnchor, constant: TBAppKitSpacing.page),
            detailContentStack.bottomAnchor.constraint(equalTo: detailDocView.bottomAnchor, constant: -TBAppKitSpacing.page),
        ])

        let hdr = NSStackView(views: [pageTitleLabel, pageSubtitleLabel])
        hdr.orientation = .vertical
        hdr.alignment = .leading
        hdr.spacing = 2
        detailContentStack.addArrangedSubview(hdr)

        categoryBodyStack.orientation = .vertical
        categoryBodyStack.alignment = .leading
        categoryBodyStack.spacing = TBAppKitSpacing.section
        detailContentStack.addArrangedSubview(categoryBodyStack)
        categoryBodyStack.widthAnchor.constraint(equalTo: detailContentStack.widthAnchor).isActive = true
    }

    private func refreshSidebarSelection() {
        for (cat, item) in sidebarRows {
            item.setSelected(cat == selectedCategory)
        }
    }

    private func rebuildDetailPane(force: Bool) {
        if !force && liveScrollGuard?.deferIfScrolling() == true { return }
        TBAppKitTheme.setTextIfChanged(pageTitleLabel, selectedCategory.title)
        TBAppKitTheme.setTextIfChanged(pageSubtitleLabel, selectedCategory.subtitle)

        // Zero-reflection structural equality check so 1Hz telemetry ticks never tear down controls or stall scroll.
        let structureKey = computeStructureKey()
        if !force && structureKey == lastRenderedStructureKey {
            if selectedCategory == .appearanceAndMenuBar {
                updateMenuBarPreviewContent()
            }
            return
        }
        lastRenderedStructureKey = structureKey
        livePreviewRowStack = nil
        previewModeIconView = nil
        previewThermalLabel = nil
        previewFpsLabel = nil
        previewMemLabel = nil
        previewDiskLabel = nil
        previewNetLabel = nil
        lastPreviewModeIconKey = ""
        lastPreviewContentKey = ""

        for sub in categoryBodyStack.arrangedSubviews {
            categoryBodyStack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }

        switch selectedCategory {
        case .appearanceAndMenuBar: buildAppearanceAndMenuBar()
        case .powerAndAutomation: buildPowerAndAutomation()
        case .hotkeysAndHud: buildHotkeysAndHud()
        case .aboutAndPermissions: buildAboutAndPermissions()
        }
    }

    private func computeStructureKey() -> SettingsStructureKey {
        switch selectedCategory {
        case .appearanceAndMenuBar:
            return SettingsStructureKey(
                category: .appearanceAndMenuBar,
                preferences: store.preferences,
                powerSource: nil,
                displayState: nil,
                loginItemStatus: nil,
                loginItemError: nil,
                profileCount: 0,
                hotkeyErrors: [:],
                recordingAction: nil,
                connectionState: nil,
                connectionDetail: nil,
                screenCaptureGranted: store.frameRateState.screenCapturePermissionGranted
            )
        case .powerAndAutomation:
            return SettingsStructureKey(
                category: .powerAndAutomation,
                preferences: store.preferences,
                powerSource: store.powerSource,
                displayState: store.displayState,
                loginItemStatus: store.loginItemStatus,
                loginItemError: store.loginItemError,
                profileCount: store.profiles.count,
                hotkeyErrors: [:],
                recordingAction: nil,
                connectionState: nil,
                connectionDetail: nil,
                screenCaptureGranted: false
            )
        case .hotkeysAndHud:
            return SettingsStructureKey(
                category: .hotkeysAndHud,
                preferences: store.preferences,
                powerSource: nil,
                displayState: nil,
                loginItemStatus: nil,
                loginItemError: nil,
                profileCount: 0,
                hotkeyErrors: store.hotkeyErrors,
                recordingAction: recordingAction,
                connectionState: nil,
                connectionDetail: nil,
                screenCaptureGranted: false
            )
        case .aboutAndPermissions:
            return SettingsStructureKey(
                category: .aboutAndPermissions,
                preferences: store.preferences,
                powerSource: nil,
                displayState: nil,
                loginItemStatus: nil,
                loginItemError: nil,
                profileCount: 0,
                hotkeyErrors: [:],
                recordingAction: nil,
                connectionState: store.connectionState,
                connectionDetail: store.connectionDetail,
                screenCaptureGranted: store.frameRateState.screenCapturePermissionGranted
            )
        }
    }

    // MARK: - 1. 外观与菜单栏

    private func buildAppearanceAndMenuBar() {
        let appColor = TBSettingsCategory.appearanceAndMenuBar.badgeColor

        // Group 1: Appearance
        let appearanceSeg = NSSegmentedControl(labels: AppAppearanceMode.allCases.map(\.shortTitle), trackingMode: .selectOne, target: self, action: #selector(appearanceSegmentChanged(_:)))
        appearanceSeg.segmentStyle = .rounded
        appearanceSeg.selectedSegment = AppAppearanceMode.allCases.firstIndex(of: store.preferences.appearanceMode) ?? 0
        appearanceSeg.widthAnchor.constraint(equalToConstant: 240).isActive = true

        addSettingsGroup(title: "外观与主题", rows: [
            makeSettingsRow(
                icon: store.preferences.appearanceMode.icon,
                badgeColor: appColor,
                title: "界面外观模式",
                subtitle: "浅色 / 暗黑 / 跟随系统，零全局模糊高帧率合成",
                trailing: appearanceSeg
            ),
        ])

        // Group 2: Live Preview
        let previewCaps = buildMenuBarPreviewPill()
        let pSp = NSView()
        pSp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let pRow = NSStackView(views: [TBAppKitTheme.makeLabel("当前预览", font: TBAppKitFont.body, color: TBAppKitColor.textSecondary), pSp, previewCaps])
        pRow.orientation = .horizontal
        pRow.alignment = .centerY
        addSettingsGroup(title: "统一单图标菜单栏实时预览", rows: [pRow])

        // Group 3: Module order & switches
        let order = store.preferences.unifiedMenuBar.moduleOrder
        var modRows: [NSView] = []
        for (idx, module) in order.enumerated() {
            let isEnabled = store.preferences.unifiedMenuBar.enabledModules.contains(module)
            let upBtn = NSButton(image: TBAppKitTheme.symbolImage("chevron.up", pointSize: 10.5, weight: .semibold) ?? NSImage(), target: self, action: #selector(moveModuleUp(_:)))
            upBtn.tag = idx
            upBtn.bezelStyle = .rounded
            upBtn.controlSize = .small
            upBtn.isEnabled = (idx > 0)

            let downBtn = NSButton(image: TBAppKitTheme.symbolImage("chevron.down", pointSize: 10.5, weight: .semibold) ?? NSImage(), target: self, action: #selector(moveModuleDown(_:)))
            downBtn.tag = idx
            downBtn.bezelStyle = .rounded
            downBtn.controlSize = .small
            downBtn.isEnabled = (idx < order.count - 1)

            let toggle = NSSwitch()
            toggle.tag = idx
            toggle.state = isEnabled ? .on : .off
            toggle.target = self
            toggle.action = #selector(toggleModuleClicked(_:))

            let ctrl = NSStackView(views: [upBtn, downBtn, toggle])
            ctrl.orientation = .horizontal
            ctrl.alignment = .centerY
            ctrl.spacing = 8

            modRows.append(makeSettingsRow(
                icon: module.symbolName,
                badgeColor: isEnabled ? TBAppKitColor.cpuAccent : TBAppKitColor.textSecondary,
                title: module.displayName,
                subtitle: moduleSubtitle(module),
                trailing: ctrl
            ))
        }
        addSettingsGroup(title: "菜单栏模块开关与排序（按需唤醒系统采样器）", rows: modRows)

        // Group 4: Metrics & Formats
        let cpuCheck = NSButton(checkboxWithTitle: "CPU", target: self, action: #selector(toggleCpuTemp(_:)))
        cpuCheck.state = store.preferences.menuBar.showCpuTemp ? .on : .off
        let gpuCheck = NSButton(checkboxWithTitle: "GPU", target: self, action: #selector(toggleGpuTemp(_:)))
        gpuCheck.state = store.preferences.menuBar.showGpuTemp ? .on : .off
        let tempTrail = NSStackView(views: [cpuCheck, gpuCheck])
        tempTrail.orientation = .horizontal
        tempTrail.spacing = 12

        let powerPopup = NSPopUpButton()
        for fmt in MenuBarPowerFormat.allCases { powerPopup.addItem(withTitle: fmt.title) }
        if let i = MenuBarPowerFormat.allCases.firstIndex(of: store.preferences.menuBar.powerFormat) { powerPopup.selectItem(at: i) }
        powerPopup.target = self
        powerPopup.action = #selector(powerFormatChanged(_:))
        powerPopup.widthAnchor.constraint(equalToConstant: 240).isActive = true

        let fanPopup = NSPopUpButton()
        for fmt in MenuBarFanFormat.allCases { fanPopup.addItem(withTitle: fmt.title) }
        if let i = MenuBarFanFormat.allCases.firstIndex(of: store.preferences.menuBar.fanFormat) { fanPopup.selectItem(at: i) }
        fanPopup.target = self
        fanPopup.action = #selector(fanFormatChanged(_:))
        fanPopup.widthAnchor.constraint(equalToConstant: 240).isActive = true

        let fpsPopup = NSPopUpButton()
        for mode in MenuBarFrameRateMode.allCases { fpsPopup.addItem(withTitle: mode.title) }
        if let i = MenuBarFrameRateMode.allCases.firstIndex(of: store.preferences.menuBar.frameRateMode) { fpsPopup.selectItem(at: i) }
        fpsPopup.target = self
        fpsPopup.action = #selector(frameRateModeChanged(_:))
        fpsPopup.widthAnchor.constraint(equalToConstant: 210).isActive = true

        let fpsTrail = NSStackView()
        fpsTrail.orientation = .horizontal
        fpsTrail.spacing = 8
        if store.preferences.menuBar.frameRateMode == .perDisplayFps,
           !store.frameRateState.usesSinglePanelCounter(for: store.displayState.displays),
           !store.frameRateState.screenCapturePermissionGranted {
            let permBtn = NSButton(title: "授予权限", target: self, action: #selector(requestScreenCaptureClicked))
            permBtn.bezelStyle = .rounded
            permBtn.controlSize = .small
            permBtn.contentTintColor = TBAppKitColor.orange
            fpsTrail.addArrangedSubview(permBtn)
        }
        fpsTrail.addArrangedSubview(fpsPopup)

        let pStateCheck = NSButton(checkboxWithTitle: "GPU P-State", target: self, action: #selector(toggleGpuPState(_:)))
        pStateCheck.state = store.preferences.menuBar.showGpuPState ? .on : .off
        let coopTagCheck = NSButton(checkboxWithTitle: "协作状态", target: self, action: #selector(toggleCoopTag(_:)))
        coopTagCheck.state = store.preferences.menuBar.showCooperativeTag ? .on : .off
        let healthCheck = NSButton(checkboxWithTitle: "告警图标", target: self, action: #selector(toggleHealthAlert(_:)))
        healthCheck.state = store.preferences.menuBar.showHealthAlert ? .on : .off
        let tagTrail = NSStackView(views: [pStateCheck, coopTagCheck, healthCheck])
        tagTrail.orientation = .horizontal
        tagTrail.spacing = 14

        let pubIpSwitch = NSSwitch()
        pubIpSwitch.state = store.preferences.systemMenuBar.fetchPublicIP ? .on : .off
        pubIpSwitch.target = self
        pubIpSwitch.action = #selector(togglePublicIP(_:))

        addSettingsGroup(title: "热工指标、帧率与网络附加项", rows: [
            makeSettingsRow(icon: "thermometer", badgeColor: .systemRed, title: "显示 CPU / GPU 温度", trailing: tempTrail),
            makeSettingsRow(icon: "bolt.fill", badgeColor: TBSubsystem.power.nsColor, title: "功耗显示格式", trailing: powerPopup),
            makeSettingsRow(icon: "wind", badgeColor: TBAppKitColor.diskAccent, title: "风扇转速格式", trailing: fanPopup),
            makeSettingsRow(icon: "speedometer", badgeColor: TBAppKitColor.gpuAccent, title: "实时帧率模式", subtitle: store.preferences.menuBar.frameRateMode.shortHint, trailing: fpsTrail),
            makeSettingsRow(icon: "tag.fill", badgeColor: TBAppKitColor.indigo, title: "状态栏标签与健康告警", trailing: tagTrail),
            makeSettingsRow(icon: "globe", badgeColor: TBAppKitColor.indigo, title: "网络面板显示公网 IP 与国家/地区", trailing: pubIpSwitch),
        ])
    }

    private func buildMenuBarPreviewPill() -> TBCardView {
        let cap = TBCardView(cornerRadius: 999, fillColor: TBAppKitColor.inset)
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 7
        row.translatesAutoresizingMaskIntoConstraints = false
        cap.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: cap.leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: cap.trailingAnchor, constant: -12),
            row.topAnchor.constraint(equalTo: cap.topAnchor, constant: 5),
            row.bottomAnchor.constraint(equalTo: cap.bottomAnchor, constant: -5),
        ])
        livePreviewRowStack = row

        let enabled = store.preferences.unifiedMenuBar.enabledModules
        for mod in store.preferences.unifiedMenuBar.moduleOrder where enabled.contains(mod) {
            switch mod {
            case .modeIcon:
                let iv = NSImageView()
                iv.translatesAutoresizingMaskIntoConstraints = false
                previewModeIconView = iv
                row.addArrangedSubview(iv)
            case .thermalPower:
                let lbl = TBAppKitTheme.makeLabel("", font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold))
                previewThermalLabel = lbl
                row.addArrangedSubview(lbl)
            case .frameRate:
                let lbl = TBAppKitTheme.makeLabel("", font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium), color: TBAppKitColor.textSecondary)
                previewFpsLabel = lbl
                row.addArrangedSubview(lbl)
            case .memoryBar:
                let lbl = TBAppKitTheme.makeLabel("", font: TBAppKitFont.monoDigits10, color: TBSubsystem.memory.nsColor)
                previewMemLabel = lbl
                row.addArrangedSubview(lbl)
            case .diskBar:
                let lbl = TBAppKitTheme.makeLabel("", font: TBAppKitFont.monoDigits10, color: TBAppKitColor.diskAccent)
                previewDiskLabel = lbl
                row.addArrangedSubview(lbl)
            case .networkSpeed:
                let lbl = TBAppKitTheme.makeLabel("", font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium), color: TBAppKitColor.indigo)
                previewNetLabel = lbl
                row.addArrangedSubview(lbl)
            }
        }

        updateMenuBarPreviewContent()
        return cap
    }

    private func updateMenuBarPreviewContent() {
        guard livePreviewRowStack != nil else { return }
        let style = TBAppKitTheme.profileStyle(for: store.activeProfile)
        let showWarn = store.preferences.menuBar.showHealthAlert && store.hasHealthWarning
        let thermal = store.menuBarThermalPowerText
        let fpsText = store.frameRateState.formattedMenuBarText(mode: store.preferences.menuBar.frameRateMode, displayState: store.displayState) ?? ""
        let sys = store.systemResources
        let upRate = SystemResourceFormatter.rate(sys.network.uploadBytesPerSec, compactZero: true)
        let downRate = SystemResourceFormatter.rate(sys.network.downloadBytesPerSec, compactZero: true)
        let previewKey = "\(style.id)|\(showWarn)|\(thermal)|\(fpsText)|\(sys.memory.usedPercentInt)|\(sys.disk.usedPercentInt)|\(upRate)|\(downRate)"
        guard previewKey != lastPreviewContentKey else { return }
        lastPreviewContentKey = previewKey

        if let iv = previewModeIconView {
            let iconKey = "\(showWarn ? "warn" : style.icon)|\(style.id)"
            if iconKey != lastPreviewModeIconKey {
                lastPreviewModeIconKey = iconKey
                iv.image = TBAppKitTheme.symbolImage(showWarn ? "exclamationmark.triangle.fill" : style.icon, pointSize: 11.5, weight: .semibold, color: showWarn ? TBAppKitColor.orange : style.accent)
            }
        }
        if let lbl = previewThermalLabel {
            lbl.isHidden = thermal.isEmpty
            if !thermal.isEmpty { TBAppKitTheme.setTextIfChanged(lbl, thermal) }
        }
        if let lbl = previewFpsLabel {
            lbl.isHidden = fpsText.isEmpty
            if !fpsText.isEmpty { TBAppKitTheme.setTextIfChanged(lbl, fpsText) }
        }
        if let lbl = previewMemLabel {
            TBAppKitTheme.setTextIfChanged(lbl, "MEM \(sys.memory.usedPercentInt)%")
        }
        if let lbl = previewDiskLabel {
            TBAppKitTheme.setTextIfChanged(lbl, "DSK \(sys.disk.usedPercentInt)%")
        }
        if let lbl = previewNetLabel {
            TBAppKitTheme.setTextIfChanged(lbl, "↑\(upRate) ↓\(downRate)")
        }
    }

    // MARK: - 2. 供电与自动化

    private func buildPowerAndAutomation() {
        let display = store.displayState
        let lowRates = display.distinctRatesHz.filter { $0 <= 120 }
        let batteryRates = lowRates.isEmpty ? [60, 120] : lowRates
        let highRates = display.distinctRatesHz.filter { $0 >= 120 }
        let acRates = highRates.isEmpty ? [240] : highRates
        let managed = store.managedProfiles

        let autoSwitch = NSSwitch()
        autoSwitch.state = store.preferences.autoSwitchOnPowerChange ? .on : .off
        autoSwitch.target = self
        autoSwitch.action = #selector(toggleAutoPowerSwitch(_:))

        let acProfPopup = NSPopUpButton()
        for p in managed { acProfPopup.addItem(withTitle: TBAppKitTheme.profileStyle(for: p).title) }
        if let idx = managed.firstIndex(where: { $0.id == store.preferences.acProfileID }) { acProfPopup.selectItem(at: idx) }
        acProfPopup.isEnabled = store.preferences.autoSwitchOnPowerChange
        acProfPopup.target = self
        acProfPopup.action = #selector(acProfileChanged(_:))
        acProfPopup.widthAnchor.constraint(equalToConstant: 160).isActive = true

        let batProfPopup = NSPopUpButton()
        for p in managed { batProfPopup.addItem(withTitle: TBAppKitTheme.profileStyle(for: p).title) }
        if let idx = managed.firstIndex(where: { $0.id == store.preferences.batteryProfileID }) { batProfPopup.selectItem(at: idx) }
        batProfPopup.isEnabled = store.preferences.autoSwitchOnPowerChange
        batProfPopup.target = self
        batProfPopup.action = #selector(batteryProfileChanged(_:))
        batProfPopup.widthAnchor.constraint(equalToConstant: 160).isActive = true

        addSettingsGroup(title: "电源状态自动切档（当前：\(store.powerSource.title)）", rows: [
            makeSettingsRow(icon: store.powerSource.icon, badgeColor: store.powerSource == .ac ? TBAppKitColor.gpuAccent : TBSubsystem.power.nsColor, title: "插拔电源时自动切换场景档位", subtitle: "1.5 秒防抖 · 忽略伪 60W 适配器瞬态值", trailing: autoSwitch),
            makeSettingsRow(icon: "powerplug.fill", badgeColor: TBAppKitColor.gpuAccent, title: "插电 (AC) 默认档位", trailing: acProfPopup),
            makeSettingsRow(icon: "battery.75percent", badgeColor: TBSubsystem.power.nsColor, title: "电池供电默认档位", trailing: batProfPopup),
        ])

        let autoCoopSw = NSSwitch()
        autoCoopSw.state = store.preferences.autoCooperativeOnPowerChange ? .on : .off
        autoCoopSw.target = self
        autoCoopSw.action = #selector(toggleAutoCoopPower(_:))

        let acCoopSw = NSSwitch()
        acCoopSw.state = store.preferences.acCooperativeEnabled ? .on : .off
        acCoopSw.isEnabled = store.preferences.autoCooperativeOnPowerChange
        acCoopSw.target = self
        acCoopSw.action = #selector(toggleAcCoop(_:))

        let batCoopSw = NSSwitch()
        batCoopSw.state = store.preferences.batteryCooperativeEnabled ? .on : .off
        batCoopSw.isEnabled = store.preferences.autoCooperativeOnPowerChange
        batCoopSw.target = self
        batCoopSw.action = #selector(toggleBatCoop(_:))

        addSettingsGroup(title: "CPU+GPU 协作调功联动", rows: [
            makeSettingsRow(icon: "arrow.triangle.2.circlepath", badgeColor: TBAppKitColor.indigo, title: "插拔电源自动切换协作模式", trailing: autoCoopSw),
            makeSettingsRow(icon: "powerplug.fill", badgeColor: TBAppKitColor.gpuAccent, title: "插电 (AC) 时启用协作", trailing: acCoopSw),
            makeSettingsRow(icon: "battery.50percent", badgeColor: TBSubsystem.power.nsColor, title: "电池供电时启用协作", trailing: batCoopSw),
        ])

        // Display Refresh Automation
        let autoHzSw = NSSwitch()
        autoHzSw.state = store.preferences.autoSwitchRefreshRateOnBattery ? .on : .off
        autoHzSw.target = self
        autoHzSw.action = #selector(toggleAutoHz(_:))

        let batHzPop = NSPopUpButton()
        for hz in batteryRates { batHzPop.addItem(withTitle: "\(hz) Hz"); batHzPop.lastItem?.tag = hz }
        if let idx = batteryRates.firstIndex(of: store.preferences.batteryRefreshHz) { batHzPop.selectItem(at: idx) }
        batHzPop.isEnabled = store.preferences.autoSwitchRefreshRateOnBattery
        batHzPop.target = self
        batHzPop.action = #selector(batteryHzChanged(_:))
        batHzPop.widthAnchor.constraint(equalToConstant: 120).isActive = true

        let acHzPop = NSPopUpButton()
        for hz in acRates { acHzPop.addItem(withTitle: "\(hz) Hz"); acHzPop.lastItem?.tag = hz }
        if let idx = acRates.firstIndex(of: store.preferences.acRefreshHz) { acHzPop.selectItem(at: idx) }
        acHzPop.isEnabled = store.preferences.autoSwitchRefreshRateOnBattery
        acHzPop.target = self
        acHzPop.action = #selector(acHzChanged(_:))
        acHzPop.widthAnchor.constraint(equalToConstant: 120).isActive = true

        let manualHzStack = NSStackView()
        manualHzStack.orientation = .horizontal
        manualHzStack.spacing = 6
        let rates = display.distinctRatesHz.isEmpty ? [60, 120, 240] : display.distinctRatesHz
        for hz in rates {
            let b = NSButton(title: "\(hz) Hz", target: self, action: #selector(builtinHzClicked(_:)))
            b.tag = hz
            b.bezelStyle = .rounded
            b.controlSize = .small
            b.contentTintColor = (hz == display.currentRoundedHz) ? TBAppKitColor.teal : TBAppKitColor.textSecondary
            b.isEnabled = display.builtinDisplayAvailable
            manualHzStack.addArrangedSubview(b)
        }

        var hzRows: [NSView] = [
            makeSettingsRow(icon: "display", badgeColor: TBAppKitColor.diskAccent, title: "离电自动降频、插电恢复高刷", subtitle: "CoreGraphics sameSize 同尺寸严格匹配，锁定 HiDPI 原生分辨率", trailing: autoHzSw),
            makeSettingsRow(icon: "battery.25", badgeColor: TBSubsystem.power.nsColor, title: "电池目标刷新率", trailing: batHzPop),
            makeSettingsRow(icon: "bolt.circle.fill", badgeColor: TBAppKitColor.cpuAccent, title: "插电恢复刷新率", trailing: acHzPop),
            makeSettingsRow(icon: "slider.horizontal.below.rectangle", badgeColor: TBAppKitColor.diskAccent, title: "内建屏手动测试切换", subtitle: display.lastError, trailing: manualHzStack),
        ]

        for ext in display.externalDisplays {
            let extStack = NSStackView()
            extStack.orientation = .horizontal
            extStack.spacing = 6
            for hz in ext.distinctRatesHz {
                let b = NSButton(title: "\(hz) Hz", target: self, action: #selector(externalHzClicked(_:)))
                b.tag = hz
                b.identifier = NSUserInterfaceItemIdentifier(String(ext.id))
                b.bezelStyle = .rounded
                b.controlSize = .small
                b.contentTintColor = (hz == ext.roundedHz) ? TBAppKitColor.teal : TBAppKitColor.textSecondary
                extStack.addArrangedSubview(b)
            }
            hzRows.append(makeSettingsRow(
                icon: "display.2",
                badgeColor: TBAppKitColor.diskAccent,
                title: "\(ext.shortName) (\(ext.resolutionLabel))",
                subtitle: "当前 \(ext.roundedHz) Hz",
                trailing: extStack
            ))
        }
        addSettingsGroup(title: "屏幕刷新率自动化（当前内建屏：\(display.resolutionLabel) @ \(display.currentRoundedHz) Hz）", rows: hzRows)

        let loginSw = NSSwitch()
        loginSw.state = (store.loginItemStatus == .enabled) ? .on : .off
        loginSw.target = self
        loginSw.action = #selector(toggleLoginItem(_:))
        addSettingsGroup(title: "系统启动", rows: [
            makeSettingsRow(
                icon: "power.circle.fill",
                badgeColor: store.loginItemStatus == .enabled ? TBAppKitColor.gpuAccent : TBAppKitColor.textSecondary,
                title: "登录时自动启动 ThinkBook Control",
                subtitle: store.loginItemError ?? "通过 macOS 原生 SMAppService 注册（\(store.loginItemStatus.title)）",
                trailing: loginSw
            ),
        ])
    }

    // MARK: - 3. 快捷键与 HUD

    private func buildHotkeysAndHud() {
        let hotkeysSw = NSSwitch()
        hotkeysSw.state = store.preferences.hotkeysEnabled ? .on : .off
        hotkeysSw.target = self
        hotkeysSw.action = #selector(toggleHotkeys(_:))

        let testHudBtn = NSButton(title: "测试 HUD", target: self, action: #selector(testHudClicked))
        testHudBtn.bezelStyle = .rounded
        testHudBtn.controlSize = .small
        let resetHkBtn = NSButton(title: "恢复默认热键", target: self, action: #selector(resetHotkeysClicked))
        resetHkBtn.bezelStyle = .rounded
        resetHkBtn.controlSize = .small
        let hudSw = NSSwitch()
        hudSw.state = store.preferences.hudEnabled ? .on : .off
        hudSw.target = self
        hudSw.action = #selector(toggleHud(_:))

        let hudTrail = NSStackView(views: [testHudBtn, resetHkBtn, hudSw])
        hudTrail.orientation = .horizontal
        hudTrail.alignment = .centerY
        hudTrail.spacing = 8

        addSettingsGroup(title: "快捷键与视觉反馈", rows: [
            makeSettingsRow(icon: "keyboard.fill", badgeColor: TBSettingsCategory.hotkeysAndHud.badgeColor, title: "启用系统级全局快捷键", subtitle: "注册 Carbon RegisterEventHotKey", trailing: hotkeysSw),
            makeSettingsRow(icon: "sparkles.rectangle.stack.fill", badgeColor: TBSettingsCategory.hotkeysAndHud.badgeColor, title: "切档与涡轮触发时显示屏幕 HUD", trailing: hudTrail),
        ])

        var keyRows: [NSView] = []
        for action in HotkeyAction.allCases {
            let recorder = TBHotkeyRecorderButton(
                shortcut: store.preferences.shortcut(for: action),
                isRecording: recordingAction == action,
                enabled: store.preferences.hotkeysEnabled,
                onStartRecording: { [weak self] in
                    self?.recordingAction = action
                    self?.rebuildDetailPane(force: true)
                },
                onFinishRecording: { [weak self] newShortcut in
                    guard let self else { return }
                    self.recordingAction = nil
                    if let newShortcut {
                        self.store.preferences.setShortcut(newShortcut, for: action)
                    }
                    self.rebuildDetailPane(force: true)
                }
            )
            keyRows.append(makeSettingsRow(
                icon: hotkeyIcon(for: action),
                badgeColor: hotkeyTint(for: action),
                title: action.title,
                subtitle: store.hotkeyErrors[action],
                trailing: recorder
            ))
        }
        addSettingsGroup(title: "动作按键绑定", rows: keyRows)
    }

    // MARK: - 4. 关于与权限

    private func buildAboutAndPermissions() {
        let hzLbl = TBAppKitTheme.makeLabel("120/240Hz", font: TBAppKitFont.monoDigits11, color: TBAppKitColor.textSecondary)

        let connTrail = NSStackView()
        connTrail.orientation = .horizontal
        connTrail.alignment = .centerY
        connTrail.spacing = 8
        if !store.isConnected {
            connTrail.addArrangedSubview(TBStatusPillView(text: store.connectionState.label, color: TBAppKitColor.orange))
        }
        let reconnectBtn = NSButton(title: "重新连接", target: self, action: #selector(reconnectClicked))
        reconnectBtn.bezelStyle = .rounded
        reconnectBtn.controlSize = .small
        connTrail.addArrangedSubview(reconnectBtn)

        addSettingsGroup(title: "版本与硬件平台", rows: [
            makeSettingsRow(icon: "macbook.gen2", badgeColor: TBAppKitColor.cpuAccent, title: "ThinkBook Control v2.0.0", subtitle: "Lenovo ThinkBook 16p Gen 6 · AMD Ryzen 9 9955HX · NVIDIA RTX 5060 Laptop", trailing: hzLbl),
            makeSettingsRow(icon: "antenna.radiowaves.left.and.right", badgeColor: store.isConnected ? TBAppKitColor.gpuAccent : TBAppKitColor.orange, title: "守护进程 thinkbook-controld", subtitle: store.connectionDetail, trailing: connTrail),
        ])

        let permTrailing: NSView
        if store.frameRateState.screenCapturePermissionGranted {
            permTrailing = TBAppKitTheme.makeLabel("已授权", font: TBAppKitFont.caption, color: TBAppKitColor.gpuAccent)
        } else {
            let btn = NSButton(title: "请求权限", target: self, action: #selector(requestScreenCaptureClicked))
            btn.bezelStyle = .rounded
            btn.controlSize = .small
            btn.contentTintColor = TBAppKitColor.orange
            permTrailing = btn
        }

        let resetBtn = NSButton(title: "恢复默认设置", target: self, action: #selector(resetDefaultsClicked))
        resetBtn.bezelStyle = .rounded
        resetBtn.controlSize = .small
        resetBtn.contentTintColor = .systemRed

        addSettingsGroup(title: "系统权限与重置", rows: [
            makeSettingsRow(
                icon: "rectangle.dashed.badge.record",
                badgeColor: store.frameRateState.screenCapturePermissionGranted ? TBAppKitColor.gpuAccent : TBSubsystem.power.nsColor,
                title: "屏幕录制权限（分屏 FPS 采集）",
                subtitle: store.frameRateState.screenCapturePermissionGranted ? "已授权 · 支持 ScreenCaptureKit 分屏帧率监测" : "未授权 · 硬件刷新率切换与全局核心功能不受影响",
                trailing: permTrailing
            ),
            makeSettingsRow(
                icon: "arrow.counterclockwise.circle.fill",
                badgeColor: .systemRed,
                title: "恢复全部默认偏好设置",
                subtitle: "不影响已记录的历史数据库文件",
                trailing: resetBtn
            ),
        ])
    }

    // MARK: - Group & Row Helpers

    private func addSettingsGroup(title: String, rows: [NSView]) {
        let header = TBAppKitTheme.makeLabel(title, font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary)
        let card = TBCardView(cornerRadius: TBAppKitRadius.card)
        let cardStack = NSStackView()
        cardStack.orientation = .vertical
        cardStack.alignment = .leading
        cardStack.spacing = 0
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(cardStack)
        NSLayoutConstraint.activate([
            cardStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: TBAppKitSpacing.cardPadding),
            cardStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -TBAppKitSpacing.cardPadding),
            cardStack.topAnchor.constraint(equalTo: card.topAnchor, constant: 4),
            cardStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -4),
        ])

        for (idx, row) in rows.enumerated() {
            let wrapper = NSView()
            wrapper.translatesAutoresizingMaskIntoConstraints = false
            wrapper.addSubview(row)
            row.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor),
                row.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor),
                row.topAnchor.constraint(equalTo: wrapper.topAnchor, constant: 10),
                row.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor, constant: -10),
            ])
            cardStack.addArrangedSubview(wrapper)
            wrapper.widthAnchor.constraint(equalTo: cardStack.widthAnchor).isActive = true

            if idx < rows.count - 1 {
                let div = NSView()
                div.wantsLayer = true
                div.layer?.backgroundColor = TBAppKitColor.divider.cgColor
                div.translatesAutoresizingMaskIntoConstraints = false
                div.heightAnchor.constraint(equalToConstant: 1).isActive = true
                cardStack.addArrangedSubview(div)
                div.widthAnchor.constraint(equalTo: cardStack.widthAnchor).isActive = true
            }
        }

        let grp = NSStackView(views: [header, card])
        grp.orientation = .vertical
        grp.alignment = .leading
        grp.spacing = 6
        categoryBodyStack.addArrangedSubview(grp)
        grp.widthAnchor.constraint(equalTo: categoryBodyStack.widthAnchor).isActive = true
        card.widthAnchor.constraint(equalTo: grp.widthAnchor).isActive = true
    }

    private func makeSettingsRow(icon: String, badgeColor: NSColor, title: String, subtitle: String? = nil, trailing: NSView) -> NSView {
        let badge = TBIconBadgeView(symbol: icon, color: badgeColor, size: 28, cornerRadius: 7)
        let tLbl = TBAppKitTheme.makeLabel(title, font: TBAppKitFont.body)
        let tCol = NSStackView(views: [tLbl])
        tCol.orientation = .vertical
        tCol.alignment = .leading
        tCol.spacing = 2
        if let subtitle, !subtitle.isEmpty {
            let sLbl = TBAppKitTheme.makeLabel(subtitle, font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary)
            sLbl.maximumNumberOfLines = 0
            sLbl.lineBreakMode = .byWordWrapping
            sLbl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            tCol.addArrangedSubview(sLbl)
        }
        tCol.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let sp = NSView()
        sp.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let row = NSStackView(views: [badge, tCol, sp, trailing])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 12
        return row
    }

    // MARK: - Actions

    @objc private func appearanceSegmentChanged(_ sender: NSSegmentedControl) {
        if AppAppearanceMode.allCases.indices.contains(sender.selectedSegment) {
            store.preferences.appearanceMode = AppAppearanceMode.allCases[sender.selectedSegment]
        }
    }

    @objc private func moveModuleUp(_ sender: NSButton) {
        let order = store.preferences.unifiedMenuBar.moduleOrder
        if order.indices.contains(sender.tag) {
            store.preferences.unifiedMenuBar.moveModule(id: order[sender.tag], direction: -1)
        }
    }

    @objc private func moveModuleDown(_ sender: NSButton) {
        let order = store.preferences.unifiedMenuBar.moduleOrder
        if order.indices.contains(sender.tag) {
            store.preferences.unifiedMenuBar.moveModule(id: order[sender.tag], direction: 1)
        }
    }

    @objc private func toggleModuleClicked(_ sender: NSSwitch) {
        let order = store.preferences.unifiedMenuBar.moduleOrder
        if order.indices.contains(sender.tag) {
            store.preferences.unifiedMenuBar.setModule(order[sender.tag], enabled: sender.state == .on)
        }
    }

    @objc private func toggleCpuTemp(_ sender: NSButton) { store.preferences.menuBar.showCpuTemp = (sender.state == .on) }
    @objc private func toggleGpuTemp(_ sender: NSButton) { store.preferences.menuBar.showGpuTemp = (sender.state == .on) }
    @objc private func toggleGpuPState(_ sender: NSButton) { store.preferences.menuBar.showGpuPState = (sender.state == .on) }
    @objc private func toggleCoopTag(_ sender: NSButton) { store.preferences.menuBar.showCooperativeTag = (sender.state == .on) }
    @objc private func toggleHealthAlert(_ sender: NSButton) { store.preferences.menuBar.showHealthAlert = (sender.state == .on) }
    @objc private func togglePublicIP(_ sender: NSSwitch) { store.preferences.systemMenuBar.fetchPublicIP = (sender.state == .on) }

    @objc private func powerFormatChanged(_ sender: NSPopUpButton) {
        let idx = sender.indexOfSelectedItem
        if MenuBarPowerFormat.allCases.indices.contains(idx) { store.preferences.menuBar.powerFormat = MenuBarPowerFormat.allCases[idx] }
    }

    @objc private func fanFormatChanged(_ sender: NSPopUpButton) {
        let idx = sender.indexOfSelectedItem
        if MenuBarFanFormat.allCases.indices.contains(idx) { store.preferences.menuBar.fanFormat = MenuBarFanFormat.allCases[idx] }
    }

    @objc private func frameRateModeChanged(_ sender: NSPopUpButton) {
        let idx = sender.indexOfSelectedItem
        if MenuBarFrameRateMode.allCases.indices.contains(idx) { store.preferences.menuBar.frameRateMode = MenuBarFrameRateMode.allCases[idx] }
    }

    @objc private func requestScreenCaptureClicked() { store.requestScreenCaptureForPerDisplayFps() }

    @objc private func toggleAutoPowerSwitch(_ sender: NSSwitch) { store.preferences.autoSwitchOnPowerChange = (sender.state == .on) }
    @objc private func acProfileChanged(_ sender: NSPopUpButton) {
        let idx = sender.indexOfSelectedItem
        if store.managedProfiles.indices.contains(idx) { store.preferences.acProfileID = store.managedProfiles[idx].id }
    }
    @objc private func batteryProfileChanged(_ sender: NSPopUpButton) {
        let idx = sender.indexOfSelectedItem
        if store.managedProfiles.indices.contains(idx) { store.preferences.batteryProfileID = store.managedProfiles[idx].id }
    }

    @objc private func toggleAutoCoopPower(_ sender: NSSwitch) { store.preferences.autoCooperativeOnPowerChange = (sender.state == .on) }
    @objc private func toggleAcCoop(_ sender: NSSwitch) { store.preferences.acCooperativeEnabled = (sender.state == .on) }
    @objc private func toggleBatCoop(_ sender: NSSwitch) { store.preferences.batteryCooperativeEnabled = (sender.state == .on) }

    @objc private func toggleAutoHz(_ sender: NSSwitch) { store.preferences.autoSwitchRefreshRateOnBattery = (sender.state == .on) }
    @objc private func batteryHzChanged(_ sender: NSPopUpButton) {
        if let tag = sender.selectedItem?.tag, tag > 0 { store.preferences.batteryRefreshHz = tag }
    }
    @objc private func acHzChanged(_ sender: NSPopUpButton) {
        if let tag = sender.selectedItem?.tag, tag > 0 { store.preferences.acRefreshHz = tag }
    }
    @objc private func builtinHzClicked(_ sender: NSButton) {
        store.setDisplayRefreshRate(hz: sender.tag, showHUD: true)
    }
    @objc private func externalHzClicked(_ sender: NSButton) {
        if let idStr = sender.identifier?.rawValue, let did = UInt32(idStr) {
            store.setDisplayRefreshRate(hz: sender.tag, displayID: did, showHUD: true)
        }
    }
    @objc private func toggleLoginItem(_ sender: NSSwitch) {
        store.toggleLaunchAtLogin(sender.state == .on)
    }

    @objc private func toggleHotkeys(_ sender: NSSwitch) { store.preferences.hotkeysEnabled = (sender.state == .on) }
    @objc private func toggleHud(_ sender: NSSwitch) { store.preferences.hudEnabled = (sender.state == .on) }
    @objc private func testHudClicked() { store.testHUD() }
    @objc private func resetHotkeysClicked() { store.resetDefaultHotkeys() }

    @objc private func reconnectClicked() { store.reconnect() }

    @objc private func resetDefaultsClicked() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "恢复全部默认设置？"
        alert.informativeText = "将重置主题外观、统一菜单栏模块排序、供电自动化策略与快捷键配置。"
        alert.addButton(withTitle: "恢复默认")
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn {
            store.preferences.resetToDefaults()
            rebuildDetailPane(force: true)
        }
    }

    // MARK: - Helpers

    private func moduleSubtitle(_ module: UnifiedMenuBarModule) -> String {
        switch module {
        case .modeIcon: return "当前场景档案图标（健康异常时切换为告警符号）"
        case .thermalPower: return "CPU/GPU 温度、整机或分路功耗、风扇转速"
        case .frameRate: return "当前硬件刷新率或屏幕录制实时 FPS"
        case .memoryBar: return "实时物理内存占用柱（唤醒内存采样）"
        case .diskBar: return "系统卷容量与读写吞吐（唤醒磁盘采样）"
        case .networkSpeed: return "双行实时上传/下载网速（唤醒网络采样）"
        }
    }

    private func hotkeyIcon(for action: HotkeyAction) -> String {
        switch action {
        case .eco: return "leaf.fill"
        case .office: return "laptopcomputer"
        case .smart: return "gauge.with.dots.needle.50percent"
        case .beast: return "flame.fill"
        case .turboBlast: return "wind"
        case .toggleCooperative: return "arrow.triangle.2.circlepath"
        }
    }

    private func hotkeyTint(for action: HotkeyAction) -> NSColor {
        switch action {
        case .eco: return TBAppKitColor.green
        case .office: return TBAppKitColor.blue
        case .smart: return TBAppKitColor.indigo
        case .beast: return TBAppKitColor.orange
        case .turboBlast: return TBAppKitColor.cyan
        case .toggleCooperative: return TBAppKitColor.indigo
        }
    }

    private func refreshAppearance() {
        rootView.effectiveAppearance.performAsCurrentDrawingAppearance {
            rootView.layer?.backgroundColor = TBAppKitColor.canvas.cgColor
            sidebarView.layer?.backgroundColor = TBAppKitColor.sidebar.cgColor
            dividerView.layer?.backgroundColor = TBAppKitColor.border.cgColor
            detailScrollView.backgroundColor = TBAppKitColor.canvas
        }
        refreshSidebarSelection()
    }
}

// MARK: - Settings Sidebar & Hotkey Recorder Subviews

private final class TBSettingsSidebarItemView: NSView {
    private let category: TBSettingsCategory
    private let onTap: () -> Void
    private let badgeView: TBIconBadgeView
    private let titleLabel: NSTextField
    private var selected = false

    init(category: TBSettingsCategory, onTap: @escaping () -> Void) {
        self.category = category
        self.onTap = onTap
        self.badgeView = TBIconBadgeView(symbol: category.icon, color: category.badgeColor, size: 24, cornerRadius: 6)
        self.titleLabel = TBAppKitTheme.makeLabel(category.title, font: NSFont.systemFont(ofSize: 13, weight: .medium))
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = TBAppKitRadius.nested
        layer?.cornerCurve = .continuous

        let row = NSStackView(views: [badgeView, titleLabel])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setSelected(_ selected: Bool) {
        self.selected = selected
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: selected ? .semibold : .medium)
        refreshColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColors()
    }

    private func refreshColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            layer?.backgroundColor = selected ? category.badgeColor.withAlphaComponent(isDark ? 0.18 : 0.12).cgColor : NSColor.clear.cgColor
        }
    }

    override func mouseDown(with event: NSEvent) {
        onTap()
    }
}

private final class TBHotkeyRecorderButton: NSButton {
    private let shortcut: HotkeyShortcut
    private let isRecording: Bool
    private let onStartRecording: () -> Void
    private let onFinishRecording: (HotkeyShortcut?) -> Void
    private var monitor: Any?

    init(
        shortcut: HotkeyShortcut,
        isRecording: Bool,
        enabled: Bool,
        onStartRecording: @escaping () -> Void,
        onFinishRecording: @escaping (HotkeyShortcut?) -> Void
    ) {
        self.shortcut = shortcut
        self.isRecording = isRecording
        self.onStartRecording = onStartRecording
        self.onFinishRecording = onFinishRecording
        super.init(frame: .zero)

        title = isRecording ? "请按下组合键 (Esc 取消)" : shortcut.displayString
        font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .semibold)
        bezelStyle = .rounded
        controlSize = .small
        contentTintColor = isRecording ? TBAppKitColor.indigo : TBAppKitColor.textPrimary
        isEnabled = enabled
        target = self
        action = #selector(clicked)
        widthAnchor.constraint(greaterThanOrEqualToConstant: 124).isActive = true

        if isRecording {
            startMonitoring()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    @objc private func clicked() {
        if isRecording {
            stopMonitoring(result: nil)
        } else {
            onStartRecording()
        }
    }

    private func startMonitoring() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == UInt16(kVK_Escape) {
                self.stopMonitoring(result: nil)
                return nil
            }
            let flags = event.modifierFlags.intersection([.control, .option, .shift, .command])
            guard !flags.isEmpty else {
                NSSound.beep()
                return nil
            }
            let carbonMods = HotkeyShortcut.carbonModifiers(from: flags.rawValue)
            let recorded = HotkeyShortcut(keyCode: UInt32(event.keyCode), modifiers: carbonMods)
            self.stopMonitoring(result: recorded)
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
