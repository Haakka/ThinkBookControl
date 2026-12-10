import AppKit
import ThinkBookShared

@MainActor
final class FanStudioViewController: NSViewController {
    private let store: ControlCenterStore

    private var selectedProfileID: String = ScenarioProfile.smart.id
    private var draftCpuCurve: [FanCurvePoint] = ScenarioProfile.smart.cpuCurve
    private var draftGpuCurve: [FanCurvePoint] = ScenarioProfile.smart.gpuCurve
    private var draftSmoothing: FanSmoothingConfig = ScenarioProfile.smart.smoothing
    private var draftMaxFeedforwardRPM: Double = Double(CooperativeConfig().maxFanFeedforwardRPM)
    private var isDirty: Bool = false
    private var isFeedforwardDirty: Bool = false
    private var seeded: Bool = false
    private var lastProfilesRenderKey: String = ""

    private let rootView = TBAppearanceRootView()
    private let scrollView = NSScrollView()
    private let contentDocView = TBFlippedView()
    private var liveScrollGuard: TBLiveScrollGuard?

    // Header
    private let dirtyPill = TBStatusPillView(text: "有未保存修改", color: TBAppKitColor.orange)
    private let saveAndApplyButton = NSButton(title: "保存并应用", target: nil, action: nil)

    // Quick Manual Override card
    private let quickOverrideCard = TBQuickFanOverrideCardView()

    // Profile selector card
    private let profileSubtitleLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary)
    private let discardButton = NSButton(title: "放弃更改", target: nil, action: nil)
    private let saveOnlyButton = NSButton(title: "仅保存曲线", target: nil, action: nil)
    private let profilesWrapStack = NSStackView()
    private let newProfileButton = NSButton(title: "新建自定义", target: nil, action: nil)
    private let copyProfileButton = NSButton(title: "复制当前", target: nil, action: nil)
    private let renameProfileButton = NSButton(title: "重命名", target: nil, action: nil)
    private let deleteProfileButton = NSButton(title: "删除", target: nil, action: nil)
    private let restoreDefaultButton = NSButton(title: "恢复预设默认", target: nil, action: nil)

    // Curve Editor Card
    private let curveSubtitleLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary)
    private let curveEditorView = TBFanCurveEditorView()
    private let curveInvalidLabel = TBAppKitTheme.makeLabel(
        "当前曲线或平滑参数超出安全校验范围（需至少 2 个严格递增温度节点）",
        font: NSFont.systemFont(ofSize: 11.5),
        color: .systemRed
    )

    // Smoothing Sliders
    private var hysteresisSlider: TBParameterSliderView!
    private var fallDelaySlider: TBParameterSliderView!
    private var rampUpSlider: TBParameterSliderView!
    private var rampDownSlider: TBParameterSliderView!
    private var sharedDeltaSlider: TBParameterSliderView!
    private var emergencyTempSlider: TBParameterSliderView!
    private let cpuFanSegment = NSSegmentedControl(labels: ["Fan 1 (通道 0)", "Fan 2 (通道 1)"], trackingMode: .selectOne, target: nil, action: nil)

    // Cooperative feedforward
    private let coopBoxCard = TBCardView(cornerRadius: TBAppKitRadius.nested)
    private let coopPill = TBStatusPillView(text: "协作未开启", icon: "circle.slash", color: TBAppKitColor.textSecondary)
    private let applyFeedforwardButton = NSButton(title: "应用前馈上限", target: nil, action: nil)
    private var feedforwardSlider: TBParameterSliderView!
    private let liveFeedforwardLabel = TBAppKitTheme.makeLabel("F1 +0 / F2 +0 RPM", font: TBAppKitFont.monoDigits11)
    private let effectiveDeltaLabel = TBAppKitTheme.makeLabel("600 RPM", font: TBAppKitFont.monoDigits11)
    private let coopReasonLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary, alignment: .right)

    private var selectedProfile: ScenarioProfile {
        store.managedProfiles.first(where: { $0.id == selectedProfileID })
            ?? store.managedProfiles.first
            ?? .smart
    }

    private var isCustomSelected: Bool {
        !ScenarioProfile.builtIns.contains(where: { $0.id == selectedProfile.id })
    }

    private var fanLimits: FanLimits {
        store.fanLimits ?? .reference
    }

    private var isDraftValid: Bool {
        ScenarioProfile.isValidCurve(draftCpuCurve)
            && ScenarioProfile.isValidCurve(draftGpuCurve)
            && draftSmoothing.isValid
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
    }

    private func seedIfNeeded() {
        guard !seeded else { return }
        seeded = true
        let initial = store.activeProfile.isFactoryAuto ? ScenarioProfile.smart.id : store.activeProfile.id
        loadProfileDraft(id: initial)
        draftMaxFeedforwardRPM = Double(store.cooperativeConfig.maxFanFeedforwardRPM)
        isFeedforwardDirty = false
    }

    // MARK: - Build UI

    private func buildUI() {
        TBAppKitTheme.configureSmoothScrollView(scrollView, documentView: contentDocView)
        view.addSubview(scrollView)
        liveScrollGuard = TBLiveScrollGuard(scrollView: scrollView) { [weak self] in
            self?.reloadFromStore()
        }

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            contentDocView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
        ])

        let pageStack = NSStackView()
        pageStack.orientation = .vertical
        pageStack.alignment = .leading
        pageStack.spacing = TBAppKitSpacing.section
        pageStack.translatesAutoresizingMaskIntoConstraints = false
        contentDocView.addSubview(pageStack)

        NSLayoutConstraint.activate([
            pageStack.leadingAnchor.constraint(equalTo: contentDocView.leadingAnchor, constant: TBAppKitSpacing.page),
            pageStack.trailingAnchor.constraint(equalTo: contentDocView.trailingAnchor, constant: -TBAppKitSpacing.page),
            pageStack.topAnchor.constraint(equalTo: contentDocView.topAnchor, constant: TBAppKitSpacing.page),
            pageStack.bottomAnchor.constraint(equalTo: contentDocView.bottomAnchor, constant: -TBAppKitSpacing.page),
        ])

        // 1. Header
        let headerRow = buildHeader()
        pageStack.addArrangedSubview(headerRow)
        headerRow.widthAnchor.constraint(equalTo: pageStack.widthAnchor).isActive = true

        // 2. Quick Manual Override
        quickOverrideCard.onApplyManual = { [weak self] f1, f2, secs in
            self?.store.setManualFan(fan1: f1, fan2: f2, seconds: secs)
        }
        quickOverrideCard.onClearManual = { [weak self] in
            self?.store.clearManualFan()
        }
        pageStack.addArrangedSubview(quickOverrideCard)
        quickOverrideCard.widthAnchor.constraint(equalTo: pageStack.widthAnchor).isActive = true

        // 3. Profile Selector Card
        let profCard = buildProfileSelectorCard()
        pageStack.addArrangedSubview(profCard)
        profCard.widthAnchor.constraint(equalTo: pageStack.widthAnchor).isActive = true

        // 4. Dual Curve Editor Card
        let curveCard = buildCurveEditorCard()
        pageStack.addArrangedSubview(curveCard)
        curveCard.widthAnchor.constraint(equalTo: pageStack.widthAnchor).isActive = true

        // 5. Smoothing & Cooperative Card
        let smoothCard = buildSmoothingCard()
        pageStack.addArrangedSubview(smoothCard)
        smoothCard.widthAnchor.constraint(equalTo: pageStack.widthAnchor).isActive = true

        // 6. Thermal Fuse Guardrails
        let guardCard = buildGuardrailCard()
        pageStack.addArrangedSubview(guardCard)
        guardCard.widthAnchor.constraint(equalTo: pageStack.widthAnchor).isActive = true
    }

    private func buildHeader() -> NSStackView {
        let titleLbl = TBAppKitTheme.makeLabel("风扇曲线工坊", font: TBAppKitFont.pageTitle)
        let subLbl = TBAppKitTheme.makeLabel("双风扇独立插值曲线 · 平滑斜率限制 · CPU+GPU 协作前馈 · 自定义场景管理", font: TBAppKitFont.pageSubtitle, color: TBAppKitColor.textSecondary)
        let leftCol = NSStackView(views: [titleLbl, subLbl])
        leftCol.orientation = .vertical
        leftCol.alignment = .leading
        leftCol.spacing = 2

        dirtyPill.isHidden = true

        saveAndApplyButton.bezelStyle = .rounded
        saveAndApplyButton.keyEquivalent = "\r"
        saveAndApplyButton.contentTintColor = .white
        saveAndApplyButton.bezelColor = .controlAccentColor
        saveAndApplyButton.image = TBAppKitTheme.symbolImage("checkmark.circle.fill", pointSize: 12, weight: .semibold, color: .white)
        saveAndApplyButton.imagePosition = .imageLeading
        saveAndApplyButton.target = self
        saveAndApplyButton.action = #selector(saveAndApplyClicked)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let row = NSStackView(views: [leftCol, spacer, dirtyPill, saveAndApplyButton])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = TBAppKitSpacing.controlGap
        row.translatesAutoresizingMaskIntoConstraints = false
        return row
    }

    private func buildProfileSelectorCard() -> TBCardView {
        let card = TBCardView(cornerRadius: TBAppKitRadius.card)
        let stack = makeCardStack(inside: card)

        let badge = TBIconBadgeView(symbol: "square.stack.3d.up", color: TBAppKitColor.cpuAccent, size: 26, cornerRadius: 7)
        let titleLbl = TBAppKitTheme.makeLabel("场景档位选择", font: TBAppKitFont.sectionTitle)
        let titleCol = NSStackView(views: [titleLbl, profileSubtitleLabel])
        titleCol.orientation = .vertical
        titleCol.alignment = .leading
        titleCol.spacing = 1

        discardButton.bezelStyle = .rounded
        discardButton.controlSize = .regular
        discardButton.target = self
        discardButton.action = #selector(discardClicked)

        saveOnlyButton.bezelStyle = .rounded
        saveOnlyButton.controlSize = .regular
        saveOnlyButton.image = TBAppKitTheme.symbolImage("square.and.arrow.down", pointSize: 11, weight: .semibold)
        saveOnlyButton.imagePosition = .imageLeading
        saveOnlyButton.target = self
        saveOnlyButton.action = #selector(saveOnlyClicked)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let header = NSStackView(views: [badge, titleCol, spacer, discardButton, saveOnlyButton])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 8
        stack.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        profilesWrapStack.orientation = .vertical
        profilesWrapStack.alignment = .leading
        profilesWrapStack.spacing = 8
        profilesWrapStack.translatesAutoresizingMaskIntoConstraints = false
        profilesWrapStack.setClippingResistancePriority(.required, for: .horizontal)
        profilesWrapStack.setClippingResistancePriority(.required, for: .vertical)
        stack.addArrangedSubview(profilesWrapStack)
        profilesWrapStack.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        stack.addArrangedSubview(makeDivider(in: stack))

        for (btn, img, action) in [
            (newProfileButton, "plus", #selector(newProfileClicked)),
            (copyProfileButton, "doc.on.doc", #selector(copyProfileClicked)),
            (renameProfileButton, "pencil", #selector(renameProfileClicked)),
            (deleteProfileButton, "trash", #selector(deleteProfileClicked)),
            (restoreDefaultButton, "arrow.counterclockwise", #selector(restoreDefaultsClicked)),
        ] as [(NSButton, String, Selector)] {
            btn.bezelStyle = .rounded
            btn.controlSize = .regular
            btn.image = TBAppKitTheme.symbolImage(img, pointSize: 11, weight: .semibold)
            btn.imagePosition = .imageLeading
            btn.target = self
            btn.action = action
        }
        deleteProfileButton.contentTintColor = .systemRed

        let actionSp = NSView()
        actionSp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let actionRow = NSStackView(views: [newProfileButton, copyProfileButton, renameProfileButton, deleteProfileButton, actionSp, restoreDefaultButton])
        actionRow.orientation = .horizontal
        actionRow.alignment = .centerY
        actionRow.spacing = TBAppKitSpacing.controlGap
        stack.addArrangedSubview(actionRow)
        actionRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        return card
    }

    private func buildCurveEditorCard() -> TBCardView {
        let card = TBCardView(cornerRadius: TBAppKitRadius.card)
        let stack = makeCardStack(inside: card)

        let badge = TBIconBadgeView(symbol: "waveform.path.ecg", color: TBAppKitColor.orange, size: 26, cornerRadius: 7)
        let titleLbl = TBAppKitTheme.makeLabel("双通道温控曲线编辑器", font: TBAppKitFont.sectionTitle)
        let titleCol = NSStackView(views: [titleLbl, curveSubtitleLabel])
        titleCol.orientation = .vertical
        titleCol.alignment = .leading
        titleCol.spacing = 1

        let header = NSStackView(views: [badge, titleCol])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 8
        stack.addArrangedSubview(header)

        curveEditorView.onCurvesChanged = { [weak self] cpu, gpu in
            guard let self else { return }
            self.draftCpuCurve = cpu
            self.draftGpuCurve = gpu
            self.isDirty = true
            self.updateUIState()
        }
        stack.addArrangedSubview(curveEditorView)
        curveEditorView.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        curveInvalidLabel.isHidden = true
        stack.addArrangedSubview(curveInvalidLabel)
        return card
    }

    private func buildSmoothingCard() -> TBCardView {
        let card = TBCardView(cornerRadius: TBAppKitRadius.card)
        let stack = makeCardStack(inside: card)

        let badge = TBIconBadgeView(symbol: "waveform.path", color: TBAppKitColor.blue, size: 26, cornerRadius: 7)
        let titleLbl = TBAppKitTheme.makeLabel("闭环平滑、双扇联动与协作前馈", font: TBAppKitFont.sectionTitle)
        let subLbl = TBAppKitTheme.makeLabel("ThermalController 实时状态机参数", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary)
        let titleCol = NSStackView(views: [titleLbl, subLbl])
        titleCol.orientation = .vertical
        titleCol.alignment = .leading
        titleCol.spacing = 1
        let header = NSStackView(views: [badge, titleCol])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 8
        stack.addArrangedSubview(header)

        hysteresisSlider = TBParameterSliderView(title: "滞回温差 (hysteresisC)", min: 0, max: 15, step: 1, unit: "°C") { [weak self] val in
            self?.draftSmoothing.hysteresisC = val
            self?.markDirty()
        }
        fallDelaySlider = TBParameterSliderView(title: "降速延时 (fallDelaySec)", min: 0, max: 60, step: 1, unit: "s") { [weak self] val in
            self?.draftSmoothing.fallDelaySec = val
            self?.markDirty()
        }
        rampUpSlider = TBParameterSliderView(title: "升速斜率 (maxRampUp)", min: 100, max: 2000, step: 50, unit: "RPM/s") { [weak self] val in
            self?.draftSmoothing.maxRampUpRPMPerSec = val
            self?.markDirty()
        }
        rampDownSlider = TBParameterSliderView(title: "降速斜率 (maxRampDown)", min: 50, max: 1000, step: 25, unit: "RPM/s") { [weak self] val in
            self?.draftSmoothing.maxRampDownRPMPerSec = val
            self?.markDirty()
        }
        sharedDeltaSlider = TBParameterSliderView(title: "共享热管最大转速差", min: 0, max: 2000, step: 100, unit: "RPM") { [weak self] val in
            self?.draftSmoothing.sharedHeatsinkDeltaRPM = Int(val.rounded())
            self?.markDirty()
        }
        emergencyTempSlider = TBParameterSliderView(title: "紧急拉满温度阈值", min: 80, max: 96, step: 1, unit: "°C") { [weak self] val in
            self?.draftSmoothing.emergencyTempC = val
            self?.markDirty()
        }

        for pair in [(hysteresisSlider!, fallDelaySlider!), (rampUpSlider!, rampDownSlider!), (sharedDeltaSlider!, emergencyTempSlider!)] {
            let row = NSStackView(views: [pair.0, pair.1])
            row.orientation = .horizontal
            row.distribution = .fillEqually
            row.spacing = 18
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        stack.addArrangedSubview(makeDivider(in: stack))

        let fanIdxLabel = TBAppKitTheme.makeLabel("CPU 主控风扇索引 (cpuFanIndex)", font: NSFont.systemFont(ofSize: 12, weight: .medium))
        cpuFanSegment.segmentStyle = .rounded
        cpuFanSegment.controlSize = .small
        cpuFanSegment.target = self
        cpuFanSegment.action = #selector(cpuFanIndexChanged)
        cpuFanSegment.widthAnchor.constraint(equalToConstant: 240).isActive = true
        let sp = NSView()
        sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let fanIdxRow = NSStackView(views: [fanIdxLabel, sp, cpuFanSegment])
        fanIdxRow.orientation = .horizontal
        fanIdxRow.alignment = .centerY
        stack.addArrangedSubview(fanIdxRow)
        fanIdxRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        stack.addArrangedSubview(makeDivider(in: stack))

        // Cooperative feedforward nested box
        let coopStack = NSStackView()
        coopStack.orientation = .vertical
        coopStack.alignment = .leading
        coopStack.spacing = 10
        coopStack.translatesAutoresizingMaskIntoConstraints = false
        coopBoxCard.addSubview(coopStack)
        NSLayoutConstraint.activate([
            coopStack.leadingAnchor.constraint(equalTo: coopBoxCard.leadingAnchor, constant: TBAppKitSpacing.compactCardPadding),
            coopStack.trailingAnchor.constraint(equalTo: coopBoxCard.trailingAnchor, constant: -TBAppKitSpacing.compactCardPadding),
            coopStack.topAnchor.constraint(equalTo: coopBoxCard.topAnchor, constant: TBAppKitSpacing.compactCardPadding),
            coopStack.bottomAnchor.constraint(equalTo: coopBoxCard.bottomAnchor, constant: -TBAppKitSpacing.compactCardPadding),
        ])

        let coopIcon = NSImageView(image: TBAppKitTheme.symbolImage("arrow.triangle.2.circlepath", pointSize: 12, weight: .semibold, color: TBAppKitColor.textPrimary) ?? NSImage())
        let coopTitle = TBAppKitTheme.makeLabel("CPU+GPU 协作前馈", font: NSFont.systemFont(ofSize: 12.5, weight: .semibold))

        applyFeedforwardButton.bezelStyle = .rounded
        applyFeedforwardButton.controlSize = .small
        applyFeedforwardButton.bezelColor = TBAppKitColor.indigo
        applyFeedforwardButton.contentTintColor = .white
        applyFeedforwardButton.target = self
        applyFeedforwardButton.action = #selector(applyFeedforwardClicked)

        let coopSp = NSView()
        coopSp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let coopTop = NSStackView(views: [coopIcon, coopTitle, coopPill, coopSp, applyFeedforwardButton])
        coopTop.orientation = .horizontal
        coopTop.alignment = .centerY
        coopTop.spacing = 8
        coopStack.addArrangedSubview(coopTop)
        coopTop.widthAnchor.constraint(equalTo: coopStack.widthAnchor).isActive = true

        feedforwardSlider = TBParameterSliderView(title: "最大热导前馈转速上限 (maxFanFeedforwardRPM)", min: 0, max: 1200, step: 50, unit: "RPM") { [weak self] val in
            self?.draftMaxFeedforwardRPM = val
            self?.isFeedforwardDirty = true
            self?.updateUIState()
        }
        coopStack.addArrangedSubview(feedforwardSlider)
        feedforwardSlider.widthAnchor.constraint(equalTo: coopStack.widthAnchor).isActive = true

        let fTitle = TBAppKitTheme.makeLabel("实时前馈增量", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary)
        let dTitle = TBAppKitTheme.makeLabel("有效共享热管差", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary)
        let infoSp = NSView()
        infoSp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let infoRow = NSStackView(views: [fTitle, liveFeedforwardLabel, TBAppKitTheme.makeLabel("·", font: TBAppKitFont.caption, color: TBAppKitColor.textTertiary), dTitle, effectiveDeltaLabel, infoSp, coopReasonLabel])
        infoRow.orientation = .horizontal
        infoRow.alignment = .centerY
        infoRow.spacing = 6
        coopStack.addArrangedSubview(infoRow)
        infoRow.widthAnchor.constraint(equalTo: coopStack.widthAnchor).isActive = true

        stack.addArrangedSubview(coopBoxCard)
        coopBoxCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        return card
    }

    private func buildGuardrailCard() -> TBCardView {
        let card = TBCardView(cornerRadius: TBAppKitRadius.card)
        card.strokeColor = TBAppKitColor.orange.withAlphaComponent(0.32)
        let stack = makeCardStack(inside: card)

        let badge = TBIconBadgeView(symbol: "shield.checkered", color: TBAppKitColor.orange, size: 26, cornerRadius: 7)
        let titleLbl = TBAppKitTheme.makeLabel("守护进程不可绕过安全护栏（与 UI 存活无关）", font: TBAppKitFont.sectionTitle)
        let header = NSStackView(views: [badge, titleLbl])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 8
        stack.addArrangedSubview(header)

        for text in [
            "手动定速高温熔断：EC CPU ≥ 92°C 或 GPU ≥ 88°C 时，强制覆盖手动转速并拉升至 ≥90% 最大转速。",
            "极温直通拉满：CPU ≥ 96°C 或 GPU ≥ 94°C（或低于曲线紧急阈值）时，绕过斜率限制直接下发 5500 RPM。",
            "失速锁死与内核看门狗：实测转速持续 5 秒低于目标 800 RPM 以上自动锁定故障并交还 EC；ThinkBookFan.kext 每 5 秒无续约自动释放控制权。",
        ] {
            let bullet = TBAppKitTheme.makeLabel("•", font: TBAppKitFont.body, color: TBAppKitColor.orange)
            let msg = TBAppKitTheme.makeLabel(text, font: NSFont.systemFont(ofSize: 11.5), color: TBAppKitColor.textSecondary)
            msg.maximumNumberOfLines = 0
            msg.lineBreakMode = .byWordWrapping
            msg.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let row = NSStackView(views: [bullet, msg])
            row.orientation = .horizontal
            row.alignment = .top
            row.spacing = 6
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return card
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

    private func markDirty() {
        isDirty = true
        updateUIState()
    }

    // MARK: - Actions

    @objc private func saveAndApplyClicked() {
        saveDraftToDaemon(andActivate: true)
    }

    @objc private func saveOnlyClicked() {
        saveDraftToDaemon(andActivate: false)
    }

    @objc private func discardClicked() {
        loadProfileDraft(id: selectedProfile.id)
    }

    @objc private func cpuFanIndexChanged() {
        draftSmoothing.cpuFanIndex = cpuFanSegment.selectedSegment
        markDirty()
    }

    @objc private func applyFeedforwardClicked() {
        var next = store.cooperativeConfig
        next.maxFanFeedforwardRPM = Int(draftMaxFeedforwardRPM.rounded())
        let submitted = draftMaxFeedforwardRPM
        store.setCooperativeConfig(next.clamped, triggerHUD: true) { [weak self] in
            guard let self, draftMaxFeedforwardRPM == submitted else { return }
            isFeedforwardDirty = false
        }
    }

    @objc private func newProfileClicked() {
        promptProfileName(
            title: "新建自定义场景档位",
            subtitle: "将基于「\(TBAppKitTheme.profileStyle(for: selectedProfile).title)」当前的双风扇曲线、平滑策略与功耗配置生成可管理档位。",
            initial: "",
            confirmTitle: "创建并保存"
        ) { [weak self] name in
            self?.createCustomProfile(named: name)
        }
    }

    @objc private func copyProfileClicked() {
        let title = TBAppKitTheme.profileStyle(for: selectedProfile).title
        promptProfileName(
            title: "新建自定义场景档位",
            subtitle: "将基于「\(title)」当前的双风扇曲线、平滑策略与功耗配置生成可管理档位。",
            initial: "\(title) 副本",
            confirmTitle: "创建并保存"
        ) { [weak self] name in
            self?.createCustomProfile(named: name)
        }
    }

    @objc private func renameProfileClicked() {
        promptProfileName(
            title: "重命名自定义档位",
            subtitle: "更新显示名称（保留内部 ID：\(selectedProfile.id)）。",
            initial: selectedProfile.name,
            confirmTitle: "保存名称"
        ) { [weak self] name in
            self?.renameSelectedCustomProfile(to: name)
        }
    }

    @objc private func deleteProfileClicked() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "删除自定义档位「\(selectedProfile.name)」？"
        alert.informativeText = "若该档位当前正处于激活状态，守护进程会自动切回「智能」模式。"
        alert.addButton(withTitle: "删除")
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn {
            let idToDelete = selectedProfile.id
            store.deleteCustomProfile(idToDelete)
            loadProfileDraft(id: ScenarioProfile.smart.id)
        }
    }

    @objc private func restoreDefaultsClicked() {
        guard let builtIn = ScenarioProfile.builtIns.first(where: { $0.id == selectedProfile.id }) else { return }
        draftCpuCurve = builtIn.cpuCurve
        draftGpuCurve = builtIn.gpuCurve
        draftSmoothing = builtIn.smoothing
        isDirty = true
        saveDraftToDaemon(andActivate: false)
    }

    private func promptProfileName(title: String, subtitle: String, initial: String, confirmTitle: String, onConfirm: @escaping (String) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = subtitle
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = "输入场景名称（如：夜间编译、静音游戏）"
        field.stringValue = initial
        alert.accessoryView = field
        alert.addButton(withTitle: confirmTitle)
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = field
        if alert.runModal() == .alertFirstButtonReturn {
            let trimmed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                onConfirm(trimmed)
            }
        }
    }

    private func loadProfileDraft(id: String) {
        let profile = store.managedProfiles.first(where: { $0.id == id })
            ?? store.managedProfiles.first
            ?? .smart
        selectedProfileID = profile.id
        draftCpuCurve = profile.cpuCurve
        draftGpuCurve = profile.gpuCurve
        draftSmoothing = profile.smoothing
        isDirty = false
        updateUIState()
    }

    private func saveDraftToDaemon(andActivate: Bool) {
        let profileID = selectedProfile.id
        let cpu = draftCpuCurve
        let gpu = draftGpuCurve
        let smoothing = draftSmoothing
        store.updateProfileCurve(profileID: profileID, cpuCurve: cpu, gpuCurve: gpu,
                                 smoothing: smoothing, activate: andActivate) { [weak self] in
            guard let self, selectedProfileID == profileID, draftCpuCurve == cpu,
                  draftGpuCurve == gpu, draftSmoothing == smoothing else { return }
            isDirty = false
        }
    }

    private func createCustomProfile(named name: String) {
        let slugBase = name.unicodeScalars.compactMap { scalar -> Character? in
            let v = scalar.value
            if (48...57).contains(v) || (65...90).contains(v) || (97...122).contains(v) {
                return Character(scalar)
            }
            return nil
        }
        let prefix = slugBase.isEmpty ? "custom" : String(slugBase.prefix(20)).lowercased()
        let uniqueID = "\(prefix)-\(UUID().uuidString.lowercased())"
        let baseTuning = selectedProfile.cpuTuning ?? ScenarioProfile.smart.cpuTuning!
        let newProfile = ScenarioProfile(
            id: uniqueID,
            name: String(name.prefix(80)),
            cpuTuning: baseTuning,
            cpuCurve: draftCpuCurve,
            gpuCurve: draftGpuCurve,
            smoothing: draftSmoothing,
            batteryHz: selectedProfile.batteryHz ?? 240
        )
        store.saveCustomProfile(newProfile) { [weak self] in
            self?.loadProfileDraft(id: uniqueID)
        }
    }

    private func renameSelectedCustomProfile(to newName: String) {
        var updated = selectedProfile
        updated.name = String(newName.prefix(80))
        updated.cpuCurve = draftCpuCurve
        updated.gpuCurve = draftGpuCurve
        updated.smoothing = draftSmoothing
        store.saveCustomProfile(updated) { [weak self] in
            guard let self, selectedProfileID == updated.id, draftCpuCurve == updated.cpuCurve,
                  draftGpuCurve == updated.gpuCurve, draftSmoothing == updated.smoothing else { return }
            isDirty = false
        }
    }

    // MARK: - Reload & Sync

    private func reloadFromStore() {
        if liveScrollGuard?.deferIfScrolling() == true { return }
        if !isDirty {
            let profile = store.managedProfiles.first(where: { $0.id == selectedProfileID })
                ?? store.managedProfiles.first
                ?? .smart
            selectedProfileID = profile.id
            draftCpuCurve = profile.cpuCurve
            draftGpuCurve = profile.gpuCurve
            draftSmoothing = profile.smoothing
        }
        if !isFeedforwardDirty {
            draftMaxFeedforwardRPM = Double(store.cooperativeConfig.maxFanFeedforwardRPM)
        }
        updateUIState()
    }

    private func updateUIState() {
        let snap = store.snapshot
        let coop = store.cooperativeStatus

        dirtyPill.isHidden = !isDirty
        saveAndApplyButton.isEnabled = store.isConnected && isDraftValid
        discardButton.isHidden = !isDirty
        saveOnlyButton.isEnabled = store.isConnected && isDraftValid

        quickOverrideCard.update(store: store)

        TBAppKitTheme.setTextIfChanged(profileSubtitleLabel, "当前实测风扇：\(TBAppKitTheme.rpmPair(snap.fan1RPM, snap.fan2RPM)) RPM · 目标：\(TBAppKitTheme.rpmPair(snap.requestedRPM.fan1, snap.requestedRPM.fan2)) RPM")

        let profilesKey = store.managedProfiles.map { "\($0.id)|\($0.name)" }.joined(separator: ";") + "::\(selectedProfile.id)::\(snap.profileID)"
        if profilesKey != lastProfilesRenderKey {
            lastProfilesRenderKey = profilesKey
            for sub in profilesWrapStack.arrangedSubviews {
                profilesWrapStack.removeArrangedSubview(sub)
                sub.removeFromSuperview()
            }
            let allManaged = store.managedProfiles
            let perRow = 4
            var idx = 0
            while idx < allManaged.count {
                let row = NSStackView()
                row.orientation = .horizontal
                row.alignment = .top
                row.distribution = .fillEqually
                row.spacing = 10
                row.setClippingResistancePriority(.required, for: .horizontal)
                row.setClippingResistancePriority(.required, for: .vertical)
                for col in 0..<perRow {
                    let pIdx = idx + col
                    if pIdx < allManaged.count {
                        let profile = allManaged[pIdx]
                        let style = TBAppKitTheme.profileStyle(for: profile)
                        let isSelected = (profile.id == selectedProfile.id)
                        let activeInDaemon = (profile.id == snap.profileID)
                        let chip = TBProfileSelectPillView(
                            title: style.title,
                            subtitle: TBAppKitTheme.powerSpecSummary(for: profile),
                            icon: style.icon,
                            accent: style.accent,
                            selected: isSelected,
                            activeInDaemon: activeInDaemon
                        ) { [weak self] in
                            self?.loadProfileDraft(id: profile.id)
                        }
                        row.addArrangedSubview(chip)
                    } else {
                        let filler = NSView()
                        filler.translatesAutoresizingMaskIntoConstraints = false
                        row.addArrangedSubview(filler)
                    }
                }
                profilesWrapStack.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: profilesWrapStack.widthAnchor).isActive = true
                idx += perRow
            }
        }

        newProfileButton.isEnabled = store.isConnected
        copyProfileButton.isEnabled = store.isConnected
        renameProfileButton.isHidden = !isCustomSelected
        renameProfileButton.isEnabled = store.isConnected
        deleteProfileButton.isHidden = !isCustomSelected
        deleteProfileButton.isEnabled = store.isConnected
        restoreDefaultButton.isHidden = isCustomSelected
        restoreDefaultButton.isEnabled = store.isConnected

        let minL = min(fanLimits.minimum.fan1, fanLimits.minimum.fan2)
        let maxL = max(fanLimits.maximum.fan1, fanLimits.maximum.fan2)
        TBAppKitTheme.setTextIfChanged(curveSubtitleLabel, "硬件安全转速范围：\(TBAppKitTheme.plainInt(minL)) – \(TBAppKitTheme.plainInt(maxL)) RPM")
        curveEditorView.update(
            cpuCurve: draftCpuCurve,
            gpuCurve: draftGpuCurve,
            currentCpuTempC: snap.ecCpuC,
            currentGpuTempC: snap.effectiveGpuC,
            minRPM: minL,
            maxRPM: maxL,
            cpuFanIndex: draftSmoothing.cpuFanIndex,
            cooperativeEnabled: coop.enabled,
            fan1FeedforwardRPM: coop.fan1FeedforwardRPM,
            fan2FeedforwardRPM: coop.fan2FeedforwardRPM
        )
        curveInvalidLabel.isHidden = isDraftValid

        hysteresisSlider.setValue(draftSmoothing.hysteresisC)
        fallDelaySlider.setValue(draftSmoothing.fallDelaySec)
        rampUpSlider.setValue(draftSmoothing.maxRampUpRPMPerSec)
        rampDownSlider.setValue(draftSmoothing.maxRampDownRPMPerSec)
        sharedDeltaSlider.setValue(Double(draftSmoothing.sharedHeatsinkDeltaRPM))
        emergencyTempSlider.setValue(draftSmoothing.emergencyTempC)
        cpuFanSegment.selectedSegment = max(0, min(1, draftSmoothing.cpuFanIndex))

        let regimeColor = TBAppKitTheme.cooperativeRegimeColor(coop.regime)
        coopPill.update(
            text: coop.enabled ? coop.regime.displayName : "协作未开启",
            icon: coop.enabled ? TBAppKitTheme.cooperativeRegimeIcon(coop.regime) : "circle.slash",
            color: coop.enabled ? regimeColor : TBAppKitColor.textSecondary
        )

        let roundedFF = Int(draftMaxFeedforwardRPM.rounded())
        let ffChanged = roundedFF != store.cooperativeConfig.maxFanFeedforwardRPM
        applyFeedforwardButton.isEnabled = store.isConnected && ffChanged
        feedforwardSlider.setValue(draftMaxFeedforwardRPM)

        TBAppKitTheme.setTextIfChanged(liveFeedforwardLabel, "F1 +\(coop.fan1FeedforwardRPM) / F2 +\(coop.fan2FeedforwardRPM) RPM")
        liveFeedforwardLabel.textColor = (coop.fan1FeedforwardRPM > 0 || coop.fan2FeedforwardRPM > 0) ? TBAppKitColor.indigo : TBAppKitColor.textSecondary

        if let eff = coop.effectiveSharedDeltaRPM {
            TBAppKitTheme.setTextIfChanged(effectiveDeltaLabel, "\(eff) RPM")
            effectiveDeltaLabel.textColor = regimeColor
        } else {
            TBAppKitTheme.setTextIfChanged(effectiveDeltaLabel, "\(draftSmoothing.sharedHeatsinkDeltaRPM) RPM（档位基线）")
            effectiveDeltaLabel.textColor = TBAppKitColor.textSecondary
        }

        TBAppKitTheme.setTextIfChanged(coopReasonLabel, (coop.enabled && !coop.reason.isEmpty) ? coop.reason : "")
        coopBoxCard.strokeColor = coop.enabled ? regimeColor.withAlphaComponent(0.45) : TBAppKitColor.border
    }

    private func refreshAppearance() {
        rootView.effectiveAppearance.performAsCurrentDrawingAppearance {
            rootView.layer?.backgroundColor = TBAppKitColor.canvas.cgColor
            scrollView.backgroundColor = TBAppKitColor.canvas
        }
    }
}

// MARK: - Pure AppKit Shared Controls for FanStudio

final class TBAppearanceRootView: NSView {
    var onAppearanceChanged: (() -> Void)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChanged?()
    }
}

final class TBParameterSliderView: NSView {
    private let titleLabel: NSTextField
    private let valueLabel: NSTextField
    private let slider = NSSlider()
    private let step: Double
    private let unit: String
    private let onChanged: (Double) -> Void

    init(title: String, min: Double, max: Double, step: Double, unit: String, tint: NSColor = .controlAccentColor, onChanged: @escaping (Double) -> Void) {
        self.step = step
        self.unit = unit
        self.onChanged = onChanged
        self.titleLabel = TBAppKitTheme.makeLabel(title, font: NSFont.systemFont(ofSize: 11.5), color: TBAppKitColor.textSecondary)
        self.valueLabel = TBAppKitTheme.makeLabel("—", font: TBAppKitFont.monoDigits11, alignment: .right)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        slider.minValue = min
        slider.maxValue = max
        slider.controlSize = .small
        slider.isContinuous = true
        if tint != .controlAccentColor {
            slider.trackFillColor = tint
        }
        slider.target = self
        slider.action = #selector(sliderMoved)

        let sp = NSView()
        sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let top = NSStackView(views: [titleLabel, sp, valueLabel])
        top.orientation = .horizontal
        top.alignment = .centerY

        let col = NSStackView(views: [top, slider])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 4
        col.translatesAutoresizingMaskIntoConstraints = false
        addSubview(col)
        NSLayoutConstraint.activate([
            col.leadingAnchor.constraint(equalTo: leadingAnchor),
            col.trailingAnchor.constraint(equalTo: trailingAnchor),
            col.topAnchor.constraint(equalTo: topAnchor),
            col.bottomAnchor.constraint(equalTo: bottomAnchor),
            top.widthAnchor.constraint(equalTo: col.widthAnchor),
            slider.widthAnchor.constraint(equalTo: col.widthAnchor),
            slider.heightAnchor.constraint(greaterThanOrEqualToConstant: 20),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setValue(_ val: Double, displayText: String? = nil) {
        if abs(slider.doubleValue - val) > 0.01 {
            slider.doubleValue = val
        }
        let nextText: String
        if let displayText {
            nextText = displayText
        } else {
            let rounded = Int(val.rounded())
            nextText = unit.isEmpty ? "\(rounded)" : "\(rounded) \(unit)"
        }
        TBAppKitTheme.setTextIfChanged(valueLabel, nextText)
    }

    func setRange(_ range: ClosedRange<Double>) {
        if abs(slider.minValue - range.lowerBound) > 0.01 { slider.minValue = range.lowerBound }
        if abs(slider.maxValue - range.upperBound) > 0.01 { slider.maxValue = range.upperBound }
    }

    func setEnabled(_ enabled: Bool) {
        if slider.isEnabled != enabled { slider.isEnabled = enabled }
    }

    @objc private func sliderMoved() {
        let raw = slider.doubleValue
        let snapped = (raw / step).rounded() * step
        let clamped = min(max(snapped, slider.minValue), slider.maxValue)
        if abs(slider.doubleValue - clamped) > 0.001 {
            slider.doubleValue = clamped
        }
        let rounded = Int(clamped.rounded())
        valueLabel.stringValue = unit.isEmpty ? "\(rounded)" : "\(rounded) \(unit)"
        onChanged(clamped)
    }
}

private final class TBProfileSelectPillView: TBCardView {
    private let onTap: () -> Void

    init(title: String, subtitle: String, icon: String, accent: NSColor, selected: Bool, activeInDaemon: Bool, onTap: @escaping () -> Void) {
        self.onTap = onTap
        super.init(cornerRadius: TBAppKitRadius.nested)
        fillColor = selected ? accent.withAlphaComponent(0.12) : TBAppKitColor.inset
        strokeColor = selected ? accent.withAlphaComponent(0.65) : TBAppKitColor.border
        strokeWidth = selected ? 1.5 : 0.75

        let badge = TBIconBadgeView(symbol: icon, color: selected ? accent : TBAppKitColor.textSecondary, size: 26, cornerRadius: 6)
        let label = TBAppKitTheme.makeLabel(title, font: NSFont.systemFont(ofSize: 12.5, weight: selected ? .bold : .semibold), color: selected ? accent : TBAppKitColor.textPrimary)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let subLabel = TBAppKitTheme.makeLabel(subtitle, font: TBAppKitFont.micro, color: TBAppKitColor.textSecondary)
        subLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let titleRow = NSStackView(views: [label])
        titleRow.orientation = .horizontal
        titleRow.alignment = .centerY
        titleRow.spacing = 6
        if activeInDaemon {
            let activeBadge = TBStatusPillView(text: "运行中", color: TBAppKitColor.green)
            titleRow.addArrangedSubview(activeBadge)
        }

        let textCol = NSStackView(views: [titleRow, subLabel])
        textCol.orientation = .vertical
        textCol.alignment = .leading
        textCol.spacing = 2

        let row = NSStackView(views: [badge, textCol])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false

        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
        ])
    }

    override func mouseDown(with event: NSEvent) {
        onTap()
    }
}

private final class TBManualPresetChipView: TBCardView {
    private let rpm: Int
    private let titleLabel: NSTextField
    private let onTap: (Int) -> Void
    private var lastSelected: Bool?

    init(rpm: Int, onTap: @escaping (Int) -> Void) {
        self.rpm = rpm
        self.onTap = onTap
        self.titleLabel = TBAppKitTheme.makeLabel("\(rpm) RPM", font: TBAppKitFont.monoDigits11, color: TBAppKitColor.textSecondary, alignment: .center)
        super.init(cornerRadius: TBAppKitRadius.chip, fillColor: TBAppKitColor.inset)
        strokeWidth = 0.75

        addSubview(titleLabel)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 28),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setSelected(false)
    }

    func setSelected(_ selected: Bool) {
        guard lastSelected != selected else { return }
        lastSelected = selected
        fillColor = selected ? TBAppKitColor.cyan.withAlphaComponent(0.16) : TBAppKitColor.inset
        strokeColor = selected ? TBAppKitColor.cyan.withAlphaComponent(0.65) : TBAppKitColor.border
        strokeWidth = selected ? 1.25 : 0.75
        titleLabel.textColor = selected ? TBAppKitColor.cyan : TBAppKitColor.textPrimary
        titleLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: selected ? .bold : .medium)
    }

    override func mouseDown(with event: NSEvent) {
        onTap(rpm)
    }
}

// MARK: - Pure AppKit Quick Manual Fan Override Card

private final class TBQuickFanOverrideCardView: TBCardView {
    var onApplyManual: ((Int, Int, TimeInterval?) -> Void)?
    var onClearManual: (() -> Void)?

    private var syncFans: Bool = true
    private var fan1RPM: Double = 3000
    private var fan2RPM: Double = 3000
    private var durationSeconds: TimeInterval? = 900
    private var seeded: Bool = false

    private var activeManualExpiresAt: Date?
    private var countdownTimer: Timer?

    private let syncSwitch = NSSwitch()
    private let activeBanner = TBCardView(cornerRadius: TBAppKitRadius.nested, fillColor: TBAppKitColor.cyan.withAlphaComponent(0.10))
    private let activeDot = NSView()
    private let activeBannerLabel = TBAppKitTheme.makeLabel("", font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium))
    private let activeBannerRemainLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.monoDigits11, color: TBAppKitColor.textSecondary, alignment: .right)

    private var fan1Slider: TBParameterSliderView!
    private var fan2Slider: TBParameterSliderView!
    private let presets = [2000, 2800, 3600, 4500, 5500]
    private var presetChips: [Int: TBManualPresetChipView] = [:]

    private let durations: [(String, TimeInterval?)] = [
        ("切档前有效", nil),
        ("5 分钟", 300),
        ("15 分钟", 900),
        ("30 分钟", 1800),
    ]
    private let durationPopup = NSPopUpButton()
    private let clearButton = NSButton(title: "恢复曲线", target: nil, action: nil)
    private let applyButton = NSButton(title: "应用定速", target: nil, action: nil)

    private var fan1Range: ClosedRange<Double> = 1200...5500
    private var fan2Range: ClosedRange<Double> = 1200...5500

    init() {
        super.init(cornerRadius: TBAppKitRadius.card)
        buildUI()
    }

    deinit {
        countdownTimer?.invalidate()
    }

    private func buildUI() {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TBAppKitSpacing.cardPadding),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -TBAppKitSpacing.cardPadding),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: TBAppKitSpacing.cardPadding),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -TBAppKitSpacing.cardPadding),
        ])

        // Header
        let iconView = NSImageView(image: TBAppKitTheme.symbolImage("slider.horizontal.2.square", pointSize: 13, weight: .semibold, color: TBAppKitColor.textPrimary) ?? NSImage())
        let titleLbl = TBAppKitTheme.makeLabel("临时手动定速", font: NSFont.systemFont(ofSize: 12, weight: .semibold))
        let syncLbl = TBAppKitTheme.makeLabel("同步双扇", font: NSFont.systemFont(ofSize: 11), color: TBAppKitColor.textSecondary)
        syncSwitch.controlSize = .mini
        syncSwitch.state = .on
        syncSwitch.target = self
        syncSwitch.action = #selector(syncToggled)

        let sp = NSView()
        sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let header = NSStackView(views: [iconView, titleLbl, sp, syncLbl, syncSwitch])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 6
        stack.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // Active Banner
        activeBanner.strokeWidth = 0
        activeDot.wantsLayer = true
        activeDot.layer?.cornerRadius = 3
        activeDot.translatesAutoresizingMaskIntoConstraints = false
        activeDot.widthAnchor.constraint(equalToConstant: 6).isActive = true
        activeDot.heightAnchor.constraint(equalToConstant: 6).isActive = true
        let bSp = NSView()
        bSp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let bRow = NSStackView(views: [activeDot, activeBannerLabel, bSp, activeBannerRemainLabel])
        bRow.orientation = .horizontal
        bRow.alignment = .centerY
        bRow.spacing = 6
        bRow.translatesAutoresizingMaskIntoConstraints = false
        activeBanner.addSubview(bRow)
        NSLayoutConstraint.activate([
            bRow.leadingAnchor.constraint(equalTo: activeBanner.leadingAnchor, constant: 8),
            bRow.trailingAnchor.constraint(equalTo: activeBanner.trailingAnchor, constant: -8),
            bRow.topAnchor.constraint(equalTo: activeBanner.topAnchor, constant: 5),
            bRow.bottomAnchor.constraint(equalTo: activeBanner.bottomAnchor, constant: -5),
        ])
        activeBanner.isHidden = true
        stack.addArrangedSubview(activeBanner)
        activeBanner.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // Sliders
        fan1Slider = TBParameterSliderView(title: "双扇目标", min: 1200, max: 5500, step: 100, unit: "RPM", tint: TBAppKitColor.cyan) { [weak self] val in
            guard let self else { return }
            self.fan1RPM = val
            if self.syncFans {
                self.fan2RPM = min(max(val, self.fan2Range.lowerBound), self.fan2Range.upperBound)
                self.fan2Slider.setValue(self.fan2RPM)
            }
            self.refreshPresetHighlight()
        }
        fan2Slider = TBParameterSliderView(title: "风扇 2 (右侧)", min: 1200, max: 5500, step: 100, unit: "RPM", tint: TBAppKitColor.cyan) { [weak self] val in
            self?.fan2RPM = val
        }
        fan2Slider.isHidden = true
        stack.addArrangedSubview(fan1Slider)
        fan1Slider.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        stack.addArrangedSubview(fan2Slider)
        fan2Slider.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // Presets
        let presetRow = NSStackView()
        presetRow.orientation = .horizontal
        presetRow.distribution = .fillEqually
        presetRow.spacing = 8
        for rpm in presets {
            let chip = TBManualPresetChipView(rpm: rpm) { [weak self] chosen in
                self?.selectPreset(rpm: chosen)
            }
            presetChips[rpm] = chip
            presetRow.addArrangedSubview(chip)
        }
        stack.addArrangedSubview(presetRow)
        presetRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // Bottom controls
        let durLbl = TBAppKitTheme.makeLabel("定时恢复", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary)
        durationPopup.controlSize = .regular
        for (idx, item) in durations.enumerated() {
            durationPopup.addItem(withTitle: item.0)
            durationPopup.item(at: idx)?.tag = idx
        }
        durationPopup.selectItem(at: 2)
        durationPopup.target = self
        durationPopup.action = #selector(durationChanged)
        durationPopup.widthAnchor.constraint(greaterThanOrEqualToConstant: 112).isActive = true

        clearButton.bezelStyle = .rounded
        clearButton.controlSize = .regular
        clearButton.target = self
        clearButton.action = #selector(clearClicked)
        clearButton.isHidden = true

        applyButton.bezelStyle = .rounded
        applyButton.controlSize = .regular
        applyButton.bezelColor = TBAppKitColor.cyan
        applyButton.contentTintColor = .white
        applyButton.image = TBAppKitTheme.symbolImage("fanblades.fill", pointSize: 11, weight: .semibold, color: .white)
        applyButton.imagePosition = .imageLeading
        applyButton.target = self
        applyButton.action = #selector(applyClicked)

        let btmSp = NSView()
        btmSp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let btmRow = NSStackView(views: [durLbl, durationPopup, btmSp, clearButton, applyButton])
        btmRow.orientation = .horizontal
        btmRow.alignment = .centerY
        btmRow.spacing = 8
        stack.addArrangedSubview(btmRow)
        btmRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let note = TBAppKitTheme.makeLabel("注：守护进程内置高热硬熔断（CPU ≥ 92°C 或 GPU ≥ 88°C 自动拉高转速）。", font: TBAppKitFont.micro, color: TBAppKitColor.textTertiary)
        stack.addArrangedSubview(note)
    }

    func update(store: ControlCenterStore) {
        let snap = store.snapshot
        let limits = store.fanLimits ?? .reference
        fan1Range = Double(limits.minimum.fan1)...Double(limits.maximum.fan1)
        fan2Range = Double(limits.minimum.fan2)...Double(limits.maximum.fan2)

        if !seeded {
            seeded = true
            if let manual = snap.manualFan {
                fan1RPM = Double(manual.fan1RPM)
                fan2RPM = Double(manual.fan2RPM)
                syncFans = manual.fan1RPM == manual.fan2RPM
            } else {
                let f1 = (Double(snap.fan1RPM ?? 2800) / 100.0).rounded() * 100.0
                let f2 = (Double(snap.fan2RPM ?? 2800) / 100.0).rounded() * 100.0
                fan1RPM = min(max(f1, fan1Range.lowerBound), fan1Range.upperBound)
                fan2RPM = min(max(f2, fan2Range.lowerBound), fan2Range.upperBound)
            }
            syncSwitch.state = syncFans ? .on : .off
            fan2Slider.isHidden = syncFans
        }
        fan1Slider.setRange(fan1Range)
        fan2Slider.setRange(fan2Range)
        fan1RPM = min(max(fan1RPM, fan1Range.lowerBound), fan1Range.upperBound)
        fan2RPM = min(max(syncFans ? fan1RPM : fan2RPM, fan2Range.lowerBound), fan2Range.upperBound)
        fan1Slider.setValue(fan1RPM)
        fan2Slider.setValue(fan2RPM)

        let canControl = store.isConnected && !snap.observeOnly && !store.activeProfile.isFactoryAuto && snap.faultLatched == nil
        clearButton.isEnabled = canControl
        applyButton.isEnabled = canControl && store.fanLimits != nil

        if let manual = snap.manualFan {
            activeBanner.isHidden = false
            clearButton.isHidden = false
            strokeColor = TBAppKitColor.cyan.withAlphaComponent(0.5)
            activeDot.layer?.backgroundColor = (snap.thermalFuseActive ? TBAppKitColor.red : TBAppKitColor.cyan).cgColor
            activeBannerLabel.stringValue = "当前定速：\(manual.fan1RPM) / \(manual.fan2RPM) RPM"
            activeManualExpiresAt = manual.expiresAt
            updateCountdownLabel()
            reconcileTimer(active: manual.expiresAt != nil)
        } else {
            activeBanner.isHidden = true
            clearButton.isHidden = true
            strokeColor = TBAppKitColor.border
            activeManualExpiresAt = nil
            reconcileTimer(active: false)
        }
        refreshPresetHighlight()
    }

    private func reconcileTimer(active: Bool) {
        if active {
            if countdownTimer == nil {
                let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.updateCountdownLabel()
                    }
                }
                RunLoop.main.add(timer, forMode: .common)
                countdownTimer = timer
            }
        } else {
            countdownTimer?.invalidate()
            countdownTimer = nil
        }
    }

    private func updateCountdownLabel() {
        if let exp = activeManualExpiresAt {
            let rem = max(0, Int(ceil(exp.timeIntervalSinceNow)))
            activeBannerRemainLabel.stringValue = "剩余 \(rem)s"
        } else {
            activeBannerRemainLabel.stringValue = "手动锁定"
        }
    }

    private func refreshPresetHighlight() {
        let current = Int(fan1RPM.rounded())
        for (rpm, chip) in presetChips {
            chip.setSelected(current == rpm)
        }
    }

    @objc private func syncToggled() {
        syncFans = (syncSwitch.state == .on)
        fan2Slider.isHidden = syncFans
        if syncFans {
            fan2RPM = min(max(fan1RPM, fan2Range.lowerBound), fan2Range.upperBound)
            fan2Slider.setValue(fan2RPM)
        }
    }

    private func selectPreset(rpm: Int) {
        let val = Double(rpm)
        fan1RPM = min(max(val, fan1Range.lowerBound), fan1Range.upperBound)
        fan2RPM = min(max(val, fan2Range.lowerBound), fan2Range.upperBound)
        fan1Slider.setValue(fan1RPM)
        fan2Slider.setValue(fan2RPM)
        refreshPresetHighlight()
    }

    @objc private func durationChanged() {
        let idx = durationPopup.indexOfSelectedItem
        if durations.indices.contains(idx) {
            durationSeconds = durations[idx].1
        }
    }

    @objc private func clearClicked() {
        onClearManual?()
    }

    @objc private func applyClicked() {
        let f1 = Int(fan1RPM.rounded())
        let f2 = Int(fan2RPM.rounded())
        onApplyManual?(f1, f2, durationSeconds)
    }
}
