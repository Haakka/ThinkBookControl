import AppKit
import Foundation
import ThinkBookShared

@MainActor
final class MainConsoleViewController: NSViewController {
    private let store: ControlCenterStore

    // Top-level split structure (direct Auto Layout constraints — no NSStackView gravity-area collapse)
    private let sidebarContainer = NSView()
    private let sidebarDivider = NSView()
    private let bottomDivider = NSView()
    private let detailContainer = NSView()
    private let detailStack = NSStackView()
    private var detailLeadingExpanded: NSLayoutConstraint?
    private var detailLeadingCollapsed: NSLayoutConstraint?

    // Sidebar header & sections
    private let brandBadge = TBIconBadgeView(symbol: "fanblades.fill", color: TBAppKitColor.gpuAccent, size: 28, cornerRadius: 8)
    private let collapseButton = NSButton()
    private let expandButton = NSButton()
    private let collapsedBar = NSView()
    private let collapsedTitleLabel = TBAppKitTheme.makeLabel("", font: NSFont.systemFont(ofSize: 13, weight: .semibold))
    private let collapsedDivider = NSView()
    private let expandedTopSpacer = NSView()
    private var expandedTopSpacerHeight: NSLayoutConstraint?

    private let sectionsStack = NSStackView()
    private var expandedSections: Set<ConsoleSidebarSection> = Set(ConsoleSidebarSection.allCases)
    private var sectionHeaders: [ConsoleSidebarSection: NSButton] = [:]
    private var sectionLists: [ConsoleSidebarSection: NSStackView] = [:]
    private var tabRows: [ConsoleTab: SidebarTabRowView] = [:]

    // Bottom hardware summary card
    private let hardwareCard = TBCardView(cornerRadius: TBAppKitRadius.card)
    private let hwProfileDot = NSView()
    private let hwProfileTitle = TBAppKitTheme.makeLabel("", font: NSFont.systemFont(ofSize: 11.5, weight: .semibold))
    private let hwPowerIcon = NSImageView()
    private let hwPowerLabel = TBAppKitTheme.makeLabel("", font: NSFont.systemFont(ofSize: 10.5, weight: .medium))
    private let hwCpuTempLabel = TBAppKitTheme.makeLabel("--°", font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .bold))
    private let hwGpuTempLabel = TBAppKitTheme.makeLabel("--°", font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .bold))
    private let hwFansLabel = TBAppKitTheme.makeLabel("-- / --", font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .bold), color: TBAppKitColor.cpuAccent, alignment: .right)
    private let hwActionButton = NSButton(title: "", target: nil, action: nil)

    // Banners
    private let trialBanner = TBAlertBannerView()
    private let connectionBanner = TBAlertBannerView()
    private let errorBanner = TBAlertBannerView()
    private var trialCountdownTimer: Timer?

    // Active child page host (single page alive at a time to keep RAM footprint minimal)
    private let pageHostView = NSView()
    private var activeTab: ConsoleTab?
    private var activePageController: NSViewController?
    private var keyMonitor: Any?

    private var isSidebarCollapsed = false {
        didSet {
            sidebarContainer.isHidden = isSidebarCollapsed
            sidebarDivider.isHidden = isSidebarCollapsed
            collapsedBar.isHidden = !isSidebarCollapsed
            collapsedDivider.isHidden = !isSidebarCollapsed
            expandedTopSpacer.isHidden = isSidebarCollapsed
            detailLeadingExpanded?.isActive = !isSidebarCollapsed
            detailLeadingCollapsed?.isActive = isSidebarCollapsed
        }
    }
    private var lastPowerIconKey: String = ""

    init(store: ControlCenterStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let root = ConsoleRootView()
        root.translatesAutoresizingMaskIntoConstraints = false
        root.wantsLayer = true
        root.onAppearanceChanged = { [weak self] in
            self?.refreshAppearanceColors()
            self?.refreshUI()
        }
        self.view = root

        buildSidebar()
        buildDetailArea()
        refreshAppearanceColors()
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        store.addObserver(self) { [weak self] in
            self?.refreshUI()
        }
        installKeyboardShortcuts()
        refreshUI()
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        stopTrialTimer()
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        store.removeObserver(self)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        if let pageView = activePageController?.view, pageView.frame != pageHostView.bounds {
            pageView.frame = pageHostView.bounds
        }
    }

    // MARK: - Build UI

    private func buildSidebar() {
        sidebarContainer.translatesAutoresizingMaskIntoConstraints = false
        sidebarContainer.wantsLayer = true
        sidebarDivider.translatesAutoresizingMaskIntoConstraints = false
        sidebarDivider.wantsLayer = true

        view.addSubview(sidebarContainer)
        view.addSubview(sidebarDivider)

        NSLayoutConstraint.activate([
            sidebarContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            sidebarContainer.topAnchor.constraint(equalTo: view.topAnchor),
            sidebarContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            sidebarContainer.widthAnchor.constraint(equalToConstant: 232),

            sidebarDivider.leadingAnchor.constraint(equalTo: sidebarContainer.trailingAnchor),
            sidebarDivider.topAnchor.constraint(equalTo: view.topAnchor),
            sidebarDivider.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            sidebarDivider.widthAnchor.constraint(equalToConstant: 1),
        ])

        // Brand Header (padded below traffic lights)
        let headerRow = NSStackView()
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.distribution = .fill
        headerRow.spacing = 7
        headerRow.translatesAutoresizingMaskIntoConstraints = false

        let brandTitle = TBAppKitTheme.makeLabel("ThinkBook Control", font: NSFont.systemFont(ofSize: 12.5, weight: .bold))
        brandTitle.setContentCompressionResistancePriority(.required, for: .horizontal)
        let brandSub = TBAppKitTheme.makeLabel("16p Gen 6 · v2.0", font: NSFont.systemFont(ofSize: 10, weight: .medium), color: TBAppKitColor.textSecondary)
        let brandText = NSStackView(views: [brandTitle, brandSub])
        brandText.orientation = .vertical
        brandText.alignment = .leading
        brandText.spacing = 1
        brandText.setContentHuggingPriority(.defaultLow, for: .horizontal)

        configureSidebarButton(collapseButton, toolTip: "收起侧边栏")
        headerRow.addArrangedSubview(brandBadge)
        headerRow.addArrangedSubview(brandText)
        headerRow.addArrangedSubview(collapseButton)

        // Scrollable 3-group navigation (flipped document view so items stay top-aligned)
        let navScroll = NSScrollView()
        navScroll.translatesAutoresizingMaskIntoConstraints = false
        navScroll.drawsBackground = false
        navScroll.hasVerticalScroller = true
        navScroll.hasHorizontalScroller = false
        navScroll.autohidesScrollers = true

        sectionsStack.orientation = .vertical
        sectionsStack.alignment = .leading
        sectionsStack.spacing = 12
        sectionsStack.translatesAutoresizingMaskIntoConstraints = false

        let navDoc = TBFlippedView()
        navDoc.translatesAutoresizingMaskIntoConstraints = false
        navDoc.addSubview(sectionsStack)
        navScroll.documentView = navDoc

        for section in ConsoleSidebarSection.allCases {
            let sectionBox = NSStackView()
            sectionBox.orientation = .vertical
            sectionBox.alignment = .leading
            sectionBox.spacing = 3

            let headerBtn = NSButton(title: section.title, target: self, action: #selector(toggleSection(_:)))
            headerBtn.isBordered = false
            headerBtn.alignment = .left
            headerBtn.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
            headerBtn.contentTintColor = TBAppKitColor.textTertiary
            headerBtn.tag = ConsoleSidebarSection.allCases.firstIndex(of: section) ?? 0
            sectionHeaders[section] = headerBtn
            sectionBox.addArrangedSubview(headerBtn)
            headerBtn.widthAnchor.constraint(equalTo: sectionBox.widthAnchor).isActive = true

            let tabList = NSStackView()
            tabList.orientation = .vertical
            tabList.alignment = .leading
            tabList.spacing = 2
            for tab in section.tabs {
                let row = SidebarTabRowView(tab: tab) { [weak self] chosen in
                    self?.store.selectedTab = chosen
                }
                tabRows[tab] = row
                tabList.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: tabList.widthAnchor).isActive = true
            }
            sectionLists[section] = tabList
            sectionBox.addArrangedSubview(tabList)
            tabList.widthAnchor.constraint(equalTo: sectionBox.widthAnchor).isActive = true

            sectionsStack.addArrangedSubview(sectionBox)
            sectionBox.widthAnchor.constraint(equalTo: sectionsStack.widthAnchor).isActive = true
        }

        bottomDivider.translatesAutoresizingMaskIntoConstraints = false
        bottomDivider.wantsLayer = true

        buildHardwareCard()

        sidebarContainer.addSubview(headerRow)
        sidebarContainer.addSubview(navScroll)
        sidebarContainer.addSubview(bottomDivider)
        sidebarContainer.addSubview(hardwareCard)

        NSLayoutConstraint.activate([
            headerRow.leadingAnchor.constraint(equalTo: sidebarContainer.leadingAnchor, constant: 12),
            headerRow.trailingAnchor.constraint(equalTo: sidebarContainer.trailingAnchor, constant: -10),
            headerRow.topAnchor.constraint(equalTo: sidebarContainer.topAnchor, constant: 38),

            navScroll.leadingAnchor.constraint(equalTo: sidebarContainer.leadingAnchor),
            navScroll.trailingAnchor.constraint(equalTo: sidebarContainer.trailingAnchor),
            navScroll.topAnchor.constraint(equalTo: headerRow.bottomAnchor, constant: 12),
            navScroll.bottomAnchor.constraint(equalTo: bottomDivider.topAnchor, constant: -8),

            navDoc.widthAnchor.constraint(equalTo: navScroll.contentView.widthAnchor),
            sectionsStack.leadingAnchor.constraint(equalTo: navDoc.leadingAnchor, constant: 10),
            sectionsStack.trailingAnchor.constraint(equalTo: navDoc.trailingAnchor, constant: -10),
            sectionsStack.topAnchor.constraint(equalTo: navDoc.topAnchor, constant: 4),
            sectionsStack.bottomAnchor.constraint(equalTo: navDoc.bottomAnchor, constant: -4),

            bottomDivider.leadingAnchor.constraint(equalTo: sidebarContainer.leadingAnchor),
            bottomDivider.trailingAnchor.constraint(equalTo: sidebarContainer.trailingAnchor),
            bottomDivider.heightAnchor.constraint(equalToConstant: 1),
            bottomDivider.bottomAnchor.constraint(equalTo: hardwareCard.topAnchor, constant: -12),

            hardwareCard.leadingAnchor.constraint(equalTo: sidebarContainer.leadingAnchor, constant: 12),
            hardwareCard.trailingAnchor.constraint(equalTo: sidebarContainer.trailingAnchor, constant: -12),
            hardwareCard.bottomAnchor.constraint(equalTo: sidebarContainer.bottomAnchor, constant: -12),
        ])
    }

    private func configureSidebarButton(_ button: NSButton, toolTip: String) {
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.title = ""
        button.image = TBAppKitTheme.symbolImage("sidebar.left", pointSize: 13, weight: .medium, color: TBAppKitColor.textSecondary)
        button.target = self
        button.action = #selector(toggleSidebarCollapsed)
        button.toolTip = toolTip
        button.setAccessibilityLabel(toolTip)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: 26).isActive = true
        button.heightAnchor.constraint(equalToConstant: 26).isActive = true
    }

    private func buildHardwareCard() {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        hardwareCard.addSubview(stack)

        hwProfileDot.translatesAutoresizingMaskIntoConstraints = false
        hwProfileDot.wantsLayer = true
        hwProfileDot.layer?.cornerRadius = 3.5
        hwProfileDot.widthAnchor.constraint(equalToConstant: 7).isActive = true
        hwProfileDot.heightAnchor.constraint(equalToConstant: 7).isActive = true

        hwPowerIcon.translatesAutoresizingMaskIntoConstraints = false
        hwPowerIcon.imageScaling = .scaleProportionallyDown

        let topRow = NSStackView(views: [hwProfileDot, hwProfileTitle])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = 6
        let sp1 = NSView()
        sp1.setContentHuggingPriority(.defaultLow, for: .horizontal)
        topRow.addArrangedSubview(sp1)
        topRow.addArrangedSubview(hwPowerIcon)
        topRow.addArrangedSubview(hwPowerLabel)
        stack.addArrangedSubview(topRow)
        topRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // Metrics row
        let tempTitle = TBAppKitTheme.makeLabel("CPU / GPU", font: NSFont.systemFont(ofSize: 9.5, weight: .medium), color: TBAppKitColor.textSecondary)
        let slash = TBAppKitTheme.makeLabel("/", font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .bold), color: TBAppKitColor.textTertiary)
        let tempValRow = NSStackView(views: [hwCpuTempLabel, slash, hwGpuTempLabel])
        tempValRow.orientation = .horizontal
        tempValRow.spacing = 3
        let tempCol = NSStackView(views: [tempTitle, tempValRow])
        tempCol.orientation = .vertical
        tempCol.alignment = .leading
        tempCol.spacing = 1

        let fanTitle = TBAppKitTheme.makeLabel("双风扇", font: NSFont.systemFont(ofSize: 9.5, weight: .medium), color: TBAppKitColor.textSecondary, alignment: .right)
        let fanCol = NSStackView(views: [fanTitle, hwFansLabel])
        fanCol.orientation = .vertical
        fanCol.alignment = .trailing
        fanCol.spacing = 1

        let metricsRow = NSStackView(views: [tempCol])
        metricsRow.orientation = .horizontal
        metricsRow.alignment = .centerY
        let sp2 = NSView()
        sp2.setContentHuggingPriority(.defaultLow, for: .horizontal)
        metricsRow.addArrangedSubview(sp2)
        metricsRow.addArrangedSubview(fanCol)
        stack.addArrangedSubview(metricsRow)
        metricsRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        hwActionButton.bezelStyle = .rounded
        hwActionButton.controlSize = .mini
        hwActionButton.target = self
        hwActionButton.action = #selector(hardwareCardButtonClicked)
        stack.addArrangedSubview(hwActionButton)
        hwActionButton.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: hardwareCard.leadingAnchor, constant: 11),
            stack.trailingAnchor.constraint(equalTo: hardwareCard.trailingAnchor, constant: -11),
            stack.topAnchor.constraint(equalTo: hardwareCard.topAnchor, constant: 11),
            stack.bottomAnchor.constraint(equalTo: hardwareCard.bottomAnchor, constant: -11),
        ])
    }

    private func buildDetailArea() {
        detailContainer.translatesAutoresizingMaskIntoConstraints = false
        detailContainer.wantsLayer = true
        view.addSubview(detailContainer)

        let expandedLead = detailContainer.leadingAnchor.constraint(equalTo: sidebarDivider.trailingAnchor)
        let collapsedLead = detailContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor)
        detailLeadingExpanded = expandedLead
        detailLeadingCollapsed = collapsedLead

        NSLayoutConstraint.activate([
            expandedLead,
            detailContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            detailContainer.topAnchor.constraint(equalTo: view.topAnchor),
            detailContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        detailStack.orientation = .vertical
        detailStack.alignment = .leading
        detailStack.distribution = .fill
        detailStack.spacing = 0
        detailStack.translatesAutoresizingMaskIntoConstraints = false
        detailContainer.addSubview(detailStack)

        NSLayoutConstraint.activate([
            detailStack.leadingAnchor.constraint(equalTo: detailContainer.leadingAnchor),
            detailStack.trailingAnchor.constraint(equalTo: detailContainer.trailingAnchor),
            detailStack.topAnchor.constraint(equalTo: detailContainer.topAnchor),
            detailStack.bottomAnchor.constraint(equalTo: detailContainer.bottomAnchor),
        ])

        // Collapsed top bar (hidden when sidebar is visible)
        collapsedBar.translatesAutoresizingMaskIntoConstraints = false
        collapsedBar.wantsLayer = true
        configureSidebarButton(expandButton, toolTip: "展开侧边栏")
        let barRow = NSStackView(views: [expandButton, collapsedTitleLabel])
        barRow.orientation = .horizontal
        barRow.alignment = .centerY
        barRow.spacing = 10
        barRow.translatesAutoresizingMaskIntoConstraints = false
        collapsedBar.addSubview(barRow)
        NSLayoutConstraint.activate([
            collapsedBar.heightAnchor.constraint(equalToConstant: 38),
            barRow.leadingAnchor.constraint(equalTo: collapsedBar.leadingAnchor, constant: 76),
            barRow.trailingAnchor.constraint(lessThanOrEqualTo: collapsedBar.trailingAnchor, constant: -16),
            barRow.centerYAnchor.constraint(equalTo: collapsedBar.centerYAnchor),
        ])
        collapsedBar.isHidden = true

        collapsedDivider.translatesAutoresizingMaskIntoConstraints = false
        collapsedDivider.wantsLayer = true
        collapsedDivider.heightAnchor.constraint(equalToConstant: 1).isActive = true
        collapsedDivider.isHidden = true

        expandedTopSpacer.translatesAutoresizingMaskIntoConstraints = false
        expandedTopSpacerHeight = expandedTopSpacer.heightAnchor.constraint(equalToConstant: 22)
        expandedTopSpacerHeight?.isActive = true

        pageHostView.translatesAutoresizingMaskIntoConstraints = false
        pageHostView.autoresizesSubviews = true

        detailStack.addArrangedSubview(collapsedBar)
        detailStack.addArrangedSubview(collapsedDivider)
        detailStack.addArrangedSubview(expandedTopSpacer)
        detailStack.addArrangedSubview(trialBanner)
        detailStack.addArrangedSubview(connectionBanner)
        detailStack.addArrangedSubview(errorBanner)
        detailStack.addArrangedSubview(pageHostView)

        for v in [collapsedBar, collapsedDivider, expandedTopSpacer, trialBanner, connectionBanner, errorBanner] {
            v.widthAnchor.constraint(equalTo: detailStack.widthAnchor).isActive = true
            v.setContentHuggingPriority(.required, for: .vertical)
            v.setContentCompressionResistancePriority(.required, for: .vertical)
        }
        pageHostView.widthAnchor.constraint(equalTo: detailStack.widthAnchor).isActive = true
        pageHostView.setContentHuggingPriority(.defaultLow, for: .vertical)
        pageHostView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
    }

    // MARK: - Refresh State

    private func refreshUI() {
        let selected = store.selectedTab
        TBAppKitTheme.setTextIfChanged(collapsedTitleLabel, selected.title)

        // Update sidebar sections & rows
        for section in ConsoleSidebarSection.allCases {
            let expanded = expandedSections.contains(section)
            if let list = sectionLists[section], list.isHidden == expanded {
                list.isHidden = !expanded
            }
            let arrow = expanded ? "▾ " : "▸ "
            let nextSecTitle = arrow + section.title
            if let btn = sectionHeaders[section], btn.title != nextSecTitle {
                btn.title = nextSecTitle
            }
            for tab in section.tabs {
                guard let row = tabRows[tab] else { continue }
                let dotColor: NSColor?
                if tab == .diagnostics && store.hasHealthWarning {
                    dotColor = healthIndicatorColor()
                } else if tab == .cpuTuning && store.isCooperativeEnabled && store.cooperativeStatus.cpuPowerShiftW != 0 {
                    dotColor = TBAppKitTheme.cooperativeRegimeColor(store.cooperativeStatus.regime)
                } else {
                    dotColor = nil
                }
                row.update(selected: tab == selected, accentColor: accentColor(for: tab), dotColor: dotColor)
            }
        }

        // Update Hardware Card
        let snap = store.snapshot
        let style = TBAppKitTheme.profileStyle(for: store.activeProfile)
        hwProfileDot.layer?.backgroundColor = style.accent.cgColor
        TBAppKitTheme.setTextIfChanged(hwProfileTitle, style.title)
        let powerColor = store.powerSource == .ac ? TBAppKitColor.powerAccent : TBAppKitColor.orange
        let powerKey = "\(store.powerSource.icon)|\(store.powerSource == .ac ? 1 : 0)|\(view.effectiveAppearance.name.rawValue)"
        if powerKey != lastPowerIconKey {
            lastPowerIconKey = powerKey
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                hwPowerIcon.image = TBAppKitTheme.symbolImage(store.powerSource.icon, pointSize: 10.5, weight: .medium, color: powerColor)
            }
        }
        TBAppKitTheme.setTextIfChanged(hwPowerLabel, store.powerSource.shortTitle)
        hwPowerLabel.textColor = powerColor
        TBAppKitTheme.setTextIfChanged(hwCpuTempLabel, TBAppKitTheme.compactTemp(snap.ecCpuC))
        hwCpuTempLabel.textColor = TBAppKitTheme.thermalColor(for: snap.ecCpuC)
        TBAppKitTheme.setTextIfChanged(hwGpuTempLabel, TBAppKitTheme.compactTemp(snap.effectiveGpuC))
        hwGpuTempLabel.textColor = TBAppKitTheme.thermalColor(for: snap.effectiveGpuC)
        TBAppKitTheme.setTextIfChanged(hwFansLabel, "\(TBAppKitTheme.compactRPM(snap.fan1RPM)) / \(TBAppKitTheme.compactRPM(snap.fan2RPM))")

        if snap.faultLatched != nil && store.isConnected {
            hwActionButton.isHidden = false
            if hwActionButton.title != "解除故障锁死" { hwActionButton.title = "解除故障锁死" }
            hwActionButton.contentTintColor = TBAppKitColor.red
        } else if !store.activeProfile.isFactoryAuto && store.isConnected {
            hwActionButton.isHidden = false
            if hwActionButton.title != "还权 EC" { hwActionButton.title = "还权 EC" }
            hwActionButton.contentTintColor = nil
        } else if !store.isConnected {
            hwActionButton.isHidden = false
            if hwActionButton.title != "重连守护进程" { hwActionButton.title = "重连守护进程" }
            hwActionButton.contentTintColor = nil
        } else {
            hwActionButton.isHidden = true
        }

        // Update Banners
        refreshTrialBanner()

        if store.connectionState == .legacyPreview {
            connectionBanner.configure(
                visible: true,
                icon: "eye.fill",
                tint: TBAppKitColor.orange,
                message: "只读预览模式（数据来自 /tmp/thinkbook-thermald-status.json）。启动 thinkbook-controld 后解锁控制能力。",
                primaryTitle: "重连",
                primaryAction: { [weak self] in self?.store.reconnect() }
            )
        } else if store.connectionState == .disconnected {
            connectionBanner.configure(
                visible: true,
                icon: "wifi.slash",
                tint: TBAppKitColor.orange,
                message: store.connectionDetail,
                primaryTitle: "重连",
                primaryAction: { [weak self] in self?.store.reconnect() }
            )
        } else {
            connectionBanner.configure(visible: false)
        }

        if let err = store.lastActionError {
            errorBanner.configure(
                visible: true,
                icon: "exclamationmark.triangle.fill",
                tint: TBAppKitColor.red,
                message: err,
                primaryTitle: "清除",
                primaryAction: { [weak self] in self?.store.lastActionError = nil }
            )
        } else {
            errorBanner.configure(visible: false)
        }

        // Switch child page controller cleanly
        switchToTabIfNeeded(selected)
    }

    private func refreshTrialBanner() {
        if let trial = store.snapshot.trialMode {
            let remaining = max(0, Int(ceil(trial.expiresAt.timeIntervalSinceNow)))
            trialBanner.configure(
                visible: true,
                icon: "timer",
                tint: TBAppKitColor.indigo,
                message: "CO 试运行中（\(TBAppKitTheme.coSummary(trial.candidate))）· 剩余 \(remaining)s，未确认将自动回退",
                primaryTitle: "确认保留",
                primaryAction: { [weak self] in self?.store.confirmTrialMode() },
                secondaryTitle: "立即回退",
                secondaryAction: { [weak self] in self?.store.cancelTrialMode() }
            )
            startTrialTimerIfNeeded()
        } else {
            trialBanner.configure(visible: false)
            stopTrialTimer()
        }
    }

    private func startTrialTimerIfNeeded() {
        guard trialCountdownTimer == nil else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshTrialBanner()
            }
        }
        timer.tolerance = 0.1
        trialCountdownTimer = timer
    }

    private func stopTrialTimer() {
        trialCountdownTimer?.invalidate()
        trialCountdownTimer = nil
    }

    private func switchToTabIfNeeded(_ tab: ConsoleTab) {
        guard activeTab != tab else { return }
        activeTab = tab

        if let existing = activePageController {
            store.removeObserver(existing)
            existing.view.removeFromSuperview()
            existing.removeFromParent()
            activePageController = nil
        }

        let nextVC: NSViewController
        switch tab {
        case .dashboard:
            nextVC = DashboardViewController(store: store)
        case .performance:
            nextVC = PerformanceViewController(store: store)
        case .processes:
            nextVC = ProcessesViewController(store: store)
        case .fanStudio:
            nextVC = FanStudioViewController(store: store)
        case .cpuTuning:
            nextVC = CpuTuningViewController(store: store)
        case .diagnostics:
            nextVC = DiagnosticsViewController(store: store)
        case .settings:
            nextVC = SettingsViewController(store: store)
        }

        addChild(nextVC)
        // Use autoresizing mask as an Auto Layout firewall so dynamic child controls/labels
        // can never push NSWindow wider than the user's chosen window size.
        nextVC.view.translatesAutoresizingMaskIntoConstraints = true
        nextVC.view.autoresizingMask = [.width, .height]
        nextVC.view.frame = pageHostView.bounds
        pageHostView.addSubview(nextVC.view)
        activePageController = nextVC
    }

    private func refreshAppearanceColors() {
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            view.layer?.backgroundColor = TBAppKitColor.canvas.cgColor
            sidebarContainer.layer?.backgroundColor = TBAppKitColor.sidebar.cgColor
            sidebarDivider.layer?.backgroundColor = TBAppKitColor.divider.cgColor
            detailContainer.layer?.backgroundColor = TBAppKitColor.canvas.cgColor
            collapsedBar.layer?.backgroundColor = TBAppKitColor.canvas.cgColor
            collapsedDivider.layer?.backgroundColor = TBAppKitColor.divider.cgColor
            bottomDivider.layer?.backgroundColor = TBAppKitColor.divider.cgColor
            collapseButton.image = TBAppKitTheme.symbolImage("sidebar.left", pointSize: 13, weight: .medium, color: TBAppKitColor.textSecondary)
            expandButton.image = TBAppKitTheme.symbolImage("sidebar.left", pointSize: 13, weight: .medium, color: TBAppKitColor.textSecondary)
        }
    }

    private func accentColor(for tab: ConsoleTab) -> NSColor {
        switch tab {
        case .dashboard: TBAppKitColor.cpuAccent
        case .performance: TBAppKitColor.memoryAccent
        case .processes: TBAppKitColor.gpuAccent
        case .fanStudio: TBAppKitColor.networkAccent
        case .cpuTuning: TBAppKitColor.cpuAccent
        case .diagnostics: store.hasHealthWarning ? healthIndicatorColor() : TBAppKitColor.orange
        case .settings: TBAppKitColor.textSecondary
        }
    }

    private func healthIndicatorColor() -> NSColor {
        let snap = store.snapshot
        if snap.faultLatched != nil || snap.thermalFuseActive || store.daemonHealth.grade == .faulted {
            return TBAppKitColor.red
        }
        return TBAppKitTheme.healthGradeColor(store.daemonHealth.grade)
    }

    // MARK: - Keyboard Shortcuts (Cmd+1..Cmd+8)

    private func installKeyboardShortcuts() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self,
                  event.window === self.view.window,
                  event.modifierFlags.intersection(.deviceIndependentFlagsMask) == [.command],
                  let chars = event.charactersIgnoringModifiers,
                  let digit = Int(chars),
                  (1...ConsoleTab.allCases.count).contains(digit) else {
                return event
            }
            self.store.selectedTab = ConsoleTab.allCases[digit - 1]
            return nil
        }
    }

    // MARK: - Actions

    @objc private func toggleSidebarCollapsed() {
        isSidebarCollapsed.toggle()
    }

    @objc private func toggleSection(_ sender: NSButton) {
        let idx = sender.tag
        guard idx >= 0 && idx < ConsoleSidebarSection.allCases.count else { return }
        let section = ConsoleSidebarSection.allCases[idx]
        if expandedSections.contains(section) {
            expandedSections.remove(section)
        } else {
            expandedSections.insert(section)
        }
        refreshUI()
    }

    @objc private func hardwareCardButtonClicked() {
        let snap = store.snapshot
        if snap.faultLatched != nil && store.isConnected {
            store.clearFaultLatch(triggerHUD: true)
        } else if !store.activeProfile.isFactoryAuto && store.isConnected {
            store.releaseAutoEC()
        } else if !store.isConnected {
            store.reconnect()
        }
    }
}

private final class ConsoleRootView: NSView {
    var onAppearanceChanged: (() -> Void)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChanged?()
    }
}

// MARK: - Sidebar Row View

@MainActor
private final class SidebarTabRowView: NSView {
    private let tab: ConsoleTab
    private let onSelect: (ConsoleTab) -> Void
    private let iconView = NSImageView()
    private let titleLabel: NSTextField
    private let dotView = NSView()
    private var isSelected = false
    private var accentColor: NSColor = TBAppKitColor.cpuAccent
    private var dotColor: NSColor?

    init(tab: ConsoleTab, onSelect: @escaping (ConsoleTab) -> Void) {
        self.tab = tab
        self.onSelect = onSelect
        self.titleLabel = TBAppKitTheme.makeLabel(tab.title, font: NSFont.systemFont(ofSize: 12.5, weight: .medium))
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = TBAppKitRadius.nested
        layer?.cornerCurve = .continuous

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(tab.title)

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown

        dotView.translatesAutoresizingMaskIntoConstraints = false
        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 3.5
        dotView.isHidden = true

        let row = NSStackView(views: [iconView, titleLabel])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        let sp = NSView()
        sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(sp)
        row.addArrangedSubview(dotView)
        addSubview(row)

        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 18),
            dotView.widthAnchor.constraint(equalToConstant: 7),
            dotView.heightAnchor.constraint(equalToConstant: 7),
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

    private var lastRenderKey: String = ""

    func update(selected: Bool, accentColor: NSColor, dotColor: NSColor?) {
        var accentKey = ""
        var dotKey = "nil"
        effectiveAppearance.performAsCurrentDrawingAppearance {
            accentKey = TBAppKitTheme.colorCacheKey(accentColor)
            if let dotColor { dotKey = TBAppKitTheme.colorCacheKey(dotColor) }
        }
        let key = "\(selected ? 1 : 0)|\(accentKey)|\(dotKey)|\(effectiveAppearance.name.rawValue)"
        if key == lastRenderKey { return }
        lastRenderKey = key

        self.isSelected = selected
        self.accentColor = accentColor
        self.dotColor = dotColor
        titleLabel.font = NSFont.systemFont(ofSize: 12.5, weight: selected ? .semibold : .medium)
        dotView.isHidden = (dotColor == nil)
        refreshColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        lastRenderKey = ""
        refreshColors()
    }

    override func mouseDown(with event: NSEvent) {
        onSelect(tab)
    }

    override func accessibilityPerformPress() -> Bool {
        onSelect(tab)
        return true
    }

    private func refreshColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isSelected {
                layer?.backgroundColor = TBAppKitColor.card.cgColor
                layer?.borderColor = TBAppKitColor.border.cgColor
                layer?.borderWidth = 0.75
            } else {
                layer?.backgroundColor = NSColor.clear.cgColor
                layer?.borderWidth = 0
            }
            let iconColor = isSelected ? accentColor : TBAppKitColor.textSecondary
            iconView.image = TBAppKitTheme.symbolImage(tab.icon, pointSize: 13, weight: .semibold, color: iconColor)
            titleLabel.textColor = isSelected ? TBAppKitColor.textPrimary : TBAppKitColor.textSecondary
            if let dotColor {
                dotView.layer?.backgroundColor = dotColor.cgColor
            }
        }
    }
}
