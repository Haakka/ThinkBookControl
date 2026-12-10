import AppKit
import CoreGraphics
import Foundation
import ThinkBookShared

private enum DashboardChartKind: Equatable {
    case temperature
    case fanSpeed
    case power
    case gpuPState
}

private final class FlippedDocumentView: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
final class DashboardViewController: NSViewController {
    private let store: ControlCenterStore
    private let scrollView = NSScrollView()
    private let documentView = FlippedDocumentView()
    private let rootStack = NSStackView()

    // Header controls
    private let titleLabel = TBAppKitTheme.makeLabel("实时遥测仪表盘", font: TBAppKitFont.pageTitle)
    private let subtitleLabel = TBAppKitTheme.makeLabel(
        "Ryzen 9 9955HX · RTX 5060 · ThinkBookFan v2.0.0 闭环监控",
        font: TBAppKitFont.pageSubtitle,
        color: TBAppKitColor.textSecondary
    )
    private let profileButton = NSButton(title: "", target: nil, action: nil)
    private let blastButton = NSButton(title: "", target: nil, action: nil)

    // Responsive 4-col / 2-col KPI Grid
    private let kpiContainer = NSStackView()
    private let kpiRow1 = NSStackView()
    private let kpiRow2 = NSStackView()
    private var kpiSizingConstraints: [NSLayoutConstraint] = []
    private var isFourColumnLayout: Bool?
    private var liveScrollGuard: TBLiveScrollGuard?

    private let cpuTile = TBKpiTileView(icon: "cpu", title: "CPU 处理器", badgeColor: TBAppKitColor.cpuAccent)
    private let gpuTile = TBKpiTileView(icon: "display.2", title: "RTX 5060", badgeColor: TBAppKitColor.gpuAccent)
    private let fanTile = TBKpiTileView(icon: "fanblades.fill", title: "EC 双涡轮风扇 (CPU/GPU)", badgeColor: TBAppKitColor.networkAccent, compactHero: true)
    private let displayTile = TBKpiTileView(icon: "display.2", title: "实时帧率与屏幕", badgeColor: TBAppKitColor.powerAccent)

    private let gpuPStatePill = TBStatusPillView()
    private let fanActionPill = TBStatusPillView()
    private let fanFeedforwardPill = TBStatusPillView()
    private let powerSourcePill = TBStatusPillView()
    private let raplPendingPill = TBStatusPillView(text: "SMU v1.1 解锁 RAPL", color: TBAppKitColor.textSecondary)
    private var hzButtonsContainer = NSStackView()
    private var renderedHzOptions: [Int] = []
    private var renderedCurrentHz: Int = 0

    // Cooperative strip (active & disabled cards)
    private let coopActiveCard = TBCardView(cornerRadius: TBAppKitRadius.card)
    private let coopActiveBadge = TBIconBadgeView(symbol: "arrow.triangle.2.circlepath", color: TBAppKitColor.indigo, size: 24, cornerRadius: 6)
    private let coopRegimePill = TBStatusPillView()
    private let coopPolicyPill = TBStatusPillView()
    private let coopSourcePill = TBStatusPillView()
    private let coopHeaderSummaryLabel = TBAppKitTheme.makeLabel("", font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold), color: TBAppKitColor.teal, alignment: .right)
    private let coopStapmValueLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.monoDigits11)
    private let coopStapmShiftLabel = TBAppKitTheme.makeLabel("", font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .bold))
    private let coopStapmBar = TBProgressBarView()
    private let coopGpuValueLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.monoDigits11)
    private let coopSkinValueLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.monoDigits11)
    private let coopGpuBar = TBProgressBarView()
    private let coopSkinBar = TBProgressBarView()
    private let coopFeedforwardLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.monoDigits11, alignment: .right)
    private let coopFeedforwardBar = TBProgressBarView()

    // Chart toolbar
    private let windowSegmented = NSSegmentedControl(labels: TelemetryTimeWindow.allCases.map(\.title), trackingMode: .selectOne, target: nil, action: nil)
    private let sampleCountLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary)
    private let hoverReadoutPill = TBCardView(cornerRadius: 999, fillColor: TBAppKitColor.pill)
    private let hoverReadoutLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.monoDigits11, color: TBAppKitColor.textPrimary)

    // 4 Real CoreGraphics Charts
    private let tempCard = TBChartCardView(
        title: "核心温度趋势 (°C)",
        icon: "thermometer.medium",
        badgeColor: TBAppKitColor.orange,
        chartHeight: 175,
        emptyMessage: "等待 1Hz 遥测数据写入环形缓冲...",
        legends: [
            TBChartLegendSpec(color: TBAppKitColor.orange, text: "CPU EC"),
            TBChartLegendSpec(color: TBAppKitColor.gpuAccent, text: "GPU 有效"),
            TBChartLegendSpec(color: TBAppKitColor.purple, text: "C面皮肤", dashed: true),
        ]
    )
    private let fanCard = TBChartCardView(
        title: "双风扇转速闭环 (RPM)",
        icon: "fanblades",
        badgeColor: TBAppKitColor.cyan,
        chartHeight: 165,
        emptyMessage: "等待风扇转速采样...",
        legends: [
            TBChartLegendSpec(color: TBAppKitColor.cyan, text: "Fan 1"),
            TBChartLegendSpec(color: TBAppKitColor.blue, text: "Fan 2"),
            TBChartLegendSpec(color: TBAppKitColor.cyan.withAlphaComponent(0.75), text: "目标 1", dashed: true),
            TBChartLegendSpec(color: TBAppKitColor.blue.withAlphaComponent(0.75), text: "目标 2", dashed: true),
        ]
    )
    private let powerCard = TBChartCardView(
        title: "CPU + GPU 实时功耗与动态墙 (W)",
        icon: "bolt.fill",
        badgeColor: TBAppKitColor.cpuAccent,
        chartHeight: 155,
        emptyMessage: "等待功耗采样...",
        legends: [
            TBChartLegendSpec(color: TBAppKitColor.cpuAccent, text: "CPU RAPL"),
            TBChartLegendSpec(color: TBAppKitColor.gpuAccent, text: "GPU RUSD"),
            TBChartLegendSpec(color: TBAppKitColor.green, text: "STAPM 墙", dashed: true),
        ]
    )
    private let pStateCard = TBChartCardView(
        title: "RTX 5060 GPU P-State 状态",
        icon: "bolt.horizontal.circle",
        badgeColor: TBAppKitColor.gpuAccent,
        chartHeight: 92,
        emptyMessage: "等待 GPU P-State 采样...",
        legends: [
            TBChartLegendSpec(color: TBAppKitColor.orange, text: "P0–P2 全速"),
            TBChartLegendSpec(color: TBAppKitColor.blue, text: "P3–P5 中载"),
            TBChartLegendSpec(color: TBAppKitColor.teal, text: "P8+ 待机"),
        ]
    )

    private var inspectedTimestamp: Date?
    private var hoveredChart: DashboardChartKind?
    private var lastPowerLegendKey: String = ""
    private var lastChartRenderKey: String = ""
    private var currentSamples: [TelemetryHistorySample] = []

    private static let hoverTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private static let shortTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "mm:ss"
        return f
    }()

    init(store: ControlCenterStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let container = TBAppearanceRootView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.onAppearanceChanged = { [weak self] in
            guard let self else { return }
            self.scrollView.backgroundColor = TBAppKitColor.canvas
        }
        self.view = container

        TBAppKitTheme.configureSmoothScrollView(scrollView, documentView: documentView)
        container.addSubview(scrollView)
        liveScrollGuard = TBLiveScrollGuard(scrollView: scrollView) { [weak self] in
            self?.refreshUI()
        }

        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = TBAppKitSpacing.section
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        documentView.addSubview(rootStack)

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: container.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: container.bottomAnchor),

            documentView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),

            rootStack.leadingAnchor.constraint(equalTo: documentView.leadingAnchor, constant: TBAppKitSpacing.page),
            rootStack.trailingAnchor.constraint(equalTo: documentView.trailingAnchor, constant: -TBAppKitSpacing.page),
            rootStack.topAnchor.constraint(equalTo: documentView.topAnchor, constant: TBAppKitSpacing.page),
            rootStack.bottomAnchor.constraint(equalTo: documentView.bottomAnchor, constant: -TBAppKitSpacing.page),
        ])

        buildHeaderSection()
        buildKpiGrid()
        buildCooperativeSection()
        buildChartToolbar()
        buildChartsSection()
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        store.addObserver(self) { [weak self] in
            self?.refreshUI()
        }
        refreshUI()
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        store.removeObserver(self)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        updateKpiColumnsIfNeeded(width: view.bounds.width)
    }

    // MARK: - Section Builders

    private func buildHeaderSection() {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 12

        let titleStack = NSStackView(views: [titleLabel, subtitleLabel])
        titleStack.orientation = .vertical
        titleStack.alignment = .leading
        titleStack.spacing = 2
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(titleStack)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(spacer)

        profileButton.bezelStyle = .rounded
        profileButton.target = self
        profileButton.action = #selector(profileMenuClicked)

        blastButton.bezelStyle = .rounded
        blastButton.target = self
        blastButton.action = #selector(blastButtonClicked)

        let actions = NSStackView(views: [profileButton, blastButton])
        actions.orientation = .horizontal
        actions.alignment = .centerY
        actions.spacing = TBAppKitSpacing.controlGap
        row.addArrangedSubview(actions)

        rootStack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
    }

    private func buildKpiGrid() {
        cpuTile.topAccessoryStack.addArrangedSubview(raplPendingPill)
        raplPendingPill.isHidden = true

        gpuTile.topAccessoryStack.addArrangedSubview(gpuPStatePill)
        gpuPStatePill.isHidden = true

        fanTile.topAccessoryStack.addArrangedSubview(fanActionPill)
        fanTile.topAccessoryStack.addArrangedSubview(fanFeedforwardPill)
        fanFeedforwardPill.isHidden = true

        displayTile.topAccessoryStack.addArrangedSubview(powerSourcePill)
        hzButtonsContainer.orientation = .horizontal
        hzButtonsContainer.spacing = 4
        displayTile.footerAccessoryStack.addArrangedSubview(hzButtonsContainer)

        kpiContainer.orientation = .vertical
        kpiContainer.alignment = .leading
        kpiContainer.spacing = TBAppKitSpacing.gridGap

        for r in [kpiRow1, kpiRow2] {
            r.orientation = .horizontal
            r.alignment = .top
            r.distribution = .fillEqually
            r.spacing = TBAppKitSpacing.gridGap
            kpiContainer.addArrangedSubview(r)
            r.widthAnchor.constraint(equalTo: kpiContainer.widthAnchor).isActive = true
        }

        rootStack.addArrangedSubview(kpiContainer)
        kpiContainer.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
        updateKpiColumnsIfNeeded(width: 960)
    }

    private func updateKpiColumnsIfNeeded(width: CGFloat) {
        guard width > 100 else { return }
        let wantFour = width >= 880
        if isFourColumnLayout == wantFour { return }
        isFourColumnLayout = wantFour

        NSLayoutConstraint.deactivate(kpiSizingConstraints)
        kpiSizingConstraints.removeAll()

        for r in [kpiRow1, kpiRow2] {
            for v in r.arrangedSubviews {
                r.removeArrangedSubview(v)
                v.removeFromSuperview()
            }
        }
        if wantFour {
            let tiles = [cpuTile, gpuTile, fanTile, displayTile]
            for tile in tiles {
                kpiRow1.addArrangedSubview(tile)
            }
            kpiRow2.isHidden = true
            kpiSizingConstraints = [
                gpuTile.widthAnchor.constraint(equalTo: cpuTile.widthAnchor),
                fanTile.widthAnchor.constraint(equalTo: cpuTile.widthAnchor),
                displayTile.widthAnchor.constraint(equalTo: cpuTile.widthAnchor),
                cpuTile.heightAnchor.constraint(equalTo: kpiRow1.heightAnchor),
                gpuTile.heightAnchor.constraint(equalTo: kpiRow1.heightAnchor),
                fanTile.heightAnchor.constraint(equalTo: kpiRow1.heightAnchor),
                displayTile.heightAnchor.constraint(equalTo: kpiRow1.heightAnchor),
                kpiRow1.heightAnchor.constraint(greaterThanOrEqualToConstant: 136),
            ]
        } else {
            kpiRow1.addArrangedSubview(cpuTile)
            kpiRow1.addArrangedSubview(gpuTile)
            kpiRow2.addArrangedSubview(fanTile)
            kpiRow2.addArrangedSubview(displayTile)
            kpiRow2.isHidden = false
            kpiSizingConstraints = [
                gpuTile.widthAnchor.constraint(equalTo: cpuTile.widthAnchor),
                displayTile.widthAnchor.constraint(equalTo: fanTile.widthAnchor),
                cpuTile.heightAnchor.constraint(equalTo: kpiRow1.heightAnchor),
                gpuTile.heightAnchor.constraint(equalTo: kpiRow1.heightAnchor),
                fanTile.heightAnchor.constraint(equalTo: kpiRow2.heightAnchor),
                displayTile.heightAnchor.constraint(equalTo: kpiRow2.heightAnchor),
                kpiRow2.heightAnchor.constraint(equalTo: kpiRow1.heightAnchor),
                kpiRow1.heightAnchor.constraint(greaterThanOrEqualToConstant: 132),
            ]
        }
        NSLayoutConstraint.activate(kpiSizingConstraints)
    }

    private func buildCooperativeSection() {
        // Active card
        let activeRoot = NSStackView()
        activeRoot.orientation = .vertical
        activeRoot.alignment = .leading
        activeRoot.spacing = 10
        activeRoot.translatesAutoresizingMaskIntoConstraints = false
        coopActiveCard.addSubview(activeRoot)

        let hdr = NSStackView()
        hdr.orientation = .horizontal
        hdr.alignment = .centerY
        hdr.spacing = 8
        hdr.addArrangedSubview(coopActiveBadge)
        hdr.addArrangedSubview(TBAppKitTheme.makeLabel("CPU+GPU 协同热功平衡", font: TBAppKitFont.sectionTitle))
        hdr.addArrangedSubview(coopRegimePill)
        hdr.addArrangedSubview(coopPolicyPill)
        hdr.addArrangedSubview(coopSourcePill)
        let sp = NSView()
        sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        hdr.addArrangedSubview(sp)
        hdr.addArrangedSubview(coopHeaderSummaryLabel)
        activeRoot.addArrangedSubview(hdr)
        hdr.widthAnchor.constraint(equalTo: activeRoot.widthAnchor).isActive = true

        let cols = NSStackView()
        cols.orientation = .horizontal
        cols.alignment = .top
        cols.distribution = .fillEqually
        cols.spacing = 16

        let col1 = makeCoopMetricColumn(
            title: "CPU 动态 STAPM 墙",
            valueViews: [coopStapmValueLabel, coopStapmShiftLabel],
            bars: [coopStapmBar]
        )
        let col2 = makeCoopMetricColumn(
            title: "GPU 热压 / C面余量",
            valueViews: [coopGpuValueLabel, coopSkinValueLabel],
            bars: [coopGpuBar, coopSkinBar]
        )
        let col3 = makeCoopMetricColumn(
            title: "双扇预前馈增量",
            valueViews: [coopFeedforwardLabel],
            bars: [coopFeedforwardBar]
        )
        cols.addArrangedSubview(col1)
        cols.addArrangedSubview(col2)
        cols.addArrangedSubview(col3)
        activeRoot.addArrangedSubview(cols)
        cols.widthAnchor.constraint(equalTo: activeRoot.widthAnchor).isActive = true

        NSLayoutConstraint.activate([
            activeRoot.leadingAnchor.constraint(equalTo: coopActiveCard.leadingAnchor, constant: TBAppKitSpacing.cardPadding),
            activeRoot.trailingAnchor.constraint(equalTo: coopActiveCard.trailingAnchor, constant: -TBAppKitSpacing.cardPadding),
            activeRoot.topAnchor.constraint(equalTo: coopActiveCard.topAnchor, constant: TBAppKitSpacing.cardPadding),
            activeRoot.bottomAnchor.constraint(equalTo: coopActiveCard.bottomAnchor, constant: -TBAppKitSpacing.cardPadding),
        ])

        coopActiveCard.isHidden = true
        rootStack.addArrangedSubview(coopActiveCard)
        coopActiveCard.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
    }

    private func makeCoopMetricColumn(title: String, valueViews: [NSView], bars: [TBProgressBarView]) -> NSView {
        let col = NSStackView()
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 5

        let top = NSStackView()
        top.orientation = .horizontal
        top.alignment = .centerY
        top.spacing = 4
        top.addArrangedSubview(TBAppKitTheme.makeLabel(title, font: TBAppKitFont.micro, color: TBAppKitColor.textSecondary))
        let sp = NSView()
        sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        top.addArrangedSubview(sp)
        for v in valueViews {
            top.addArrangedSubview(v)
        }
        col.addArrangedSubview(top)
        top.widthAnchor.constraint(equalTo: col.widthAnchor).isActive = true

        let barRow = NSStackView()
        barRow.orientation = .horizontal
        barRow.distribution = .fillEqually
        barRow.spacing = 6
        for b in bars {
            barRow.addArrangedSubview(b)
        }
        col.addArrangedSubview(barRow)
        barRow.widthAnchor.constraint(equalTo: col.widthAnchor).isActive = true
        return col
    }

    private func buildChartToolbar() {
        let bar = NSStackView()
        bar.orientation = .horizontal
        bar.alignment = .centerY
        bar.spacing = 12

        windowSegmented.segmentStyle = .rounded
        windowSegmented.selectedSegment = TelemetryTimeWindow.allCases.firstIndex(of: store.selectedTimeWindow) ?? 0
        windowSegmented.target = self
        windowSegmented.action = #selector(timeWindowChanged)
        windowSegmented.setWidth(80, forSegment: 0)
        windowSegmented.setWidth(80, forSegment: 1)

        bar.addArrangedSubview(windowSegmented)
        sampleCountLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        bar.addArrangedSubview(sampleCountLabel)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        bar.addArrangedSubview(spacer)

        hoverReadoutLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hoverReadoutPill.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hoverReadoutPill.addSubview(hoverReadoutLabel)
        NSLayoutConstraint.activate([
            hoverReadoutLabel.leadingAnchor.constraint(equalTo: hoverReadoutPill.leadingAnchor, constant: 10),
            hoverReadoutLabel.trailingAnchor.constraint(equalTo: hoverReadoutPill.trailingAnchor, constant: -10),
            hoverReadoutLabel.topAnchor.constraint(equalTo: hoverReadoutPill.topAnchor, constant: 4),
            hoverReadoutLabel.bottomAnchor.constraint(equalTo: hoverReadoutPill.bottomAnchor, constant: -4),
        ])
        hoverReadoutPill.isHidden = true
        bar.addArrangedSubview(hoverReadoutPill)

        rootStack.addArrangedSubview(bar)
        bar.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
    }

    private func buildChartsSection() {
        let chartCards: [(TBChartCardView, DashboardChartKind)] = [
            (tempCard, .temperature),
            (fanCard, .fanSpeed),
            (powerCard, .power),
            (pStateCard, .gpuPState),
        ]
        for (card, kind) in chartCards {
            rootStack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
            card.chartView.onHoverTimestamp = { [weak self] date in
                self?.handleChartHover(kind: kind, date: date)
            }
        }
    }

    // MARK: - Refresh Pipeline (1 Hz & State Driven)

    private func refreshUI() {
        if liveScrollGuard?.deferIfScrolling() == true { return }
        let snap = store.snapshot
        let coop = store.cooperativeStatus
        let activeProfile = store.activeProfile
        let profileStyle = TBAppKitTheme.profileStyle(for: activeProfile)

        // Header buttons
        let nextProfileTitle = "\(profileStyle.title) ▾"
        if profileButton.title != nextProfileTitle { profileButton.title = nextProfileTitle }
        profileButton.isEnabled = store.isConnected
        profileButton.isHidden = !store.isConnected

        if snap.turboBlast != nil {
            if blastButton.title != "取消强冷" { blastButton.title = "取消强冷" }
            blastButton.isEnabled = store.isConnected
        } else {
            if blastButton.title != "强冷 60s" { blastButton.title = "强冷 60s" }
            blastButton.isEnabled = store.isConnected && !activeProfile.isFactoryAuto
        }

        // KPI 1: CPU
        let tuning = snap.cpuTuning ?? activeProfile.cpuTuning
        let regimeColor = TBAppKitTheme.cooperativeRegimeColor(coop.regime)
        if let watts = snap.cpuPackagePowerW {
            raplPendingPill.isHidden = true
            let footerLead: String
            let footerLeadColor: NSColor
            let footerTrail: String
            let footerTrailColor: NSColor
            if coop.enabled, let targetW = coop.targetCpuStapmW {
                let baseW = coop.baseCpuStapmW ?? tuning?.stapmW
                footerLead = "动态墙 \(TBAppKitTheme.plainInt(targetW))W · 基线 \(TBAppKitTheme.plainInt(baseW))W"
                footerLeadColor = regimeColor
                if coop.cpuPowerShiftW != 0 {
                    footerTrail = "\(TBAppKitTheme.signedInt(coop.cpuPowerShiftW))W"
                    footerTrailColor = regimeColor
                } else if let tctl = coop.targetCpuTctlC ?? tuning?.tctlC {
                    footerTrail = "Tctl \(tctl)°"
                    footerTrailColor = TBAppKitColor.textSecondary
                } else {
                    footerTrail = ""
                    footerTrailColor = TBAppKitColor.textSecondary
                }
            } else if let tuning {
                footerLead = "墙 \(tuning.stapmW)/\(tuning.slowW)/\(tuning.fastW)W"
                footerLeadColor = TBAppKitColor.textSecondary
                footerTrail = "Tctl \(tuning.tctlC)° · \(TBAppKitTheme.coSummary(tuning))"
                footerTrailColor = TBAppKitColor.textSecondary
            } else {
                footerLead = "当前为原厂固件托管策略"
                footerLeadColor = TBAppKitColor.textSecondary
                footerTrail = ""
                footerTrailColor = TBAppKitColor.textSecondary
            }
            cpuTile.update(
                hero: TBAppKitTheme.tempString(snap.ecCpuC),
                heroColor: TBAppKitTheme.thermalColor(for: snap.ecCpuC),
                secondaryTop: TBAppKitTheme.wattsString(watts),
                secondaryTopColor: TBAppKitColor.indigo,
                secondarySub: "RAPL 封装 · C面 \(TBAppKitTheme.compactTemp(snap.ecCpuSkinC))",
                footerLeading: footerLead,
                footerLeadingColor: footerLeadColor,
                footerTrailing: footerTrail,
                footerTrailingColor: footerTrailColor
            )
        } else {
            raplPendingPill.isHidden = false
            let footerLead = tuning.map { "墙 \($0.stapmW)/\($0.slowW)/\($0.fastW)W" } ?? "当前为原厂固件托管策略"
            let footerTrail = tuning.map { "Tctl \($0.tctlC)° · \(TBAppKitTheme.coSummary($0))" } ?? ""
            cpuTile.update(
                hero: TBAppKitTheme.tempString(snap.ecCpuC),
                heroColor: TBAppKitTheme.thermalColor(for: snap.ecCpuC),
                secondaryTop: "",
                secondarySub: "C面 \(TBAppKitTheme.compactTemp(snap.ecCpuSkinC))",
                footerLeading: footerLead,
                footerTrailing: footerTrail
            )
        }

        // KPI 2: GPU
        let powerProgress: Double? = {
            guard let power = snap.gpuPowerW, let limit = snap.gpuPowerLimitW, limit > 0 else { return nil }
            return min(1.0, max(0.0, power / limit))
        }()
        if let pState = snap.gpuPState {
            gpuPStatePill.isHidden = false
            gpuPStatePill.update(text: pState, color: TBAppKitTheme.pStateColor(pState))
        } else {
            gpuPStatePill.isHidden = true
        }
        let vramSummary: String? = {
            guard let used = snap.gpuVramUsedBytes, let total = snap.gpuVramTotalBytes, total > 0 else { return nil }
            return String(format: "VRAM %.1f/%.1fG", Double(used) / 1_073_741_824.0, Double(total) / 1_073_741_824.0)
        }()
        let gpuSecTop = snap.gpuPowerW.map { TBAppKitTheme.wattsString($0) } ?? ""
        let gpuSecSub: String = {
            var parts: [String] = []
            if let memC = snap.gpuMemoryC { parts.append("显存 \(Int(memC.rounded()))°") }
            if let clk = snap.gpuGraphicsClockMHz { parts.append("\(clk) MHz") }
            else if let age = snap.gpuSampleAgeSec { parts.append(String(format: "%.1fs 前", age)) }
            return parts.joined(separator: " · ")
        }()
        gpuTile.update(
            hero: TBAppKitTheme.tempString(snap.effectiveGpuC),
            heroColor: TBAppKitTheme.thermalColor(for: snap.effectiveGpuC),
            secondaryTop: gpuSecTop,
            secondaryTopColor: TBAppKitColor.teal,
            secondarySub: gpuSecSub,
            progress: powerProgress,
            progressColor: (powerProgress ?? 0) > 0.8 ? TBAppKitColor.orange : TBAppKitColor.teal,
            progressLeading: snap.gpuUtilPct.map { "GPU 占用 \($0)%" } ?? "TGP 功率占比",
            progressTrailing: snap.gpuPowerLimitW.map { "TGP \(Int($0.rounded()))W" } ?? "",
            footerLeading: vramSummary ?? "EC \(TBAppKitTheme.tempString(snap.ecGpuC))",
            footerTrailing: (snap.gpuMemoryClockMHz ?? 0) > 0
                ? "显频 \(snap.gpuMemoryClockMHz ?? 0) MHz"
                : "NVRM \(TBAppKitTheme.tempString(snap.nvrmGpuC))"
        )

        // KPI 3: Fans
        let cpuIdx = activeProfile.smoothing.cpuFanIndex
        let cpuRPM = cpuIdx == 0 ? snap.fan1RPM : snap.fan2RPM
        let gpuRPM = cpuIdx == 0 ? snap.fan2RPM : snap.fan1RPM
        let leaseProgress = min(1.0, max(0.0, Double(snap.leaseRemainingMs) / 5000.0))
        fanActionPill.update(text: snap.action.rawValue.uppercased(), color: TBAppKitColor.cyan)
        let maxFF = max(coop.fan1FeedforwardRPM, coop.fan2FeedforwardRPM)
        if coop.enabled && maxFF > 0 {
            fanFeedforwardPill.isHidden = false
            let tag = coop.gpuPowerFeedforwardRPM > 0 ? "+\(maxFF) 功率前馈" : "+\(maxFF) 预前馈"
            fanFeedforwardPill.update(text: tag, color: TBAppKitColor.indigo)
        } else {
            fanFeedforwardPill.isHidden = true
        }
        fanTile.update(
            hero: TBAppKitTheme.rpmPair(cpuRPM, gpuRPM),
            heroColor: TBAppKitColor.cyan,
            unit: "RPM",
            progress: leaseProgress,
            progressColor: leaseProgress > 0.35 ? TBAppKitColor.cyan : TBAppKitColor.orange,
            progressLeading: "EC 共享热管双扇 · 5s 租约",
            progressTrailing: "\(snap.leaseRemainingMs) ms",
            footerLeading: "目标 \(TBAppKitTheme.rpmPair(snap.requestedRPM.fan1, snap.requestedRPM.fan2))",
            footerTrailing: snap.reason
        )

        // KPI 4: Display & Live FPS
        let display = store.displayState
        let fps = store.frameRateState
        let fpsMode = store.preferences.menuBar.frameRateMode
        let (heroVal, heroUnit): (String, String) = {
            if fpsMode == .perDisplayFps && fps.perDisplayActive && !display.displays.isEmpty {
                let vals = display.displays.map { max(0, Int((fps.perDisplayFps[$0.id] ?? 0).rounded())) }
                return (vals.map(String.init).joined(separator: "/"), "FPS")
            }
            if let hw = fps.roundedHardwareFps {
                return (String(hw), "FPS")
            }
            let rates = display.displays.map(\.roundedHz).filter { $0 > 0 }
            if !rates.isEmpty {
                return (rates.map(String.init).joined(separator: "/"), "Hz")
            }
            return (String(display.currentRoundedHz), "Hz")
        }()
        powerSourcePill.update(
            text: store.powerSource.shortTitle,
            color: store.powerSource == .ac ? TBAppKitColor.green : TBAppKitColor.orange
        )
        let extText = display.externalDisplays.first.map { "外屏 \($0.roundedHz)Hz" } ?? ""
        updateHzButtons(options: display.distinctRatesHz, currentHz: display.currentRoundedHz)
        displayTile.update(
            title: display.hasExternalDisplay ? "实时帧率与多屏" : "实时帧率与屏幕",
            icon: display.hasExternalDisplay ? "display.2" : store.powerSource.icon,
            badgeColor: TBAppKitColor.powerAccent,
            hero: heroVal,
            heroColor: TBAppKitColor.textPrimary,
            unit: heroUnit,
            secondaryTop: "",
            secondarySub: display.tooltipSummary ?? display.resolutionLabel,
            footerLeading: display.distinctRatesHz.isEmpty ? (display.lastError ?? "仅外接显示器或无内建模式") : "",
            footerTrailing: extText,
            footerTrailingColor: TBAppKitColor.teal
        )

        // Cooperative strip (shown only while cooperative mode is active; toggle lives in Menu Bar & CPU Tuning)
        if coop.enabled {
            coopActiveCard.isHidden = false
            let config = store.cooperativeConfig
            let baseStapm = coop.baseCpuStapmW ?? snap.cpuTuning?.stapmW ?? activeProfile.cpuTuning?.stapmW ?? 55
            let targetStapm = coop.targetCpuStapmW ?? baseStapm
            let stapmRatio = baseStapm > 0 ? min(1.0, max(0.0, Double(targetStapm) / Double(baseStapm))) : 1.0
            let gpuPressure = min(1.0, max(0.0, coop.gpuThermalPressure))
            let skinPressure = min(1.0, max(0.0, coop.skinThermalPressure))

            coopActiveBadge.update(symbol: "arrow.triangle.2.circlepath", color: regimeColor)
            coopRegimePill.update(text: coop.regime.displayName, icon: TBAppKitTheme.cooperativeRegimeIcon(coop.regime), color: regimeColor)
            let pColor = TBAppKitTheme.cooperativePolicyColor(coop.policy)
            coopPolicyPill.update(text: coop.policy.displayName, icon: TBAppKitTheme.cooperativePolicyIcon(coop.policy), color: pColor)

            if let src = coop.gpuControlSource {
                coopSourcePill.isHidden = false
                coopSourcePill.update(
                    text: src == "power" ? "RUSD 功率闭环" : "温控回退",
                    icon: src == "power" ? "bolt.fill" : "thermometer.medium",
                    color: src == "power" ? TBAppKitColor.teal : TBAppKitColor.textSecondary
                )
            } else {
                coopSourcePill.isHidden = true
            }

            if let total = coop.combinedPowerW, let budget = coop.combinedPowerBudgetW {
                let headroom = coop.combinedPowerHeadroomW ?? (budget - total)
                coopHeaderSummaryLabel.stringValue = "合计 \(Int(total.rounded()))/\(Int(budget.rounded()))W（余量 \(TBAppKitTheme.signedInt(Int(headroom.rounded())))W）"
                coopHeaderSummaryLabel.textColor = headroom < 0 ? TBAppKitColor.orange : TBAppKitColor.teal
            } else {
                coopHeaderSummaryLabel.stringValue = coop.reason
                coopHeaderSummaryLabel.textColor = TBAppKitColor.textSecondary
            }

            coopStapmValueLabel.stringValue = "\(baseStapm)W → \(targetStapm)W"
            if coop.cpuPowerShiftW != 0 {
                coopStapmShiftLabel.isHidden = false
                coopStapmShiftLabel.stringValue = "(\(TBAppKitTheme.signedInt(coop.cpuPowerShiftW))W)"
                coopStapmShiftLabel.textColor = regimeColor
            } else {
                coopStapmShiftLabel.isHidden = true
            }
            coopStapmBar.progress = stapmRatio
            coopStapmBar.fillColor = regimeColor

            coopGpuValueLabel.stringValue = "GPU \(Int((gpuPressure * 100).rounded()))%"
            coopGpuValueLabel.textColor = gpuPressure >= 0.75 ? TBAppKitColor.orange : TBAppKitColor.cyan
            if let skin = snap.ecCpuSkinC {
                let headroom = config.skinTempTargetC - skin
                coopSkinValueLabel.stringValue = "· C面 \(TBAppKitTheme.signedInt(Int(headroom.rounded())))°C"
                coopSkinValueLabel.textColor = headroom <= 2 ? TBAppKitColor.red : (headroom <= 5 ? TBAppKitColor.orange : TBAppKitColor.teal)
            } else {
                coopSkinValueLabel.stringValue = "· 目标 \(Int(config.skinTempTargetC.rounded()))°C"
                coopSkinValueLabel.textColor = TBAppKitColor.textSecondary
            }
            coopGpuBar.progress = gpuPressure
            coopGpuBar.fillColor = gpuPressure >= 0.75 ? TBAppKitColor.orange : TBAppKitColor.cyan
            coopSkinBar.progress = skinPressure
            coopSkinBar.fillColor = skinPressure >= 0.8 ? TBAppKitColor.red : TBAppKitColor.purple

            let ff1 = coop.fan1FeedforwardRPM
            let ff2 = coop.fan2FeedforwardRPM
            coopFeedforwardLabel.stringValue = (ff1 > 0 || ff2 > 0) ? "+\(ff1) / +\(ff2) RPM" : "0 / 0 RPM"
            coopFeedforwardLabel.textColor = (ff1 > 0 || ff2 > 0) ? TBAppKitColor.indigo : TBAppKitColor.textSecondary
            coopFeedforwardBar.progress = min(1.0, Double(max(ff1, ff2)) / Double(max(1, config.maxFanFeedforwardRPM)))
            coopFeedforwardBar.fillColor = TBAppKitColor.indigo
        } else {
            coopActiveCard.isHidden = true
        }

        // Chart Toolbar & 4 Charts (only re-render charts when telemetry history or window changed, not on 0.5s FPS ticks)
        windowSegmented.selectedSegment = TelemetryTimeWindow.allCases.firstIndex(of: store.selectedTimeWindow) ?? 0
        sampleCountLabel.stringValue = "采样 \(store.windowRawSampleCount) / \(store.selectedTimeWindow.maxSamples) 帧（总缓存 \(store.totalBufferedSamples)）"

        let chartKey = "\(store.historyRevision)|\(store.selectedTimeWindow.rawValue)|\(store.daemonHealth.sensorGlitchesRejected)|\(store.daemonHealth.raplGlitchesRejected)|\(store.activeProfile.id)"
        if chartKey != lastChartRenderKey {
            lastChartRenderKey = chartKey
            let samples = store.historySamples
            currentSamples = samples
            refreshCharts(samples: samples)
            refreshCrosshair()
        }
    }

    private func updateHzButtons(options: [Int], currentHz: Int) {
        if options == renderedHzOptions && currentHz == renderedCurrentHz { return }
        renderedHzOptions = options
        renderedCurrentHz = currentHz
        for v in hzButtonsContainer.arrangedSubviews {
            hzButtonsContainer.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        hzButtonsContainer.isHidden = options.isEmpty
        for hz in options {
            let btn = NSButton(title: "\(hz)Hz", target: self, action: #selector(hzButtonClicked(_:)))
            btn.bezelStyle = .rounded
            btn.controlSize = .mini
            btn.tag = hz
            btn.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: hz == currentHz ? .bold : .medium)
            btn.contentTintColor = hz == currentHz ? TBAppKitColor.teal : TBAppKitColor.textSecondary
            hzButtonsContainer.addArrangedSubview(btn)
        }
    }

    private func refreshCharts(samples: [TelemetryHistorySample]) {
        let domain = chartDomain(for: samples)
        let timestamps = samples.map(\.timestamp)

        // 1. Temperature Chart
        let tempValues = samples.flatMap { [$0.ecCpuC, $0.effectiveGpuC, $0.ecCpuSkinC].compactMap { $0 } }
        let tempDomain = TBChartYDomain.temperature(values: tempValues, referenceValues: [92, 96])
        let tempPeak = tempDomain.peakValue.map { "峰值 \(Int($0.rounded()))°C" }
        tempCard.setHeaderStatus(
            peakText: tempPeak,
            peakColor: TBAppKitTheme.thermalColor(for: tempDomain.peakValue),
            glitchCount: store.daemonHealth.sensorGlitchesRejected,
            isEmpty: samples.isEmpty
        )
        tempCard.chartView.updateData(
            series: [
                TBChartSeries(id: "cpu", label: "CPU EC", color: TBAppKitColor.orange, values: samples.map(\.ecCpuC), timestamps: timestamps, lineWidth: 1.75, fillGradient: true),
                TBChartSeries(id: "gpu", label: "GPU 有效", color: TBAppKitColor.gpuAccent, values: samples.map(\.effectiveGpuC), timestamps: timestamps, lineWidth: 1.75),
                TBChartSeries(id: "skin", label: "C面皮肤", color: TBAppKitColor.purple.withAlphaComponent(0.85), values: samples.map(\.ecCpuSkinC), timestamps: timestamps, dashed: true, dashPattern: [3, 3], lineWidth: 1.4),
            ],
            rules: [
                TBChartRuleLine(value: 92, label: "92°C 熔断线", color: TBAppKitColor.red.withAlphaComponent(0.45)),
                TBChartRuleLine(value: 96, label: "96°C 紧急线", color: TBAppKitColor.red.withAlphaComponent(0.75)),
            ],
            xDomain: domain,
            yDomain: tempDomain,
            yTickFormatter: { "\(Int($0.rounded()))°" }
        )

        // 2. Fan Speed Chart
        let fanLimits = store.fanLimits ?? .reference
        var rpmVals: [Double] = []
        rpmVals.reserveCapacity(samples.count * 4)
        for s in samples {
            if let f1 = s.fan1RPM { rpmVals.append(Double(f1)) }
            if let f2 = s.fan2RPM { rpmVals.append(Double(f2)) }
            if s.requestedFan1RPM > 0 { rpmVals.append(Double(s.requestedFan1RPM)) }
            if s.requestedFan2RPM > 0 { rpmVals.append(Double(s.requestedFan2RPM)) }
        }
        let minHint = min(1200, min(fanLimits.minimum.fan1, fanLimits.minimum.fan2))
        let maxHint = max(5600, max(fanLimits.maximum.fan1, fanLimits.maximum.fan2))
        let fanDomain = TBChartYDomain.fanRPM(values: rpmVals, minHint: minHint, maxHint: maxHint)
        fanCard.setHeaderStatus(
            peakText: fanDomain.peakValue.map { "峰值 \(Int($0.rounded())) RPM" },
            peakColor: TBAppKitColor.cyan,
            glitchCount: 0,
            isEmpty: samples.isEmpty
        )
        fanCard.chartView.updateData(
            series: [
                TBChartSeries(id: "f1", label: "Fan 1", color: TBAppKitColor.cyan, values: samples.map { $0.fan1RPM.map(Double.init) }, timestamps: timestamps, lineWidth: 1.75),
                TBChartSeries(id: "f2", label: "Fan 2", color: TBAppKitColor.blue, values: samples.map { $0.fan2RPM.map(Double.init) }, timestamps: timestamps, lineWidth: 1.75),
                TBChartSeries(id: "t1", label: "目标 1", color: TBAppKitColor.cyan.withAlphaComponent(0.6), values: samples.map { $0.requestedFan1RPM > 0 ? Double($0.requestedFan1RPM) : nil }, timestamps: timestamps, dashed: true, dashPattern: [4, 4], lineWidth: 1.25),
                TBChartSeries(id: "t2", label: "目标 2", color: TBAppKitColor.blue.withAlphaComponent(0.6), values: samples.map { $0.requestedFan2RPM > 0 ? Double($0.requestedFan2RPM) : nil }, timestamps: timestamps, dashed: true, dashPattern: [2, 3], lineWidth: 1.25),
            ],
            rules: [],
            xDomain: domain,
            yDomain: fanDomain,
            yTickFormatter: { TBAppKitTheme.compactRPM(Int($0.rounded())) }
        )

        // 3. Power Chart
        let hasRAPL = samples.contains { $0.cpuPackagePowerW != nil }
        let hasGPU = samples.contains { $0.gpuPowerW != nil }
        let hasCoopTarget = samples.contains { $0.coopEnabled && $0.coopTargetStapmW != nil }
        let legendKey = "\(hasRAPL)-\(hasGPU)-\(hasCoopTarget)"
        if legendKey != lastPowerLegendKey {
            lastPowerLegendKey = legendKey
            var legends: [TBChartLegendSpec] = []
            if hasRAPL { legends.append(.init(color: TBAppKitColor.cpuAccent, text: "CPU RAPL")) }
            if hasGPU { legends.append(.init(color: TBAppKitColor.gpuAccent, text: "GPU RUSD")) }
            legends.append(.init(color: TBAppKitColor.green, text: "STAPM 墙", dashed: true))
            if hasCoopTarget { legends.append(.init(color: TBAppKitColor.cyan, text: "动态协作 STAPM", dashed: true)) }
            powerCard.setLegends(legends)
        }

        var powerVals: [Double] = []
        var refVals: [Double] = []
        for s in samples {
            if let c = s.cpuPackagePowerW { powerVals.append(c) }
            if let g = s.gpuPowerW { powerVals.append(g) }
            if let st = s.stapmLimitW { refVals.append(Double(st)) }
            if let sl = s.slowLimitW { refVals.append(Double(sl)) }
            if s.coopEnabled, let dyn = s.coopTargetStapmW { refVals.append(Double(dyn)) }
        }
        let powerDomain = TBChartYDomain.powerWatts(values: powerVals, referenceValues: refVals)
        let powerPeak: String? = {
            let maxC = samples.compactMap(\.cpuPackagePowerW).max()
            let maxG = samples.compactMap(\.gpuPowerW).max()
            if let c = maxC, let g = maxG {
                return String(format: "CPU峰 %.0fW · GPU峰 %.0fW", c, g)
            }
            return powerDomain.peakValue.map { String(format: "峰值 %.1fW", $0) }
        }()
        powerCard.setHeaderStatus(
            peakText: powerPeak,
            peakColor: hasGPU ? TBAppKitColor.gpuAccent : TBAppKitColor.indigo,
            glitchCount: store.daemonHealth.raplGlitchesRejected,
            isEmpty: samples.isEmpty
        )
        powerCard.chartView.updateData(
            series: [
                TBChartSeries(id: "stapm", label: "STAPM", color: TBAppKitColor.green.withAlphaComponent(0.75), values: samples.map { $0.stapmLimitW.map(Double.init) }, timestamps: timestamps, dashed: true, dashPattern: [4, 3], lineWidth: 1.4),
                TBChartSeries(id: "coop_stapm", label: "动态 STAPM", color: TBAppKitColor.cyan, values: samples.map { $0.coopEnabled ? $0.coopTargetStapmW.map(Double.init) : nil }, timestamps: timestamps, dashed: true, dashPattern: [6, 3], lineWidth: 2.0),
                TBChartSeries(id: "gpu_w", label: "GPU RUSD", color: TBAppKitColor.gpuAccent, values: samples.map(\.gpuPowerW), timestamps: timestamps, lineWidth: 1.75, fillGradient: true),
                TBChartSeries(id: "cpu_w", label: "CPU RAPL", color: TBAppKitColor.cpuAccent, values: samples.map(\.cpuPackagePowerW), timestamps: timestamps, lineWidth: 1.75, fillGradient: true),
            ],
            rules: [],
            xDomain: domain,
            yDomain: powerDomain,
            yTickFormatter: { "\(Int($0.rounded()))W" }
        )

        // 4. GPU P-State Chart
        let pStateVals = samples.compactMap { $0.gpuPStateLevel.map(Double.init) }
        let pStateDomain = TBChartYDomain.gpuPState(values: pStateVals)
        let bestLevel = pStateVals.min().map { Int($0.rounded()) }
        pStateCard.setHeaderStatus(
            peakText: bestLevel.map { "最高性能 P\($0)" },
            peakColor: bestLevel.map { TBAppKitTheme.pStateColor("P\($0)") } ?? TBAppKitColor.gpuAccent,
            glitchCount: 0,
            isEmpty: samples.isEmpty
        )
        pStateCard.chartView.updateData(
            series: [
                TBChartSeries(
                    id: "pstate",
                    label: "P-State",
                    color: TBAppKitColor.gpuAccent,
                    values: samples.map { $0.gpuPStateLevel.map(Double.init) },
                    timestamps: timestamps,
                    style: .scatterDots(radius: 2.8, colorForValue: { val in
                        TBAppKitTheme.pStateColor("P\(Int(val.rounded()))")
                    })
                ),
            ],
            rules: [],
            xDomain: domain,
            yDomain: pStateDomain,
            yTickFormatter: { "P\(Int($0.rounded()))" }
        )
    }

    private func chartDomain(for samples: [TelemetryHistorySample]) -> ClosedRange<Date> {
        guard let first = samples.first?.timestamp, let last = samples.last?.timestamp else {
            let now = Date()
            return now.addingTimeInterval(-30)...now
        }
        if last.timeIntervalSince(first) < 30 {
            return first...first.addingTimeInterval(30)
        }
        return first...last
    }

    // MARK: - Synchronized O(1) Crosshair

    private func handleChartHover(kind: DashboardChartKind, date: Date?) {
        if let date {
            let snapped = store.nearestHistorySample(to: date, in: currentSamples)?.timestamp ?? date
            if inspectedTimestamp == snapped && hoveredChart == kind { return }
            inspectedTimestamp = snapped
            hoveredChart = kind
        } else if hoveredChart == kind {
            hoveredChart = nil
            inspectedTimestamp = nil
        }
        refreshCrosshair()
    }

    private func refreshCrosshair() {
        let inspected = store.nearestHistorySample(to: inspectedTimestamp, in: currentSamples)
        if let inspected {
            hoverReadoutPill.isHidden = false
            var parts = [
                Self.hoverTimeFormatter.string(from: inspected.timestamp),
                "CPU \(TBAppKitTheme.tempString(inspected.ecCpuC))",
                "GPU \(TBAppKitTheme.tempString(inspected.effectiveGpuC))",
                "风扇 \(TBAppKitTheme.compactRPM(inspected.fan1RPM))/\(TBAppKitTheme.compactRPM(inspected.fan2RPM))",
            ]
            if let cw = inspected.cpuPackagePowerW { parts.append("CPU \(TBAppKitTheme.wattsString(cw))") }
            if let gw = inspected.gpuPowerW { parts.append("GPU \(TBAppKitTheme.wattsString(gw))") }
            hoverReadoutLabel.stringValue = parts.joined(separator: "  ")
        } else {
            hoverReadoutPill.isHidden = true
        }

        let ts = inspected?.timestamp
        let timeText = ts.map { Self.shortTimeFormatter.string(from: $0) } ?? ""

        let tempSegments: [(String, NSColor)]? = inspected.map { s in
            var segs: [(String, NSColor)] = [
                (timeText, TBAppKitColor.textSecondary),
                ("CPU \(TBAppKitTheme.tempString(s.ecCpuC))", TBAppKitColor.orange),
                ("GPU \(TBAppKitTheme.tempString(s.effectiveGpuC))", TBAppKitColor.gpuAccent),
            ]
            if let skin = s.ecCpuSkinC { segs.append(("C面 \(TBAppKitTheme.compactTemp(skin))", TBAppKitColor.purple)) }
            return segs
        }
        let fanSegments: [(String, NSColor)]? = inspected.map { s in
            var segs: [(String, NSColor)] = [
                (timeText, TBAppKitColor.textSecondary),
                ("实测 \(TBAppKitTheme.rpmPair(s.fan1RPM, s.fan2RPM))", TBAppKitColor.cyan),
            ]
            if s.requestedFan1RPM > 0 || s.requestedFan2RPM > 0 {
                segs.append(("目标 \(TBAppKitTheme.rpmPair(s.requestedFan1RPM, s.requestedFan2RPM))", TBAppKitColor.textSecondary))
            }
            return segs
        }
        let powerSegments: [(String, NSColor)]? = inspected.map { s in
            var segs: [(String, NSColor)] = [(timeText, TBAppKitColor.textSecondary)]
            if let w = s.cpuPackagePowerW { segs.append(("CPU \(TBAppKitTheme.wattsString(w))", TBAppKitColor.cpuAccent)) }
            if let gw = s.gpuPowerW { segs.append(("GPU \(TBAppKitTheme.wattsString(gw))", TBAppKitColor.gpuAccent)) }
            if let tot = s.combinedPowerW { segs.append(("合 \(Int(tot.rounded()))W", TBAppKitColor.textPrimary)) }
            return segs
        }
        let pStateSegments: [(String, NSColor)]? = inspected.map { s in
            var segs: [(String, NSColor)] = [
                (timeText, TBAppKitColor.textSecondary),
                (s.gpuPState ?? "—", TBAppKitTheme.pStateColor(s.gpuPState)),
            ]
            if let util = s.gpuUtilPct { segs.append(("占用 \(util)%", TBAppKitColor.cyan)) }
            if let clk = s.gpuGraphicsClockMHz { segs.append(("\(clk)MHz", TBAppKitColor.indigo)) }
            return segs
        }

        tempCard.chartView.updateCrosshair(timestamp: ts, calloutSegments: tempSegments, isHoveredChart: hoveredChart == .temperature)
        fanCard.chartView.updateCrosshair(timestamp: ts, calloutSegments: fanSegments, isHoveredChart: hoveredChart == .fanSpeed)
        powerCard.chartView.updateCrosshair(timestamp: ts, calloutSegments: powerSegments, isHoveredChart: hoveredChart == .power)
        pStateCard.chartView.updateCrosshair(timestamp: ts, calloutSegments: pStateSegments, isHoveredChart: hoveredChart == .gpuPState)
    }

    // MARK: - Actions

    @objc private func profileMenuClicked() {
        let menu = NSMenu()
        for profile in store.profiles {
            let style = TBAppKitTheme.profileStyle(for: profile)
            let title = profile.id == store.snapshot.profileID
                ? style.title
                : "\(style.title) · \(TBAppKitTheme.powerSpecSummary(for: profile))"
            let item = NSMenuItem(title: title, action: #selector(selectProfileMenuItem(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = profile.id
            item.state = profile.id == store.snapshot.profileID ? .on : .off
            menu.addItem(item)
        }
        let location = NSPoint(x: 0, y: profileButton.bounds.height + 4)
        menu.popUp(positioning: nil, at: location, in: profileButton)
    }

    @objc private func selectProfileMenuItem(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        store.selectProfile(id, triggerHUD: true)
    }

    @objc private func blastButtonClicked() {
        if store.snapshot.turboBlast != nil {
            store.cancelTurboBlast(triggerHUD: true)
        } else {
            store.triggerTurboBlast(seconds: TurboBlastState.defaultDuration, triggerHUD: true)
        }
    }

    @objc private func timeWindowChanged() {
        let idx = windowSegmented.selectedSegment
        guard idx >= 0 && idx < TelemetryTimeWindow.allCases.count else { return }
        store.selectedTimeWindow = TelemetryTimeWindow.allCases[idx]
    }

    @objc private func hzButtonClicked(_ sender: NSButton) {
        store.setDisplayRefreshRate(hz: sender.tag, showHUD: true)
    }
}
