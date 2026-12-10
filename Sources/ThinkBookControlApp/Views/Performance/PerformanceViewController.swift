import AppKit
import CoreGraphics
import Foundation
import ThinkBookAppCore
import ThinkBookShared

@MainActor
final class PerformanceViewController: NSViewController {
    private let store: ControlCenterStore

    // Master-detail split (direct Auto Layout constraints — detailScroll fills remaining width)
    private let leftColumn = NSView()
    private let leftDivider = NSView()
    private let leftListStack = NSStackView()
    private var subsystemCards: [TBSubsystem: SubsystemCardView] = [:]
    private var lastVolumesRenderKey: String = ""
    private var lastInterfacesRenderKey: String = ""

    private let detailScroll = NSScrollView()
    private let detailDoc = TBFlippedView()
    private let detailStack = NSStackView()
    private var liveScrollGuard: TBLiveScrollGuard?

    // Detail Header
    private let headerBadge = TBIconBadgeView(symbol: "cpu.fill", color: TBAppKitColor.cpuAccent, size: 32, cornerRadius: 8)
    private let headerTitle = TBAppKitTheme.makeLabel("", font: TBAppKitFont.pageTitle)
    private let headerSubtitle = TBAppKitTheme.makeLabel("", font: TBAppKitFont.pageSubtitle, color: TBAppKitColor.textSecondary)
    private let headerPill = TBStatusPillView()

    // Containers per subsystem (only visible one updated)
    private let cpuPanel = NSStackView()
    private let gpuPanel = NSStackView()
    private let memoryPanel = NSStackView()
    private let diskPanel = NSStackView()
    private let networkPanel = NSStackView()
    private let powerPanel = NSStackView()

    // CPU widgets
    private let cpuHeroValue = TBAppKitTheme.makeLabel("0.0%", font: TBAppKitFont.heroMetric, color: TBAppKitColor.cpuAccent)
    private let cpuBreakdownLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.monoDigits11, color: TBAppKitColor.textSecondary)
    private let cpuUtilChart = TBChartView()
    private let cpuTempPowerTile = TBPerfMetricTileView(title: "温度与封装功耗", dotColor: TBAppKitColor.orange)
    private let cpuTuningTile = TBPerfMetricTileView(title: "SMU 功耗墙与负压", dotColor: TBAppKitColor.indigo)
    private let cpuLoadTile = TBPerfMetricTileView(title: "系统负载与线程", dotColor: TBAppKitColor.cpuAccent)
    private let cpuCoresGrid = NSStackView()
    private var coreCells: [CoreCellView] = []
    private var lastCoreGridColumns: Int = 0
    private var lastCoreCount: Int = 0

    // GPU widgets
    private let gpuHeroTemp = TBAppKitTheme.makeLabel("—", font: TBAppKitFont.heroMetric, color: TBAppKitColor.gpuAccent)
    private let gpuPStatePill = TBStatusPillView()
    private let gpuUtilSpark = TBSparklineView()
    private let gpuPowerSpark = TBSparklineView()
    private let gpuClockSpark = TBSparklineView()
    private let gpuUtilBar = TBProgressBarView()
    private let gpuVramBar = TBProgressBarView()
    private let gpuSpecsLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary)
    private let gpuClocksLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary)
    private let gpuThrottleLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary)
    private let gpuFpsLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.caption)
    private let gpuFpsAuthBtn = NSButton(title: "授权逐屏 FPS 采集", target: nil, action: nil)

    // Memory widgets
    private let memHeroLabel = TBAppKitTheme.makeLabel("—", font: TBAppKitFont.heroMetric, color: TBAppKitColor.memoryAccent)
    private let memPressurePill = TBStatusPillView()
    private let memUsedHeadlineLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.monoDigits11, color: TBAppKitColor.textPrimary, alignment: .right)
    private let memAvailHeadlineLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary, alignment: .right)
    private let memUtilChart = TBChartView()
    private let memSegmentedBar = TBSegmentedBarView(height: 12)
    private let memAppTile = TBPerfMetricTileView(title: "应用内存 (App)", dotColor: TBAppKitColor.memoryAccent)
    private let memWiredTile = TBPerfMetricTileView(title: "联动内存 (Wired)", dotColor: TBAppKitColor.diskAccent)
    private let memCompressedTile = TBPerfMetricTileView(title: "已压缩内存", dotColor: TBAppKitColor.cyan)
    private let memCacheTile = TBPerfMetricTileView(title: "文件缓存 (Cached)", dotColor: TBAppKitColor.cpuAccent)
    private let memActiveInactiveTile = TBPerfMetricTileView(title: "活跃 / 非活跃", dotColor: TBAppKitColor.teal)
    private let memPurgeableFreeTile = TBPerfMetricTileView(title: "可清理 / 物理空闲", dotColor: TBAppKitColor.green)
    private let memSwapValueLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.monoDigits11, color: TBAppKitColor.textPrimary, alignment: .right)
    private let memSwapBar = TBProgressBarView(height: 7)
    private let memVmSpecTile = TBPerfMetricTileView(title: "物理内存规格", dotColor: TBAppKitColor.indigo)
    private let memVmPageTile = TBPerfMetricTileView(title: "页面换入 / 换出", dotColor: TBAppKitColor.blue)
    private let memVmSwapTile = TBPerfMetricTileView(title: "交换换入 / 换出", dotColor: TBAppKitColor.orange)
    private let memVmSpeculativeTile = TBPerfMetricTileView(title: "投机预读缓存", dotColor: TBAppKitColor.textSecondary)

    // Disk widgets
    private let diskRateLabel = TBAppKitTheme.makeLabel("—", font: TBAppKitFont.compactHeroMetric, color: TBAppKitColor.diskAccent)
    private let diskReadSpark = TBSparklineView()
    private let diskWriteSpark = TBSparklineView()
    private let diskNoteLabel = TBAppKitTheme.makeLabel("说明：容量基于 statfs 即时可用空间语义（非 APFS 可清除空间口径）", font: TBAppKitFont.micro, color: TBAppKitColor.textTertiary)
    private let diskVolumesStack = NSStackView()

    // Network widgets
    private let netRateLabel = TBAppKitTheme.makeLabel("—", font: TBAppKitFont.compactHeroMetric, color: TBAppKitColor.networkAccent)
    private let netUpSpark = TBSparklineView()
    private let netDownSpark = TBSparklineView()
    private let netPublicIpLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.caption)
    private let netRefreshIpBtn = NSButton(title: "刷新公网 IP", target: nil, action: nil)
    private let netInterfacesStack = NSStackView()

    // Power widgets
    private let powerHeroLabel = TBAppKitTheme.makeLabel("—", font: TBAppKitFont.heroMetric, color: TBAppKitColor.powerAccent)
    private let powerStatusPill = TBStatusPillView()
    private let powerSparkline = TBSparklineView()
    private let powerSpecsLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary)
    private let powerHealthLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary)

    init(store: ControlCenterStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let root = PerfRootView()
        root.translatesAutoresizingMaskIntoConstraints = false
        root.wantsLayer = true
        root.onAppearanceChanged = { [weak self] in
            self?.refreshColors()
            self?.refreshUI()
        }
        self.view = root

        leftColumn.translatesAutoresizingMaskIntoConstraints = false
        leftColumn.wantsLayer = true
        leftDivider.translatesAutoresizingMaskIntoConstraints = false
        leftDivider.wantsLayer = true
        TBAppKitTheme.configureSmoothScrollView(detailScroll, documentView: detailDoc)
        liveScrollGuard = TBLiveScrollGuard(scrollView: detailScroll) { [weak self] in
            self?.refreshUI()
        }

        root.addSubview(leftColumn)
        root.addSubview(leftDivider)
        root.addSubview(detailScroll)

        NSLayoutConstraint.activate([
            leftColumn.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            leftColumn.topAnchor.constraint(equalTo: root.topAnchor),
            leftColumn.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            leftColumn.widthAnchor.constraint(equalToConstant: 218),

            leftDivider.leadingAnchor.constraint(equalTo: leftColumn.trailingAnchor),
            leftDivider.topAnchor.constraint(equalTo: root.topAnchor),
            leftDivider.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            leftDivider.widthAnchor.constraint(equalToConstant: 1),

            detailScroll.leadingAnchor.constraint(equalTo: leftDivider.trailingAnchor),
            detailScroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            detailScroll.topAnchor.constraint(equalTo: root.topAnchor),
            detailScroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])

        buildLeftColumn()
        buildRightDetail()
        refreshColors()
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
        let desiredCols = desiredCoreColumns(for: detailScroll.bounds.width)
        if desiredCols != lastCoreGridColumns && lastCoreCount > 0 {
            rebuildCoreGridIfNeeded(count: lastCoreCount, force: true)
            for (idx, sample) in store.perCoreCpu.cores.enumerated() where idx < coreCells.count {
                coreCells[idx].update(core: sample)
            }
        }
    }

    private func desiredCoreColumns(for detailWidth: CGFloat) -> Int {
        if detailWidth >= 1060 { return 8 }
        if detailWidth >= 520 { return 4 }
        return 2
    }

    // MARK: - Build UI

    private func buildLeftColumn() {
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        leftColumn.addSubview(scroll)

        let doc = TBFlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = doc

        leftListStack.orientation = .vertical
        leftListStack.alignment = .leading
        leftListStack.spacing = 8
        leftListStack.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(leftListStack)

        for subsystem in TBSubsystem.allCases {
            let card = SubsystemCardView(subsystem: subsystem) { [weak self] chosen in
                self?.store.selectedPerformanceSubsystem = chosen
            }
            subsystemCards[subsystem] = card
            leftListStack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: leftListStack.widthAnchor).isActive = true
        }

        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leftColumn.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: leftColumn.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: leftColumn.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: leftColumn.bottomAnchor),
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            leftListStack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 12),
            leftListStack.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -12),
            leftListStack.topAnchor.constraint(equalTo: doc.topAnchor, constant: 14),
            leftListStack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -14),
        ])
    }

    private func buildRightDetail() {
        detailStack.orientation = .vertical
        detailStack.alignment = .leading
        detailStack.spacing = TBAppKitSpacing.section
        detailStack.translatesAutoresizingMaskIntoConstraints = false
        detailDoc.addSubview(detailStack)

        NSLayoutConstraint.activate([
            detailDoc.widthAnchor.constraint(equalTo: detailScroll.contentView.widthAnchor),
            detailStack.leadingAnchor.constraint(equalTo: detailDoc.leadingAnchor, constant: TBAppKitSpacing.page),
            detailStack.trailingAnchor.constraint(equalTo: detailDoc.trailingAnchor, constant: -TBAppKitSpacing.page),
            detailStack.topAnchor.constraint(equalTo: detailDoc.topAnchor, constant: TBAppKitSpacing.page),
            detailStack.bottomAnchor.constraint(equalTo: detailDoc.bottomAnchor, constant: -TBAppKitSpacing.page),
        ])

        // Header
        let hdrRow = NSStackView()
        hdrRow.orientation = .horizontal
        hdrRow.alignment = .centerY
        hdrRow.spacing = 10
        let titleCol = NSStackView(views: [headerTitle, headerSubtitle])
        titleCol.orientation = .vertical
        titleCol.alignment = .leading
        titleCol.spacing = 2
        hdrRow.addArrangedSubview(headerBadge)
        hdrRow.addArrangedSubview(titleCol)
        let sp = NSView()
        sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        hdrRow.addArrangedSubview(sp)
        headerPill.isHidden = true
        hdrRow.addArrangedSubview(headerPill)
        detailStack.addArrangedSubview(hdrRow)
        hdrRow.widthAnchor.constraint(equalTo: detailStack.widthAnchor).isActive = true

        buildCpuPanel()
        buildGpuPanel()
        buildMemoryPanel()
        buildDiskPanel()
        buildNetworkPanel()
        buildPowerPanel()

        for panel in [cpuPanel, gpuPanel, memoryPanel, diskPanel, networkPanel, powerPanel] {
            panel.orientation = .vertical
            panel.alignment = .leading
            panel.spacing = TBAppKitSpacing.section
            panel.isHidden = true
            detailStack.addArrangedSubview(panel)
            panel.widthAnchor.constraint(equalTo: detailStack.widthAnchor).isActive = true
        }
    }

    private func buildCpuPanel() {
        let heroCard = makePanelCard(title: "总利用率与功耗参数", badgeIcon: "cpu", badgeColor: TBAppKitColor.cpuAccent) { stack in
            let topRow = NSStackView()
            topRow.orientation = .horizontal
            topRow.alignment = .lastBaseline
            topRow.spacing = 12
            cpuHeroValue.setContentHuggingPriority(.required, for: .horizontal)
            topRow.addArrangedSubview(cpuHeroValue)
            topRow.addArrangedSubview(cpuBreakdownLabel)
            let sp = NSView()
            sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
            topRow.addArrangedSubview(sp)
            topRow.addArrangedSubview(TBAppKitTheme.makeLabel("近 60 秒利用率 (0–100%)", font: TBAppKitFont.micro, color: TBAppKitColor.textTertiary))
            stack.addArrangedSubview(topRow)
            topRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

            cpuUtilChart.heightAnchor.constraint(equalToConstant: 128).isActive = true
            stack.addArrangedSubview(cpuUtilChart)
            cpuUtilChart.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

            let specsRow = NSStackView(views: [cpuTempPowerTile, cpuTuningTile, cpuLoadTile])
            specsRow.orientation = .horizontal
            specsRow.alignment = .top
            specsRow.distribution = .fillEqually
            specsRow.spacing = 10
            stack.addArrangedSubview(specsRow)
            specsRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            NSLayoutConstraint.activate([
                cpuTempPowerTile.heightAnchor.constraint(equalTo: specsRow.heightAnchor),
                cpuTuningTile.heightAnchor.constraint(equalTo: specsRow.heightAnchor),
                cpuLoadTile.heightAnchor.constraint(equalTo: specsRow.heightAnchor),
            ])
        }

        let coresCard = makePanelCard(title: "逻辑核心实时负载", badgeIcon: "square.grid.4x3.fill", badgeColor: TBAppKitColor.cpuAccent) { stack in
            let legendRow = NSStackView(views: [
                makeLegendDotLabel("用户态", color: TBAppKitColor.cpuAccent),
                makeLegendDotLabel("内核态", color: TBAppKitColor.orange),
                TBAppKitTheme.makeLabel("· 窗口缩放自动切换 4 / 8 列", font: TBAppKitFont.micro, color: TBAppKitColor.textTertiary),
            ])
            legendRow.orientation = .horizontal
            legendRow.alignment = .centerY
            legendRow.spacing = 10
            stack.addArrangedSubview(legendRow)

            cpuCoresGrid.orientation = .vertical
            cpuCoresGrid.alignment = .leading
            cpuCoresGrid.spacing = 8
            stack.addArrangedSubview(cpuCoresGrid)
            cpuCoresGrid.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        cpuPanel.addArrangedSubview(heroCard)
        cpuPanel.addArrangedSubview(coresCard)
        heroCard.widthAnchor.constraint(equalTo: cpuPanel.widthAnchor).isActive = true
        coresCard.widthAnchor.constraint(equalTo: cpuPanel.widthAnchor).isActive = true
    }

    private func buildGpuPanel() {
        let mainCard = makePanelCard(title: "RTX 5060 实时遥测", badgeIcon: "display.2", badgeColor: TBAppKitColor.gpuAccent) { stack in
            let top = NSStackView(views: [gpuHeroTemp, gpuPStatePill])
            top.orientation = .horizontal
            top.alignment = .centerY
            top.spacing = 10
            stack.addArrangedSubview(top)

            let sparkRow = NSStackView(views: [
                makeLabeledSpark("GPU 占用", gpuUtilSpark, TBAppKitColor.gpuAccent),
                makeLabeledSpark("GPU 功耗", gpuPowerSpark, TBAppKitColor.teal),
                makeLabeledSpark("核心频率", gpuClockSpark, TBAppKitColor.indigo),
            ])
            sparkRow.orientation = .horizontal
            sparkRow.distribution = .fillEqually
            sparkRow.spacing = 12
            stack.addArrangedSubview(sparkRow)
            sparkRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

            stack.addArrangedSubview(TBAppKitTheme.makeLabel("GPU 占用率", font: TBAppKitFont.micro, color: TBAppKitColor.textSecondary))
            stack.addArrangedSubview(gpuUtilBar)
            gpuUtilBar.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

            stack.addArrangedSubview(TBAppKitTheme.makeLabel("显存占用", font: TBAppKitFont.micro, color: TBAppKitColor.textSecondary))
            stack.addArrangedSubview(gpuVramBar)
            gpuVramBar.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

            gpuSpecsLabel.maximumNumberOfLines = 2
            gpuClocksLabel.maximumNumberOfLines = 2
            gpuThrottleLabel.maximumNumberOfLines = 2
            stack.addArrangedSubview(gpuSpecsLabel)
            stack.addArrangedSubview(gpuClocksLabel)
            stack.addArrangedSubview(gpuThrottleLabel)
        }

        let fpsCard = makePanelCard(title: "多屏与实时 FPS 状态", badgeIcon: "display", badgeColor: TBAppKitColor.cyan) { stack in
            let row = NSStackView(views: [gpuFpsLabel])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 10
            let sp = NSView()
            sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
            row.addArrangedSubview(sp)
            gpuFpsAuthBtn.bezelStyle = .rounded
            gpuFpsAuthBtn.controlSize = .small
            gpuFpsAuthBtn.target = self
            gpuFpsAuthBtn.action = #selector(authorizeFpsClicked)
            row.addArrangedSubview(gpuFpsAuthBtn)
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        gpuPanel.addArrangedSubview(mainCard)
        gpuPanel.addArrangedSubview(fpsCard)
        mainCard.widthAnchor.constraint(equalTo: gpuPanel.widthAnchor).isActive = true
        fpsCard.widthAnchor.constraint(equalTo: gpuPanel.widthAnchor).isActive = true
    }

    private func buildMemoryPanel() {
        // Card 1: Memory usage trend chart
        let trendCard = makePanelCard(title: "物理内存实时趋势", badgeIcon: "memorychip.fill", badgeColor: TBAppKitColor.memoryAccent) { stack in
            let topRow = NSStackView()
            topRow.orientation = .horizontal
            topRow.alignment = .centerY
            topRow.spacing = 10
            memHeroLabel.setContentHuggingPriority(.required, for: .horizontal)
            topRow.addArrangedSubview(memHeroLabel)
            topRow.addArrangedSubview(memPressurePill)
            let sp = NSView()
            sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
            topRow.addArrangedSubview(sp)
            let rightCol = NSStackView(views: [memUsedHeadlineLabel, memAvailHeadlineLabel])
            rightCol.orientation = .vertical
            rightCol.alignment = .trailing
            rightCol.spacing = 2
            topRow.addArrangedSubview(rightCol)
            stack.addArrangedSubview(topRow)
            topRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

            memUtilChart.heightAnchor.constraint(equalToConstant: 124).isActive = true
            stack.addArrangedSubview(memUtilChart)
            memUtilChart.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        // Card 2: Memory composition breakdown
        let compositionCard = makePanelCard(title: "内存组成与分配详情", badgeIcon: "chart.bar.xaxis", badgeColor: TBAppKitColor.memoryAccent) { stack in
            stack.addArrangedSubview(memSegmentedBar)
            memSegmentedBar.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

            let legendRow = NSStackView(views: [
                makeLegendDotLabel("应用内存", color: TBAppKitColor.memoryAccent),
                makeLegendDotLabel("联动内存", color: TBAppKitColor.diskAccent),
                makeLegendDotLabel("已压缩", color: TBAppKitColor.cyan),
                makeLegendDotLabel("文件缓存", color: TBAppKitColor.cpuAccent),
                makeLegendDotLabel("物理空闲", color: TBAppKitColor.track),
            ])
            legendRow.orientation = .horizontal
            legendRow.alignment = .centerY
            legendRow.spacing = 12
            stack.addArrangedSubview(legendRow)

            let row1 = NSStackView(views: [memAppTile, memWiredTile, memCompressedTile])
            row1.orientation = .horizontal
            row1.alignment = .top
            row1.distribution = .fillEqually
            row1.spacing = 10
            stack.addArrangedSubview(row1)
            row1.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            NSLayoutConstraint.activate([
                memAppTile.heightAnchor.constraint(equalTo: row1.heightAnchor),
                memWiredTile.heightAnchor.constraint(equalTo: row1.heightAnchor),
                memCompressedTile.heightAnchor.constraint(equalTo: row1.heightAnchor),
            ])

            let row2 = NSStackView(views: [memCacheTile, memActiveInactiveTile, memPurgeableFreeTile])
            row2.orientation = .horizontal
            row2.alignment = .top
            row2.distribution = .fillEqually
            row2.spacing = 10
            stack.addArrangedSubview(row2)
            row2.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            NSLayoutConstraint.activate([
                memCacheTile.heightAnchor.constraint(equalTo: row2.heightAnchor),
                memActiveInactiveTile.heightAnchor.constraint(equalTo: row2.heightAnchor),
                memPurgeableFreeTile.heightAnchor.constraint(equalTo: row2.heightAnchor),
            ])
        }

        // Card 3: Swap & Mach VM counters
        let vmCard = makePanelCard(title: "交换分区与虚拟内存统计", badgeIcon: "arrow.left.arrow.right.square.fill", badgeColor: TBAppKitColor.indigo) { stack in
            let swapRow = NSStackView(views: [
                TBAppKitTheme.makeLabel("交换分区使用量 (Swap)", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary),
            ])
            swapRow.orientation = .horizontal
            swapRow.alignment = .centerY
            let sp = NSView()
            sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
            swapRow.addArrangedSubview(sp)
            swapRow.addArrangedSubview(memSwapValueLabel)
            stack.addArrangedSubview(swapRow)
            swapRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

            stack.addArrangedSubview(memSwapBar)
            memSwapBar.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

            let vmRow = NSStackView(views: [memVmSpecTile, memVmPageTile, memVmSwapTile, memVmSpeculativeTile])
            vmRow.orientation = .horizontal
            vmRow.alignment = .top
            vmRow.distribution = .fillEqually
            vmRow.spacing = 10
            stack.addArrangedSubview(vmRow)
            vmRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            NSLayoutConstraint.activate([
                memVmSpecTile.heightAnchor.constraint(equalTo: vmRow.heightAnchor),
                memVmPageTile.heightAnchor.constraint(equalTo: vmRow.heightAnchor),
                memVmSwapTile.heightAnchor.constraint(equalTo: vmRow.heightAnchor),
                memVmSpeculativeTile.heightAnchor.constraint(equalTo: vmRow.heightAnchor),
            ])
        }

        for card in [trendCard, compositionCard, vmCard] {
            memoryPanel.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: memoryPanel.widthAnchor).isActive = true
        }
    }

    private func makeLegendDotLabel(_ title: String, color: NSColor) -> NSView {
        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3.5
        dot.layer?.backgroundColor = color.cgColor
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.widthAnchor.constraint(equalToConstant: 7).isActive = true
        dot.heightAnchor.constraint(equalToConstant: 7).isActive = true
        let lbl = TBAppKitTheme.makeLabel(title, font: TBAppKitFont.micro, color: TBAppKitColor.textSecondary)
        let row = NSStackView(views: [dot, lbl])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 5
        return row
    }

    private func buildDiskPanel() {
        let rateCard = makePanelCard(title: "磁盘 I/O 吞吐", badgeIcon: "internaldrive.fill", badgeColor: TBAppKitColor.diskAccent) { stack in
            stack.addArrangedSubview(diskRateLabel)
            let sparks = NSStackView(views: [
                makeLabeledSpark("读取速率", diskReadSpark, TBAppKitColor.diskAccent),
                makeLabeledSpark("写入速率", diskWriteSpark, TBAppKitColor.orange),
            ])
            sparks.orientation = .horizontal
            sparks.distribution = .fillEqually
            sparks.spacing = 12
            stack.addArrangedSubview(sparks)
            sparks.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            stack.addArrangedSubview(diskNoteLabel)
        }

        let volumesCard = makePanelCard(title: "已挂载卷（即时可用容量）", badgeIcon: "externaldrive.fill", badgeColor: TBAppKitColor.diskAccent) { stack in
            diskVolumesStack.orientation = .vertical
            diskVolumesStack.alignment = .leading
            diskVolumesStack.spacing = 8
            stack.addArrangedSubview(diskVolumesStack)
            diskVolumesStack.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        diskPanel.addArrangedSubview(rateCard)
        diskPanel.addArrangedSubview(volumesCard)
        rateCard.widthAnchor.constraint(equalTo: diskPanel.widthAnchor).isActive = true
        volumesCard.widthAnchor.constraint(equalTo: diskPanel.widthAnchor).isActive = true
    }

    private func buildNetworkPanel() {
        let rateCard = makePanelCard(title: "网络吞吐与出口信息", badgeIcon: "network", badgeColor: TBAppKitColor.networkAccent) { stack in
            stack.addArrangedSubview(netRateLabel)
            let sparks = NSStackView(views: [
                makeLabeledSpark("上行速率", netUpSpark, TBAppKitColor.networkAccent),
                makeLabeledSpark("下行速率", netDownSpark, TBAppKitColor.blue),
            ])
            sparks.orientation = .horizontal
            sparks.distribution = .fillEqually
            sparks.spacing = 12
            stack.addArrangedSubview(sparks)
            sparks.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

            let ipRow = NSStackView(views: [netPublicIpLabel])
            ipRow.orientation = .horizontal
            ipRow.alignment = .centerY
            ipRow.spacing = 8
            let sp = NSView()
            sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
            ipRow.addArrangedSubview(sp)
            netRefreshIpBtn.bezelStyle = .rounded
            netRefreshIpBtn.controlSize = .small
            netRefreshIpBtn.target = self
            netRefreshIpBtn.action = #selector(refreshPublicIpClicked)
            ipRow.addArrangedSubview(netRefreshIpBtn)
            stack.addArrangedSubview(ipRow)
            ipRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        let ifCard = makePanelCard(title: "活动网络接口", badgeIcon: "cable.connector", badgeColor: TBAppKitColor.networkAccent) { stack in
            netInterfacesStack.orientation = .vertical
            netInterfacesStack.alignment = .leading
            netInterfacesStack.spacing = 8
            stack.addArrangedSubview(netInterfacesStack)
            netInterfacesStack.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        networkPanel.addArrangedSubview(rateCard)
        networkPanel.addArrangedSubview(ifCard)
        rateCard.widthAnchor.constraint(equalTo: networkPanel.widthAnchor).isActive = true
        ifCard.widthAnchor.constraint(equalTo: networkPanel.widthAnchor).isActive = true
    }

    private func buildPowerPanel() {
        let card = makePanelCard(title: "电池与供电详情", badgeIcon: "bolt.batteryblock.fill", badgeColor: TBAppKitColor.powerAccent) { stack in
            let row = NSStackView(views: [powerHeroLabel, powerStatusPill, powerSparkline])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 12
            powerHeroLabel.setContentHuggingPriority(.required, for: .horizontal)
            powerSparkline.heightAnchor.constraint(equalToConstant: 44).isActive = true
            powerSparkline.strokeColor = TBAppKitColor.powerAccent
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

            powerSpecsLabel.maximumNumberOfLines = 3
            powerHealthLabel.maximumNumberOfLines = 3
            stack.addArrangedSubview(powerSpecsLabel)
            stack.addArrangedSubview(powerHealthLabel)
        }
        powerPanel.addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: powerPanel.widthAnchor).isActive = true
    }

    private func makePanelCard(title: String, badgeIcon: String, badgeColor: NSColor, build: (NSStackView) -> Void) -> TBCardView {
        let card = TBCardView(cornerRadius: TBAppKitRadius.card)
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        let hdr = NSStackView(views: [
            TBIconBadgeView(symbol: badgeIcon, color: badgeColor, size: 24, cornerRadius: 6),
            TBAppKitTheme.makeLabel(title, font: TBAppKitFont.sectionTitle),
        ])
        hdr.orientation = .horizontal
        hdr.alignment = .centerY
        hdr.spacing = 8
        stack.addArrangedSubview(hdr)

        build(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: TBAppKitSpacing.cardPadding),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -TBAppKitSpacing.cardPadding),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: TBAppKitSpacing.cardPadding),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -TBAppKitSpacing.cardPadding),
        ])
        return card
    }

    private func makeLabeledSpark(_ title: String, _ spark: TBSparklineView, _ color: NSColor) -> NSView {
        let box = TBCardView(cornerRadius: TBAppKitRadius.nested, fillColor: TBAppKitColor.inset)
        box.strokeWidth = 0
        let col = NSStackView()
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 4
        col.translatesAutoresizingMaskIntoConstraints = false
        col.addArrangedSubview(TBAppKitTheme.makeLabel(title, font: TBAppKitFont.micro, color: TBAppKitColor.textSecondary))
        spark.strokeColor = color
        spark.heightAnchor.constraint(equalToConstant: 36).isActive = true
        col.addArrangedSubview(spark)
        spark.widthAnchor.constraint(equalTo: col.widthAnchor).isActive = true
        box.addSubview(col)
        NSLayoutConstraint.activate([
            col.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10),
            col.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -10),
            col.topAnchor.constraint(equalTo: box.topAnchor, constant: 8),
            col.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -8),
        ])
        return box
    }

    // MARK: - Refresh

    private func refreshUI() {
        if liveScrollGuard?.deferIfScrolling() == true { return }
        let selected = store.selectedPerformanceSubsystem
        let snap = store.snapshot
        let sys = store.systemResources
        let cpu = store.perCoreCpu
        let bat = store.batteryDetail

        // Update 6 left cards
        for sub in TBSubsystem.allCases {
            guard let card = subsystemCards[sub] else { continue }
            let isSelected = (sub == selected)
            switch sub {
            case .cpu:
                card.update(
                    selected: isSelected,
                    primary: String(format: "%.0f%%", cpu.totalPct),
                    secondary: "\(TBAppKitTheme.tempString(snap.ecCpuC)) · \(snap.cpuPackagePowerW.map { TBAppKitTheme.wattsString($0) } ?? "—")",
                    sparkValues: cpu.history
                )
            case .gpu:
                card.update(
                    selected: isSelected,
                    primary: snap.gpuUtilPct.map { "\($0)%" } ?? TBAppKitTheme.tempString(snap.effectiveGpuC),
                    secondary: "\(snap.gpuPState ?? "—") · \(snap.gpuPowerW.map { TBAppKitTheme.wattsString($0) } ?? TBAppKitTheme.tempString(snap.effectiveGpuC))",
                    sparkValues: store.gpuUtilHistory
                )
            case .memory:
                card.update(
                    selected: isSelected,
                    primary: "\(sys.memory.usedPercentInt)%",
                    secondary: "\(SystemResourceFormatter.memorySize(sys.memory.usedBytes)) / \(SystemResourceFormatter.memorySize(sys.memory.totalBytes))",
                    sparkValues: sys.memoryHistory
                )
            case .disk:
                card.update(
                    selected: isSelected,
                    primary: SystemResourceFormatter.rate(sys.disk.readBytesPerSec + sys.disk.writeBytesPerSec, compactZero: true),
                    secondary: "\(sys.disk.usedPercentInt)% · 余 \(SystemResourceFormatter.diskSize(sys.disk.availableBytes))",
                    sparkValues: sys.diskHistory.map { ($0.up + $0.down) / 1_048_576.0 }
                )
            case .network:
                card.update(
                    selected: isSelected,
                    primary: SystemResourceFormatter.rate(sys.network.downloadBytesPerSec, compactZero: true),
                    secondary: "↑ \(SystemResourceFormatter.rate(sys.network.uploadBytesPerSec, compactZero: true))",
                    sparkValues: sys.networkHistory.map { $0.down / 1_000_000.0 }
                )
            case .power:
                card.update(
                    selected: isSelected,
                    primary: bat.map { "\($0.chargePercent)%" } ?? store.powerSource.shortTitle,
                    secondary: bat?.systemWatts.map { String(format: "%.1f W", $0) } ?? store.powerSource.title,
                    sparkValues: store.batteryPowerHistory
                )
            }
        }

        // Header
        headerBadge.update(symbol: selected.icon, color: selected.nsColor)
        headerTitle.stringValue = selected.title
        headerSubtitle.stringValue = subtitleText(for: selected)

        cpuPanel.isHidden = selected != .cpu
        gpuPanel.isHidden = selected != .gpu
        memoryPanel.isHidden = selected != .memory
        diskPanel.isHidden = selected != .disk
        networkPanel.isHidden = selected != .network
        powerPanel.isHidden = selected != .power

        switch selected {
        case .cpu: renderCpu(cpu: cpu, snap: snap)
        case .gpu: renderGpu(snap: snap)
        case .memory: renderMemory(mem: sys.memory, history: sys.memoryHistory)
        case .disk: renderDisk(disk: sys.disk, volumes: sys.volumes, history: sys.diskHistory)
        case .network: renderNetwork(net: sys.network, interfaces: sys.interfaces, history: sys.networkHistory)
        case .power: renderPower(bat: bat)
        }
    }

    private func subtitleText(for sub: TBSubsystem) -> String {
        switch sub {
        case .cpu: "Ryzen 9 9955HX · 16 核 / 32 线程每核占用与功耗墙"
        case .gpu: "NVIDIA RTX 5060 · NVRM RUSD 共享内存直读遥测"
        case .memory: "物理内存占用、压缩内存与系统内存压力"
        case .disk: "磁盘实时读写速率与挂载卷容量（statfs）"
        case .network: "活动网络接口实时速率与可选公网 IP"
        case .power: "SmartBattery 充放功率、健康度与循环次数"
        }
    }

    private func renderCpu(cpu: CpuLoadSnapshot, snap: TelemetrySnapshot) {
        headerPill.isHidden = false
        headerPill.update(text: String(format: "%.1f%%", cpu.totalPct), color: TBAppKitColor.cpuAccent)

        TBAppKitTheme.setTextIfChanged(cpuHeroValue, String(format: "%.1f%%", cpu.totalPct))
        TBAppKitTheme.setTextIfChanged(cpuBreakdownLabel, String(
            format: "用户态 %.1f%% · 内核态 %.1f%% · 空闲 %.1f%%",
            cpu.userPct, cpu.systemPct, cpu.idlePct
        ))

        let now = Date()
        let history = cpu.history.isEmpty ? [cpu.totalPct] : cpu.history
        let timestamps = history.enumerated().map { idx, _ in
            now.addingTimeInterval(-Double(history.count - 1 - idx))
        }
        let xDomain = now.addingTimeInterval(-59)...now
        let yDomain = TBChartYDomain(range: 0...100, ticks: [0, 25, 50, 75, 100], peakValue: history.max())
        cpuUtilChart.updateData(
            series: [
                TBChartSeries(
                    id: "cpu-total",
                    label: "总利用率",
                    color: TBAppKitColor.cpuAccent,
                    values: history.map { Optional($0) },
                    timestamps: timestamps,
                    lineWidth: 1.8,
                    fillGradient: true
                ),
            ],
            rules: [],
            xDomain: xDomain,
            yDomain: yDomain,
            yTickFormatter: { "\(Int($0.rounded()))%" }
        )

        let tempStr = TBAppKitTheme.tempString(snap.ecCpuC)
        let raplStr = snap.cpuPackagePowerW.map { TBAppKitTheme.wattsString($0) } ?? "—"
        let skinStr = snap.ecCpuSkinC.map { "C面 \(TBAppKitTheme.compactTemp($0))" } ?? "C面 —"
        cpuTempPowerTile.update(
            value: "\(tempStr) · \(raplStr)",
            detail: "\(skinStr) · 双扇 \(TBAppKitTheme.compactRPM(snap.fan1RPM))/\(TBAppKitTheme.compactRPM(snap.fan2RPM))",
            accent: TBAppKitTheme.thermalColor(for: snap.ecCpuC)
        )

        let tuning = snap.cpuTuning ?? store.activeProfile.cpuTuning
        if let tuning {
            cpuTuningTile.update(
                value: "\(tuning.stapmW)/\(tuning.slowW)/\(tuning.fastW) W",
                detail: "Tctl \(tuning.tctlC)°C · \(TBAppKitTheme.coSummary(tuning))",
                accent: TBAppKitColor.indigo
            )
        } else {
            cpuTuningTile.update(value: "原厂托管", detail: "由 ThinkBook EC 固件控制", accent: TBAppKitColor.textSecondary)
        }

        cpuLoadTile.update(
            value: String(format: "%.2f / %.2f / %.2f", cpu.loadAverage1m, cpu.loadAverage5m, cpu.loadAverage15m),
            detail: "进程 \(cpu.processCount) · 线程 \(cpu.threadCount) · 运行 \(TBAppKitTheme.plainInt(Int(cpu.uptimeSeconds / 60)))m",
            accent: TBAppKitColor.textPrimary
        )

        rebuildCoreGridIfNeeded(count: cpu.cores.count, force: false)
        for (idx, sample) in cpu.cores.enumerated() where idx < coreCells.count {
            coreCells[idx].update(core: sample)
        }
    }

    private func rebuildCoreGridIfNeeded(count: Int, force: Bool) {
        let perRow = desiredCoreColumns(for: detailScroll.bounds.width > 100 ? detailScroll.bounds.width : 720)
        guard force || coreCells.count != count || lastCoreGridColumns != perRow else { return }
        lastCoreCount = count
        lastCoreGridColumns = perRow
        coreCells.removeAll()
        for v in cpuCoresGrid.arrangedSubviews {
            cpuCoresGrid.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        guard count > 0 else { return }

        let splitCCD = (count == 32)
        let ranges: [(title: String?, range: Range<Int>)] = splitCCD
            ? [("CCD0 · 逻辑核心 C0–C15", 0..<16), ("CCD1 · 逻辑核心 C16–C31", 16..<32)]
            : [(nil, 0..<count)]

        for section in ranges {
            if let title = section.title {
                let secLbl = TBAppKitTheme.makeLabel(title, font: NSFont.systemFont(ofSize: 11, weight: .semibold), color: TBAppKitColor.textSecondary)
                cpuCoresGrid.addArrangedSubview(secLbl)
            }
            var idx = section.range.lowerBound
            while idx < section.range.upperBound {
                let row = NSStackView()
                row.orientation = .horizontal
                row.distribution = .fillEqually
                row.spacing = 8
                for col in 0..<perRow {
                    let coreIndex = idx + col
                    if coreIndex < section.range.upperBound {
                        let cell = CoreCellView(index: coreIndex)
                        coreCells.append(cell)
                        row.addArrangedSubview(cell)
                    } else {
                        let dummy = NSView()
                        row.addArrangedSubview(dummy)
                    }
                }
                cpuCoresGrid.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: cpuCoresGrid.widthAnchor).isActive = true
                idx += perRow
            }
        }
    }

    private func renderGpu(snap: TelemetrySnapshot) {
        if let p = snap.gpuPState {
            headerPill.isHidden = false
            headerPill.update(text: p, color: TBAppKitTheme.pStateColor(p))
            gpuPStatePill.isHidden = false
            gpuPStatePill.update(text: p, color: TBAppKitTheme.pStateColor(p))
        } else {
            headerPill.isHidden = true
            gpuPStatePill.isHidden = true
        }

        gpuHeroTemp.stringValue = TBAppKitTheme.tempString(snap.effectiveGpuC)
        gpuHeroTemp.textColor = TBAppKitTheme.thermalColor(for: snap.effectiveGpuC)
        gpuUtilSpark.values = store.gpuUtilHistory
        gpuPowerSpark.values = store.gpuPowerHistory
        gpuClockSpark.values = store.gpuClockHistory

        let utilFrac = Double(snap.gpuUtilPct ?? 0) / 100.0
        gpuUtilBar.progress = utilFrac
        gpuUtilBar.fillColor = TBAppKitColor.gpuUtilColor(snap.gpuUtilPct ?? 0)

        let vramFrac: Double = {
            guard let u = snap.gpuVramUsedBytes, let t = snap.gpuVramTotalBytes, t > 0 else { return 0 }
            return Double(u) / Double(t)
        }()
        gpuVramBar.progress = vramFrac
        gpuVramBar.fillColor = vramFrac > 0.85 ? TBAppKitColor.orange : TBAppKitColor.indigo

        let vramText: String = {
            guard let u = snap.gpuVramUsedBytes, let t = snap.gpuVramTotalBytes else { return "—" }
            return "\(SystemResourceFormatter.memorySize(u)) / \(SystemResourceFormatter.memorySize(t))"
        }()
        gpuSpecsLabel.stringValue = "核心 \(snap.gpuUtilPct.map { "\($0)%" } ?? "—") · 显存控 \(snap.gpuMemoryUtilPct.map { "\($0)%" } ?? "—") · 编码/解码 \(snap.gpuEncodeUtilPct ?? 0)%/\(snap.gpuDecodeUtilPct ?? 0)% · 功耗 \(snap.gpuPowerW.map { TBAppKitTheme.wattsString($0) } ?? "—") / \(snap.gpuPowerLimitW.map { "\(Int($0.rounded()))W" } ?? "—") · VRAM \(vramText)"
        gpuClocksLabel.stringValue = "核心时钟 \(TBAppKitTheme.plainInt(snap.gpuGraphicsClockMHz)) MHz（目标 \(TBAppKitTheme.plainInt(snap.gpuGraphicsTargetClockMHz)) MHz）· 显存时钟 \(TBAppKitTheme.plainInt(snap.gpuMemoryClockMHz)) MHz · 视频 \(TBAppKitTheme.plainInt(snap.gpuVideoClockMHz)) MHz"
        gpuThrottleLabel.stringValue = "限频状态：\(ThinkBookTheme.throttleReasonsDescription(snap.gpuThrottleReasons))"

        let fps = store.frameRateState
        let display = store.displayState
        if fps.perDisplayActive && !display.displays.isEmpty {
            let parts = display.displays.map { d in "\(d.shortName) \(Int((fps.perDisplayFps[d.id] ?? 0).rounded())) FPS" }
            gpuFpsLabel.stringValue = "逐屏实测：" + parts.joined(separator: " · ")
            gpuFpsAuthBtn.isHidden = true
        } else if let hw = fps.roundedHardwareFps {
            gpuFpsLabel.stringValue = "当前帧率：\(hw) FPS · 屏幕 \(display.resolutionLabel) @ \(display.currentRoundedHz)Hz"
            gpuFpsAuthBtn.isHidden = false
        } else {
            gpuFpsLabel.stringValue = "屏幕模式：\(display.resolutionLabel) @ \(display.currentRoundedHz)Hz（未授权逐屏 ScreenCaptureKit）"
            gpuFpsAuthBtn.isHidden = false
        }
    }

    private func renderMemory(mem: MemoryResourceSnapshot, history: [Double]) {
        headerPill.isHidden = false
        let pressureColor: NSColor = {
            switch mem.pressure {
            case .normal: TBAppKitColor.green
            case .warning: TBAppKitColor.orange
            case .critical: TBAppKitColor.red
            }
        }()
        headerPill.update(text: "压力 \(mem.pressure.chineseLabel)", color: pressureColor)
        memPressurePill.update(text: "内存压力：\(mem.pressure.chineseLabel)", color: pressureColor)

        TBAppKitTheme.setTextIfChanged(memHeroLabel, "\(mem.usedPercentInt)%")
        TBAppKitTheme.setTextIfChanged(memUsedHeadlineLabel, "已用 \(SystemResourceFormatter.memorySize(mem.usedBytes)) / 总计 \(SystemResourceFormatter.memorySize(mem.totalBytes))")
        TBAppKitTheme.setTextIfChanged(memAvailHeadlineLabel, "可用 \(SystemResourceFormatter.memorySize(mem.availableBytes)) · 文件缓存 \(SystemResourceFormatter.memorySize(mem.fileCacheBytes))")

        let now = Date()
        let plotValues = history.isEmpty ? [mem.usedFraction * 100.0] : history
        let timestamps = plotValues.enumerated().map { idx, _ in
            now.addingTimeInterval(-Double(plotValues.count - 1 - idx))
        }
        let xDomain = now.addingTimeInterval(-59)...now
        let yDomain = TBChartYDomain(range: 0...100, ticks: [0, 25, 50, 75, 100], peakValue: plotValues.max())
        memUtilChart.updateData(
            series: [
                TBChartSeries(
                    id: "mem-used",
                    label: "已用内存",
                    color: TBAppKitColor.memoryAccent,
                    values: plotValues.map { Optional($0) },
                    timestamps: timestamps,
                    lineWidth: 1.8,
                    fillGradient: true
                ),
            ],
            rules: [
                TBChartRuleLine(value: 85, label: "85% 高压线", color: TBAppKitColor.orange.withAlphaComponent(0.55)),
            ],
            xDomain: xDomain,
            yDomain: yDomain,
            yTickFormatter: { "\(Int($0.rounded()))%" }
        )

        memSegmentedBar.update(segments: [
            .init(fraction: mem.appFraction, color: TBAppKitColor.memoryAccent),
            .init(fraction: mem.wiredFraction, color: TBAppKitColor.diskAccent),
            .init(fraction: mem.compressedFraction, color: TBAppKitColor.cyan),
            .init(fraction: mem.fileCacheFraction, color: TBAppKitColor.cpuAccent),
        ])

        let pctString: (Double) -> String = { String(format: "占总内存 %.1f%%", $0 * 100.0) }
        memAppTile.update(
            value: SystemResourceFormatter.memorySize(mem.appBytes),
            detail: pctString(mem.appFraction),
            accent: TBAppKitColor.memoryAccent
        )
        memWiredTile.update(
            value: SystemResourceFormatter.memorySize(mem.wiredBytes),
            detail: "\(pctString(mem.wiredFraction)) · 内核锁定不可换出",
            accent: TBAppKitColor.diskAccent
        )
        memCompressedTile.update(
            value: SystemResourceFormatter.memorySize(mem.compressedBytes),
            detail: "压缩 \(Self.compactCount(mem.compressions)) · 解压 \(Self.compactCount(mem.decompressions))",
            accent: TBAppKitColor.cyan
        )
        memCacheTile.update(
            value: SystemResourceFormatter.memorySize(mem.fileCacheBytes),
            detail: "\(pctString(mem.fileCacheFraction)) · 系统文件缓存可回收",
            accent: TBAppKitColor.cpuAccent
        )
        memActiveInactiveTile.update(
            value: "\(SystemResourceFormatter.memorySize(mem.activeBytes))",
            detail: "非活跃 \(SystemResourceFormatter.memorySize(mem.inactiveBytes))",
            accent: TBAppKitColor.teal
        )
        memPurgeableFreeTile.update(
            value: SystemResourceFormatter.memorySize(mem.freeBytes),
            detail: "可清理 \(SystemResourceFormatter.memorySize(mem.purgeableBytes))",
            accent: TBAppKitColor.green
        )

        if mem.swapTotalBytes > 0 {
            TBAppKitTheme.setTextIfChanged(memSwapValueLabel, "\(SystemResourceFormatter.memorySize(mem.swapUsedBytes)) / \(SystemResourceFormatter.memorySize(mem.swapTotalBytes))")
        } else {
            TBAppKitTheme.setTextIfChanged(memSwapValueLabel, "0 KB（未启用交换文件）")
        }
        memSwapBar.progress = mem.swapUsedFraction
        memSwapBar.fillColor = mem.swapUsedFraction > 0.7 ? TBAppKitColor.orange : TBAppKitColor.indigo

        memVmSpecTile.update(
            value: SystemResourceFormatter.memorySize(mem.totalBytes),
            detail: "内核页大小 \(mem.pageSizeBytes / 1024) KB",
            accent: TBAppKitColor.indigo
        )
        memVmPageTile.update(
            value: "\(Self.compactCount(mem.pageIns)) / \(Self.compactCount(mem.pageOuts))",
            detail: "Page Ins / Page Outs",
            accent: TBAppKitColor.blue
        )
        memVmSwapTile.update(
            value: "\(Self.compactCount(mem.swapIns)) / \(Self.compactCount(mem.swapOuts))",
            detail: "Swap Ins / Swap Outs",
            accent: TBAppKitColor.orange
        )
        memVmSpeculativeTile.update(
            value: SystemResourceFormatter.memorySize(mem.speculativeBytes),
            detail: "可用余量 \(SystemResourceFormatter.memorySize(mem.availableBytes))",
            accent: TBAppKitColor.textPrimary
        )
    }

    private static func compactCount(_ value: UInt64) -> String {
        if value >= 1_000_000_000 { return String(format: "%.1fB", Double(value) / 1_000_000_000.0) }
        if value >= 1_000_000 { return String(format: "%.1fM", Double(value) / 1_000_000.0) }
        if value >= 1_000 { return String(format: "%.1fK", Double(value) / 1_000.0) }
        return "\(value)"
    }

    private func renderDisk(disk: DiskResourceSnapshot, volumes: [MountedVolumeInfo], history: [TrafficSample]) {
        headerPill.isHidden = true
        diskRateLabel.stringValue = "读 \(SystemResourceFormatter.rate(disk.readBytesPerSec)) · 写 \(SystemResourceFormatter.rate(disk.writeBytesPerSec))"
        diskReadSpark.values = history.map { $0.down / 1_048_576.0 }
        diskWriteSpark.values = history.map { $0.up / 1_048_576.0 }

        let items: [(mountPath: String, name: String, totalBytes: UInt64, usedBytes: UInt64, availableBytes: UInt64, fsType: String)] = volumes.isEmpty
            ? [(mountPath: "/", name: disk.volumeName, totalBytes: disk.totalBytes, usedBytes: disk.usedBytes, availableBytes: disk.availableBytes, fsType: "apfs")]
            : volumes.map { ($0.mountPath, $0.name, $0.totalBytes, $0.usedBytes, $0.availableBytes, $0.fileSystemType) }
        let volKey = items.map { "\($0.mountPath)|\($0.usedBytes / 10_485_760)|\($0.availableBytes / 10_485_760)|\($0.totalBytes)" }.joined(separator: ";")
        guard volKey != lastVolumesRenderKey else { return }
        lastVolumesRenderKey = volKey

        for v in diskVolumesStack.arrangedSubviews {
            diskVolumesStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        for vol in items {
            let rowCard = TBCardView(cornerRadius: TBAppKitRadius.nested, fillColor: TBAppKitColor.inset)
            rowCard.strokeWidth = 0
            let col = NSStackView()
            col.orientation = .vertical
            col.alignment = .leading
            col.spacing = 4
            col.translatesAutoresizingMaskIntoConstraints = false

            let top = NSStackView(views: [
                TBAppKitTheme.makeLabel("\(vol.name) (\(vol.mountPath))", font: NSFont.systemFont(ofSize: 12, weight: .semibold)),
                TBAppKitTheme.makeLabel(vol.fsType.uppercased(), font: TBAppKitFont.micro, color: TBAppKitColor.textTertiary),
            ])
            top.orientation = .horizontal
            top.spacing = 6
            let sp = NSView()
            sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
            top.addArrangedSubview(sp)
            top.addArrangedSubview(TBAppKitTheme.makeLabel(
                "已用 \(SystemResourceFormatter.diskSize(vol.usedBytes)) / \(SystemResourceFormatter.diskSize(vol.totalBytes)) · 即时可用 \(SystemResourceFormatter.diskSize(vol.availableBytes))",
                font: TBAppKitFont.monoDigits10,
                color: TBAppKitColor.textSecondary
            ))
            col.addArrangedSubview(top)
            top.widthAnchor.constraint(equalTo: col.widthAnchor).isActive = true

            let bar = TBProgressBarView()
            bar.progress = vol.totalBytes > 0 ? Double(vol.usedBytes) / Double(vol.totalBytes) : 0
            bar.fillColor = TBAppKitColor.diskAccent
            col.addArrangedSubview(bar)
            bar.widthAnchor.constraint(equalTo: col.widthAnchor).isActive = true

            rowCard.addSubview(col)
            NSLayoutConstraint.activate([
                col.leadingAnchor.constraint(equalTo: rowCard.leadingAnchor, constant: 10),
                col.trailingAnchor.constraint(equalTo: rowCard.trailingAnchor, constant: -10),
                col.topAnchor.constraint(equalTo: rowCard.topAnchor, constant: 8),
                col.bottomAnchor.constraint(equalTo: rowCard.bottomAnchor, constant: -8),
            ])
            diskVolumesStack.addArrangedSubview(rowCard)
            rowCard.widthAnchor.constraint(equalTo: diskVolumesStack.widthAnchor).isActive = true
        }
    }

    private func renderNetwork(net: NetworkResourceSnapshot, interfaces: [NetworkInterfaceInfo], history: [TrafficSample]) {
        headerPill.isHidden = true
        netRateLabel.stringValue = "↑ \(SystemResourceFormatter.rate(net.uploadBytesPerSec)) · ↓ \(SystemResourceFormatter.rate(net.downloadBytesPerSec))"
        netUpSpark.values = history.map { $0.up / 1_000_000.0 }
        netDownSpark.values = history.map { $0.down / 1_000_000.0 }

        if store.preferences.systemMenuBar.fetchPublicIP {
            let ipStr = net.publicIPFetching ? "查询中..." : (net.publicIP ?? "暂未获取")
            let flag = net.countryFlag
            netPublicIpLabel.stringValue = "本地 IP \(net.localIP ?? "—") · 公网 IP \(flag.isEmpty ? "" : "\(flag) ")\(ipStr)"
            netRefreshIpBtn.isEnabled = !net.publicIPFetching
        } else {
            netPublicIpLabel.stringValue = "本地 IP \(net.localIP ?? "—") · 公网 IP 查询已在设置中关闭"
            netRefreshIpBtn.isEnabled = false
        }

        let ifaceKey = interfaces.map { "\($0.name)|\($0.isPrimary)|\($0.ipv4 ?? "")|\(Int($0.uploadBytesPerSec / 1024))|\(Int($0.downloadBytesPerSec / 1024))" }.joined(separator: ";")
        guard ifaceKey != lastInterfacesRenderKey else { return }
        lastInterfacesRenderKey = ifaceKey

        for v in netInterfacesStack.arrangedSubviews {
            netInterfacesStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        if interfaces.isEmpty {
            netInterfacesStack.addArrangedSubview(TBAppKitTheme.makeLabel("暂无活动网络接口详情", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary))
            return
        }
        for iface in interfaces {
            let rowCard = TBCardView(cornerRadius: TBAppKitRadius.nested, fillColor: TBAppKitColor.inset)
            rowCard.strokeWidth = 0
            let row = NSStackView()
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 8
            row.translatesAutoresizingMaskIntoConstraints = false

            let title = TBAppKitTheme.makeLabel("\(iface.displayName) (\(iface.name))", font: NSFont.systemFont(ofSize: 12, weight: .semibold))
            let ip = TBAppKitTheme.makeLabel(iface.ipv4 ?? "无 IPv4", font: TBAppKitFont.monoDigits10, color: TBAppKitColor.textSecondary)
            let sp = NSView()
            sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
            let rate = TBAppKitTheme.makeLabel(
                "↑ \(SystemResourceFormatter.rate(iface.uploadBytesPerSec, compactZero: true)) · ↓ \(SystemResourceFormatter.rate(iface.downloadBytesPerSec, compactZero: true))",
                font: TBAppKitFont.monoDigits11,
                color: TBAppKitColor.networkAccent,
                alignment: .right
            )

            row.addArrangedSubview(title)
            if iface.isPrimary {
                row.addArrangedSubview(TBStatusPillView(text: "主接口", color: TBAppKitColor.networkAccent))
            }
            row.addArrangedSubview(ip)
            row.addArrangedSubview(sp)
            row.addArrangedSubview(rate)

            rowCard.addSubview(row)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: rowCard.leadingAnchor, constant: 10),
                row.trailingAnchor.constraint(equalTo: rowCard.trailingAnchor, constant: -10),
                row.topAnchor.constraint(equalTo: rowCard.topAnchor, constant: 8),
                row.bottomAnchor.constraint(equalTo: rowCard.bottomAnchor, constant: -8),
            ])
            netInterfacesStack.addArrangedSubview(rowCard)
            rowCard.widthAnchor.constraint(equalTo: netInterfacesStack.widthAnchor).isActive = true
        }
    }

    private func renderPower(bat: BatteryDetailSnapshot?) {
        headerPill.isHidden = false
        let psColor = store.powerSource == .ac ? TBAppKitColor.green : TBAppKitColor.orange
        headerPill.update(text: store.powerSource.shortTitle, color: psColor)

        guard let bat, bat.isPresent else {
            powerHeroLabel.stringValue = store.powerSource.shortTitle
            powerStatusPill.update(text: "未检测到内置电池或正在等待采样", color: TBAppKitColor.textSecondary)
            powerSparkline.values = store.batteryPowerHistory
            powerSpecsLabel.stringValue = ""
            powerHealthLabel.stringValue = ""
            return
        }

        powerHeroLabel.stringValue = "\(bat.chargePercent)%"
        let stateText = bat.isFullyCharged ? "已充满" : (bat.isCharging ? "充电中" : (bat.isPluggedIn ? "外接供电" : "电池放电"))
        powerStatusPill.update(text: stateText, color: bat.isCharging ? TBAppKitColor.green : psColor)
        powerSparkline.values = store.batteryPowerHistory

        let wattsStr = bat.systemWatts.map { String(format: "%.1f W", $0) } ?? "—"
        let voltStr = bat.voltageV.map { String(format: "%.2f V", $0) } ?? "—"
        let ampStr = bat.amperageMa.map { "\($0) mA" } ?? "—"
        let remStr = bat.timeRemainingMinutes.map { "\($0 / 60)h \($0 % 60)m" } ?? "—"
        powerSpecsLabel.stringValue = "整机电池功率 \(wattsStr) · 电压 \(voltStr) · 电流 \(ampStr) · 预计剩余 \(remStr)"

        let healthStr = bat.healthPercent.map { String(format: "%.1f%%", $0) } ?? "—"
        let capStr = "\(bat.currentCapacityMah ?? 0) / \(bat.maxCapacityMah ?? 0) mAh（设计 \(bat.designCapacityMah ?? 0) mAh）"
        powerHealthLabel.stringValue = "电池健康 \(healthStr) · 循环 \(TBAppKitTheme.plainInt(bat.cycleCount)) 次 · 容量 \(capStr)"
    }

    private func refreshColors() {
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            leftColumn.layer?.backgroundColor = TBAppKitColor.sidebar.cgColor
            leftDivider.layer?.backgroundColor = TBAppKitColor.divider.cgColor
            detailScroll.backgroundColor = TBAppKitColor.canvas
        }
    }

    // MARK: - Actions

    @objc private func authorizeFpsClicked() {
        store.requestScreenCaptureForPerDisplayFps()
    }

    @objc private func refreshPublicIpClicked() {
        store.refreshPublicIP()
    }
}

// MARK: - Subviews

private final class PerfRootView: NSView {
    var onAppearanceChanged: (() -> Void)?
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChanged?()
    }
}

@MainActor
private final class SubsystemCardView: TBCardView {
    private let subsystem: TBSubsystem
    private let onSelect: (TBSubsystem) -> Void
    private let badge: TBIconBadgeView
    private let titleLabel: NSTextField
    private let primaryLabel = TBAppKitTheme.makeLabel("—", font: TBAppKitFont.monoDigits11, alignment: .right)
    private let secondaryLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.micro, color: TBAppKitColor.textSecondary)
    private let sparkline = TBSparklineView()

    init(subsystem: TBSubsystem, onSelect: @escaping (TBSubsystem) -> Void) {
        self.subsystem = subsystem
        self.onSelect = onSelect
        self.badge = TBIconBadgeView(symbol: subsystem.icon, color: subsystem.nsColor, size: 22, cornerRadius: 6)
        self.titleLabel = TBAppKitTheme.makeLabel(subsystem.shortTitle, font: NSFont.systemFont(ofSize: 12, weight: .semibold))
        super.init(cornerRadius: TBAppKitRadius.nested)

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false

        let top = NSStackView(views: [badge, titleLabel])
        top.orientation = .horizontal
        top.alignment = .centerY
        top.spacing = 6
        let sp = NSView()
        sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        top.addArrangedSubview(sp)
        top.addArrangedSubview(primaryLabel)
        stack.addArrangedSubview(top)
        top.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        stack.addArrangedSubview(secondaryLabel)
        sparkline.strokeColor = subsystem.nsColor
        switch subsystem {
        case .cpu, .gpu, .memory:
            sparkline.fixedDomain = 0...100
        case .disk, .network, .power:
            sparkline.fixedDomain = nil
            sparkline.anchorMinToZero = true
        }
        sparkline.heightAnchor.constraint(equalToConstant: 24).isActive = true
        stack.addArrangedSubview(sparkline)
        sparkline.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
        ])
    }

    func update(selected: Bool, primary: String, secondary: String, sparkValues: [Double]) {
        primaryLabel.stringValue = primary
        secondaryLabel.stringValue = secondary
        sparkline.values = sparkValues
        fillColor = selected ? TBAppKitColor.card : TBAppKitColor.inset
        strokeColor = selected ? subsystem.nsColor.withAlphaComponent(0.55) : TBAppKitColor.border
        strokeWidth = selected ? 1.25 : 0.75
    }

    override func mouseDown(with event: NSEvent) {
        onSelect(subsystem)
    }
}

@MainActor
private final class TBPerfMetricTileView: TBCardView {
    private let dotView = NSView()
    private let titleLabel: NSTextField
    private let valueLabel = TBAppKitTheme.makeLabel("—", font: NSFont.monospacedDigitSystemFont(ofSize: 15, weight: .bold))
    private let detailLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.micro, color: TBAppKitColor.textSecondary)

    init(title: String, dotColor: NSColor) {
        self.titleLabel = TBAppKitTheme.makeLabel(title, font: TBAppKitFont.micro, color: TBAppKitColor.textSecondary)
        super.init(cornerRadius: TBAppKitRadius.nested, fillColor: TBAppKitColor.inset)
        strokeWidth = 0

        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 3
        dotView.layer?.backgroundColor = dotColor.cgColor
        dotView.translatesAutoresizingMaskIntoConstraints = false
        dotView.widthAnchor.constraint(equalToConstant: 6).isActive = true
        dotView.heightAnchor.constraint(equalToConstant: 6).isActive = true

        valueLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let hdr = NSStackView(views: [dotView, titleLabel])
        hdr.orientation = .horizontal
        hdr.alignment = .centerY
        hdr.spacing = 5

        let col = NSStackView(views: [hdr, valueLabel, detailLabel])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 4
        col.translatesAutoresizingMaskIntoConstraints = false
        addSubview(col)
        NSLayoutConstraint.activate([
            col.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            col.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            col.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            col.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -9),
        ])
    }

    func update(value: String, detail: String, accent: NSColor) {
        TBAppKitTheme.setTextIfChanged(valueLabel, value)
        valueLabel.textColor = accent
        TBAppKitTheme.setTextIfChanged(detailLabel, detail)
    }
}

@MainActor
private final class CoreCellView: TBCardView {
    private let label: NSTextField
    private let pctLabel = TBAppKitTheme.makeLabel("0%", font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .bold), alignment: .right)
    private let subLabel = TBAppKitTheme.makeLabel("用户 0% · 内核 0%", font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular), color: TBAppKitColor.textSecondary)
    private let bar = TBSegmentedBarView(height: 6)

    init(index: Int) {
        self.label = TBAppKitTheme.makeLabel("Core \(index)", font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold), color: TBAppKitColor.textPrimary)
        super.init(cornerRadius: TBAppKitRadius.nested, fillColor: TBAppKitColor.inset)
        strokeWidth = 0

        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        pctLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        subLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let col = NSStackView()
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 5
        col.translatesAutoresizingMaskIntoConstraints = false

        let top = NSStackView(views: [label])
        top.orientation = .horizontal
        top.alignment = .centerY
        top.spacing = 4
        let sp = NSView()
        sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        top.addArrangedSubview(sp)
        top.addArrangedSubview(pctLabel)
        col.addArrangedSubview(top)
        top.widthAnchor.constraint(equalTo: col.widthAnchor).isActive = true

        col.addArrangedSubview(bar)
        bar.widthAnchor.constraint(equalTo: col.widthAnchor).isActive = true

        col.addArrangedSubview(subLabel)

        addSubview(col)
        NSLayoutConstraint.activate([
            col.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            col.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            col.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            col.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
        ])
    }

    func update(core: CoreLoadSample) {
        let pct = core.totalPct
        TBAppKitTheme.setTextIfChanged(pctLabel, String(format: "%.0f%%", pct))
        pctLabel.textColor = pct >= 80 ? TBAppKitColor.orange : (pct >= 35 ? TBAppKitColor.cpuAccent : TBAppKitColor.textPrimary)
        TBAppKitTheme.setTextIfChanged(subLabel, String(format: "用户 %.0f%% · 内核 %.0f%%", core.userPct, core.systemPct))
        bar.update(segments: [
            .init(fraction: core.userPct / 100.0, color: TBAppKitColor.cpuAccent),
            .init(fraction: core.systemPct / 100.0, color: TBAppKitColor.orange),
        ])
    }
}
