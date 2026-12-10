import AppKit
import CThinkBookABI
import ThinkBookShared
import UniformTypeIdentifiers

@MainActor
final class DiagnosticsViewController: NSViewController {
    private let store: ControlCenterStore
    private var isExporting: Bool = false
    private var lastWarningsKey: String = ""
    private var lastDriverFlags: UInt32?

    private let rootView = TBAppearanceRootView()
    private let scrollView = NSScrollView()
    private let docView = TBFlippedView()
    private var liveScrollGuard: TBLiveScrollGuard?

    // Header pills
    private let healthHeaderPill = TBStatusPillView(text: "健康：健康", color: TBAppKitColor.green)
    private let connHeaderPill = TBStatusPillView(text: "守护状态", color: TBAppKitColor.orange)

    // Stability & Telemetry Health
    private let healthCard = TBCardView(cornerRadius: TBAppKitRadius.card)
    private let healthCardBadge = TBIconBadgeView(symbol: "checkmark.shield.fill", color: TBAppKitColor.green, size: 26, cornerRadius: 7)
    private let raplOfflinePill = TBStatusPillView(text: "RAPL 离线", color: TBAppKitColor.orange)
    private let healthWarnPill = TBStatusPillView(text: "降级", color: TBAppKitColor.orange)

    private let faultBanner = TBCardView(cornerRadius: TBAppKitRadius.nested, fillColor: TBAppKitColor.red.withAlphaComponent(0.10))
    private let faultDescLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary)
    private let clearFaultBtn = NSButton(title: "解除故障锁死", target: nil, action: nil)

    private let configWarnBanner = TBCardView(cornerRadius: TBAppKitRadius.nested, fillColor: TBAppKitColor.orange.withAlphaComponent(0.10))
    private let configWarnDescLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary)

    private let tileUptime = TBDiagMetricTileView(title: "守护运行时长")
    private let tileSensorGlitch = TBDiagMetricTileView(title: "传感器毛刺拦截")
    private let tileRaplGlitch = TBDiagMetricTileView(title: "RAPL 毛刺拦截")
    private let tileEcSweeps = TBDiagMetricTileView(title: "重复 / 过期 EC 采样")
    private let tileFanReconnect = TBDiagMetricTileView(title: "IOKit 风扇重连 / 连败")
    private let tileGpuFailures = TBDiagMetricTileView(title: "GPU 轮询失败 / 连败")
    private let tileSmuApplies = TBDiagMetricTileView(title: "SMU 下发 / 失败")
    private let tileIpcReconnect = TBDiagMetricTileView(title: "IPC 客户端重连")

    private let warningsBox = TBCardView(cornerRadius: TBAppKitRadius.nested, fillColor: TBAppKitColor.orange.withAlphaComponent(0.08))
    private let warningsTitleLabel = TBAppKitTheme.makeLabel("", font: NSFont.systemFont(ofSize: 11.5, weight: .semibold), color: TBAppKitColor.orange)
    private let warningsListStack = NSStackView()

    // Fan driver card
    private let fanHexLabel = TBAppKitTheme.makeLabel("", font: NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold), color: TBAppKitColor.textSecondary, alignment: .right)
    private var flagPills: [UInt32: (card: TBCardView, dot: NSView, label: NSTextField, color: NSColor)] = [:]
    private let fanLeaseVal = TBAppKitTheme.makeLabel("—", font: TBAppKitFont.monoDigits11)
    private let fanRestoreCountVal = TBAppKitTheme.makeLabel("—", font: TBAppKitFont.monoDigits11)
    private let fanRestoreMaskVal = TBAppKitTheme.makeLabel("—", font: TBAppKitFont.monoDigits11)
    private let fanFullSpeedVal = TBAppKitTheme.makeLabel("—", font: TBAppKitFont.monoDigits11)
    private let fanFaultVal = TBAppKitTheme.makeLabel("—", font: TBAppKitFont.monoDigits11)
    private let fanDecisionVal = TBAppKitTheme.makeLabel("—", font: TBAppKitFont.monoDigits11)
    private let fanErrLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.caption, color: .systemRed)

    // SMU & Firmware card
    private let smuRaplPill = TBStatusPillView(text: "v1.0.0", color: TBAppKitColor.textSecondary)
    private let smuPowerVal = TBAppKitTheme.makeLabel("—", font: TBAppKitFont.monoDigits11)
    private let smuWallsTitle = TBAppKitTheme.makeLabel("SMU 功耗墙", font: TBAppKitFont.micro, color: TBAppKitColor.textSecondary)
    private let smuWallsVal = TBAppKitTheme.makeLabel("—", font: TBAppKitFont.monoDigits11)
    private let smuCoTitle = TBAppKitTheme.makeLabel("SMU 温度墙 / CO", font: TBAppKitFont.micro, color: TBAppKitColor.textSecondary)
    private let smuCoVal = TBAppKitTheme.makeLabel("—", font: TBAppKitFont.monoDigits11)
    private let smuCoContainer = NSStackView()
    private let smuErrLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.caption, color: TBAppKitColor.orange)
    private let crossSplPill = TBStatusPillView(text: "", icon: "bolt.shield.fill", color: TBAppKitColor.indigo)
    private var firmwareTiles: [String: TBDiagMetricTileView] = [:]

    // NVRM card
    private let nvrmPStatePill = TBStatusPillView(text: "P0", color: TBAppKitColor.textSecondary)
    private let nvrmTempVal = TBAppKitTheme.makeLabel("—", font: TBAppKitFont.monoDigits11)
    private let nvrmEcTempVal = TBAppKitTheme.makeLabel("—", font: TBAppKitFont.monoDigits11)
    private let nvrmEffTempVal = TBAppKitTheme.makeLabel("—", font: TBAppKitFont.monoDigits11)
    private let nvrmAgeVal = TBAppKitTheme.makeLabel("—", font: TBAppKitFont.monoDigits11)

    // Emergency & export
    private let releaseECBtn = NSButton(title: "立即释放风扇还权 EC", target: nil, action: nil)
    private let resetCoBtn = NSButton(title: "重置 CPU 负压归零 (CO = 0)", target: nil, action: nil)
    private let exportBtn = NSButton(title: "导出诊断包 (.tar.gz)", target: nil, action: nil)
    private let exportSuccessRow = NSStackView()
    private let exportPathLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary)
    private var lastExportedURL: URL?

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
        reloadFromStore()
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        store.addObserver(self) { [weak self] in
            self?.reloadFromStore()
        }
        reloadFromStore()
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        store.removeObserver(self)
    }

    // MARK: - Build UI

    private func buildUI() {
        TBAppKitTheme.configureSmoothScrollView(scrollView, documentView: docView)
        view.addSubview(scrollView)
        liveScrollGuard = TBLiveScrollGuard(scrollView: scrollView) { [weak self] in
            self?.reloadFromStore()
        }

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            docView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
        ])

        let pageStack = NSStackView()
        pageStack.orientation = .vertical
        pageStack.alignment = .leading
        pageStack.spacing = TBAppKitSpacing.section
        pageStack.translatesAutoresizingMaskIntoConstraints = false
        docView.addSubview(pageStack)
        NSLayoutConstraint.activate([
            pageStack.leadingAnchor.constraint(equalTo: docView.leadingAnchor, constant: TBAppKitSpacing.page),
            pageStack.trailingAnchor.constraint(equalTo: docView.trailingAnchor, constant: -TBAppKitSpacing.page),
            pageStack.topAnchor.constraint(equalTo: docView.topAnchor, constant: TBAppKitSpacing.page),
            pageStack.bottomAnchor.constraint(equalTo: docView.bottomAnchor, constant: -TBAppKitSpacing.page),
        ])

        // Header
        let hTitle = TBAppKitTheme.makeLabel("内核驱动诊断与应急中心", font: TBAppKitFont.pageTitle)
        let hSub = TBAppKitTheme.makeLabel("ThinkBookFan.kext v2.0.0 · ThinkBookSMU.kext · NullMoth NVRM · 遥测稳定性健康", font: TBAppKitFont.pageSubtitle, color: TBAppKitColor.textSecondary)
        let hLeft = NSStackView(views: [hTitle, hSub])
        hLeft.orientation = .vertical
        hLeft.alignment = .leading
        hLeft.spacing = 2
        let hSp = NSView()
        hSp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let headerRow = NSStackView(views: [hLeft, hSp, healthHeaderPill, connHeaderPill])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 8
        pageStack.addArrangedSubview(headerRow)
        headerRow.widthAnchor.constraint(equalTo: pageStack.widthAnchor).isActive = true

        buildHealthCard(in: pageStack)
        buildFanDriverCard(in: pageStack)
        buildSmuFirmwareCard(in: pageStack)
        buildNvrmCard(in: pageStack)
        buildEmergencyCard(in: pageStack)
    }

    private func buildHealthCard(in pageStack: NSStackView) {
        let stack = makeCardStack(inside: healthCard)
        let titleLbl = TBAppKitTheme.makeLabel("稳定性与遥测健康中心", font: TBAppKitFont.sectionTitle)
        let subLbl = TBAppKitTheme.makeLabel("实时监控传感器毛刺过滤、EC 采样新鲜度、IOKit/IPC 重连韧性与 SMU 下发延迟", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary)
        let tCol = NSStackView(views: [titleLbl, subLbl])
        tCol.orientation = .vertical
        tCol.alignment = .leading
        tCol.spacing = 1
        tCol.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let sp = NSView()
        sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let hdr = NSStackView(views: [healthCardBadge, tCol, sp, raplOfflinePill, healthWarnPill])
        hdr.orientation = .horizontal
        hdr.alignment = .centerY
        hdr.spacing = 8
        stack.addArrangedSubview(hdr)
        hdr.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // Fault latch banner
        faultBanner.strokeColor = TBAppKitColor.red.withAlphaComponent(0.55)
        let fIcon = NSImageView(image: TBAppKitTheme.symbolImage("exclamationmark.octagon.fill", pointSize: 18, weight: .semibold, color: .systemRed) ?? NSImage())
        let fTitle = TBAppKitTheme.makeLabel("风扇故障锁死保护已触发 (faultLatched)", font: NSFont.systemFont(ofSize: 13, weight: .bold))
        faultDescLabel.maximumNumberOfLines = 0
        faultDescLabel.lineBreakMode = .byWordWrapping
        faultDescLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let fCol = NSStackView(views: [fTitle, faultDescLabel])
        fCol.orientation = .vertical
        fCol.alignment = .leading
        fCol.spacing = 2
        clearFaultBtn.bezelStyle = .rounded
        clearFaultBtn.bezelColor = .systemRed
        clearFaultBtn.contentTintColor = .white
        clearFaultBtn.image = TBAppKitTheme.symbolImage("checkmark.shield.fill", pointSize: 11, weight: .semibold, color: .white)
        clearFaultBtn.imagePosition = .imageLeading
        clearFaultBtn.target = self
        clearFaultBtn.action = #selector(clearFaultClicked)
        let fSp = NSView()
        fSp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let fRow = NSStackView(views: [fIcon, fCol, fSp, clearFaultBtn])
        fRow.orientation = .horizontal
        fRow.alignment = .centerY
        fRow.spacing = 12
        fRow.translatesAutoresizingMaskIntoConstraints = false
        faultBanner.addSubview(fRow)
        NSLayoutConstraint.activate([
            fRow.leadingAnchor.constraint(equalTo: faultBanner.leadingAnchor, constant: TBAppKitSpacing.compactCardPadding),
            fRow.trailingAnchor.constraint(equalTo: faultBanner.trailingAnchor, constant: -TBAppKitSpacing.compactCardPadding),
            fRow.topAnchor.constraint(equalTo: faultBanner.topAnchor, constant: TBAppKitSpacing.compactCardPadding),
            fRow.bottomAnchor.constraint(equalTo: faultBanner.bottomAnchor, constant: -TBAppKitSpacing.compactCardPadding),
        ])
        faultBanner.isHidden = true
        stack.addArrangedSubview(faultBanner)
        faultBanner.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // Config warn banner
        configWarnBanner.strokeColor = TBAppKitColor.orange.withAlphaComponent(0.5)
        let cIcon = NSImageView(image: TBAppKitTheme.symbolImage("doc.badge.gearshape.fill", pointSize: 15, weight: .semibold, color: TBAppKitColor.orange) ?? NSImage())
        let cTitle = TBAppKitTheme.makeLabel("配置文件已触发自动恢复", font: NSFont.systemFont(ofSize: 12, weight: .semibold))
        configWarnDescLabel.maximumNumberOfLines = 0
        configWarnDescLabel.lineBreakMode = .byWordWrapping
        configWarnDescLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let cCol = NSStackView(views: [cTitle, configWarnDescLabel])
        cCol.orientation = .vertical
        cCol.alignment = .leading
        cCol.spacing = 2
        let cRow = NSStackView(views: [cIcon, cCol])
        cRow.orientation = .horizontal
        cRow.alignment = .centerY
        cRow.spacing = 10
        cRow.translatesAutoresizingMaskIntoConstraints = false
        configWarnBanner.addSubview(cRow)
        NSLayoutConstraint.activate([
            cRow.leadingAnchor.constraint(equalTo: configWarnBanner.leadingAnchor, constant: TBAppKitSpacing.compactCardPadding),
            cRow.trailingAnchor.constraint(equalTo: configWarnBanner.trailingAnchor, constant: -TBAppKitSpacing.compactCardPadding),
            cRow.topAnchor.constraint(equalTo: configWarnBanner.topAnchor, constant: TBAppKitSpacing.compactCardPadding),
            cRow.bottomAnchor.constraint(equalTo: configWarnBanner.bottomAnchor, constant: -TBAppKitSpacing.compactCardPadding),
        ])
        configWarnBanner.isHidden = true
        stack.addArrangedSubview(configWarnBanner)
        configWarnBanner.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // 8 health metric tiles (4 x 2 grid)
        let row1 = NSStackView(views: [tileUptime, tileSensorGlitch, tileRaplGlitch, tileEcSweeps])
        row1.orientation = .horizontal
        row1.distribution = .fillEqually
        row1.spacing = 10
        stack.addArrangedSubview(row1)
        row1.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let row2 = NSStackView(views: [tileFanReconnect, tileGpuFailures, tileSmuApplies, tileIpcReconnect])
        row2.orientation = .horizontal
        row2.distribution = .fillEqually
        row2.spacing = 10
        stack.addArrangedSubview(row2)
        row2.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // Warnings list
        warningsBox.strokeWidth = 0
        let wStack = NSStackView()
        wStack.orientation = .vertical
        wStack.alignment = .leading
        wStack.spacing = 6
        wStack.translatesAutoresizingMaskIntoConstraints = false
        warningsBox.addSubview(wStack)
        NSLayoutConstraint.activate([
            wStack.leadingAnchor.constraint(equalTo: warningsBox.leadingAnchor, constant: TBAppKitSpacing.compactCardPadding),
            wStack.trailingAnchor.constraint(equalTo: warningsBox.trailingAnchor, constant: -TBAppKitSpacing.compactCardPadding),
            wStack.topAnchor.constraint(equalTo: warningsBox.topAnchor, constant: TBAppKitSpacing.compactCardPadding),
            wStack.bottomAnchor.constraint(equalTo: warningsBox.bottomAnchor, constant: -TBAppKitSpacing.compactCardPadding),
        ])
        let wIcon = NSImageView(image: TBAppKitTheme.symbolImage("exclamationmark.triangle.fill", pointSize: 11.5, weight: .semibold, color: TBAppKitColor.orange) ?? NSImage())
        let wHdr = NSStackView(views: [wIcon, warningsTitleLabel])
        wHdr.orientation = .horizontal
        wHdr.spacing = 5
        wStack.addArrangedSubview(wHdr)
        warningsListStack.orientation = .vertical
        warningsListStack.alignment = .leading
        warningsListStack.spacing = 4
        wStack.addArrangedSubview(warningsListStack)
        warningsListStack.widthAnchor.constraint(equalTo: wStack.widthAnchor).isActive = true

        warningsBox.isHidden = true
        stack.addArrangedSubview(warningsBox)
        warningsBox.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        pageStack.addArrangedSubview(healthCard)
        healthCard.widthAnchor.constraint(equalTo: pageStack.widthAnchor).isActive = true
    }

    private func buildFanDriverCard(in pageStack: NSStackView) {
        let card = TBCardView(cornerRadius: TBAppKitRadius.card)
        let stack = makeCardStack(inside: card)

        let badge = TBIconBadgeView(symbol: "fan.desk.fill", color: TBAppKitColor.cyan, size: 26, cornerRadius: 7)
        let title = TBAppKitTheme.makeLabel("ThinkBookFan.kext v2.0.0", font: TBAppKitFont.sectionTitle)
        let sp = NSView()
        sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let hdr = NSStackView(views: [badge, title, sp, fanHexLabel])
        hdr.orientation = .horizontal
        hdr.alignment = .centerY
        hdr.spacing = 8
        stack.addArrangedSubview(hdr)
        hdr.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let flagItems: [(String, UInt32, NSColor)] = [
            ("kFanStateOwned (已持租约)", UInt32(kFanStateOwned), TBAppKitColor.green),
            ("kFanStateRestorePending (待还原)", UInt32(kFanStateRestorePending), .systemYellow),
            ("kFanStateOffline (驱动离线)", UInt32(kFanStateOffline), TBAppKitColor.red),
            ("kFanStateAdminRevoked (管理员撤销)", UInt32(kFanStateAdminRevoked), TBAppKitColor.red),
            ("kFanStateFullSpeedBlocked (全速硬件锁)", UInt32(kFanStateFullSpeedBlocked), TBAppKitColor.orange),
        ]
        let pillRow1 = NSStackView()
        pillRow1.orientation = .horizontal
        pillRow1.spacing = 8
        let pillRow2 = NSStackView()
        pillRow2.orientation = .horizontal
        pillRow2.spacing = 8

        for (idx, item) in flagItems.enumerated() {
            let pillCard = TBCardView(cornerRadius: 999, fillColor: TBAppKitColor.inset)
            pillCard.strokeWidth = 0
            let dot = NSView()
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 3
            dot.translatesAutoresizingMaskIntoConstraints = false
            dot.widthAnchor.constraint(equalToConstant: 6).isActive = true
            dot.heightAnchor.constraint(equalToConstant: 6).isActive = true
            let lbl = TBAppKitTheme.makeLabel(item.0, font: NSFont.systemFont(ofSize: 10.5, weight: .regular))
            let row = NSStackView(views: [dot, lbl])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 5
            row.translatesAutoresizingMaskIntoConstraints = false
            pillCard.addSubview(row)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: pillCard.leadingAnchor, constant: 8),
                row.trailingAnchor.constraint(equalTo: pillCard.trailingAnchor, constant: -8),
                row.topAnchor.constraint(equalTo: pillCard.topAnchor, constant: 4),
                row.bottomAnchor.constraint(equalTo: pillCard.bottomAnchor, constant: -4),
            ])
            flagPills[item.1] = (pillCard, dot, lbl, item.2)
            if idx < 3 { pillRow1.addArrangedSubview(pillCard) } else { pillRow2.addArrangedSubview(pillCard) }
        }
        stack.addArrangedSubview(pillRow1)
        stack.addArrangedSubview(pillRow2)

        let fRow1 = NSStackView(views: [
            makeFieldColumn("看门狗租约剩余", fanLeaseVal),
            makeFieldColumn("驱动还权次数 (restoreCount)", fanRestoreCountVal),
            makeFieldColumn("还权错误掩码 (restoreErrorMask)", fanRestoreMaskVal),
        ])
        fRow1.orientation = .horizontal
        fRow1.distribution = .fillEqually
        fRow1.spacing = 20
        stack.addArrangedSubview(fRow1)
        fRow1.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let fRow2 = NSStackView(views: [
            makeFieldColumn("固件满速开关 (fullSpeed)", fanFullSpeedVal),
            makeFieldColumn("失速锁死告警 (faultLatched)", fanFaultVal),
            makeFieldColumn("最新控制决策", fanDecisionVal),
        ])
        fRow2.orientation = .horizontal
        fRow2.distribution = .fillEqually
        fRow2.spacing = 20
        stack.addArrangedSubview(fRow2)
        fRow2.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        fanErrLabel.isHidden = true
        stack.addArrangedSubview(fanErrLabel)

        pageStack.addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: pageStack.widthAnchor).isActive = true
    }

    private func buildSmuFirmwareCard(in pageStack: NSStackView) {
        let card = TBCardView(cornerRadius: TBAppKitRadius.card)
        let stack = makeCardStack(inside: card)

        let badge = TBIconBadgeView(symbol: "cpu", color: TBAppKitColor.indigo, size: 26, cornerRadius: 7)
        let title = TBAppKitTheme.makeLabel("ThinkBookSMU.kext 与固件限制", font: TBAppKitFont.sectionTitle)
        let sp = NSView()
        sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let hdr = NSStackView(views: [badge, title, sp, smuRaplPill])
        hdr.orientation = .horizontal
        hdr.alignment = .centerY
        hdr.spacing = 8
        stack.addArrangedSubview(hdr)
        hdr.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        smuCoContainer.orientation = .vertical
        smuCoContainer.alignment = .leading
        smuCoContainer.spacing = 2
        smuCoContainer.addArrangedSubview(smuCoTitle)
        smuCoContainer.addArrangedSubview(smuCoVal)

        let smuRow = NSStackView(views: [
            makeFieldColumn("当前生效 RAPL 功耗", smuPowerVal),
            makeFieldColumn(smuWallsTitle, smuWallsVal),
            smuCoContainer,
        ])
        smuRow.orientation = .horizontal
        smuRow.distribution = .fillEqually
        smuRow.spacing = 16
        stack.addArrangedSubview(smuRow)
        smuRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        smuErrLabel.isHidden = true
        stack.addArrangedSubview(smuErrLabel)

        let div = NSView()
        div.wantsLayer = true
        div.layer?.backgroundColor = TBAppKitColor.divider.cgColor
        div.translatesAutoresizingMaskIntoConstraints = false
        div.heightAnchor.constraint(equalToConstant: 1).isActive = true
        stack.addArrangedSubview(div)
        div.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let wqaLbl = TBAppKitTheme.makeLabel("EC WQA9 固件上报限值", font: NSFont.systemFont(ofSize: 11.5, weight: .semibold), color: TBAppKitColor.textSecondary)
        let cSp = NSView()
        cSp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        crossSplPill.isHidden = true
        let wqaHdr = NSStackView(views: [wqaLbl, cSp, crossSplPill])
        wqaHdr.orientation = .horizontal
        wqaHdr.alignment = .centerY
        stack.addArrangedSubview(wqaHdr)
        wqaHdr.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let orderedKeys: [(key: String, title: String, unit: String, isCrossLoad: Bool)] = [
            ("cpu_spl_w", "EC SPL", "W", false),
            ("cpu_sppt_w", "EC SPPT", "W", false),
            ("cpu_fppt_w", "EC FPPT", "W", false),
            ("cpu_cross_spl_w", "EC0.CCP2 Cross SPL", "W", true),
            ("cpu_tlim_c", "EC Tlim", "°C", false),
            ("gpu_ctgp_w", "GPU cTGP", "W", false),
            ("gpu_dboost_w", "DynBoost", "W", false),
        ]
        let fwRow1 = NSStackView()
        fwRow1.orientation = .horizontal
        fwRow1.distribution = .fillEqually
        fwRow1.spacing = 10
        let fwRow2 = NSStackView()
        fwRow2.orientation = .horizontal
        fwRow2.distribution = .fillEqually
        fwRow2.spacing = 10

        for (idx, item) in orderedKeys.enumerated() {
            let tile = TBDiagMetricTileView(title: item.title, isHighlightedIndigo: item.isCrossLoad)
            firmwareTiles[item.key] = tile
            if idx < 4 { fwRow1.addArrangedSubview(tile) } else { fwRow2.addArrangedSubview(tile) }
        }
        let filler = NSView()
        fwRow2.addArrangedSubview(filler)
        stack.addArrangedSubview(fwRow1)
        fwRow1.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        stack.addArrangedSubview(fwRow2)
        fwRow2.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        pageStack.addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: pageStack.widthAnchor).isActive = true
    }

    private func buildNvrmCard(in pageStack: NSStackView) {
        let card = TBCardView(cornerRadius: TBAppKitRadius.card)
        let stack = makeCardStack(inside: card)

        let badge = TBIconBadgeView(symbol: "display.2", color: TBAppKitColor.gpuAccent, size: 26, cornerRadius: 7)
        let title = TBAppKitTheme.makeLabel("NullMoth NVRM (NVIDIA RTX 5060)", font: TBAppKitFont.sectionTitle)
        let sp = NSView()
        sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        nvrmPStatePill.isHidden = true
        let hdr = NSStackView(views: [badge, title, sp, nvrmPStatePill])
        hdr.orientation = .horizontal
        hdr.alignment = .centerY
        hdr.spacing = 8
        stack.addArrangedSubview(hdr)
        hdr.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let row = NSStackView(views: [
            makeFieldColumn("NVRM 核温", nvrmTempVal),
            makeFieldColumn("EC GPU 温度", nvrmEcTempVal),
            makeFieldColumn("闭环取大值 (effectiveGpuC)", nvrmEffTempVal),
            makeFieldColumn("采样延迟", nvrmAgeVal),
        ])
        row.orientation = .horizontal
        row.distribution = .fillEqually
        row.spacing = 16
        stack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        pageStack.addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: pageStack.widthAnchor).isActive = true
    }

    private func buildEmergencyCard(in pageStack: NSStackView) {
        let card = TBCardView(cornerRadius: TBAppKitRadius.card)
        card.strokeColor = TBAppKitColor.orange.withAlphaComponent(0.35)
        let stack = makeCardStack(inside: card)

        let badge = TBIconBadgeView(symbol: "cross.case.fill", color: TBAppKitColor.orange, size: 26, cornerRadius: 7)
        let title = TBAppKitTheme.makeLabel("应急安全与诊断导出", font: TBAppKitFont.sectionTitle)
        let hdr = NSStackView(views: [badge, title])
        hdr.orientation = .horizontal
        hdr.alignment = .centerY
        hdr.spacing = 8
        stack.addArrangedSubview(hdr)

        for (btn, color, icon, action) in [
            (releaseECBtn, TBAppKitColor.orange, "shield.lefthalf.filled", #selector(releaseECClicked)),
            (resetCoBtn, NSColor.systemRed, "arrow.uturn.backward.circle.fill", #selector(resetCoClicked)),
            (exportBtn, TBAppKitColor.indigo, "square.and.arrow.up.fill", #selector(exportClicked)),
        ] as [(NSButton, NSColor, String, Selector)] {
            btn.bezelStyle = .rounded
            btn.bezelColor = color
            btn.contentTintColor = .white
            btn.image = TBAppKitTheme.symbolImage(icon, pointSize: 12, weight: .semibold, color: .white)
            btn.imagePosition = .imageLeading
            btn.target = self
            btn.action = action
        }

        let btnRow = NSStackView(views: [releaseECBtn, resetCoBtn, exportBtn])
        btnRow.orientation = .horizontal
        btnRow.distribution = .fillEqually
        btnRow.spacing = 12
        stack.addArrangedSubview(btnRow)
        btnRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let checkIcon = NSImageView(image: TBAppKitTheme.symbolImage("checkmark.circle.fill", pointSize: 12, weight: .semibold, color: .systemGreen) ?? NSImage())
        let revealBtn = NSButton(title: "在访达中显示", target: self, action: #selector(revealExportClicked))
        revealBtn.bezelStyle = .rounded
        revealBtn.controlSize = .small
        exportPathLabel.lineBreakMode = .byTruncatingMiddle
        exportPathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let eSp = NSView()
        eSp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        exportSuccessRow.orientation = .horizontal
        exportSuccessRow.alignment = .centerY
        exportSuccessRow.spacing = 8
        exportSuccessRow.addArrangedSubview(checkIcon)
        exportSuccessRow.addArrangedSubview(exportPathLabel)
        exportSuccessRow.addArrangedSubview(eSp)
        exportSuccessRow.addArrangedSubview(revealBtn)
        exportSuccessRow.isHidden = true
        stack.addArrangedSubview(exportSuccessRow)
        exportSuccessRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        pageStack.addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: pageStack.widthAnchor).isActive = true
    }

    private func makeCardStack(inside card: TBCardView) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: TBAppKitSpacing.cardPadding),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -TBAppKitSpacing.cardPadding),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: TBAppKitSpacing.cardPadding),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -TBAppKitSpacing.cardPadding),
        ])
        return stack
    }

    private func makeFieldColumn(_ title: String, _ valueLabel: NSTextField) -> NSStackView {
        makeFieldColumn(TBAppKitTheme.makeLabel(title, font: TBAppKitFont.micro, color: TBAppKitColor.textSecondary), valueLabel)
    }

    private func makeFieldColumn(_ titleLabel: NSTextField, _ valueLabel: NSTextField) -> NSStackView {
        let col = NSStackView(views: [titleLabel, valueLabel])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 2
        return col
    }

    // MARK: - Actions

    @objc private func clearFaultClicked() {
        store.clearFaultLatch(triggerHUD: true)
    }

    @objc private func releaseECClicked() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "确认立即释放风扇控制权还给 EC？"
        alert.informativeText = "将立刻切换为「原厂托管」并调用内核 releaseAuto，后续温控交由 ThinkBook EC 原厂固件负责。"
        alert.addButton(withTitle: "立即释放")
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn {
            store.releaseAutoEC()
        }
    }

    @objc private func resetCoClicked() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "确认重置 CPU 负压归零 (CO = 0)？"
        alert.informativeText = "将通过 ryzenadj 立刻把当前档位的 All-Core Curve Optimizer 复位至 0 并写入配置。"
        alert.addButton(withTitle: "重置归零")
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn {
            store.resetCpuCoZero()
        }
    }

    @objc private func exportClicked() {
        let panel = NSSavePanel()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        panel.nameFieldStringValue = "ThinkBook-Diagnostics-\(formatter.string(from: Date())).tar.gz"
        panel.allowedContentTypes = [UTType.gzip]
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let url = panel.url else { return }
        isExporting = true
        exportBtn.isEnabled = false
        exportBtn.title = "正在打包..."
        Task {
            _ = await store.exportDiagnostics(to: url)
            isExporting = false
            reloadFromStore()
        }
    }

    @objc private func revealExportClicked() {
        if let url = lastExportedURL ?? store.lastExportSuccessURL {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    // MARK: - Reload

    private func reloadFromStore() {
        if liveScrollGuard?.deferIfScrolling() == true { return }
        let snap = store.snapshot
        let health = store.daemonHealth
        let gradeColor = TBAppKitTheme.healthGradeColor(health.grade)

        healthHeaderPill.update(
            text: "健康：\(ThinkBookTheme.healthGradeTitle(health.grade))",
            icon: ThinkBookTheme.healthGradeIcon(health.grade),
            color: gradeColor
        )
        connHeaderPill.update(text: "守护状态：\(store.connectionState.label)", color: store.isConnected ? TBAppKitColor.green : TBAppKitColor.orange)

        healthCardBadge.update(symbol: ThinkBookTheme.healthGradeIcon(health.grade), color: gradeColor)
        healthCard.strokeColor = store.hasHealthWarning ? gradeColor.withAlphaComponent(0.55) : TBAppKitColor.border
        raplOfflinePill.isHidden = health.raplAvailable
        if health.grade != .healthy {
            healthWarnPill.isHidden = false
            healthWarnPill.update(text: ThinkBookTheme.healthGradeTitle(health.grade), icon: ThinkBookTheme.healthGradeIcon(health.grade), color: gradeColor)
        } else {
            healthWarnPill.isHidden = true
        }

        if let fault = snap.faultLatched {
            faultBanner.isHidden = false
            faultDescLabel.stringValue = "原因：\(fault)。风扇控制权已还给 EC 保障硬件安全；确认传感器恢复正常后可一键解除锁死。"
            clearFaultBtn.isEnabled = store.isConnected
        } else {
            faultBanner.isHidden = true
        }

        if let cfgWarn = health.configRecoveredWarning {
            configWarnBanner.isHidden = false
            configWarnDescLabel.stringValue = cfgWarn
        } else {
            configWarnBanner.isHidden = true
        }

        tileUptime.update(
            value: ThinkBookTheme.durationSummary(health.uptimeSec),
            detail: "Tick \(health.tickCount) 次",
            accent: TBAppKitColor.green
        )
        tileSensorGlitch.update(
            value: TBAppKitTheme.plainInt(health.sensorGlitchesRejected),
            detail: "EC / 温度离群值过滤",
            accent: health.sensorGlitchesRejected > 0 ? TBAppKitColor.orange : TBAppKitColor.textPrimary
        )
        tileRaplGlitch.update(
            value: TBAppKitTheme.plainInt(health.raplGlitchesRejected),
            detail: "封装功耗跳变抑制",
            accent: health.raplGlitchesRejected > 0 ? TBAppKitColor.orange : TBAppKitColor.textPrimary
        )
        tileEcSweeps.update(
            value: "\(health.duplicateEcSweeps) / \(health.staleEcSweeps)",
            detail: "EC 轮询新鲜度统计",
            accent: health.staleEcSweeps > 0 ? TBAppKitColor.orange : TBAppKitColor.textPrimary
        )
        tileFanReconnect.update(
            value: "\(health.fanReconnectCount) / \(health.fanConsecutiveFailures)",
            detail: "内核连接自愈计数",
            accent: health.fanConsecutiveFailures > 0 ? TBAppKitColor.red : (health.fanReconnectCount > 0 ? TBAppKitColor.orange : TBAppKitColor.cyan)
        )
        tileGpuFailures.update(
            value: "\(health.gpuPollFailures) / \(health.gpuConsecutiveFailures)",
            detail: "NullMoth NVRM 采样",
            accent: health.gpuConsecutiveFailures > 0 ? TBAppKitColor.orange : TBAppKitColor.textPrimary
        )
        let smuLatencyText = health.smuLastDurationMs.map { "\($0) ms" } ?? "—"
        tileSmuApplies.update(
            value: "\(health.smuApplyCount) / \(health.smuFailureCount)",
            detail: "最近耗时 \(smuLatencyText)",
            accent: health.smuFailureCount > 0 ? TBAppKitColor.orange : TBAppKitColor.indigo
        )
        tileIpcReconnect.update(
            value: TBAppKitTheme.plainInt(store.ipcReconnectCount),
            detail: "Unix Socket 断线恢复",
            accent: store.ipcReconnectCount > 0 ? TBAppKitColor.orange : TBAppKitColor.teal
        )

        let warningsKey = health.activeWarnings.joined(separator: ";;")
        if warningsKey != lastWarningsKey {
            lastWarningsKey = warningsKey
            for sub in warningsListStack.arrangedSubviews {
                warningsListStack.removeArrangedSubview(sub)
                sub.removeFromSuperview()
            }
            if health.activeWarnings.isEmpty {
                warningsBox.isHidden = true
            } else {
                warningsBox.isHidden = false
                warningsTitleLabel.stringValue = "当前活跃告警 (\(health.activeWarnings.count))"
                for w in health.activeWarnings {
                    let dot = NSView()
                    dot.wantsLayer = true
                    dot.layer?.cornerRadius = 2.5
                    dot.layer?.backgroundColor = TBAppKitColor.orange.cgColor
                    dot.translatesAutoresizingMaskIntoConstraints = false
                    dot.widthAnchor.constraint(equalToConstant: 5).isActive = true
                    dot.heightAnchor.constraint(equalToConstant: 5).isActive = true
                    let lbl = TBAppKitTheme.makeLabel(w, font: TBAppKitFont.caption)
                    lbl.maximumNumberOfLines = 0
                    lbl.lineBreakMode = .byWordWrapping
                    lbl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                    let r = NSStackView(views: [dot, lbl])
                    r.orientation = .horizontal
                    r.alignment = .centerY
                    r.spacing = 6
                    warningsListStack.addArrangedSubview(r)
                    r.widthAnchor.constraint(equalTo: warningsListStack.widthAnchor).isActive = true
                }
            }
        }

        // Fan driver card
        let flags = snap.driverFlags
        TBAppKitTheme.setTextIfChanged(fanHexLabel, String(format: "flags 0x%02x · last_kr 0x%08x", flags, snap.lastIOReturn))
        if lastDriverFlags != flags {
            lastDriverFlags = flags
            for (mask, ui) in flagPills {
                let active = (flags & mask) != 0
                ui.dot.layer?.backgroundColor = (active ? ui.color : TBAppKitColor.textSecondary.withAlphaComponent(0.35)).cgColor
                ui.label.font = NSFont.systemFont(ofSize: 10.5, weight: active ? .semibold : .regular)
                ui.card.fillColor = active ? ui.color.withAlphaComponent(0.14) : TBAppKitColor.inset
            }
        }
        TBAppKitTheme.setTextIfChanged(fanLeaseVal, "\(snap.leaseRemainingMs) ms / 5000 ms")
        TBAppKitTheme.setTextIfChanged(fanRestoreCountVal, TBAppKitTheme.plainInt(snap.restoreCount))
        TBAppKitTheme.setTextIfChanged(fanRestoreMaskVal, String(format: "0x%08x", snap.restoreErrorMask))
        TBAppKitTheme.setTextIfChanged(fanFullSpeedVal, snap.fullSpeed ? "已激活" : "正常")
        TBAppKitTheme.setTextIfChanged(fanFaultVal, snap.faultLatched ?? "无")
        TBAppKitTheme.setTextIfChanged(fanDecisionVal, "\(snap.action.rawValue) · \(snap.reason)")
        if let dErr = snap.driverError {
            fanErrLabel.isHidden = false
            TBAppKitTheme.setTextIfChanged(fanErrLabel, "驱动错误：\(dErr)")
        } else {
            fanErrLabel.isHidden = true
        }

        // SMU & Firmware
        let raplReady = snap.cpuPackagePowerW != nil || health.raplAvailable
        smuRaplPill.update(
            text: raplReady ? "v1.1.0 (RAPL 只读 MSR 已就绪)" : "v1.0.0（升级 v1.1.0 后点亮 RAPL 实时功耗）",
            color: raplReady ? TBAppKitColor.green : TBAppKitColor.textSecondary
        )
        TBAppKitTheme.setTextIfChanged(smuPowerVal, TBAppKitTheme.wattsString(snap.cpuPackagePowerW))
        if let tuning = snap.cpuTuning {
            TBAppKitTheme.setTextIfChanged(smuWallsTitle, "SMU 功耗墙")
            TBAppKitTheme.setTextIfChanged(smuWallsVal, "\(tuning.stapmW) / \(tuning.slowW) / \(tuning.fastW) W")
            smuCoContainer.isHidden = false
            TBAppKitTheme.setTextIfChanged(smuCoVal, "\(tuning.tctlC)°C · \(TBAppKitTheme.coSummary(tuning))")
        } else {
            TBAppKitTheme.setTextIfChanged(smuWallsTitle, "SMU 应用状态")
            TBAppKitTheme.setTextIfChanged(smuWallsVal, (snap.observeOnly || store.activeProfile.isFactoryAuto) ? "观察/托管中" : "等待首次刷新")
            smuCoContainer.isHidden = true
        }
        if let smuErr = snap.cpuTuningError {
            smuErrLabel.isHidden = false
            TBAppKitTheme.setTextIfChanged(smuErrLabel, "SMU 错误：\(smuErr)")
        } else {
            smuErrLabel.isHidden = true
        }
        if let crossSpl = snap.firmwareLimits["cpu_cross_spl_w"] {
            crossSplPill.isHidden = false
            crossSplPill.update(text: "双烤交叉墙 EC0.CCP2：\(crossSpl) W", icon: "bolt.shield.fill", color: TBAppKitColor.indigo)
        } else {
            crossSplPill.isHidden = true
        }
        let unitMap: [String: String] = ["cpu_tlim_c": "°C"]
        for (key, tile) in firmwareTiles {
            let unit = unitMap[key] ?? "W"
            let val = snap.firmwareLimits[key].map { "\($0) \(unit)" } ?? "—"
            let detail = key == "cpu_cross_spl_w" ? "双烤 CPU 协作硬墙" : key
            tile.update(value: val, detail: detail, accent: key == "cpu_cross_spl_w" ? TBAppKitColor.indigo : TBAppKitColor.textPrimary)
        }

        // NVRM
        if let p = snap.gpuPState {
            nvrmPStatePill.isHidden = false
            nvrmPStatePill.update(text: p, color: TBAppKitTheme.pStateColor(p))
        } else {
            nvrmPStatePill.isHidden = true
        }
        TBAppKitTheme.setTextIfChanged(nvrmTempVal, TBAppKitTheme.tempString(snap.nvrmGpuC))
        TBAppKitTheme.setTextIfChanged(nvrmEcTempVal, TBAppKitTheme.tempString(snap.ecGpuC))
        TBAppKitTheme.setTextIfChanged(nvrmEffTempVal, TBAppKitTheme.tempString(snap.effectiveGpuC))
        TBAppKitTheme.setTextIfChanged(nvrmAgeVal, snap.gpuSampleAgeSec.map { String(format: "%.2f s", $0) } ?? "—")

        // Emergency buttons
        releaseECBtn.isEnabled = store.isConnected
        resetCoBtn.isEnabled = store.isConnected && !store.biosCoTakeover && snap.autoCoProbe.status != .running
        if !isExporting {
            if exportBtn.title != "导出诊断包 (.tar.gz)" { exportBtn.title = "导出诊断包 (.tar.gz)" }
            exportBtn.isEnabled = true
        }
        if let url = store.lastExportSuccessURL {
            lastExportedURL = url
            exportSuccessRow.isHidden = false
            TBAppKitTheme.setTextIfChanged(exportPathLabel, "已导出诊断归档：\(url.path)")
        } else {
            exportSuccessRow.isHidden = true
        }
    }

    private func refreshAppearance() {
        rootView.effectiveAppearance.performAsCurrentDrawingAppearance {
            rootView.layer?.backgroundColor = TBAppKitColor.canvas.cgColor
            scrollView.backgroundColor = TBAppKitColor.canvas
        }
    }
}

private final class TBDiagMetricTileView: TBCardView {
    private let titleLbl: NSTextField
    private let valueLbl = TBAppKitTheme.makeLabel("—", font: NSFont.monospacedDigitSystemFont(ofSize: 15, weight: .bold))
    private let detailLbl = TBAppKitTheme.makeLabel("", font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular), color: TBAppKitColor.textSecondary)

    init(title: String, isHighlightedIndigo: Bool = false) {
        self.titleLbl = TBAppKitTheme.makeLabel(
            title,
            font: NSFont.systemFont(ofSize: 10.5, weight: isHighlightedIndigo ? .semibold : .medium),
            color: isHighlightedIndigo ? TBAppKitColor.indigo : TBAppKitColor.textSecondary
        )
        super.init(cornerRadius: TBAppKitRadius.nested, fillColor: TBAppKitColor.inset)
        if isHighlightedIndigo {
            strokeColor = TBAppKitColor.indigo.withAlphaComponent(0.35)
        }
        let col = NSStackView(views: [titleLbl, valueLbl, detailLbl])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 3
        col.translatesAutoresizingMaskIntoConstraints = false
        addSubview(col)
        NSLayoutConstraint.activate([
            col.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TBAppKitSpacing.compactCardPadding),
            col.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -TBAppKitSpacing.compactCardPadding),
            col.topAnchor.constraint(equalTo: topAnchor, constant: TBAppKitSpacing.compactCardPadding),
            col.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -TBAppKitSpacing.compactCardPadding),
        ])
    }

    private var lastValue: String = ""
    private var lastDetail: String = ""
    private var lastAccentKey: String = ""

    func update(value: String, detail: String, accent: NSColor) {
        let accentKey = TBAppKitTheme.colorCacheKey(accent)
        if lastValue == value && lastDetail == detail && lastAccentKey == accentKey { return }
        lastValue = value
        lastDetail = detail
        lastAccentKey = accentKey
        TBAppKitTheme.setTextIfChanged(valueLbl, value)
        valueLbl.textColor = accent
        TBAppKitTheme.setTextIfChanged(detailLbl, detail)
    }
}
