import SwiftUI
import ThinkBookShared

struct CpuTuningView: View {
    let store: ControlCenterStore

    @State private var draftTuning = CpuTuningConfig(stapmW: 55, slowW: 65, fastW: 75, tctlC: 82, coAll: -15)
    @State private var isDirty = false
    @State private var seeded = false

    @State private var draftCoop = CooperativeConfig()
    @State private var isCoopDirty = false
    @State private var coopSeeded = false

    private let policyColumns = [
        GridItem(.adaptive(minimum: 138), spacing: 10),
    ]

    private var activeManagedTuning: CpuTuningConfig? {
        store.activeProfile.cpuTuning ?? store.snapshot.cpuTuning
    }

    private var biosTakeover: Bool {
        store.biosCoTakeover
    }

    private var needsTrialMode: Bool {
        guard let stable = activeManagedTuning else { return false }
        return !biosTakeover && draftTuning.coAll < stable.coAll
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

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: TBSpacing.section) {
                headerRow
                biosTakeoverCard

                if let trial = store.snapshot.trialMode {
                    trialModeCountdownCard(trial)
                }

                if let tuningError = store.snapshot.cpuTuningError {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text("SMU 下发提示：\(tuningError)")
                            .font(TBFont.body)
                        Spacer()
                    }
                    .padding(TBSpacing.cardPadding)
                    .tahoeCard(cornerRadius: TBRadius.card, tint: .orange, highlighted: true)
                }

                cooperativeControlCard
                smuParametersCard
                AutoCoWizardView(store: store)
            }
            .padding(TBSpacing.page)
        }
        .onAppear {
            if !seeded {
                seeded = true
                syncDraftFromStore()
            }
            if !coopSeeded {
                coopSeeded = true
                syncCoopFromStore()
            }
        }
        .onChange(of: store.snapshot.profileID) { _, _ in
            syncDraftFromStore()
        }
        .onChange(of: store.profiles) { _, _ in
            if !isDirty {
                syncDraftFromStore()
            }
        }
        .onChange(of: store.cooperativeConfig) { _, newConfig in
            if !isCoopDirty {
                draftCoop = newConfig.clamped
            } else {
                draftCoop.enabled = newConfig.enabled
            }
        }
    }

    // MARK: - Header

    private var headerRow: some View {
        let appearance = ThinkBookTheme.appearance(for: store.activeProfile)
        return TBPageHeader(
            title: "CPU 调压与自动甜点探测",
            subtitle: "Ryzen 9 9955HX SMU 功耗墙 · CPU+GPU 协作调功 · All-Core Curve Optimizer"
        ) {
            HStack(spacing: 6) {
                Image(systemName: appearance.icon)
                    .foregroundStyle(appearance.accent)
                Text("当前绑定档位：\(appearance.title)")
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .tahoeGlassPill(tint: appearance.accent, interactive: false)
        }
    }

    // MARK: - BIOS CO Takeover Card

    private var biosTakeoverCard: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: TBRadius.nested, style: .continuous)
                    .fill(biosTakeover ? Color.indigo.opacity(0.22) : Color.secondary.opacity(0.12))
                    .frame(width: 44, height: 44)
                Image(systemName: biosTakeover ? "lock.shield.fill" : "cpu.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(biosTakeover ? .indigo : .secondary)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text("BIOS 负压接管模式")
                        .font(TBFont.sectionTitle)
                    TBStatusPill(
                        biosTakeover ? "已接管（软件不发 CO）" : "由软件控制 CO",
                        color: biosTakeover ? .indigo : .green
                    )
                }
                Text("开启后，软件将仅控制 STAPM / Slow / Fast 功耗墙、Tctl 温度墙与双风扇曲线，完全屏蔽 `--set-coall` 与 Auto-CO 探测，避免与 BIOS / UMAF 负压设置叠加冲突。")
                    .font(TBFont.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer()

            Toggle("", isOn: Binding(
                get: { biosTakeover },
                set: { store.setBiosCoTakeover($0) }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .disabled(!store.isConnected || store.snapshot.autoCoProbe.status == .running || store.snapshot.trialMode != nil)
        }
        .padding(TBSpacing.cardPadding)
        .tahoeCard(cornerRadius: TBRadius.card, tint: .indigo, highlighted: biosTakeover)
    }

    // MARK: - CPU+GPU Cooperative Control Card

    private var cooperativeControlCard: some View {
        let coop = store.cooperativeStatus
        let regimeColor = ThinkBookTheme.cooperativeRegimeColor(coop.regime)
        let activePolicyColor = ThinkBookTheme.cooperativePolicyColor(draftCoop.policy)

        return TBSectionCard(
            title: "CPU+GPU 协作调功控制",
            icon: "arrow.triangle.2.circlepath",
            subtitle: "根据 GPU 负载、整机 C 面温度与双烤状态动态调节 CPU STAPM 功耗墙与风扇前馈",
            tint: coop.enabled ? activePolicyColor : nil,
            highlighted: coop.enabled
        ) {
            HStack(spacing: 10) {
                TBStatusPill(
                    coop.regime.displayName,
                    icon: ThinkBookTheme.cooperativeRegimeIcon(coop.regime),
                    color: regimeColor
                )

                Toggle("", isOn: Binding(
                    get: { store.isCooperativeEnabled },
                    set: { enabled in
                        draftCoop.enabled = enabled
                        store.setCooperativeEnabled(enabled, triggerHUD: true)
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .disabled(coopControlsLocked)
            }
        } content: {
            // 4 selectable policy cards (responsive 4-col / 2x2 with equal height)
            LazyVGrid(columns: policyColumns, spacing: 10) {
                ForEach(CooperativePolicy.allCases, id: \.self) { policy in
                    cooperativePolicyCard(policy)
                }
            }
            .disabled(coopControlsLocked)

            Divider().opacity(0.35)

            // Tunable cooperative parameters
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 12) {
                GridRow {
                    smuSlider(
                        title: "CPU 最低 STAPM 保底",
                        valueText: "\(ThinkBookTheme.plainInt(draftCoop.minCpuStapmW)) W",
                        value: Binding(
                            get: { Double(draftCoop.minCpuStapmW) },
                            set: {
                                draftCoop.minCpuStapmW = Int($0.rounded())
                                draftCoop = draftCoop.clamped
                                isCoopDirty = true
                            }
                        ),
                        range: 15...65,
                        step: 1,
                        tint: .indigo
                    )

                    smuSlider(
                        title: "C 面皮肤目标温度",
                        valueText: "\(ThinkBookTheme.plainInt(Int(draftCoop.skinTempTargetC.rounded()))) °C",
                        value: Binding(
                            get: { draftCoop.skinTempTargetC },
                            set: {
                                draftCoop.skinTempTargetC = $0.rounded()
                                draftCoop = draftCoop.clamped
                                isCoopDirty = true
                            }
                        ),
                        range: 38...55,
                        step: 1,
                        tint: .teal
                    )
                }

                GridRow {
                    smuSlider(
                        title: "最大风扇预前馈增量",
                        valueText: "+\(ThinkBookTheme.plainInt(draftCoop.maxFanFeedforwardRPM)) RPM",
                        value: Binding(
                            get: { Double(draftCoop.maxFanFeedforwardRPM) },
                            set: {
                                draftCoop.maxFanFeedforwardRPM = Int(($0 / 50.0).rounded() * 50.0)
                                draftCoop = draftCoop.clamped
                                isCoopDirty = true
                            }
                        ),
                        range: 0...1200,
                        step: 50,
                        tint: .cyan
                    )

                    VStack(alignment: .leading, spacing: 4) {
                        Text("参数说明")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Text("双烤或 GPU 升温时平滑下调 CPU 长期功耗墙并提前叠加风扇前馈，防止共享热管热饱和。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .disabled(coopControlsLocked)

            // Action bar
            HStack(spacing: 10) {
                Button("恢复协作默认") {
                    let defaults = CooperativeConfig(enabled: draftCoop.enabled)
                    draftCoop = defaults
                    isCoopDirty = true
                }
                .buttonStyle(.bordered)
                .disabled(coopControlsLocked)

                if isCoopDirty {
                    Button("撤销更改") {
                        syncCoopFromStore()
                    }
                    .buttonStyle(.bordered)
                }

                Spacer()

                Button {
                    var toApply = draftCoop.clamped
                    toApply.enabled = store.isCooperativeEnabled
                    store.setCooperativeConfig(toApply, triggerHUD: true)
                    isCoopDirty = false
                } label: {
                    Label("应用协作参数", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(activePolicyColor)
                .disabled(coopControlsLocked || !isCoopDirty)
            }

            // Live cooperative telemetry strip
            cooperativeTelemetryStrip(coop)
        }
    }

    private func cooperativePolicyCard(_ policy: CooperativePolicy) -> some View {
        let isSelected = draftCoop.policy == policy
        let color = ThinkBookTheme.cooperativePolicyColor(policy)
        let icon = ThinkBookTheme.cooperativePolicyIcon(policy)

        return Button {
            withAnimation(.snappy(duration: 0.2)) {
                draftCoop.policy = policy
            }
            if !isCoopDirty && !coopControlsLocked {
                store.setCooperativePolicy(policy, triggerHUD: true)
            } else {
                isCoopDirty = true
            }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: icon)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(isSelected ? color : .secondary)
                        .frame(width: 24, height: 24)
                        .background(
                            color.opacity(isSelected ? 0.20 : 0.10),
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                        )

                    Text(policy.displayName)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Spacer(minLength: 2)

                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(color)
                    }
                }

                Text(policy.summary)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 0)
            }
            .padding(TBSpacing.compactCardPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .tahoeCard(
                cornerRadius: TBRadius.nested,
                tint: color,
                highlighted: isSelected,
                interactive: true
            )
        }
        .buttonStyle(.plain)
        .frame(maxHeight: .infinity)
    }

    private func cooperativeTelemetryStrip(_ coop: CooperativeStatus) -> some View {
        let regimeColor = ThinkBookTheme.cooperativeRegimeColor(coop.regime)
        let gpuPct = Int((coop.gpuThermalPressure * 100).rounded())
        let skinPct = Int((coop.skinThermalPressure * 100).rounded())

        let stapmFlowText: String = {
            if let base = coop.baseCpuStapmW, let target = coop.targetCpuStapmW {
                let shift = ThinkBookTheme.signedInt(coop.cpuPowerShiftW)
                return "\(ThinkBookTheme.plainInt(base))W → \(ThinkBookTheme.plainInt(target))W (\(shift)W)"
            }
            return "—"
        }()

        let lastApplyText: String = {
            guard let date = coop.lastSmuApplyAt else { return "—" }
            return Self.timeFormatter.string(from: date)
        }()

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TBStatusPill(
                    coop.regime.displayName,
                    icon: ThinkBookTheme.cooperativeRegimeIcon(coop.regime),
                    color: regimeColor,
                    compact: true
                )
                Text(coop.reason)
                    .font(TBFont.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer(minLength: 4)
            }

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 120), spacing: 8)],
                spacing: 8
            ) {
                coopMetricTile(
                    label: "STAPM 动态偏移",
                    value: stapmFlowText,
                    color: coop.cpuPowerShiftW < 0 ? .orange : (coop.cpuPowerShiftW > 0 ? .green : .primary)
                )
                coopMetricTile(
                    label: "GPU 热压力",
                    value: "\(ThinkBookTheme.plainInt(gpuPct))%",
                    color: gpuPct >= 75 ? .red : (gpuPct >= 40 ? .orange : .cyan)
                )
                coopMetricTile(
                    label: "C 面热压力",
                    value: "\(ThinkBookTheme.plainInt(skinPct))%",
                    color: skinPct >= 75 ? .red : (skinPct >= 40 ? .orange : .teal)
                )
                coopMetricTile(
                    label: "SMU 协作调功次数",
                    value: ThinkBookTheme.plainInt(coop.smuAdjustmentCount),
                    color: .indigo
                )
                coopMetricTile(
                    label: "最近 SMU 下发",
                    value: lastApplyText,
                    color: .secondary
                )
            }
        }
        .padding(TBSpacing.compactCardPadding)
        .tbNestedSurface(cornerRadius: TBRadius.nested)
    }

    private func coopMetricTile(label: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 11.5, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .tahoeCard(cornerRadius: TBRadius.chip)
    }

    // MARK: - Active Trial Countdown

    private func trialModeCountdownCard(_ trial: TrialModeState) -> some View {
        TimelineView(.periodic(from: .now, by: 1.0)) { context in
            let remaining = max(0, trial.expiresAt.timeIntervalSince(context.date))
            let progress = remaining / TrialModeState.duration

            HStack(spacing: 14) {
                ZStack {
                    CircularCountdownRing(progress: progress, lineWidth: 4.5, color: .indigo)
                        .frame(width: 48, height: 48)
                    Text("\(ThinkBookTheme.plainInt(Int(ceil(remaining))))s")
                        .font(.system(size: 13, weight: .bold))
                        .monospacedDigit()
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("30 秒试运行保护已激活：正在测试 CO \(ThinkBookTheme.plainInt(trial.candidate.coAll)) (\(ThinkBookTheme.coHexString(trial.candidate.coAll)))")
                        .font(.system(size: 13.5, weight: .bold))
                        .monospacedDigit()
                    Text("若系统稳定请点击确认写入配置；若未确认或发生异常重启，将自动回退至 CO \(ThinkBookTheme.plainInt(trial.previous.coAll))。")
                        .font(TBFont.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button("立即回退") {
                    store.cancelTrialMode()
                }
                .buttonStyle(.bordered)

                Button("确认并保存") {
                    store.confirmTrialMode()
                }
                .buttonStyle(.borderedProminent)
                .tint(.indigo)
            }
            .padding(TBSpacing.cardPadding)
            .tahoeCard(cornerRadius: TBRadius.card, tint: .indigo, highlighted: true)
        }
    }

    // MARK: - SMU Sliders Card

    private var smuParametersCard: some View {
        TBSectionCard(
            title: "SMU 功耗墙、温度墙与负压微调",
            icon: "slider.horizontal.3"
        ) {
            if store.activeProfile.isFactoryAuto {
                TBStatusPill("原厂托管下不可编辑 SMU 参数", color: .orange, compact: true)
            } else if let applied = store.snapshot.cpuTuning {
                Text("当前生效：\(ThinkBookTheme.plainInt(applied.stapmW))/\(ThinkBookTheme.plainInt(applied.slowW))/\(ThinkBookTheme.plainInt(applied.fastW))W · \(ThinkBookTheme.plainInt(applied.tctlC))°C · \(applied.biosCoTakeover ? "BIOS" : "CO \(ThinkBookTheme.plainInt(applied.coAll))")")
                    .font(TBFont.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        } content: {
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 14) {
                GridRow {
                    smuSlider(
                        title: "STAPM 长期功耗墙",
                        valueText: "\(ThinkBookTheme.plainInt(draftTuning.stapmW)) W",
                        value: Binding(
                            get: { Double(draftTuning.stapmW) },
                            set: {
                                let next = Int($0.rounded())
                                draftTuning.stapmW = next
                                draftTuning = draftTuning.clamped
                                isDirty = true
                            }
                        ),
                        range: 15...85,
                        step: 1,
                        tint: .green
                    )

                    smuSlider(
                        title: "Slow PPT 短时功耗墙",
                        valueText: "\(ThinkBookTheme.plainInt(draftTuning.slowW)) W",
                        value: Binding(
                            get: { Double(draftTuning.slowW) },
                            set: {
                                let next = Int($0.rounded())
                                draftTuning.slowW = next
                                draftTuning = draftTuning.clamped
                                isDirty = true
                            }
                        ),
                        range: 15...105,
                        step: 1,
                        tint: .blue
                    )
                }

                GridRow {
                    smuSlider(
                        title: "Fast PPT 峰值功耗墙",
                        valueText: "\(ThinkBookTheme.plainInt(draftTuning.fastW)) W",
                        value: Binding(
                            get: { Double(draftTuning.fastW) },
                            set: {
                                let next = Int($0.rounded())
                                draftTuning.fastW = next
                                draftTuning = draftTuning.clamped
                                isDirty = true
                            }
                        ),
                        range: 15...120,
                        step: 1,
                        tint: .orange
                    )

                    smuSlider(
                        title: "Tctl 温度上限墙",
                        valueText: "\(ThinkBookTheme.plainInt(draftTuning.tctlC)) °C",
                        value: Binding(
                            get: { Double(draftTuning.tctlC) },
                            set: {
                                draftTuning.tctlC = Int($0.rounded())
                                draftTuning = draftTuning.clamped
                                isDirty = true
                            }
                        ),
                        range: 60...95,
                        step: 1,
                        tint: ThinkBookTheme.thermalColor(for: Double(draftTuning.tctlC))
                    )
                }
            }
            .disabled(controlsLocked)

            Divider().opacity(0.35)

            // Curve Optimizer Row
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("All-Core Curve Optimizer (CO)")
                        .font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    if biosTakeover {
                        TBStatusPill("由 BIOS 接管", color: .indigo, compact: true)
                    } else {
                        HStack(spacing: 8) {
                            Text("CO \(ThinkBookTheme.plainInt(draftTuning.coAll))")
                                .font(.system(size: 13, weight: .bold))
                                .monospacedDigit()
                            Text("SMU 参数 \(ThinkBookTheme.coHexString(draftTuning.coAll))")
                                .font(TBFont.mono)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.purple.opacity(0.14), in: Capsule())
                                .foregroundStyle(.purple)
                        }
                    }
                }

                Slider(
                    value: Binding(
                        get: { Double(draftTuning.coAll) },
                        set: {
                            draftTuning.coAll = Int($0.rounded())
                            isDirty = true
                        }
                    ),
                    in: -25...0,
                    step: 1
                )
                .tint(.purple)
                .disabled(controlsLocked || biosTakeover)

                HStack {
                    Text("-25（激进降压）")
                    Spacer()
                    Text("-15（常见甜点）")
                    Spacer()
                    Text("0（全默认）")
                }
                .font(TBFont.micro)
                .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                if let builtIn = ScenarioProfile.builtIns.first(where: { $0.id == store.activeProfile.id }),
                   let defaultTuning = builtIn.cpuTuning {
                    Button("恢复档位默认值") {
                        draftTuning = defaultTuning
                        isDirty = true
                    }
                    .buttonStyle(.bordered)
                    .disabled(controlsLocked)
                }

                if isDirty {
                    Button("撤销更改") {
                        syncDraftFromStore()
                    }
                    .buttonStyle(.bordered)
                }

                Spacer()

                if needsTrialMode {
                    Button {
                        store.applyCpuTuning(draftTuning)
                        isDirty = false
                    } label: {
                        Label("试运行 30 秒 (CO \(ThinkBookTheme.plainInt(draftTuning.coAll)))", systemImage: "timer")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.indigo)
                    .disabled(controlsLocked)
                } else {
                    Button {
                        store.applyCpuTuning(draftTuning)
                        isDirty = false
                    } label: {
                        Label("应用并写入当前档位", systemImage: "checkmark.circle.fill")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(controlsLocked)
                }
            }
        }
    }

    private func smuSlider(
        title: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        tint: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(TBFont.body)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(valueText)
                    .font(.system(size: 13, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(tint)
            }
            Slider(value: value, in: range, step: step)
                .tint(tint)
                .controlSize(.small)
        }
    }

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

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss"
        return f
    }()
}
