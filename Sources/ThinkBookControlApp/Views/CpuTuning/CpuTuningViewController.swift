import AppKit
import CoreGraphics
import ThinkBookShared

@MainActor
final class CpuTuningViewController: NSViewController {
    private let store: ControlCenterStore

    private var draftTuning = CpuTuningConfig(stapmW: 55, slowW: 65, fastW: 75, tctlC: 82, coAll: -15)
    private var isDirty: Bool = false
    private var seeded: Bool = false
    private var boostDraftMHz: Int = 4500

    private var draftCoop = CooperativeConfig()
    private var isCoopDirty: Bool = false
    private var coopSeeded: Bool = false
    private var lastObservedProfileID: String = ""
    private var lastObservedBoostLimitMHz: Int?
    private var lastSmuNoticesKey: String = ""
    private var lastApplyButtonTrialState: Bool?
    private var lastCoopApplyPolicy: CooperativePolicy?

    private var trialTimer: Timer?
    private var activeTrialExpiresAt: Date?

    private let rootView = TBAppearanceRootView()
    private let scrollView = NSScrollView()
    private let docView = TBFlippedView()
    private var liveScrollGuard: TBLiveScrollGuard?

    // Header
    private let boundProfilePill = TBStatusPillView(text: "", color: TBAppKitColor.indigo)

    // BIOS CO Takeover
    private let biosCard = TBCardView(cornerRadius: TBAppKitRadius.card)
    private let biosBadge = TBIconBadgeView(symbol: "cpu.fill", color: TBAppKitColor.textSecondary, size: 44, cornerRadius: TBAppKitRadius.nested, iconSize: 20)
    private let biosPill = TBStatusPillView(text: "由软件控制 CO", color: TBAppKitColor.green)
    private let biosSwitch = NSSwitch()

    // 30s Trial Mode Card
    private let trialCard = TBCardView(cornerRadius: TBAppKitRadius.card, fillColor: TBAppKitColor.indigo.withAlphaComponent(0.08))
    private let trialRingView = TBCircularCountdownRingView()
    private let trialSecondsLabel = TBAppKitTheme.makeLabel("30s", font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .bold), alignment: .center)
    private let trialTitleLabel = TBAppKitTheme.makeLabel("", font: NSFont.monospacedDigitSystemFont(ofSize: 13.5, weight: .bold))
    private let trialSubLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.monoDigits11, color: TBAppKitColor.textSecondary)

    // SMU Notices
    private let smuNoticesStack = NSStackView()

    // Cooperative Control Card
    private let coopCard = TBCardView(cornerRadius: TBAppKitRadius.card)
    private let coopSubtitle = TBAppKitTheme.makeLabel("根据 GPU 负载、整机 C 面温度与双烤状态动态调节 CPU STAPM 功耗墙与风扇前馈", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary)
    private let coopRegimePill = TBStatusPillView(text: "", color: TBAppKitColor.textSecondary)
    private let coopSwitch = NSSwitch()
    private var policyCards: [CooperativePolicy: TBCoopPolicyPickCardView] = [:]
    private var minStapmSlider: TBParameterSliderView!
    private var skinTempSlider: TBParameterSliderView!
    private var coopFeedforwardSlider: TBParameterSliderView!
    private let coopRestoreBtn = NSButton(title: "恢复协作默认", target: nil, action: nil)
    private let coopUndoBtn = NSButton(title: "撤销更改", target: nil, action: nil)
    private let coopApplyBtn = NSButton(title: "应用协作参数", target: nil, action: nil)
    private let coopTelemRegimePill = TBStatusPillView(text: "", color: TBAppKitColor.textSecondary)
    private let coopTelemReasonLbl = TBAppKitTheme.makeLabel("", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary)
    private let tileStapmShift = TBCoopMiniTileView(title: "STAPM 动态偏移")
    private let tileGpuPressure = TBCoopMiniTileView(title: "GPU 热压力")
    private let tileSkinPressure = TBCoopMiniTileView(title: "C 面热压力")
    private let tileSmuCount = TBCoopMiniTileView(title: "SMU 协作调功次数")
    private let tileLastApply = TBCoopMiniTileView(title: "最近 SMU 下发")

    // SMU Sliders Card
    private let smuLockedPill = TBStatusPillView(text: "原厂托管下不可编辑 SMU 参数", color: TBAppKitColor.orange)
    private let smuCurrentLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.monoDigits11, color: TBAppKitColor.textSecondary, alignment: .right)
    private var stapmSlider: TBParameterSliderView!
    private var slowSlider: TBParameterSliderView!
    private var fastSlider: TBParameterSliderView!
    private var tctlSlider: TBParameterSliderView!
    private let biosCoNoteLabel = TBAppKitTheme.makeLabel("Curve Optimizer 由 BIOS 接管", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary)
    private let coModeContainer = NSStackView()
    private let coModeSegment = NSSegmentedControl(labels: ["全核", "分 CCD"], trackingMode: .selectOne, target: nil, action: nil)
    private let ccdCapLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary)
    private var coAllSlider: TBParameterSliderView!
    private let ccdSlidersRow = NSStackView()
    private var ccd0Slider: TBParameterSliderView!
    private var ccd1Slider: TBParameterSliderView!
    private let smuRestoreBtn = NSButton(title: "恢复档位默认值", target: nil, action: nil)
    private let smuUndoBtn = NSButton(title: "撤销更改", target: nil, action: nil)
    private let smuApplyBtn = NSButton(title: "应用并写入当前档位", target: nil, action: nil)

    // Fmax Card
    private let fmaxReadbackLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary, alignment: .right)
    private let fmaxCapLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary)
    private let fmaxErrLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.caption, color: TBAppKitColor.orange)
    private let fmaxSavedLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary)
    private let fmaxRecBtn = NSButton(title: "", target: nil, action: nil)
    private let fmaxRecNoteLbl = TBAppKitTheme.makeLabel("此档建议跟随固件", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary, alignment: .right)
    private var fmaxSlider: TBParameterSliderView!
    private let fmaxRestoreBtn = NSButton(title: "恢复固件上限", target: nil, action: nil)
    private let fmaxTestBtn = NSButton(title: "试测并恢复", target: nil, action: nil)
    private let fmaxApplyBtn = NSButton(title: "应用到当前档位", target: nil, action: nil)

    // Auto-CO Wizard
    private let autoCoWizard = TBAutoCoWizardSectionView()

    private var activeManagedTuning: CpuTuningConfig? {
        store.activeProfile.cpuTuning ?? store.snapshot.cpuTuning
    }

    private var defaultBoostDraft: Int {
        store.activeProfile.boostRecommendation?.limitMHz ?? CpuTuningConfig.boostLimitRange.upperBound
    }

    private var needsTrialMode: Bool {
        guard let stable = activeManagedTuning else { return false }
        return !store.biosCoTakeover && draftTuning.requiresCurveTrial(comparedWith: stable, applied: store.snapshot.cpuTuning)
    }

    private var controlsLocked: Bool {
        !store.isConnected
            || store.activeProfile.isFactoryAuto
            || store.snapshot.autoCoProbe.status == .running
            || store.snapshot.trialMode != nil
    }

    private var coopControlsLocked: Bool {
        !store.isConnected
            || store.snapshot.autoCoProbe.status == .running
            || store.snapshot.trialMode != nil
    }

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
        seedIfNeeded()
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
        reconcileTrialTimer(active: false)
    }

    deinit {
        trialTimer?.invalidate()
    }

    private func seedIfNeeded() {
        if !seeded {
            seeded = true
            syncDraftFromStore()
        }
        if !coopSeeded {
            coopSeeded = true
            syncCoopFromStore()
        }
        lastObservedProfileID = store.snapshot.profileID
        lastObservedBoostLimitMHz = store.activeProfile.cpuTuning?.boostLimitMHz
        boostDraftMHz = lastObservedBoostLimitMHz ?? defaultBoostDraft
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
        let hTitle = TBAppKitTheme.makeLabel("CPU 调压与自动甜点探测", font: TBAppKitFont.pageTitle)
        let hSub = TBAppKitTheme.makeLabel("Ryzen 9 9955HX SMU 功耗墙 · CPU+GPU 协作调功 · 全核与分 CCD Curve Optimizer", font: TBAppKitFont.pageSubtitle, color: TBAppKitColor.textSecondary)
        let hLeft = NSStackView(views: [hTitle, hSub])
        hLeft.orientation = .vertical
        hLeft.alignment = .leading
        hLeft.spacing = 2
        let hSp = NSView()
        hSp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let headerRow = NSStackView(views: [hLeft, hSp, boundProfilePill])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        pageStack.addArrangedSubview(headerRow)
        headerRow.widthAnchor.constraint(equalTo: pageStack.widthAnchor).isActive = true

        buildBiosCard(in: pageStack)
        buildTrialCard(in: pageStack)

        smuNoticesStack.orientation = .vertical
        smuNoticesStack.alignment = .leading
        smuNoticesStack.spacing = 8
        smuNoticesStack.isHidden = true
        pageStack.addArrangedSubview(smuNoticesStack)
        smuNoticesStack.widthAnchor.constraint(equalTo: pageStack.widthAnchor).isActive = true

        buildCooperativeCard(in: pageStack)
        buildSmuCard(in: pageStack)
        buildBoostLimitCard(in: pageStack)

        pageStack.addArrangedSubview(autoCoWizard)
        autoCoWizard.widthAnchor.constraint(equalTo: pageStack.widthAnchor).isActive = true
    }

    private func buildBiosCard(in pageStack: NSStackView) {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 14
        row.translatesAutoresizingMaskIntoConstraints = false
        biosCard.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: biosCard.leadingAnchor, constant: TBAppKitSpacing.cardPadding),
            row.trailingAnchor.constraint(equalTo: biosCard.trailingAnchor, constant: -TBAppKitSpacing.cardPadding),
            row.topAnchor.constraint(equalTo: biosCard.topAnchor, constant: TBAppKitSpacing.cardPadding),
            row.bottomAnchor.constraint(equalTo: biosCard.bottomAnchor, constant: -TBAppKitSpacing.cardPadding),
        ])

        let topTitle = TBAppKitTheme.makeLabel("BIOS 负压接管模式", font: TBAppKitFont.sectionTitle)
        let topLine = NSStackView(views: [topTitle, biosPill])
        topLine.orientation = .horizontal
        topLine.alignment = .centerY
        topLine.spacing = 8

        let desc = TBAppKitTheme.makeLabel("开启后，软件将仅控制 STAPM / Slow / Fast 功耗墙、Tctl 温度墙与双风扇曲线，完全屏蔽 `--set-coall` 与 Auto-CO 探测，避免与 BIOS / UMAF 负压设置叠加冲突。", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary)
        desc.maximumNumberOfLines = 0
        desc.lineBreakMode = .byWordWrapping
        desc.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let col = NSStackView(views: [topLine, desc])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 3
        col.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        biosSwitch.target = self
        biosSwitch.action = #selector(biosSwitchChanged)

        let sp = NSView()
        sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(biosBadge)
        row.addArrangedSubview(col)
        row.addArrangedSubview(sp)
        row.addArrangedSubview(biosSwitch)

        pageStack.addArrangedSubview(biosCard)
        biosCard.widthAnchor.constraint(equalTo: pageStack.widthAnchor).isActive = true
    }

    private func buildTrialCard(in pageStack: NSStackView) {
        trialCard.strokeColor = TBAppKitColor.indigo.withAlphaComponent(0.5)
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 14
        row.translatesAutoresizingMaskIntoConstraints = false
        trialCard.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: trialCard.leadingAnchor, constant: TBAppKitSpacing.cardPadding),
            row.trailingAnchor.constraint(equalTo: trialCard.trailingAnchor, constant: -TBAppKitSpacing.cardPadding),
            row.topAnchor.constraint(equalTo: trialCard.topAnchor, constant: TBAppKitSpacing.cardPadding),
            row.bottomAnchor.constraint(equalTo: trialCard.bottomAnchor, constant: -TBAppKitSpacing.cardPadding),
        ])

        let ringBox = NSView()
        ringBox.translatesAutoresizingMaskIntoConstraints = false
        ringBox.widthAnchor.constraint(equalToConstant: 48).isActive = true
        ringBox.heightAnchor.constraint(equalToConstant: 48).isActive = true
        ringBox.addSubview(trialRingView)
        ringBox.addSubview(trialSecondsLabel)
        NSLayoutConstraint.activate([
            trialRingView.leadingAnchor.constraint(equalTo: ringBox.leadingAnchor),
            trialRingView.trailingAnchor.constraint(equalTo: ringBox.trailingAnchor),
            trialRingView.topAnchor.constraint(equalTo: ringBox.topAnchor),
            trialRingView.bottomAnchor.constraint(equalTo: ringBox.bottomAnchor),
            trialSecondsLabel.centerXAnchor.constraint(equalTo: ringBox.centerXAnchor),
            trialSecondsLabel.centerYAnchor.constraint(equalTo: ringBox.centerYAnchor),
        ])

        let tCol = NSStackView(views: [trialTitleLabel, trialSubLabel])
        tCol.orientation = .vertical
        tCol.alignment = .leading
        tCol.spacing = 3

        let cancelBtn = NSButton(title: "立即回退", target: self, action: #selector(cancelTrialClicked))
        cancelBtn.bezelStyle = .rounded
        let confirmBtn = NSButton(title: "确认并保存", target: self, action: #selector(confirmTrialClicked))
        confirmBtn.bezelStyle = .rounded
        confirmBtn.bezelColor = TBAppKitColor.indigo
        confirmBtn.contentTintColor = .white

        let sp = NSView()
        sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(ringBox)
        row.addArrangedSubview(tCol)
        row.addArrangedSubview(sp)
        row.addArrangedSubview(cancelBtn)
        row.addArrangedSubview(confirmBtn)

        trialCard.isHidden = true
        pageStack.addArrangedSubview(trialCard)
        trialCard.widthAnchor.constraint(equalTo: pageStack.widthAnchor).isActive = true
    }

    private func buildCooperativeCard(in pageStack: NSStackView) {
        let stack = makeCardStack(inside: coopCard)
        let badge = TBIconBadgeView(symbol: "arrow.triangle.2.circlepath", color: TBAppKitColor.indigo, size: 26, cornerRadius: 7)
        let tCol = NSStackView(views: [TBAppKitTheme.makeLabel("CPU+GPU 协作调功控制", font: TBAppKitFont.sectionTitle), coopSubtitle])
        tCol.orientation = .vertical
        tCol.alignment = .leading
        tCol.spacing = 1
        tCol.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        coopSwitch.target = self
        coopSwitch.action = #selector(coopSwitchChanged)
        let sp = NSView()
        sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let hdr = NSStackView(views: [badge, tCol, sp, coopRegimePill, coopSwitch])
        hdr.orientation = .horizontal
        hdr.alignment = .centerY
        hdr.spacing = 8
        stack.addArrangedSubview(hdr)
        hdr.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // 4 Policy Cards (2x2 or 4-col)
        let policyRow = NSStackView()
        policyRow.orientation = .horizontal
        policyRow.distribution = .fillEqually
        policyRow.spacing = 10
        for policy in CooperativePolicy.allCases {
            let pCard = TBCoopPolicyPickCardView(policy: policy) { [weak self] in
                guard let self else { return }
                self.draftCoop.policy = policy
                if !self.isCoopDirty && !self.coopControlsLocked {
                    self.store.setCooperativePolicy(policy, triggerHUD: true)
                } else {
                    self.isCoopDirty = true
                }
                self.updateUIState()
            }
            policyCards[policy] = pCard
            policyRow.addArrangedSubview(pCard)
        }
        stack.addArrangedSubview(policyRow)
        policyRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        stack.addArrangedSubview(makeDivider(in: stack))

        minStapmSlider = TBParameterSliderView(title: "CPU 最低 STAPM 保底", min: 15, max: 65, step: 1, unit: "W", tint: TBAppKitColor.indigo) { [weak self] val in
            guard let self else { return }
            self.draftCoop.minCpuStapmW = Int(val.rounded())
            self.draftCoop = self.draftCoop.clamped
            self.isCoopDirty = true
            self.updateUIState()
        }
        skinTempSlider = TBParameterSliderView(title: "C 面皮肤目标温度", min: 38, max: 55, step: 1, unit: "°C", tint: TBAppKitColor.teal) { [weak self] val in
            guard let self else { return }
            self.draftCoop.skinTempTargetC = val.rounded()
            self.draftCoop = self.draftCoop.clamped
            self.isCoopDirty = true
            self.updateUIState()
        }
        coopFeedforwardSlider = TBParameterSliderView(title: "最大风扇预前馈增量", min: 0, max: 1200, step: 50, unit: "RPM", tint: TBAppKitColor.cyan) { [weak self] val in
            guard let self else { return }
            self.draftCoop.maxFanFeedforwardRPM = Int((val / 50.0).rounded() * 50.0)
            self.draftCoop = self.draftCoop.clamped
            self.isCoopDirty = true
            self.updateUIState()
        }

        let r1 = NSStackView(views: [minStapmSlider, skinTempSlider])
        r1.orientation = .horizontal
        r1.distribution = .fillEqually
        r1.spacing = 20
        stack.addArrangedSubview(r1)
        r1.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let expTitle = TBAppKitTheme.makeLabel("参数说明", font: NSFont.systemFont(ofSize: 12), color: TBAppKitColor.textSecondary)
        let expBody = TBAppKitTheme.makeLabel("双烤或 GPU 升温时平滑下调 CPU 长期功耗墙并提前叠加风扇前馈，防止共享热管热饱和。", font: NSFont.systemFont(ofSize: 10.5), color: TBAppKitColor.textSecondary)
        expBody.maximumNumberOfLines = 0
        expBody.lineBreakMode = .byWordWrapping
        expBody.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let expBox = NSStackView(views: [expTitle, expBody])
        expBox.orientation = .vertical
        expBox.alignment = .leading
        expBox.spacing = 4

        let r2 = NSStackView(views: [coopFeedforwardSlider, expBox])
        r2.orientation = .horizontal
        r2.distribution = .fillEqually
        r2.spacing = 20
        stack.addArrangedSubview(r2)
        r2.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // Action bar
        coopRestoreBtn.bezelStyle = .rounded
        coopRestoreBtn.target = self
        coopRestoreBtn.action = #selector(coopRestoreClicked)
        coopUndoBtn.bezelStyle = .rounded
        coopUndoBtn.target = self
        coopUndoBtn.action = #selector(coopUndoClicked)
        coopApplyBtn.bezelStyle = .rounded
        coopApplyBtn.contentTintColor = .white
        coopApplyBtn.image = TBAppKitTheme.symbolImage("checkmark.circle.fill", pointSize: 11, weight: .semibold, color: .white)
        coopApplyBtn.imagePosition = .imageLeading
        coopApplyBtn.target = self
        coopApplyBtn.action = #selector(coopApplyClicked)

        let aSp = NSView()
        aSp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let aRow = NSStackView(views: [coopRestoreBtn, coopUndoBtn, aSp, coopApplyBtn])
        aRow.orientation = .horizontal
        aRow.alignment = .centerY
        aRow.spacing = 10
        stack.addArrangedSubview(aRow)
        aRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // Telemetry strip
        let strip = TBCardView(cornerRadius: TBAppKitRadius.nested, fillColor: TBAppKitColor.inset)
        let sStack = NSStackView()
        sStack.orientation = .vertical
        sStack.alignment = .leading
        sStack.spacing = 8
        sStack.translatesAutoresizingMaskIntoConstraints = false
        strip.addSubview(sStack)
        NSLayoutConstraint.activate([
            sStack.leadingAnchor.constraint(equalTo: strip.leadingAnchor, constant: TBAppKitSpacing.compactCardPadding),
            sStack.trailingAnchor.constraint(equalTo: strip.trailingAnchor, constant: -TBAppKitSpacing.compactCardPadding),
            sStack.topAnchor.constraint(equalTo: strip.topAnchor, constant: TBAppKitSpacing.compactCardPadding),
            sStack.bottomAnchor.constraint(equalTo: strip.bottomAnchor, constant: -TBAppKitSpacing.compactCardPadding),
        ])

        coopTelemReasonLbl.maximumNumberOfLines = 2
        coopTelemReasonLbl.lineBreakMode = .byTruncatingTail
        coopTelemReasonLbl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let sTop = NSStackView(views: [coopTelemRegimePill, coopTelemReasonLbl])
        sTop.orientation = .horizontal
        sTop.alignment = .centerY
        sTop.spacing = 8
        sStack.addArrangedSubview(sTop)
        sTop.widthAnchor.constraint(equalTo: sStack.widthAnchor).isActive = true

        let tilesRow = NSStackView(views: [tileStapmShift, tileGpuPressure, tileSkinPressure, tileSmuCount, tileLastApply])
        tilesRow.orientation = .horizontal
        tilesRow.distribution = .fillEqually
        tilesRow.spacing = 8
        sStack.addArrangedSubview(tilesRow)
        tilesRow.widthAnchor.constraint(equalTo: sStack.widthAnchor).isActive = true

        stack.addArrangedSubview(strip)
        strip.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        pageStack.addArrangedSubview(coopCard)
        coopCard.widthAnchor.constraint(equalTo: pageStack.widthAnchor).isActive = true
    }

    private func buildSmuCard(in pageStack: NSStackView) {
        let card = TBCardView(cornerRadius: TBAppKitRadius.card)
        let stack = makeCardStack(inside: card)

        let badge = TBIconBadgeView(symbol: "slider.horizontal.3", color: TBAppKitColor.green, size: 26, cornerRadius: 7)
        let titleLbl = TBAppKitTheme.makeLabel("SMU 功耗墙、温度墙与负压微调", font: TBAppKitFont.sectionTitle)
        let sp = NSView()
        sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let hdr = NSStackView(views: [badge, titleLbl, sp, smuLockedPill, smuCurrentLabel])
        hdr.orientation = .horizontal
        hdr.alignment = .centerY
        hdr.spacing = 8
        stack.addArrangedSubview(hdr)
        hdr.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        stapmSlider = TBParameterSliderView(title: "STAPM 长期功耗墙", min: 15, max: 85, step: 1, unit: "W", tint: .systemGreen) { [weak self] val in
            guard let self else { return }
            self.draftTuning.stapmW = Int(val.rounded())
            self.draftTuning = self.draftTuning.clamped
            self.isDirty = true
            self.updateUIState()
        }
        slowSlider = TBParameterSliderView(title: "Slow PPT 短时功耗墙", min: 15, max: 105, step: 1, unit: "W", tint: .systemBlue) { [weak self] val in
            guard let self else { return }
            self.draftTuning.slowW = Int(val.rounded())
            self.draftTuning = self.draftTuning.clamped
            self.isDirty = true
            self.updateUIState()
        }
        fastSlider = TBParameterSliderView(title: "Fast PPT 峰值功耗墙", min: 15, max: 120, step: 1, unit: "W", tint: .systemOrange) { [weak self] val in
            guard let self else { return }
            self.draftTuning.fastW = Int(val.rounded())
            self.draftTuning = self.draftTuning.clamped
            self.isDirty = true
            self.updateUIState()
        }
        tctlSlider = TBParameterSliderView(title: "Tctl 温度上限墙", min: 60, max: 95, step: 1, unit: "°C", tint: .systemOrange) { [weak self] val in
            guard let self else { return }
            self.draftTuning.tctlC = Int(val.rounded())
            self.draftTuning = self.draftTuning.clamped
            self.isDirty = true
            self.updateUIState()
        }

        for pair in [(stapmSlider!, slowSlider!), (fastSlider!, tctlSlider!)] {
            let row = NSStackView(views: [pair.0, pair.1])
            row.orientation = .horizontal
            row.distribution = .fillEqually
            row.spacing = 20
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        stack.addArrangedSubview(makeDivider(in: stack))

        stack.addArrangedSubview(biosCoNoteLabel)
        coModeContainer.orientation = .vertical
        coModeContainer.alignment = .leading
        coModeContainer.spacing = 10

        let coLbl = TBAppKitTheme.makeLabel("Curve Optimizer", font: TBAppKitFont.body, color: TBAppKitColor.textSecondary)
        coModeSegment.segmentStyle = .rounded
        coModeSegment.controlSize = .small
        coModeSegment.target = self
        coModeSegment.action = #selector(coModeChanged)
        coModeSegment.widthAnchor.constraint(equalToConstant: 138).isActive = true
        let cSp = NSView()
        cSp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let coTop = NSStackView(views: [coLbl, cSp, coModeSegment])
        coTop.orientation = .horizontal
        coTop.alignment = .centerY
        coModeContainer.addArrangedSubview(coTop)
        coTop.widthAnchor.constraint(equalTo: coModeContainer.widthAnchor).isActive = true
        coModeContainer.addArrangedSubview(ccdCapLabel)

        coAllSlider = TBParameterSliderView(title: "全核偏移", min: -25, max: 0, step: 1, unit: "", tint: TBAppKitColor.purple) { [weak self] val in
            guard let self else { return }
            self.draftTuning.coAll = Int(val.rounded())
            self.isDirty = true
            self.updateUIState()
        }
        coModeContainer.addArrangedSubview(coAllSlider)
        coAllSlider.widthAnchor.constraint(equalTo: coModeContainer.widthAnchor).isActive = true

        ccd0Slider = TBParameterSliderView(title: "CCD0", min: -25, max: 0, step: 1, unit: "", tint: TBAppKitColor.purple) { [weak self] val in
            guard let self else { return }
            self.draftTuning.ccdOffsets?.ccd0 = Int(val.rounded())
            self.isDirty = true
            self.updateUIState()
        }
        ccd1Slider = TBParameterSliderView(title: "CCD1", min: -25, max: 0, step: 1, unit: "", tint: TBAppKitColor.purple) { [weak self] val in
            guard let self else { return }
            self.draftTuning.ccdOffsets?.ccd1 = Int(val.rounded())
            self.isDirty = true
            self.updateUIState()
        }
        ccdSlidersRow.orientation = .horizontal
        ccdSlidersRow.distribution = .fillEqually
        ccdSlidersRow.spacing = 20
        ccdSlidersRow.addArrangedSubview(ccd0Slider)
        ccdSlidersRow.addArrangedSubview(ccd1Slider)
        coModeContainer.addArrangedSubview(ccdSlidersRow)
        ccdSlidersRow.widthAnchor.constraint(equalTo: coModeContainer.widthAnchor).isActive = true

        stack.addArrangedSubview(coModeContainer)
        coModeContainer.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        smuRestoreBtn.bezelStyle = .rounded
        smuRestoreBtn.target = self
        smuRestoreBtn.action = #selector(smuRestoreClicked)
        smuUndoBtn.bezelStyle = .rounded
        smuUndoBtn.target = self
        smuUndoBtn.action = #selector(smuUndoClicked)
        smuApplyBtn.bezelStyle = .rounded
        smuApplyBtn.contentTintColor = .white
        smuApplyBtn.imagePosition = .imageLeading
        smuApplyBtn.target = self
        smuApplyBtn.action = #selector(smuApplyClicked)

        let bSp = NSView()
        bSp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let bRow = NSStackView(views: [smuRestoreBtn, smuUndoBtn, bSp, smuApplyBtn])
        bRow.orientation = .horizontal
        bRow.alignment = .centerY
        bRow.spacing = 10
        stack.addArrangedSubview(bRow)
        bRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        pageStack.addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: pageStack.widthAnchor).isActive = true
    }

    private func buildBoostLimitCard(in pageStack: NSStackView) {
        let card = TBCardView(cornerRadius: TBAppKitRadius.card)
        let stack = makeCardStack(inside: card)

        let badge = TBIconBadgeView(symbol: "gauge.with.dots.needle.50percent", color: TBAppKitColor.indigo, size: 26, cornerRadius: 7)
        let title = TBAppKitTheme.makeLabel("最高加速频率 (Fmax)", font: TBAppKitFont.sectionTitle)
        let sp = NSView()
        sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let hdr = NSStackView(views: [badge, title, sp, fmaxReadbackLabel])
        hdr.orientation = .horizontal
        hdr.alignment = .centerY
        hdr.spacing = 8
        stack.addArrangedSubview(hdr)
        hdr.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        stack.addArrangedSubview(fmaxCapLabel)
        stack.addArrangedSubview(fmaxErrLabel)

        fmaxRecBtn.bezelStyle = .rounded
        fmaxRecBtn.controlSize = .small
        fmaxRecBtn.target = self
        fmaxRecBtn.action = #selector(fmaxRecClicked)
        let mSp = NSView()
        mSp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let midRow = NSStackView(views: [fmaxSavedLabel, mSp, fmaxRecBtn, fmaxRecNoteLbl])
        midRow.orientation = .horizontal
        midRow.alignment = .centerY
        stack.addArrangedSubview(midRow)
        midRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        fmaxSlider = TBParameterSliderView(title: "频率上限", min: 4000, max: 5450, step: 50, unit: "MHz", tint: TBAppKitColor.indigo) { [weak self] val in
            self?.boostDraftMHz = Int(val.rounded())
            self?.updateUIState()
        }
        stack.addArrangedSubview(fmaxSlider)
        fmaxSlider.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        fmaxRestoreBtn.bezelStyle = .rounded
        fmaxRestoreBtn.target = self
        fmaxRestoreBtn.action = #selector(fmaxRestoreClicked)
        fmaxTestBtn.bezelStyle = .rounded
        fmaxTestBtn.target = self
        fmaxTestBtn.action = #selector(fmaxTestClicked)
        fmaxApplyBtn.bezelStyle = .rounded
        fmaxApplyBtn.bezelColor = .controlAccentColor
        fmaxApplyBtn.contentTintColor = .white
        fmaxApplyBtn.target = self
        fmaxApplyBtn.action = #selector(fmaxApplyClicked)

        let bSp = NSView()
        bSp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let btm = NSStackView(views: [fmaxRestoreBtn, bSp, fmaxTestBtn, fmaxApplyBtn])
        btm.orientation = .horizontal
        btm.alignment = .centerY
        btm.spacing = 8
        stack.addArrangedSubview(btm)
        btm.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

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

    private func makeDivider(in stack: NSStackView) -> NSView {
        let div = NSView()
        div.wantsLayer = true
        div.layer?.backgroundColor = TBAppKitColor.divider.cgColor
        div.translatesAutoresizingMaskIntoConstraints = false
        div.heightAnchor.constraint(equalToConstant: 1).isActive = true
        stack.addArrangedSubview(div)
        div.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        return div
    }

    // MARK: - Actions

    @objc private func biosSwitchChanged() {
        store.setBiosCoTakeover(biosSwitch.state == .on)
    }

    @objc private func cancelTrialClicked() {
        store.cancelTrialMode()
    }

    @objc private func confirmTrialClicked() {
        store.confirmTrialMode()
    }

    @objc private func coopSwitchChanged() {
        let enabled = (coopSwitch.state == .on)
        draftCoop.enabled = enabled
        store.setCooperativeEnabled(enabled, triggerHUD: true)
    }

    @objc private func coopRestoreClicked() {
        draftCoop = CooperativeConfig(enabled: draftCoop.enabled)
        isCoopDirty = true
        updateUIState()
    }

    @objc private func coopUndoClicked() {
        syncCoopFromStore()
        updateUIState()
    }

    @objc private func coopApplyClicked() {
        var toApply = draftCoop.clamped
        toApply.enabled = store.isCooperativeEnabled
        let submitted = draftCoop
        store.setCooperativeConfig(toApply, triggerHUD: true) { [weak self] in
            guard let self, draftCoop == submitted else { return }
            isCoopDirty = false
        }
    }

    @objc private func coModeChanged() {
        if coModeSegment.selectedSegment == 1 {
            draftTuning.ccdOffsets = .init(ccd0: draftTuning.coAll, ccd1: draftTuning.coAll)
        } else {
            draftTuning.useAllCoreCO(draftTuning.coAll)
        }
        isDirty = true
        updateUIState()
    }

    @objc private func smuRestoreClicked() {
        if let builtIn = ScenarioProfile.builtIns.first(where: { $0.id == store.activeProfile.id }),
           let defTuning = builtIn.cpuTuning {
            draftTuning = defTuning
            isDirty = true
            updateUIState()
        }
    }

    @objc private func smuUndoClicked() {
        syncDraftFromStore()
        updateUIState()
    }

    @objc private func smuApplyClicked() {
        let submitted = draftTuning
        store.applyCpuTuning(submitted) { [weak self] in
            guard let self, draftTuning == submitted else { return }
            isDirty = false
        }
    }

    @objc private func fmaxRecClicked() {
        if let mhz = store.activeProfile.boostRecommendation?.limitMHz {
            store.setCpuBoostLimit(mhz, profileID: store.activeProfile.id)
        }
    }

    @objc private func fmaxRestoreClicked() {
        store.setCpuBoostLimit(nil, profileID: store.activeProfile.id)
    }

    @objc private func fmaxTestClicked() {
        store.setCpuBoostLimit(boostDraftMHz, profileID: store.activeProfile.id, test: true)
    }

    @objc private func fmaxApplyClicked() {
        store.setCpuBoostLimit(boostDraftMHz, profileID: store.activeProfile.id)
    }

    // MARK: - Sync & Refresh

    private func syncDraftFromStore() {
        if let tuning = activeManagedTuning {
            draftTuning = tuning
        } else {
            draftTuning = ScenarioProfile.smart.cpuTuning!
        }
        isDirty = false
    }

    private func syncCoopFromStore() {
        draftCoop = store.cooperativeConfig.clamped
        isCoopDirty = false
    }

    private func reloadFromStore() {
        let curProf = store.snapshot.profileID
        let profileChanged = curProf != lastObservedProfileID
        if profileChanged {
            lastObservedProfileID = curProf
            syncDraftFromStore()
        } else if !isDirty {
            syncDraftFromStore()
        }

        let curBoost = store.activeProfile.cpuTuning?.boostLimitMHz
        if profileChanged || curBoost != lastObservedBoostLimitMHz {
            lastObservedBoostLimitMHz = curBoost
            boostDraftMHz = curBoost ?? defaultBoostDraft
        }

        if !isCoopDirty {
            draftCoop = store.cooperativeConfig.clamped
        } else {
            draftCoop.enabled = store.cooperativeConfig.enabled
        }

        updateUIState()
    }

    private func updateUIState() {
        if liveScrollGuard?.deferIfScrolling() == true { return }
        let snap = store.snapshot
        let profile = store.activeProfile
        let style = TBAppKitTheme.profileStyle(for: profile)

        boundProfilePill.update(text: "当前绑定档位：\(style.title)", icon: style.icon, color: style.accent)

        // BIOS takeover
        let bios = store.biosCoTakeover
        biosBadge.update(symbol: bios ? "lock.shield.fill" : "cpu.fill", color: bios ? TBAppKitColor.indigo : TBAppKitColor.textSecondary)
        biosPill.update(text: bios ? "已接管（软件不发 CO）" : "由软件控制 CO", color: bios ? TBAppKitColor.indigo : TBAppKitColor.green)
        biosCard.strokeColor = bios ? TBAppKitColor.indigo.withAlphaComponent(0.55) : TBAppKitColor.border
        biosSwitch.state = bios ? .on : .off
        biosSwitch.isEnabled = store.isConnected && snap.autoCoProbe.status != .running && snap.trialMode == nil

        // Trial mode
        if let trial = snap.trialMode {
            trialCard.isHidden = false
            trialTitleLabel.stringValue = "30 秒试运行 · \(TBAppKitTheme.coSummary(trial.candidate))"
            trialSubLabel.stringValue = "确认后保存到当前档位。试运行结束未确认时恢复 \(TBAppKitTheme.coSummary(trial.previous))。"
            activeTrialExpiresAt = trial.expiresAt
            updateTrialCountdown()
            reconcileTrialTimer(active: true)
        } else {
            trialCard.isHidden = true
            activeTrialExpiresAt = nil
            reconcileTrialTimer(active: false)
        }

        // SMU Notices
        rebuildSmuNotices()

        // Cooperative Card
        let coop = store.cooperativeStatus
        let regimeColor = TBAppKitTheme.cooperativeRegimeColor(coop.regime)
        let activePolicyColor = TBAppKitTheme.cooperativePolicyColor(draftCoop.policy)
        coopCard.strokeColor = coop.enabled ? activePolicyColor.withAlphaComponent(0.5) : TBAppKitColor.border
        coopRegimePill.update(text: coop.regime.displayName, icon: TBAppKitTheme.cooperativeRegimeIcon(coop.regime), color: regimeColor)
        coopSwitch.state = store.isCooperativeEnabled ? .on : .off
        coopSwitch.isEnabled = !coopControlsLocked

        for (p, pCard) in policyCards {
            pCard.update(selected: draftCoop.policy == p, enabled: !coopControlsLocked)
        }
        minStapmSlider.setValue(Double(draftCoop.minCpuStapmW))
        minStapmSlider.setEnabled(!coopControlsLocked)
        skinTempSlider.setValue(draftCoop.skinTempTargetC)
        skinTempSlider.setEnabled(!coopControlsLocked)
        coopFeedforwardSlider.setValue(Double(draftCoop.maxFanFeedforwardRPM), displayText: "+\(draftCoop.maxFanFeedforwardRPM) RPM")
        coopFeedforwardSlider.setEnabled(!coopControlsLocked)

        coopRestoreBtn.isEnabled = !coopControlsLocked
        coopUndoBtn.isHidden = !isCoopDirty
        if lastCoopApplyPolicy != draftCoop.policy {
            lastCoopApplyPolicy = draftCoop.policy
            coopApplyBtn.bezelColor = activePolicyColor
        }
        coopApplyBtn.isEnabled = !coopControlsLocked && isCoopDirty

        coopTelemRegimePill.update(text: coop.regime.displayName, icon: TBAppKitTheme.cooperativeRegimeIcon(coop.regime), color: regimeColor)
        TBAppKitTheme.setTextIfChanged(coopTelemReasonLbl, coop.reason)

        let stapmFlowText: String = {
            if let base = coop.baseCpuStapmW, let target = coop.targetCpuStapmW {
                let shift = TBAppKitTheme.signedInt(coop.cpuPowerShiftW)
                return "\(base)W → \(target)W (\(shift)W)"
            }
            return "—"
        }()
        let gpuPct = Int((coop.gpuThermalPressure * 100).rounded())
        let skinPct = Int((coop.skinThermalPressure * 100).rounded())
        tileStapmShift.update(value: stapmFlowText, color: coop.cpuPowerShiftW < 0 ? TBAppKitColor.orange : (coop.cpuPowerShiftW > 0 ? TBAppKitColor.green : TBAppKitColor.textPrimary))
        tileGpuPressure.update(value: "\(gpuPct)%", color: gpuPct >= 75 ? TBAppKitColor.red : (gpuPct >= 40 ? TBAppKitColor.orange : TBAppKitColor.cyan))
        tileSkinPressure.update(value: "\(skinPct)%", color: skinPct >= 75 ? TBAppKitColor.red : (skinPct >= 40 ? TBAppKitColor.orange : TBAppKitColor.teal))
        tileSmuCount.update(value: TBAppKitTheme.plainInt(coop.smuAdjustmentCount), color: TBAppKitColor.indigo)
        tileLastApply.update(value: coop.lastSmuApplyAt.map { Self.timeFormatter.string(from: $0) } ?? "—", color: TBAppKitColor.textSecondary)

        // SMU Parameters
        if profile.isFactoryAuto {
            smuLockedPill.isHidden = false
            smuCurrentLabel.isHidden = true
        } else if let limits = snap.cpuPowerLimits ?? snap.cpuTuning.map(CpuPowerLimits.init) {
            smuLockedPill.isHidden = true
            smuCurrentLabel.isHidden = false
            let curve = snap.cpuTuning.map(TBAppKitTheme.coSummary) ?? "CO 未确认"
            TBAppKitTheme.setTextIfChanged(smuCurrentLabel, "当前生效 \(limits.stapmW)/\(limits.slowW)/\(limits.fastW)W · \(limits.tctlC)°C · \(curve)")
        } else {
            smuLockedPill.isHidden = true
            smuCurrentLabel.isHidden = true
        }

        stapmSlider.setValue(Double(draftTuning.stapmW))
        slowSlider.setValue(Double(draftTuning.slowW))
        fastSlider.setValue(Double(draftTuning.fastW))
        tctlSlider.setValue(Double(draftTuning.tctlC))
        for s in [stapmSlider!, slowSlider!, fastSlider!, tctlSlider!] { s.setEnabled(!controlsLocked) }

        biosCoNoteLabel.isHidden = !bios
        coModeContainer.isHidden = bios
        if !bios {
            let isPerCcd = draftTuning.ccdOffsets != nil
            coModeSegment.selectedSegment = isPerCcd ? 1 : 0
            coModeSegment.isEnabled = !controlsLocked
            if let cap = snap.cpuTuningSupport?.perCcd {
                ccdCapLabel.isHidden = false
                TBAppKitTheme.setTextIfChanged(ccdCapLabel, "分 CCD \(capabilityLabel(cap))")
                ccdCapLabel.textColor = (cap == .unsupported) ? TBAppKitColor.orange : TBAppKitColor.textSecondary
            } else {
                ccdCapLabel.isHidden = true
            }
            coAllSlider.isHidden = isPerCcd
            ccdSlidersRow.isHidden = !isPerCcd
            coAllSlider.setValue(Double(draftTuning.coAll))
            coAllSlider.setEnabled(!controlsLocked)
            ccd0Slider.setValue(Double(draftTuning.ccdOffsets?.ccd0 ?? 0))
            ccd1Slider.setValue(Double(draftTuning.ccdOffsets?.ccd1 ?? 0))
            ccd0Slider.setEnabled(!controlsLocked)
            ccd1Slider.setEnabled(!controlsLocked)
        }

        let hasBuiltInDefault = ScenarioProfile.builtIns.contains(where: { $0.id == profile.id && $0.cpuTuning != nil })
        smuRestoreBtn.isHidden = !hasBuiltInDefault
        smuRestoreBtn.isEnabled = !controlsLocked
        smuUndoBtn.isHidden = !isDirty
        let trialModeNeeded = needsTrialMode
        if lastApplyButtonTrialState != trialModeNeeded {
            lastApplyButtonTrialState = trialModeNeeded
            if trialModeNeeded {
                smuApplyBtn.title = "试运行 30 秒"
                smuApplyBtn.bezelColor = TBAppKitColor.indigo
                smuApplyBtn.image = TBAppKitTheme.symbolImage("timer", pointSize: 11, weight: .semibold, color: .white)
            } else {
                smuApplyBtn.title = "应用并写入当前档位"
                smuApplyBtn.bezelColor = .controlAccentColor
                smuApplyBtn.image = TBAppKitTheme.symbolImage("checkmark.circle.fill", pointSize: 11, weight: .semibold, color: .white)
            }
        }
        smuApplyBtn.isEnabled = !controlsLocked

        // Fmax
        let saved = profile.cpuTuning?.boostLimitMHz
        let rec = profile.boostRecommendation
        let fStatus = snap.cpuBoost
        TBAppKitTheme.setTextIfChanged(fmaxReadbackLabel, fStatus?.capMHz.map { "固件读回 \($0) MHz" } ?? "")
        if let fCap = snap.cpuTuningSupport?.fmax {
            fmaxCapLabel.isHidden = false
            TBAppKitTheme.setTextIfChanged(fmaxCapLabel, capabilityLabel(fCap))
            fmaxCapLabel.textColor = (fCap == .unsupported) ? TBAppKitColor.orange : TBAppKitColor.textSecondary
        } else {
            fmaxCapLabel.isHidden = true
        }
        if let err = fStatus?.error {
            fmaxErrLabel.isHidden = false
            TBAppKitTheme.setTextIfChanged(fmaxErrLabel, "⚠ \(err)")
        } else {
            fmaxErrLabel.isHidden = true
        }
        TBAppKitTheme.setTextIfChanged(fmaxSavedLabel, saved.map { "档位已保存 \($0) MHz" } ?? "当前档位跟随固件上限")
        if let mhz = rec?.limitMHz {
            fmaxRecBtn.isHidden = false
            let recTitle = "采用建议 \(mhz) MHz"
            if fmaxRecBtn.title != recTitle { fmaxRecBtn.title = recTitle }
            fmaxRecBtn.isEnabled = !controlsLocked && fStatus != nil && !(saved == mhz && fStatus?.capMHz == mhz)
            fmaxRecNoteLbl.isHidden = true
        } else {
            fmaxRecBtn.isHidden = true
            fmaxRecNoteLbl.isHidden = !(rec == .firmware && saved != nil)
        }
        fmaxSlider.setValue(Double(boostDraftMHz))
        fmaxSlider.setEnabled(!controlsLocked && fStatus != nil)
        let fLocked = controlsLocked || fStatus == nil
        fmaxRestoreBtn.isEnabled = !fLocked && !(saved == nil && fStatus?.originalMHz == nil && fStatus?.error == nil)
        fmaxTestBtn.isEnabled = !fLocked && boostDraftMHz != saved
        fmaxApplyBtn.isEnabled = !fLocked

        // Auto-CO Wizard
        autoCoWizard.update(store: store)
    }

    private func rebuildSmuNotices() {
        let support = store.snapshot.cpuTuningSupport
        var items: [(String, String?)] = []
        if let error = support?.limitsError { items.append(("功耗与温度墙设置失败", error)) }
        if let offset = support?.allCoreFallbackCO {
            items.append(("分 CCD 降级为全核 CO \(offset)", support?.curveError))
        } else if let error = support?.curveError {
            items.append(("Curve Optimizer 设置失败", error))
        }
        if support?.limitsError == nil, support?.curveError == nil, let error = store.snapshot.cpuTuningError {
            items.append(("CPU 调优状态", error))
        }

        let key = items.map { "\($0.0)|\($0.1 ?? "")" }.joined(separator: ";;")
        if key == lastSmuNoticesKey { return }
        lastSmuNoticesKey = key

        for sub in smuNoticesStack.arrangedSubviews {
            smuNoticesStack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }

        smuNoticesStack.isHidden = items.isEmpty
        for (title, detail) in items {
            let notice = TBCardView(cornerRadius: TBAppKitRadius.card, fillColor: TBAppKitColor.orange.withAlphaComponent(0.08))
            notice.strokeColor = TBAppKitColor.orange.withAlphaComponent(0.45)
            let st = NSStackView()
            st.orientation = .vertical
            st.alignment = .leading
            st.spacing = 4
            st.translatesAutoresizingMaskIntoConstraints = false
            notice.addSubview(st)
            NSLayoutConstraint.activate([
                st.leadingAnchor.constraint(equalTo: notice.leadingAnchor, constant: TBAppKitSpacing.cardPadding),
                st.trailingAnchor.constraint(equalTo: notice.trailingAnchor, constant: -TBAppKitSpacing.cardPadding),
                st.topAnchor.constraint(equalTo: notice.topAnchor, constant: TBAppKitSpacing.cardPadding),
                st.bottomAnchor.constraint(equalTo: notice.bottomAnchor, constant: -TBAppKitSpacing.cardPadding),
            ])
            let icon = NSImageView(image: TBAppKitTheme.symbolImage("exclamationmark.triangle.fill", pointSize: 12, weight: .semibold, color: TBAppKitColor.orange) ?? NSImage())
            let tLbl = TBAppKitTheme.makeLabel(title, font: TBAppKitFont.body, color: TBAppKitColor.orange)
            let top = NSStackView(views: [icon, tLbl])
            top.orientation = .horizontal
            top.spacing = 6
            st.addArrangedSubview(top)
            if let detail {
                let dLbl = TBAppKitTheme.makeLabel(detail, font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary)
                dLbl.maximumNumberOfLines = 0
                dLbl.lineBreakMode = .byWordWrapping
                dLbl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                st.addArrangedSubview(dLbl)
            }
            smuNoticesStack.addArrangedSubview(notice)
            notice.widthAnchor.constraint(equalTo: smuNoticesStack.widthAnchor).isActive = true
        }
    }

    private func reconcileTrialTimer(active: Bool) {
        if active {
            if trialTimer == nil {
                let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.updateTrialCountdown()
                    }
                }
                RunLoop.main.add(t, forMode: .common)
                trialTimer = t
            }
        } else {
            trialTimer?.invalidate()
            trialTimer = nil
        }
    }

    private func updateTrialCountdown() {
        guard let exp = activeTrialExpiresAt else { return }
        let remaining = max(0, exp.timeIntervalSinceNow)
        let progress = remaining / TrialModeState.duration
        trialRingView.progress = CGFloat(progress)
        trialSecondsLabel.stringValue = "\(Int(ceil(remaining)))s"
    }

    private func capabilityLabel(_ capability: SmuCapability) -> String {
        switch capability {
        case .unknown: "待固件验证"
        case .readable: "已读回 · 待验证写入"
        case .verified: "已验证写入"
        case .unsupported: "当前固件不支持"
        }
    }

    private func refreshAppearance() {
        rootView.effectiveAppearance.performAsCurrentDrawingAppearance {
            rootView.layer?.backgroundColor = TBAppKitColor.canvas.cgColor
            scrollView.backgroundColor = TBAppKitColor.canvas
        }
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss"
        return f
    }()
}

// MARK: - Cooperative Policy Cards, Mini Tiles & Countdown Ring

private final class TBCoopPolicyPickCardView: TBCardView {
    private let policy: CooperativePolicy
    private let color: NSColor
    private let badgeView: TBIconBadgeView
    private let checkIcon = NSImageView()
    private let onTap: () -> Void
    private var isCardEnabled: Bool = true
    private var lastSelected: Bool?
    private var lastEnabled: Bool?

    init(policy: CooperativePolicy, onTap: @escaping () -> Void) {
        self.policy = policy
        self.color = TBAppKitTheme.cooperativePolicyColor(policy)
        self.onTap = onTap
        self.badgeView = TBIconBadgeView(symbol: TBAppKitTheme.cooperativePolicyIcon(policy), color: color, size: 24, cornerRadius: 7, iconSize: 12)
        super.init(cornerRadius: TBAppKitRadius.nested)

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TBAppKitSpacing.compactCardPadding),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -TBAppKitSpacing.compactCardPadding),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: TBAppKitSpacing.compactCardPadding),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -TBAppKitSpacing.compactCardPadding),
        ])

        let title = TBAppKitTheme.makeLabel(policy.displayName, font: NSFont.systemFont(ofSize: 12.5, weight: .semibold))
        checkIcon.image = TBAppKitTheme.symbolImage("checkmark.circle.fill", pointSize: 13, weight: .semibold, color: color)
        let sp = NSView()
        sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let top = NSStackView(views: [badgeView, title, sp, checkIcon])
        top.orientation = .horizontal
        top.alignment = .centerY
        top.spacing = 6
        stack.addArrangedSubview(top)
        top.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let summary = TBAppKitTheme.makeLabel(policy.summary, font: NSFont.systemFont(ofSize: 10.5), color: TBAppKitColor.textSecondary)
        summary.maximumNumberOfLines = 0
        summary.lineBreakMode = .byWordWrapping
        summary.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        stack.addArrangedSubview(summary)
    }

    func update(selected: Bool, enabled: Bool) {
        if lastSelected == selected && lastEnabled == enabled { return }
        lastSelected = selected
        lastEnabled = enabled
        self.isCardEnabled = enabled
        checkIcon.isHidden = !selected
        strokeColor = selected ? color.withAlphaComponent(0.55) : TBAppKitColor.border
        strokeWidth = selected ? 1.25 : 0.75
        fillColor = selected ? color.withAlphaComponent(0.10) : TBAppKitColor.card
        alphaValue = enabled ? 1.0 : 0.55
    }

    override func mouseDown(with event: NSEvent) {
        if isCardEnabled { onTap() }
    }
}

private final class TBCoopMiniTileView: TBCardView {
    private let valueLabel = TBAppKitTheme.makeLabel("—", font: TBAppKitFont.monoDigits11)

    init(title: String) {
        super.init(cornerRadius: TBAppKitRadius.chip)
        let lbl = TBAppKitTheme.makeLabel(title, font: NSFont.systemFont(ofSize: 10), color: TBAppKitColor.textSecondary)
        let col = NSStackView(views: [lbl, valueLabel])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 2
        col.translatesAutoresizingMaskIntoConstraints = false
        addSubview(col)
        NSLayoutConstraint.activate([
            col.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            col.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            col.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            col.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
        ])
    }

    func update(value: String, color: NSColor) {
        TBAppKitTheme.setTextIfChanged(valueLabel, value)
        valueLabel.textColor = color
    }
}

private final class TBCircularCountdownRingView: TBBitmapCanvasView {
    var progress: CGFloat = 1.0 {
        didSet {
            if abs(progress - oldValue) > 0.001 { needsDisplay = true }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
    }

    override func renderBitmap(in ctx: CGContext, bounds: CGRect) {
        let lineW: CGFloat = 4.5
        let radius = min(bounds.width, bounds.height) / 2 - lineW
        let center = CGPoint(x: bounds.midX, y: bounds.midY)

        ctx.setLineWidth(lineW)
        ctx.setStrokeColor(TBAppKitColor.indigo.withAlphaComponent(0.18).cgColor)
        ctx.strokeEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))

        let startAngle = CGFloat.pi / 2
        let endAngle = startAngle - CGFloat.pi * 2 * min(1, max(0, progress))
        ctx.setStrokeColor(TBAppKitColor.indigo.cgColor)
        ctx.setLineCap(.round)
        ctx.addArc(center: center, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: true)
        ctx.strokePath()
    }
}
