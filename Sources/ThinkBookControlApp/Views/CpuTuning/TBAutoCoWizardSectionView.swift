import AppKit
import CoreGraphics
import ThinkBookShared

private enum TBAutoCoDetailTab: Int, CaseIterable {
    case co = 0
    case fmax = 1
}

private enum TBAutoCoChartMetric: Int, CaseIterable {
    case temp = 0
    case power = 1
    case efficiency = 2
}

@MainActor
final class TBAutoCoWizardSectionView: TBCardView {
    private weak var store: ControlCenterStore?

    private var selectedMode: AutoCoProbeMode = .quick
    private var chartMetric: TBAutoCoChartMetric = .temp
    private var showCcd0Results: Bool = false
    private var detailTab: TBAutoCoDetailTab = .co
    private var selectedFmaxProfileID: String = ""

    private let stack = NSStackView()

    // Banners
    private let noticeBanner = TBWizardBannerView()
    private let crashBanner = TBCardView(cornerRadius: TBAppKitRadius.nested, fillColor: TBAppKitColor.red.withAlphaComponent(0.08))
    private let crashTitleLbl = TBAppKitTheme.makeLabel("", font: NSFont.systemFont(ofSize: 13, weight: .bold))
    private let crashDetailLbl = TBAppKitTheme.makeLabel("", font: TBAppKitFont.monoDigits11, color: TBAppKitColor.textSecondary)
    private let crashApplyBtn = NSButton(title: "", target: nil, action: nil)
    private let crashDismissBtn = NSButton(title: "忽略并清除", target: nil, action: nil)

    // Mode Selection
    private let modeSelectionBox = NSStackView()
    private var quickModeCard: TBModePickCardView!
    private var deepModeCard: TBModePickCardView!
    private let startButton = NSButton(title: "启动快速调优", target: nil, action: nil)

    // Running Progress
    private let runningCard = TBCardView(cornerRadius: TBAppKitRadius.nested, fillColor: TBAppKitColor.purple.withAlphaComponent(0.08))
    private let runningSpinner = NSProgressIndicator()
    private let runningHeadlineLbl = TBAppKitTheme.makeLabel("", font: NSFont.systemFont(ofSize: 13, weight: .semibold))
    private let abortButton = NSButton(title: "紧急中止", target: nil, action: nil)
    private let runningChipsContainer = NSStackView()
    private let runningMetricsLabel = TBAppKitTheme.makeLabel("", font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold))

    // Completed / Aborted
    private let completedCard = TBCardView(cornerRadius: TBAppKitRadius.nested)
    private let completedIcon = NSImageView()
    private let completedTitleLbl = TBAppKitTheme.makeLabel("", font: NSFont.systemFont(ofSize: 13.5, weight: .bold))
    private let completedSubLbl = TBAppKitTheme.makeLabel("", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary)
    private let applyAllBtn = NSButton(title: "一键应用全部四档", target: nil, action: nil)
    private let applyOneBtn = NSButton(title: "仅应用当前档", target: nil, action: nil)
    private let collapseRecBtn = NSButton(title: "收起结果", target: nil, action: nil)
    private let completedMatrixStack = NSStackView()

    private let abortedBanner = TBWizardBannerView()

    // Details (CO & Fmax)
    private let detailContainer = NSStackView()
    private let detailTabSegment = NSSegmentedControl(labels: ["CO 探测明细", "Fmax 扫频明细"], trackingMode: .selectOne, target: nil, action: nil)
    private let ccdSegment = NSSegmentedControl(labels: ["CCD0", "CCD1"], trackingMode: .selectOne, target: nil, action: nil)
    private let fmaxDetailBox = TBCardView(cornerRadius: TBAppKitRadius.nested, fillColor: TBAppKitColor.inset)
    private let fmaxProfilesStack = NSStackView()
    private let fmaxRowsStack = NSStackView()

    private let coDetailBox = TBCardView(cornerRadius: TBAppKitRadius.nested, fillColor: TBAppKitColor.inset)
    private let metricSegment = NSSegmentedControl(labels: ["稳态温度", "封装功耗", "能效 / 吞吐"], trackingMode: .selectOne, target: nil, action: nil)
    private let legendDot = NSView()
    private let legendTextLbl = TBAppKitTheme.makeLabel("", font: TBAppKitFont.caption)
    private let unitAxisLbl = TBAppKitTheme.makeLabel("", font: TBAppKitFont.micro, color: TBAppKitColor.textSecondary, alignment: .right)
    private let powerHintLbl = TBAppKitTheme.makeLabel("升级 ThinkBookSMU.kext v1.1.0 后可记录各 CO 档位的 RAPL 封装功耗", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary, alignment: .center)
    private let coBarChart = TBAutoCoBarChartView()
    private let coRowsStack = NSStackView()

    init() {
        super.init(cornerRadius: TBAppKitRadius.card)
        strokeColor = TBAppKitColor.purple.withAlphaComponent(0.32)
        buildUI()
    }

    private func buildUI() {
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TBAppKitSpacing.cardPadding),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -TBAppKitSpacing.cardPadding),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: TBAppKitSpacing.cardPadding),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -TBAppKitSpacing.cardPadding),
        ])

        // Header
        let badge = TBIconBadgeView(symbol: "wand.and.stars", color: TBAppKitColor.purple, size: 26, cornerRadius: 7)
        let titleLbl = TBAppKitTheme.makeLabel("CPU 自动化测试与调优 (Auto CPU Tuning)", font: TBAppKitFont.sectionTitle)
        let subLbl = TBAppKitTheme.makeLabel("集成三算子 CO 负压探测、双 CCD 联合阶跃复核与 Fmax 频点扫频，自动识别 Clock Stretching 并给出分档甜点方案。", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary)
        subLbl.maximumNumberOfLines = 0
        subLbl.lineBreakMode = .byWordWrapping
        subLbl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let tCol = NSStackView(views: [titleLbl, subLbl])
        tCol.orientation = .vertical
        tCol.alignment = .leading
        tCol.spacing = 1
        let header = NSStackView(views: [badge, tCol])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 8
        stack.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        noticeBanner.isHidden = true
        stack.addArrangedSubview(noticeBanner)
        noticeBanner.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        buildCrashBanner()
        buildModeSelection()
        buildRunningCard()
        buildCompletedCard()

        abortedBanner.isHidden = true
        stack.addArrangedSubview(abortedBanner)
        abortedBanner.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        buildDetailSection()
    }

    private func buildCrashBanner() {
        crashBanner.strokeColor = TBAppKitColor.red.withAlphaComponent(0.5)
        let cStack = NSStackView()
        cStack.orientation = .vertical
        cStack.alignment = .leading
        cStack.spacing = 8
        cStack.translatesAutoresizingMaskIntoConstraints = false
        crashBanner.addSubview(cStack)
        NSLayoutConstraint.activate([
            cStack.leadingAnchor.constraint(equalTo: crashBanner.leadingAnchor, constant: TBAppKitSpacing.compactCardPadding),
            cStack.trailingAnchor.constraint(equalTo: crashBanner.trailingAnchor, constant: -TBAppKitSpacing.compactCardPadding),
            cStack.topAnchor.constraint(equalTo: crashBanner.topAnchor, constant: TBAppKitSpacing.compactCardPadding),
            cStack.bottomAnchor.constraint(equalTo: crashBanner.bottomAnchor, constant: -TBAppKitSpacing.compactCardPadding),
        ])

        let icon = NSImageView(image: TBAppKitTheme.symbolImage("exclamationmark.shield.fill", pointSize: 18, weight: .semibold, color: .systemRed) ?? NSImage())
        let col = NSStackView(views: [crashTitleLbl, crashDetailLbl])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 2
        let top = NSStackView(views: [icon, col])
        top.orientation = .horizontal
        top.alignment = .centerY
        top.spacing = 8
        cStack.addArrangedSubview(top)

        crashApplyBtn.bezelStyle = .rounded
        crashApplyBtn.bezelColor = .systemOrange
        crashApplyBtn.contentTintColor = .white
        crashApplyBtn.target = self
        crashApplyBtn.action = #selector(crashApplyClicked)

        crashDismissBtn.bezelStyle = .rounded
        crashDismissBtn.controlSize = .small
        crashDismissBtn.target = self
        crashDismissBtn.action = #selector(dismissClicked)

        let btns = NSStackView(views: [crashApplyBtn, crashDismissBtn])
        btns.orientation = .horizontal
        btns.spacing = 8
        cStack.addArrangedSubview(btns)

        crashBanner.isHidden = true
        stack.addArrangedSubview(crashBanner)
        crashBanner.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func buildModeSelection() {
        modeSelectionBox.orientation = .vertical
        modeSelectionBox.alignment = .leading
        modeSelectionBox.spacing = 10

        quickModeCard = TBModePickCardView(
            title: "快速调优（当前档 CO + Fmax · 约 6–8 分钟）",
            subtitle: "CO -10 → -15 → -18 → -20 → -22 · Fmax 4500–5450 MHz",
            detail: "当前档三算子脉冲 + 稳态全核 + 5 频点扫频 · 余量 +2"
        ) { [weak self] in
            self?.selectedMode = .quick
            self?.refreshUI()
        }
        deepModeCard = TBModePickCardView(
            title: "全量调优（双 CCD CO + 四档 Fmax · 约 20–25 分钟）",
            subtitle: "CCD0 / CCD1 独立探测 + 阶跃复核 + 四档全量扫频",
            detail: "依次标定 省电 / 办公 / 智能 / 野兽 最优 Fmax，低功耗自动防 Clock Stretching"
        ) { [weak self] in
            self?.selectedMode = .deep
            self?.refreshUI()
        }

        let cardsRow = NSStackView(views: [quickModeCard, deepModeCard])
        cardsRow.orientation = .horizontal
        cardsRow.distribution = .fillEqually
        cardsRow.spacing = 10
        modeSelectionBox.addArrangedSubview(cardsRow)
        cardsRow.widthAnchor.constraint(equalTo: modeSelectionBox.widthAnchor).isActive = true

        let note = TBAppKitTheme.makeLabel("调优期间请保持插电与正常散热，过程不落盘未确认参数；若触底重启，开机自动归零 CO 并恢复原厂 Fmax。", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary)
        note.maximumNumberOfLines = 0
        note.lineBreakMode = .byWordWrapping
        note.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        startButton.bezelStyle = .rounded
        startButton.bezelColor = TBAppKitColor.purple
        startButton.contentTintColor = .white
        startButton.image = TBAppKitTheme.symbolImage("play.fill", pointSize: 11, weight: .semibold, color: .white)
        startButton.imagePosition = .imageLeading
        startButton.target = self
        startButton.action = #selector(startClicked)

        let sp = NSView()
        sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let btm = NSStackView(views: [note, sp, startButton])
        btm.orientation = .horizontal
        btm.alignment = .centerY
        btm.spacing = 8
        modeSelectionBox.addArrangedSubview(btm)
        btm.widthAnchor.constraint(equalTo: modeSelectionBox.widthAnchor).isActive = true

        stack.addArrangedSubview(modeSelectionBox)
        modeSelectionBox.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func buildRunningCard() {
        runningCard.strokeColor = TBAppKitColor.purple.withAlphaComponent(0.5)
        let rStack = NSStackView()
        rStack.orientation = .vertical
        rStack.alignment = .leading
        rStack.spacing = 10
        rStack.translatesAutoresizingMaskIntoConstraints = false
        runningCard.addSubview(rStack)
        NSLayoutConstraint.activate([
            rStack.leadingAnchor.constraint(equalTo: runningCard.leadingAnchor, constant: TBAppKitSpacing.compactCardPadding),
            rStack.trailingAnchor.constraint(equalTo: runningCard.trailingAnchor, constant: -TBAppKitSpacing.compactCardPadding),
            rStack.topAnchor.constraint(equalTo: runningCard.topAnchor, constant: TBAppKitSpacing.compactCardPadding),
            rStack.bottomAnchor.constraint(equalTo: runningCard.bottomAnchor, constant: -TBAppKitSpacing.compactCardPadding),
        ])

        runningSpinner.style = .spinning
        runningSpinner.controlSize = .small
        abortButton.bezelStyle = .rounded
        abortButton.controlSize = .small
        abortButton.contentTintColor = .systemRed
        abortButton.target = self
        abortButton.action = #selector(abortClicked)

        let sp = NSView()
        sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let top = NSStackView(views: [runningSpinner, runningHeadlineLbl, sp, abortButton])
        top.orientation = .horizontal
        top.alignment = .centerY
        top.spacing = 8
        rStack.addArrangedSubview(top)
        top.widthAnchor.constraint(equalTo: rStack.widthAnchor).isActive = true

        runningChipsContainer.orientation = .vertical
        runningChipsContainer.alignment = .leading
        runningChipsContainer.spacing = 6
        rStack.addArrangedSubview(runningChipsContainer)
        runningChipsContainer.widthAnchor.constraint(equalTo: rStack.widthAnchor).isActive = true

        rStack.addArrangedSubview(runningMetricsLabel)

        runningCard.isHidden = true
        stack.addArrangedSubview(runningCard)
        runningCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func buildCompletedCard() {
        let cStack = NSStackView()
        cStack.orientation = .vertical
        cStack.alignment = .leading
        cStack.spacing = 10
        cStack.translatesAutoresizingMaskIntoConstraints = false
        completedCard.addSubview(cStack)
        NSLayoutConstraint.activate([
            cStack.leadingAnchor.constraint(equalTo: completedCard.leadingAnchor, constant: TBAppKitSpacing.compactCardPadding),
            cStack.trailingAnchor.constraint(equalTo: completedCard.trailingAnchor, constant: -TBAppKitSpacing.compactCardPadding),
            cStack.topAnchor.constraint(equalTo: completedCard.topAnchor, constant: TBAppKitSpacing.compactCardPadding),
            cStack.bottomAnchor.constraint(equalTo: completedCard.bottomAnchor, constant: -TBAppKitSpacing.compactCardPadding),
        ])

        completedIcon.translatesAutoresizingMaskIntoConstraints = false
        completedIcon.widthAnchor.constraint(equalToConstant: 22).isActive = true
        completedIcon.heightAnchor.constraint(equalToConstant: 22).isActive = true

        let tCol = NSStackView(views: [completedTitleLbl, completedSubLbl])
        tCol.orientation = .vertical
        tCol.alignment = .leading
        tCol.spacing = 2
        tCol.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        applyAllBtn.bezelStyle = .rounded
        applyAllBtn.bezelColor = .systemGreen
        applyAllBtn.contentTintColor = .white
        applyAllBtn.target = self
        applyAllBtn.action = #selector(applyAllClicked)

        applyOneBtn.bezelStyle = .rounded
        applyOneBtn.target = self
        applyOneBtn.action = #selector(applyOneClicked)

        collapseRecBtn.bezelStyle = .rounded
        collapseRecBtn.controlSize = .small
        collapseRecBtn.target = self
        collapseRecBtn.action = #selector(dismissClicked)

        let sp = NSView()
        sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let top = NSStackView(views: [completedIcon, tCol, sp, applyAllBtn, applyOneBtn, collapseRecBtn])
        top.orientation = .horizontal
        top.alignment = .centerY
        top.spacing = 8
        cStack.addArrangedSubview(top)
        top.widthAnchor.constraint(equalTo: cStack.widthAnchor).isActive = true

        completedMatrixStack.orientation = .vertical
        completedMatrixStack.alignment = .leading
        completedMatrixStack.spacing = 4
        cStack.addArrangedSubview(completedMatrixStack)
        completedMatrixStack.widthAnchor.constraint(equalTo: cStack.widthAnchor).isActive = true

        completedCard.isHidden = true
        stack.addArrangedSubview(completedCard)
        completedCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func buildDetailSection() {
        detailContainer.orientation = .vertical
        detailContainer.alignment = .leading
        detailContainer.spacing = 10

        detailTabSegment.segmentStyle = .rounded
        detailTabSegment.controlSize = .small
        detailTabSegment.selectedSegment = 0
        detailTabSegment.target = self
        detailTabSegment.action = #selector(detailTabChanged)
        detailTabSegment.widthAnchor.constraint(equalToConstant: 210).isActive = true
        detailContainer.addArrangedSubview(detailTabSegment)

        ccdSegment.segmentStyle = .rounded
        ccdSegment.controlSize = .small
        ccdSegment.selectedSegment = 1
        ccdSegment.target = self
        ccdSegment.action = #selector(ccdChanged)
        ccdSegment.widthAnchor.constraint(equalToConstant: 138).isActive = true
        detailContainer.addArrangedSubview(ccdSegment)

        // Fmax Detail Box
        let fStack = NSStackView()
        fStack.orientation = .vertical
        fStack.alignment = .leading
        fStack.spacing = 10
        fStack.translatesAutoresizingMaskIntoConstraints = false
        fmaxDetailBox.addSubview(fStack)
        NSLayoutConstraint.activate([
            fStack.leadingAnchor.constraint(equalTo: fmaxDetailBox.leadingAnchor, constant: TBAppKitSpacing.compactCardPadding),
            fStack.trailingAnchor.constraint(equalTo: fmaxDetailBox.trailingAnchor, constant: -TBAppKitSpacing.compactCardPadding),
            fStack.topAnchor.constraint(equalTo: fmaxDetailBox.topAnchor, constant: TBAppKitSpacing.compactCardPadding),
            fStack.bottomAnchor.constraint(equalTo: fmaxDetailBox.bottomAnchor, constant: -TBAppKitSpacing.compactCardPadding),
        ])
        fmaxProfilesStack.orientation = .horizontal
        fmaxProfilesStack.alignment = .centerY
        fmaxProfilesStack.spacing = 6
        fStack.addArrangedSubview(fmaxProfilesStack)

        fmaxRowsStack.orientation = .vertical
        fmaxRowsStack.alignment = .leading
        fmaxRowsStack.spacing = 4
        fStack.addArrangedSubview(fmaxRowsStack)
        fmaxRowsStack.widthAnchor.constraint(equalTo: fStack.widthAnchor).isActive = true

        detailContainer.addArrangedSubview(fmaxDetailBox)
        fmaxDetailBox.widthAnchor.constraint(equalTo: detailContainer.widthAnchor).isActive = true

        // CO Detail Box
        let coStack = NSStackView()
        coStack.orientation = .vertical
        coStack.alignment = .leading
        coStack.spacing = 12
        coStack.translatesAutoresizingMaskIntoConstraints = false
        coDetailBox.addSubview(coStack)
        NSLayoutConstraint.activate([
            coStack.leadingAnchor.constraint(equalTo: coDetailBox.leadingAnchor, constant: TBAppKitSpacing.compactCardPadding),
            coStack.trailingAnchor.constraint(equalTo: coDetailBox.trailingAnchor, constant: -TBAppKitSpacing.compactCardPadding),
            coStack.topAnchor.constraint(equalTo: coDetailBox.topAnchor, constant: TBAppKitSpacing.compactCardPadding),
            coStack.bottomAnchor.constraint(equalTo: coDetailBox.bottomAnchor, constant: -TBAppKitSpacing.compactCardPadding),
        ])

        let coTitle = TBAppKitTheme.makeLabel("CO 探测数据量化对比", font: TBAppKitFont.sectionTitle)
        metricSegment.segmentStyle = .rounded
        metricSegment.controlSize = .small
        metricSegment.selectedSegment = 0
        metricSegment.target = self
        metricSegment.action = #selector(metricChanged)
        metricSegment.widthAnchor.constraint(equalToConstant: 260).isActive = true
        let coSp = NSView()
        coSp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let coHeader = NSStackView(views: [coTitle, coSp, metricSegment])
        coHeader.orientation = .horizontal
        coHeader.alignment = .centerY
        coStack.addArrangedSubview(coHeader)
        coHeader.widthAnchor.constraint(equalTo: coStack.widthAnchor).isActive = true

        legendDot.wantsLayer = true
        legendDot.layer?.cornerRadius = 4
        legendDot.translatesAutoresizingMaskIntoConstraints = false
        legendDot.widthAnchor.constraint(equalToConstant: 8).isActive = true
        legendDot.heightAnchor.constraint(equalToConstant: 8).isActive = true
        let lSp = NSView()
        lSp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let lRow = NSStackView(views: [legendDot, legendTextLbl, lSp, unitAxisLbl])
        lRow.orientation = .horizontal
        lRow.alignment = .centerY
        lRow.spacing = 6
        coStack.addArrangedSubview(lRow)
        lRow.widthAnchor.constraint(equalTo: coStack.widthAnchor).isActive = true

        powerHintLbl.heightAnchor.constraint(equalToConstant: 140).isActive = true
        coStack.addArrangedSubview(powerHintLbl)
        powerHintLbl.widthAnchor.constraint(equalTo: coStack.widthAnchor).isActive = true

        coBarChart.heightAnchor.constraint(equalToConstant: 162).isActive = true
        coStack.addArrangedSubview(coBarChart)
        coBarChart.widthAnchor.constraint(equalTo: coStack.widthAnchor).isActive = true

        coRowsStack.orientation = .vertical
        coRowsStack.alignment = .leading
        coRowsStack.spacing = 4
        coStack.addArrangedSubview(coRowsStack)
        coRowsStack.widthAnchor.constraint(equalTo: coStack.widthAnchor).isActive = true

        detailContainer.addArrangedSubview(coDetailBox)
        coDetailBox.widthAnchor.constraint(equalTo: detailContainer.widthAnchor).isActive = true

        detailContainer.isHidden = true
        stack.addArrangedSubview(detailContainer)
        detailContainer.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    func update(store: ControlCenterStore) {
        self.store = store
        refreshUI()
    }

    private var lastRunningChipsKey: String = ""
    private var lastCompletedMatrixKey: String = ""
    private var lastFmaxDetailKey: String = ""
    private var lastCoDetailKey: String = ""
    private var lastSpinnerRunning: Bool = false

    private func refreshUI() {
        guard let store else { return }
        let snap = store.snapshot
        let probe = snap.autoCoProbe
        let biosTakeover = store.biosCoTakeover
        let perCcd = store.activeProfile.cpuTuning?.ccdOffsets != nil && !probe.holdCOAtZero

        quickModeCard.setSelected(selectedMode == .quick)
        quickModeCard.setDetail(perCcd ? "当前档分 CCD 探测 + 联合复核 + 5 频点扫频 · 余量 +2" : "当前档三算子脉冲 + 稳态全核 + 5 频点扫频 · 余量 +2")
        deepModeCard.setSelected(selectedMode == .deep)

        if biosTakeover {
            noticeBanner.isHidden = false
            noticeBanner.configure(
                icon: "lock.shield.fill",
                color: TBAppKitColor.indigo,
                title: "已开启「BIOS 负压接管模式」",
                message: "当前由 BIOS/UMAF 接管 Curve Optimizer，CPU 自动调优已安全锁定以避免双端叠加负压。",
                buttonTitle: nil,
                action: nil
            )
        } else if store.activeProfile.isFactoryAuto {
            noticeBanner.isHidden = false
            noticeBanner.configure(
                icon: "shield.lefthalf.filled",
                color: TBAppKitColor.textSecondary,
                title: "当前处于「原厂托管」模式",
                message: "请先在上方或菜单栏切入任一可控场景档位（如「智能」或「野兽」），确保风扇闭环接管后再启动自动调优。",
                buttonTitle: nil,
                action: nil
            )
        } else {
            noticeBanner.isHidden = true
        }

        let rec = recommendationText(probe: probe)
        if probe.status == .recoveredAfterReboot || probe.holdCOAtZero {
            crashBanner.isHidden = false
            crashTitleLbl.stringValue = probe.status == .recoveredAfterReboot
                ? "检测到上轮调优期间系统异常重启 — 已自动定位体质红线"
                : "安全保护锁定中（重启恢复后已暂持 CO = 0）"
            crashDetailLbl.stringValue = "失败档位 \(probe.ccd?.rawValue.uppercased() ?? "全核") CO \(probe.failedCO.map(TBAppKitTheme.plainInt) ?? "未知") · 建议 \(rec ?? "维持 CO 0")"
            if let rec {
                crashApplyBtn.title = "应用 \(rec)"
                crashApplyBtn.isHidden = false
                crashApplyBtn.isEnabled = store.isConnected && !biosTakeover
            } else {
                crashApplyBtn.isHidden = true
            }
            crashDismissBtn.isEnabled = store.isConnected
        } else {
            crashBanner.isHidden = true
        }

        let canStart = store.isConnected && !biosTakeover && !store.activeProfile.isFactoryAuto && snap.trialMode == nil && probe.status != .running && snap.ecCpuC != nil && snap.ecGpuC != nil && !snap.fullSpeed
        if probe.status == .running {
            runningCard.isHidden = false
            modeSelectionBox.isHidden = true
            if !lastSpinnerRunning {
                lastSpinnerRunning = true
                runningSpinner.startAnimation(nil)
            }
            let mode = probe.mode ?? .quick
            let activeCO = probe.phase == .baseline ? 0 : (probe.candidateCO ?? 0)
            TBAppKitTheme.setTextIfChanged(runningHeadlineLbl, runningHeadline(probe: probe, mode: mode, activeCO: activeCO))
            let chipsKey = "\(probe.phase?.rawValue ?? "")|\(probe.fmaxProfileIndex)|\(probe.activeFmaxMHz ?? -1)|\(activeCO)|\(probe.steps.count)|\(probe.currentFmaxPoints.count)|\(probe.baseline != nil)"
            if chipsKey != lastRunningChipsKey {
                lastRunningChipsKey = chipsKey
                rebuildRunningChips(probe: probe, mode: mode, activeCO: activeCO)
            }

            var parts = [
                "实时 CPU：\(TBAppKitTheme.tempString(snap.ecCpuC))",
                "双扇：\(TBAppKitTheme.compactRPM(snap.fan1RPM)) / \(TBAppKitTheme.compactRPM(snap.fan2RPM))",
            ]
            if let watts = snap.cpuPackagePowerW { parts.append("封装功耗：\(TBAppKitTheme.wattsString(watts))") }
            if let mhz = probe.activeFmaxMHz ?? snap.cpuBoost?.capMHz { parts.append("Fmax：\(mhz) MHz") }
            TBAppKitTheme.setTextIfChanged(runningMetricsLabel, parts.joined(separator: "   ·   "))
        } else {
            if lastSpinnerRunning {
                lastSpinnerRunning = false
                runningSpinner.stopAnimation(nil)
            }
            runningCard.isHidden = true
            modeSelectionBox.isHidden = false
            let nextStartTitle = selectedMode == .deep ? "启动全量调优" : "启动快速调优"
            if startButton.title != nextStartTitle { startButton.title = nextStartTitle }
            startButton.isEnabled = canStart
        }

        if probe.status == .completed, (!probe.profileRecommendations.isEmpty || rec != nil) {
            completedCard.isHidden = false
            abortedBanner.isHidden = true
            let recs = probe.profileRecommendations
            let anyStretched = recs.contains(where: \.clockStretchingDetected)
            let failed = probe.failedCO != nil || probe.completedCcd0?.failedCO != nil
            let accent = (failed || anyStretched) ? TBAppKitColor.orange : TBAppKitColor.green
            completedCard.strokeColor = accent.withAlphaComponent(0.5)
            completedCard.fillColor = accent.withAlphaComponent(0.08)
            let matKey = "\(recs.count)|\(recs.map { "\($0.profileID):\($0.recommendedCO ?? 0):\($0.recommendedBoostLimitMHz ?? 0):\($0.clockStretchingDetected)" }.joined(separator: ";"))|\(failed)|\(rec ?? "")"
            if matKey != lastCompletedMatrixKey {
                lastCompletedMatrixKey = matKey
                completedIcon.image = TBAppKitTheme.symbolImage((failed || anyStretched) ? "exclamationmark.circle.fill" : "checkmark.seal.fill", pointSize: 20, weight: .semibold, color: accent)
                TBAppKitTheme.setTextIfChanged(completedTitleLbl, recs.count > 1 ? "全量调优完成 · 已生成四档位最优方案" : "推荐 \(rec ?? "调优方案")")
                TBAppKitTheme.setTextIfChanged(completedSubLbl, anyStretched
                    ? "低功耗高频段检测到 Clock Stretching，已自动为低功耗档保留保守 CO 并封顶 Fmax。"
                    : (failed ? "部分档位复测出现吞吐回落，推荐值已按最后稳定档位留出安全余量。"
                              : "已完成三算子校验与频点拐点标定，并留出安全余量。"))
                rebuildCompletedMatrix(recs: recs)
            }
            if recs.count > 1 {
                applyAllBtn.isHidden = false
                applyAllBtn.isEnabled = store.isConnected && !biosTakeover
                if applyOneBtn.title != "仅应用当前档" { applyOneBtn.title = "仅应用当前档" }
                applyOneBtn.isEnabled = store.isConnected && !biosTakeover
            } else {
                applyAllBtn.isHidden = true
                if applyOneBtn.title != "应用推荐方案" { applyOneBtn.title = "应用推荐方案" }
                applyOneBtn.isEnabled = store.isConnected && !biosTakeover
            }
        } else if probe.status == .aborted, let reason = probe.reason {
            completedCard.isHidden = true
            abortedBanner.isHidden = false
            abortedBanner.configure(
                icon: "exclamationmark.circle.fill",
                color: TBAppKitColor.orange,
                title: "自动调优已中止",
                message: reason,
                buttonTitle: "清除状态"
            ) { [weak self] in
                self?.store?.dismissAutoCoResult()
            }
        } else {
            completedCard.isHidden = true
            abortedBanner.isHidden = true
        }

        let recordedSteps = allRecordedSteps(probe: probe)
        if !recordedSteps.isEmpty || !probe.profileRecommendations.isEmpty {
            detailContainer.isHidden = false
            detailTabSegment.isHidden = !(!probe.profileRecommendations.isEmpty && !recordedSteps.isEmpty)
            let showFmax = (detailTab == .fmax && !probe.profileRecommendations.isEmpty) || recordedSteps.isEmpty
            ccdSegment.isHidden = showFmax || (probe.completedCcd0 == nil)
            fmaxDetailBox.isHidden = !showFmax
            coDetailBox.isHidden = showFmax || recordedSteps.isEmpty

            if showFmax {
                let fKey = "\(selectedFmaxProfileID)|\(probe.profileRecommendations.map { "\($0.profileID):\($0.fmaxPoints.count):\($0.recommendedBoostLimitMHz ?? 0)" }.joined(separator: ";"))"
                if fKey != lastFmaxDetailKey {
                    lastFmaxDetailKey = fKey
                    rebuildFmaxDetail(recs: probe.profileRecommendations)
                }
            } else if !recordedSteps.isEmpty {
                let cKey = "\(chartMetric)|\(showCcd0Results)|\(probe.status.rawValue)|\(probe.recommendedCO ?? 0)|\(probe.failedCO ?? 0)|\(recordedSteps.count)|\(recordedSteps.last?.co ?? 0)"
                if cKey != lastCoDetailKey {
                    lastCoDetailKey = cKey
                    rebuildCoDetail(probe: probe, rows: recordedSteps)
                }
            }
        } else {
            detailContainer.isHidden = true
        }
    }

    private func rebuildRunningChips(probe: AutoCoProbeState, mode: AutoCoProbeMode, activeCO: Int) {
        for sub in runningChipsContainer.arrangedSubviews {
            runningChipsContainer.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
        if probe.phase == .fmaxSweep {
            if probe.fmaxTargets.count > 1 {
                let targetRow = NSStackView()
                targetRow.orientation = .horizontal
                targetRow.spacing = 6
                for (idx, t) in probe.fmaxTargets.enumerated() {
                    let done = idx < probe.fmaxProfileIndex
                    let cur = idx == probe.fmaxProfileIndex
                    let pill = TBStatusPillView(text: t.profileName, color: cur ? TBAppKitColor.purple : (done ? TBAppKitColor.green : TBAppKitColor.textSecondary))
                    targetRow.addArrangedSubview(pill)
                }
                runningChipsContainer.addArrangedSubview(targetRow)
            }
            let doneSet = Set(probe.currentFmaxPoints.map(\.mhz))
            let row = NSStackView()
            row.orientation = .horizontal
            row.spacing = 6
            for mhz in mode.fmaxCandidates {
                let done = doneSet.contains(mhz)
                let cur = probe.activeFmaxMHz == mhz
                let pill = TBStatusPillView(
                    text: "\(mhz) MHz",
                    icon: done ? "checkmark.circle.fill" : (cur ? "speedometer" : "circle"),
                    color: cur ? TBAppKitColor.purple : (done ? TBAppKitColor.green : TBAppKitColor.textSecondary)
                )
                row.addArrangedSubview(pill)
            }
            runningChipsContainer.addArrangedSubview(row)
        } else if probe.phase == .combinedVerify {
            let co = probe.recommendedCcdOffsets.map(ThinkBookTheme.coSummary) ?? "推荐 CO"
            let lbl = TBAppKitTheme.makeLabel("正在同时应用 \(co) 执行多核阶跃切换与稳态全核复核…", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary)
            runningChipsContainer.addArrangedSubview(lbl)
        } else {
            let stepsList = [0] + mode.candidates
            let passedSet = Set(([probe.baseline?.co].compactMap { $0 }) + probe.steps.map(\.co))
            let row = NSStackView()
            row.orientation = .horizontal
            row.spacing = 6
            for co in stepsList {
                let passed = passedSet.contains(co)
                let cur = (co == activeCO)
                let pill = TBStatusPillView(
                    text: co == 0 ? "基线 0" : "CO \(co)",
                    icon: passed ? "checkmark.circle.fill" : (cur ? "bolt.circle.fill" : "circle"),
                    color: cur ? TBAppKitColor.purple : (passed ? TBAppKitColor.green : TBAppKitColor.textSecondary)
                )
                row.addArrangedSubview(pill)
            }
            runningChipsContainer.addArrangedSubview(row)
        }
    }

    private func rebuildCompletedMatrix(recs: [AutoProfileTuningRecommendation]) {
        for sub in completedMatrixStack.arrangedSubviews {
            completedMatrixStack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
        guard !recs.isEmpty else { return }
        let hdr = makeTableRow(cells: [
            ("档位", 56, .left, TBAppKitColor.textSecondary, true),
            ("推荐 CO", 138, .left, TBAppKitColor.textSecondary, true),
            ("推荐 Fmax", 96, .left, TBAppKitColor.textSecondary, true),
            ("实测依据", 0, .left, TBAppKitColor.textSecondary, true),
        ], tint: nil)
        completedMatrixStack.addArrangedSubview(hdr)
        hdr.widthAnchor.constraint(equalTo: completedMatrixStack.widthAnchor).isActive = true

        for rec in recs {
            let coStr: String = {
                if let off = rec.recommendedCcdOffsets { return ThinkBookTheme.coSummary(off) }
                if let co = rec.recommendedCO { return "CO \(co)" }
                return "—"
            }()
            let fmaxStr = rec.recommendedBoostLimitMHz.map { "\($0) MHz" } ?? "跟随固件"
            let tint = rec.clockStretchingDetected ? TBAppKitColor.orange : TBAppKitColor.green
            let row = makeTableRow(cells: [
                (rec.profileName, 56, .left, TBAppKitColor.textPrimary, true),
                (coStr, 138, .left, rec.clockStretchingDetected ? TBAppKitColor.orange : TBAppKitColor.textPrimary, false),
                (fmaxStr, 96, .left, TBAppKitColor.green, true),
                (rec.rationale, 0, .left, TBAppKitColor.textSecondary, false),
            ], tint: tint)
            completedMatrixStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: completedMatrixStack.widthAnchor).isActive = true
        }
    }

    private func rebuildFmaxDetail(recs: [AutoProfileTuningRecommendation]) {
        for sub in fmaxProfilesStack.arrangedSubviews {
            fmaxProfilesStack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
        let activeRec = recs.first { $0.profileID == selectedFmaxProfileID } ?? recs.first
        if recs.count > 1 {
            fmaxProfilesStack.isHidden = false
            fmaxProfilesStack.addArrangedSubview(TBAppKitTheme.makeLabel("查看档位：", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary))
            for rec in recs {
                let isSel = activeRec?.profileID == rec.profileID
                let btn = NSButton(title: rec.profileName, target: self, action: #selector(fmaxProfileClicked(_:)))
                btn.identifier = NSUserInterfaceItemIdentifier(rec.profileID)
                btn.bezelStyle = .rounded
                btn.controlSize = .small
                btn.contentTintColor = isSel ? TBAppKitColor.purple : TBAppKitColor.textSecondary
                fmaxProfilesStack.addArrangedSubview(btn)
            }
        } else {
            fmaxProfilesStack.isHidden = true
        }

        for sub in fmaxRowsStack.arrangedSubviews {
            fmaxRowsStack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
        guard let rec = activeRec, !rec.fmaxPoints.isEmpty else { return }
        let hdr = makeTableRow(cells: [
            ("Fmax", 76, .left, TBAppKitColor.textSecondary, true),
            ("单核得分", 0, .right, TBAppKitColor.textSecondary, true),
            ("单核峰值温", 0, .right, TBAppKitColor.textSecondary, true),
            ("单核功耗", 0, .right, TBAppKitColor.textSecondary, true),
            ("全核稳态", 0, .right, TBAppKitColor.textSecondary, true),
            ("稳态温度", 0, .right, TBAppKitColor.textSecondary, true),
            ("平均风扇", 0, .right, TBAppKitColor.textSecondary, true),
        ], tint: nil)
        fmaxRowsStack.addArrangedSubview(hdr)
        hdr.widthAnchor.constraint(equalTo: fmaxRowsStack.widthAnchor).isActive = true

        for pt in rec.fmaxPoints {
            let isRec = (rec.recommendedBoostLimitMHz ?? 5450) == pt.mhz
            let fColor = pt.clockStretched ? TBAppKitColor.orange : (isRec ? TBAppKitColor.green : TBAppKitColor.textPrimary)
            let row = makeTableRow(cells: [
                ("\(pt.mhz) MHz", 76, .left, fColor, isRec),
                (pt.singleCoreScore.map { String(format: "%.0f", $0) } ?? "—", 0, .right, pt.clockStretched ? TBAppKitColor.orange : TBAppKitColor.textPrimary, false),
                (pt.singleCorePeakTempC.map { String(format: "%.0f°C", $0) } ?? "—", 0, .right, TBAppKitTheme.thermalColor(for: pt.singleCorePeakTempC), false),
                (pt.singleCorePowerW.map { String(format: "%.1fW", $0) } ?? "—", 0, .right, TBAppKitColor.textPrimary, false),
                (pt.allCoreScore.map { String(format: "%.0f", $0) } ?? "—", 0, .right, pt.clockStretched ? TBAppKitColor.orange : TBAppKitColor.textPrimary, false),
                (pt.allCoreMeanTempC.map { String(format: "%.1f°C", $0) } ?? "—", 0, .right, TBAppKitTheme.thermalColor(for: pt.allCoreMeanTempC), false),
                (pt.allCoreFanRPM.map { TBAppKitTheme.plainInt(Int($0.rounded())) } ?? "—", 0, .right, TBAppKitColor.textPrimary, false),
            ], tint: pt.clockStretched ? TBAppKitColor.orange : (isRec ? TBAppKitColor.green : nil))
            fmaxRowsStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: fmaxRowsStack.widthAnchor).isActive = true
        }
    }

    private func rebuildCoDetail(probe: AutoCoProbeState, rows: [AutoCoStepResult]) {
        let hasPower = rows.contains { $0.meanPackagePowerW != nil }
        let hasPerfPerWatt = rows.contains { $0.performancePerWatt != nil }

        switch chartMetric {
        case .temp:
            legendDot.layer?.backgroundColor = TBAppKitColor.orange.cgColor
            legendTextLbl.stringValue = "稳态平均温度 (°C)"
            unitAxisLbl.stringValue = "纵轴单位：°C"
        case .power:
            legendDot.layer?.backgroundColor = TBAppKitColor.indigo.cgColor
            legendTextLbl.stringValue = "平均封装功耗 (W)"
            unitAxisLbl.stringValue = hasPower ? "纵轴单位：W (RAPL)" : "纵轴单位：W"
        case .efficiency:
            if hasPerfPerWatt {
                legendDot.layer?.backgroundColor = TBAppKitColor.purple.cgColor
                legendTextLbl.stringValue = "能效比 Perf/Watt"
                unitAxisLbl.stringValue = "纵轴单位：Perf/W"
            } else {
                legendDot.layer?.backgroundColor = TBAppKitColor.teal.cgColor
                legendTextLbl.stringValue = "全核稳态吞吐分"
                unitAxisLbl.stringValue = "纵轴单位：吞吐分"
            }
        }

        if chartMetric == .power && !hasPower {
            powerHintLbl.isHidden = false
            coBarChart.isHidden = true
        } else {
            powerHintLbl.isHidden = true
            coBarChart.isHidden = false
            var bars: [(label: String, value: Double, color: NSColor)] = []
            var unitSuffix = ""
            let domain: TBChartYDomain
            switch chartMetric {
            case .temp:
                unitSuffix = "°C"
                let vals = rows.compactMap(\.meanCpuTempC)
                let peak = vals.max() ?? 80
                domain = TBChartYDomain.compute(values: vals, baseline: 0...max(60, peak * 1.15), hardBounds: 0...125, stepCandidates: [10, 15, 20, 25], headroomFraction: 0.15, desiredTickCount: 5)
                for s in rows {
                    if let t = s.meanCpuTempC {
                        bars.append((s.co == 0 ? "0" : "\(s.co)", t, TBAppKitTheme.thermalColor(for: t)))
                    }
                }
            case .power:
                unitSuffix = "W"
                let vals = rows.compactMap(\.meanPackagePowerW)
                let peak = vals.max() ?? 60
                domain = TBChartYDomain.compute(values: vals, baseline: 0...max(40, peak * 1.15), hardBounds: 0...220, stepCandidates: [10, 15, 20, 25, 30, 50], headroomFraction: 0.15, desiredTickCount: 5)
                for s in rows {
                    if let w = s.meanPackagePowerW {
                        bars.append((s.co == 0 ? "0" : "\(s.co)", w, TBAppKitColor.indigo))
                    }
                }
            case .efficiency:
                let vals = hasPerfPerWatt ? rows.compactMap(\.performancePerWatt) : rows.compactMap(\.allCoreScore)
                let peak = vals.max() ?? 100
                domain = TBChartYDomain.compute(values: vals, baseline: 0...max(10, peak * 1.15), hardBounds: 0...max(1000, peak * 2.0), stepCandidates: [5, 10, 20, 25, 50, 100, 200, 500, 1000, 2000, 5000], headroomFraction: 0.15, desiredTickCount: 5)
                for s in rows {
                    if hasPerfPerWatt, let pw = s.performancePerWatt {
                        bars.append((s.co == 0 ? "0" : "\(s.co)", pw, TBAppKitColor.purple))
                    } else if !hasPerfPerWatt, let sc = s.allCoreScore {
                        bars.append((s.co == 0 ? "0" : "\(s.co)", sc, TBAppKitColor.teal))
                    }
                }
            }
            coBarChart.update(bars: bars, yDomain: domain, unitSuffix: unitSuffix)
        }

        for sub in coRowsStack.arrangedSubviews {
            coRowsStack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
        let hdr = makeTableRow(cells: [
            ("CO", 68, .left, TBAppKitColor.textSecondary, true),
            ("单核脉冲", 0, .right, TBAppKitColor.textSecondary, true),
            ("全核稳态", 0, .right, TBAppKitColor.textSecondary, true),
            ("稳态温度", 0, .right, TBAppKitColor.textSecondary, true),
            ("平均风扇", 0, .right, TBAppKitColor.textSecondary, true),
            ("RAPL 功耗", 0, .right, TBAppKitColor.textSecondary, true),
            ("Perf/W", 0, .right, TBAppKitColor.textSecondary, true),
        ], tint: nil)
        coRowsStack.addArrangedSubview(hdr)
        hdr.widthAnchor.constraint(equalTo: coRowsStack.widthAnchor).isActive = true

        let series = showCcd0Results ? probe.completedCcd0 : nil
        let recommended = series?.recommendedCO ?? probe.recommendedCcdOffsets?.ccd1 ?? probe.recommendedCO
        let failed = series == nil ? probe.failedCO : series?.failedCO

        for step in rows {
            let isRec = recommended == step.co
            let dropped = (series != nil || probe.status == .completed) && failed == step.co
            let row = makeTableRow(cells: [
                (step.co == 0 ? "0 (基线)" : "\(step.co)", 68, .left, isRec ? TBAppKitColor.green : TBAppKitColor.textPrimary, isRec),
                (step.singleCoreScore.map { String(format: "%.0f", $0) } ?? "—", 0, .right, TBAppKitColor.textPrimary, false),
                (step.allCoreScore.map { String(format: "%.0f", $0) } ?? "—", 0, .right, dropped ? TBAppKitColor.orange : TBAppKitColor.textPrimary, false),
                (step.meanCpuTempC.map { String(format: "%.1f°C", $0) } ?? "—", 0, .right, TBAppKitTheme.thermalColor(for: step.meanCpuTempC), false),
                (step.meanFanRPM.map { TBAppKitTheme.plainInt(Int($0.rounded())) } ?? "—", 0, .right, TBAppKitColor.textPrimary, false),
                (step.meanPackagePowerW.map { String(format: "%.1fW", $0) } ?? (hasPower ? "—" : "需 v1.1"), 0, .right, TBAppKitColor.textPrimary, false),
                (step.performancePerWatt.map { String(format: "%.1f", $0) } ?? "—", 0, .right, TBAppKitColor.textPrimary, false),
            ], tint: isRec ? TBAppKitColor.green : nil)
            coRowsStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: coRowsStack.widthAnchor).isActive = true
        }
    }

    private func makeTableRow(
        cells: [(text: String, fixedWidth: CGFloat, alignment: NSTextAlignment, color: NSColor, bold: Bool)],
        tint: NSColor?
    ) -> NSView {
        let container: NSView
        if let tint {
            let card = TBCardView(cornerRadius: 6, fillColor: TBAppKitColor.card)
            card.strokeColor = tint.withAlphaComponent(0.32)
            container = card
        } else {
            let v = NSView()
            v.translatesAutoresizingMaskIntoConstraints = false
            container = v
        }

        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false

        var flexLabels: [NSTextField] = []
        for c in cells {
            let lbl = TBAppKitTheme.makeLabel(
                c.text,
                font: NSFont.monospacedDigitSystemFont(ofSize: tint == nil && c.bold ? 10.5 : 11, weight: c.bold ? .semibold : .regular),
                color: c.color,
                alignment: c.alignment
            )
            if c.fixedWidth > 0 {
                lbl.widthAnchor.constraint(equalToConstant: c.fixedWidth).isActive = true
            } else {
                lbl.setContentHuggingPriority(.defaultLow, for: .horizontal)
                lbl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                flexLabels.append(lbl)
            }
            row.addArrangedSubview(lbl)
        }
        if flexLabels.count > 1, let firstFlex = flexLabels.first {
            for other in flexLabels.dropFirst() {
                other.widthAnchor.constraint(equalTo: firstFlex.widthAnchor).isActive = true
            }
        }

        container.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -8),
            row.topAnchor.constraint(equalTo: container.topAnchor, constant: 5),
            row.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -5),
        ])
        return container
    }

    private func allRecordedSteps(probe: AutoCoProbeState) -> [AutoCoStepResult] {
        if showCcd0Results, let ccd0 = probe.completedCcd0 {
            return [ccd0.baseline].compactMap { $0 } + ccd0.steps
        }
        return [probe.baseline].compactMap { $0 } + probe.steps
    }

    private func recommendationText(probe: AutoCoProbeState) -> String? {
        let coText = probe.recommendedCcdOffsets.map(ThinkBookTheme.coSummary)
            ?? probe.recommendedCO.map { "CO \($0)" }
        if let coText, let fmax = probe.recommendedBoostLimitMHz {
            return "\(coText) · Fmax \(fmax) MHz"
        }
        return coText
    }

    private func runningHeadline(probe: AutoCoProbeState, mode: AutoCoProbeMode, activeCO: Int) -> String {
        let modeName = mode == .deep ? "全量调优" : "快速调优"
        switch probe.phase {
        case .combinedVerify:
            return "\(modeName) · 阶段 2/3：双 CCD 联合阶跃复核"
        case .fmaxSweep:
            let profileName = probe.fmaxTargets.first { $0.profileID == probe.activeProfileID }?.profileName
                ?? probe.activeProfileID ?? "当前档"
            let mhzText = probe.activeFmaxMHz.map { "\($0) MHz" } ?? ""
            return "\(modeName) · 阶段 3/3：Fmax 扫频（\(profileName) \(mhzText)）"
        default:
            let scope = probe.ccd?.rawValue.uppercased() ?? "全核"
            let pTitle: String = switch probe.phase {
            case .baseline: "CO=0 基线"
            case .singleCorePulse: "三算子单核脉冲"
            case .allCoreThroughput: "全核稳态压测"
            case .combinedVerify: "双 CCD 联合复核"
            case .fmaxSweep: "Fmax 频点扫频"
            case nil: "准备中"
            }
            return "\(modeName) · 阶段 1/3：\(scope) \(pTitle) (CO \(activeCO))"
        }
    }

    @objc private func startClicked() {
        store?.startAutoCoProbe(selectedMode)
    }

    @objc private func abortClicked() {
        store?.cancelAutoCoProbe()
    }

    @objc private func crashApplyClicked() {
        store?.applyAutoCoRecommendation(applyAllProfiles: false)
    }

    @objc private func applyAllClicked() {
        store?.applyAutoCoRecommendation(applyAllProfiles: true)
    }

    @objc private func applyOneClicked() {
        store?.applyAutoCoRecommendation(applyAllProfiles: false)
    }

    @objc private func dismissClicked() {
        store?.dismissAutoCoResult()
    }

    @objc private func detailTabChanged() {
        detailTab = TBAutoCoDetailTab(rawValue: detailTabSegment.selectedSegment) ?? .co
        refreshUI()
    }

    @objc private func ccdChanged() {
        showCcd0Results = (ccdSegment.selectedSegment == 0)
        refreshUI()
    }

    @objc private func metricChanged() {
        chartMetric = TBAutoCoChartMetric(rawValue: metricSegment.selectedSegment) ?? .temp
        refreshUI()
    }

    @objc private func fmaxProfileClicked(_ sender: NSButton) {
        if let id = sender.identifier?.rawValue {
            selectedFmaxProfileID = id
            refreshUI()
        }
    }
}

// MARK: - Wizard Subviews

private final class TBWizardBannerView: TBCardView {
    private let iconView = NSImageView()
    private let titleLbl = TBAppKitTheme.makeLabel("", font: NSFont.systemFont(ofSize: 12, weight: .semibold))
    private let msgLbl = TBAppKitTheme.makeLabel("", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary)
    private let actionBtn = NSButton(title: "", target: nil, action: nil)
    private var handler: (() -> Void)?

    init() {
        super.init(cornerRadius: TBAppKitRadius.nested)
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TBAppKitSpacing.compactCardPadding),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -TBAppKitSpacing.compactCardPadding),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: TBAppKitSpacing.compactCardPadding),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -TBAppKitSpacing.compactCardPadding),
        ])

        msgLbl.maximumNumberOfLines = 0
        msgLbl.lineBreakMode = .byWordWrapping
        msgLbl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let col = NSStackView(views: [titleLbl, msgLbl])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 2
        col.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let sp = NSView()
        sp.setContentHuggingPriority(.defaultLow, for: .horizontal)

        actionBtn.bezelStyle = .rounded
        actionBtn.controlSize = .small
        actionBtn.target = self
        actionBtn.action = #selector(clicked)

        stack.addArrangedSubview(iconView)
        stack.addArrangedSubview(col)
        stack.addArrangedSubview(sp)
        stack.addArrangedSubview(actionBtn)
    }

    private var lastConfigKey: String = ""

    func configure(icon: String, color: NSColor, title: String, message: String, buttonTitle: String?, action: (() -> Void)?) {
        handler = action
        let key = "\(icon)|\(title)|\(message)|\(buttonTitle ?? "")|\(action != nil)"
        guard key != lastConfigKey else { return }
        lastConfigKey = key
        fillColor = color.withAlphaComponent(0.08)
        strokeColor = color.withAlphaComponent(0.35)
        iconView.image = TBAppKitTheme.symbolImage(icon, pointSize: 15, weight: .semibold, color: color)
        TBAppKitTheme.setTextIfChanged(titleLbl, title)
        TBAppKitTheme.setTextIfChanged(msgLbl, message)
        if let buttonTitle, action != nil {
            if actionBtn.title != buttonTitle { actionBtn.title = buttonTitle }
            actionBtn.isHidden = false
        } else {
            actionBtn.isHidden = true
        }
    }

    @objc private func clicked() { handler?() }
}

private final class TBModePickCardView: TBCardView {
    private let checkIcon = NSImageView()
    private let subLbl: NSTextField
    private let detailLbl: NSTextField
    private let onTap: () -> Void

    init(title: String, subtitle: String, detail: String, onTap: @escaping () -> Void) {
        self.onTap = onTap
        self.subLbl = TBAppKitTheme.makeLabel(subtitle, font: TBAppKitFont.monoDigits11)
        self.detailLbl = TBAppKitTheme.makeLabel(detail, font: TBAppKitFont.micro, color: TBAppKitColor.textSecondary)
        super.init(cornerRadius: TBAppKitRadius.nested)

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TBAppKitSpacing.compactCardPadding),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -TBAppKitSpacing.compactCardPadding),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: TBAppKitSpacing.compactCardPadding),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -TBAppKitSpacing.compactCardPadding),
        ])

        let tLbl = TBAppKitTheme.makeLabel(title, font: NSFont.systemFont(ofSize: 12.5, weight: .semibold))
        checkIcon.image = TBAppKitTheme.symbolImage("checkmark.circle.fill", pointSize: 13, weight: .semibold, color: TBAppKitColor.purple)
        let sp = NSView()
        sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let top = NSStackView(views: [tLbl, sp, checkIcon])
        top.orientation = .horizontal
        top.alignment = .centerY
        stack.addArrangedSubview(top)
        top.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        subLbl.maximumNumberOfLines = 0
        subLbl.lineBreakMode = .byWordWrapping
        detailLbl.maximumNumberOfLines = 0
        detailLbl.lineBreakMode = .byWordWrapping
        stack.addArrangedSubview(subLbl)
        stack.addArrangedSubview(detailLbl)
    }

    private var lastSelected: Bool?

    func setSelected(_ selected: Bool) {
        guard lastSelected != selected else { return }
        lastSelected = selected
        checkIcon.isHidden = !selected
        strokeColor = selected ? TBAppKitColor.purple.withAlphaComponent(0.55) : TBAppKitColor.border
        strokeWidth = selected ? 1.25 : 0.75
        fillColor = selected ? TBAppKitColor.purple.withAlphaComponent(0.08) : TBAppKitColor.card
        subLbl.textColor = selected ? TBAppKitColor.purple : TBAppKitColor.textPrimary
    }

    func setDetail(_ detail: String) {
        TBAppKitTheme.setTextIfChanged(detailLbl, detail)
    }

    override func mouseDown(with event: NSEvent) {
        onTap()
    }
}

private final class TBAutoCoBarChartView: TBBitmapCanvasView {
    private var bars: [(label: String, value: Double, color: NSColor)] = []
    private var yDomain = TBChartYDomain(range: 0...100, ticks: [0, 25, 50, 75, 100], peakValue: nil)
    private var unitSuffix: String = ""

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
    }

    func update(bars: [(label: String, value: Double, color: NSColor)], yDomain: TBChartYDomain, unitSuffix: String) {
        self.bars = bars
        self.yDomain = yDomain
        self.unitSuffix = unitSuffix
        needsDisplay = true
    }

    override func renderBitmap(in ctx: CGContext, bounds: CGRect) {
        let insets = NSEdgeInsets(top: 10, left: 48, bottom: 24, right: 12)
        let rect = CGRect(
            x: insets.left,
            y: insets.bottom,
            width: max(40, bounds.width - insets.left - insets.right),
            height: max(30, bounds.height - insets.top - insets.bottom)
        )

        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .medium),
            .foregroundColor: TBAppKitColor.textSecondary,
        ]
        let lower = yDomain.range.lowerBound
        let span = max(1e-4, yDomain.range.upperBound - lower)

        for tick in yDomain.ticks {
            let frac = (tick - lower) / span
            let y = rect.minY + CGFloat(frac) * rect.height
            ctx.saveGState()
            ctx.setStrokeColor(TBAppKitColor.gridLine.cgColor)
            ctx.setLineWidth(0.75)
            ctx.setLineDash(phase: 0, lengths: [3, 3])
            ctx.move(to: CGPoint(x: rect.minX, y: y))
            ctx.addLine(to: CGPoint(x: rect.maxX, y: y))
            ctx.strokePath()
            ctx.restoreGState()

            let txt = "\(Int(tick.rounded()))\(unitSuffix)" as NSString
            let sz = txt.size(withAttributes: labelAttrs)
            txt.draw(at: CGPoint(x: rect.minX - 6 - sz.width, y: y - sz.height / 2), withAttributes: labelAttrs)
        }

        guard !bars.isEmpty else { return }
        let slotW = rect.width / CGFloat(bars.count)
        let barW = min(38, max(12, slotW * 0.56))

        for (idx, b) in bars.enumerated() {
            let frac = max(0, min(1, (b.value - lower) / span))
            let barH = CGFloat(frac) * rect.height
            let x = rect.minX + slotW * CGFloat(idx) + (slotW - barW) / 2
            let barRect = CGRect(x: x, y: rect.minY, width: barW, height: max(2, barH))

            let path = CGPath(roundedRect: barRect, cornerWidth: 4, cornerHeight: 4, transform: nil)
            ctx.saveGState()
            ctx.addPath(path)
            ctx.clip()
            let cols = [b.color.cgColor, b.color.withAlphaComponent(0.72).cgColor] as CFArray
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: cols, locations: [0, 1]) {
                ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: barRect.maxY), end: CGPoint(x: 0, y: barRect.minY), options: [])
            }
            ctx.restoreGState()

            let txt = b.label as NSString
            let sz = txt.size(withAttributes: labelAttrs)
            txt.draw(at: CGPoint(x: x + (barW - sz.width) / 2, y: rect.minY - sz.height - 4), withAttributes: labelAttrs)
        }
    }
}
