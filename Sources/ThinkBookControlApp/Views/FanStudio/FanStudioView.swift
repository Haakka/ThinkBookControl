import SwiftUI
import ThinkBookShared

struct FanStudioView: View {
    let store: ControlCenterStore
    @Environment(\.colorScheme) private var colorScheme

    @State private var selectedProfileID: String = ScenarioProfile.smart.id
    @State private var draftCpuCurve: [FanCurvePoint] = ScenarioProfile.smart.cpuCurve
    @State private var draftGpuCurve: [FanCurvePoint] = ScenarioProfile.smart.gpuCurve
    @State private var draftSmoothing: FanSmoothingConfig = ScenarioProfile.smart.smoothing
    @State private var draftMaxFeedforwardRPM: Double = Double(CooperativeConfig().maxFanFeedforwardRPM)
    @State private var isFeedforwardDirty = false
    @State private var activeChannel: FanCurveChannel = .cpu
    @State private var isDirty = false
    @State private var seeded = false

    @State private var showNewProfileSheet = false
    @State private var showRenameSheet = false
    @State private var showDeleteConfirm = false
    @State private var profileNameInput = ""

    private var selectedProfile: ScenarioProfile {
        store.managedProfiles.first(where: { $0.id == selectedProfileID })
            ?? store.managedProfiles.first
            ?? .smart
    }

    private var isCustomSelected: Bool {
        !ScenarioProfile.builtIns.contains(where: { $0.id == selectedProfile.id })
    }

    private var fanLimits: FanLimits {
        store.snapshot.fanLimits ?? .reference
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: TBSpacing.section) {
                headerRow
                QuickFanOverrideView(store: store)
                profileSelectorBar
                curveEditorCard
                smoothingSettingsCard
                thermalFuseGuardrailCard
            }
            .padding(TBSpacing.page)
        }
        .onAppear {
            if !seeded {
                seeded = true
                let initial = store.activeProfile.isFactoryAuto ? ScenarioProfile.smart.id : store.activeProfile.id
                loadProfileDraft(id: initial)
                draftMaxFeedforwardRPM = Double(store.cooperativeConfig.maxFanFeedforwardRPM)
                isFeedforwardDirty = false
            }
        }
        .onChange(of: store.profiles) { _, _ in
            if !isDirty {
                loadProfileDraft(id: selectedProfileID)
            }
        }
        .onChange(of: store.cooperativeConfig.maxFanFeedforwardRPM) { _, newValue in
            if !isFeedforwardDirty {
                draftMaxFeedforwardRPM = Double(newValue)
            }
        }
        .sheet(isPresented: $showNewProfileSheet) {
            profileNameDialog(
                title: "新建自定义场景档位",
                subtitle: "将基于「\(ThinkBookTheme.appearance(for: selectedProfile).title)」当前的双风扇曲线、平滑策略与功耗配置生成可管理档位。",
                confirmLabel: "创建并保存"
            ) { name in
                createCustomProfile(named: name)
            }
        }
        .sheet(isPresented: $showRenameSheet) {
            profileNameDialog(
                title: "重命名自定义档位",
                subtitle: "更新显示名称（保留内部 ID：\(selectedProfile.id)）。",
                confirmLabel: "保存名称"
            ) { name in
                renameSelectedCustomProfile(to: name)
            }
        }
        .alert("删除自定义档位「\(selectedProfile.name)」？", isPresented: $showDeleteConfirm) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                let idToDelete = selectedProfile.id
                store.deleteCustomProfile(idToDelete)
                loadProfileDraft(id: ScenarioProfile.smart.id)
            }
        } message: {
            Text("若该档位当前正处于激活状态，守护进程会自动切回「智能」模式。")
        }
    }

    // MARK: - Unified Header

    private var headerRow: some View {
        TBPageHeader(
            title: "风扇曲线工坊",
            subtitle: "双风扇独立插值曲线 · 平滑斜率限制 · CPU+GPU 协作前馈 · 自定义场景管理"
        ) {
            HStack(spacing: TBSpacing.controlGap) {
                if isDirty {
                    TBStatusPill("有未保存修改", color: .orange)
                }
                Button {
                    saveDraftToDaemon(andActivate: true)
                } label: {
                    Label("保存并应用", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .disabled(!store.isConnected || !isDraftValid)
            }
        }
    }

    // MARK: - Profile Selector & CRUD

    private var profileSelectorBar: some View {
        TBSectionCard(
            title: "场景档位选择",
            icon: "square.stack.3d.up",
            subtitle: "当前实测风扇：\(ThinkBookTheme.rpmPair(store.snapshot.fan1RPM, store.snapshot.fan2RPM)) RPM · 目标：\(ThinkBookTheme.rpmPair(store.snapshot.requestedRPM.fan1, store.snapshot.requestedRPM.fan2)) RPM"
        ) {
            HStack(spacing: TBSpacing.tightGap) {
                if isDirty {
                    Button("放弃更改") {
                        loadProfileDraft(id: selectedProfile.id)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Button("仅保存曲线") {
                    saveDraftToDaemon(andActivate: false)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!store.isConnected || !isDraftValid)
            }
        } content: {
            VStack(alignment: .leading, spacing: 10) {
                TBFlowLayout(spacing: 8, lineSpacing: 8) {
                    ForEach(store.managedProfiles) { profile in
                        let appearance = ThinkBookTheme.appearance(for: profile)
                        let selected = profile.id == selectedProfile.id
                        let activeInDaemon = profile.id == store.snapshot.profileID
                        Button {
                            loadProfileDraft(id: profile.id)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: appearance.icon)
                                    .foregroundStyle(selected ? appearance.accent : TBColor.textSecondary(colorScheme))
                                Text(appearance.title)
                                    .fontWeight(selected ? .semibold : .medium)
                                    .foregroundStyle(selected ? appearance.accent : TBColor.textPrimary(colorScheme))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                if activeInDaemon {
                                    Circle()
                                        .fill(.green)
                                        .frame(width: 6, height: 6)
                                }
                            }
                            .font(TBFont.body)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .fixedSize(horizontal: true, vertical: false)
                            .tahoeGlassPill(tint: selected ? appearance.accent : nil, interactive: true)
                        }
                        .buttonStyle(.plain)
                        .fixedSize(horizontal: true, vertical: false)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: TBSpacing.controlGap) {
                    Button {
                        profileNameInput = ""
                        showNewProfileSheet = true
                    } label: {
                        Label("新建自定义", systemImage: "plus")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!store.isConnected)

                    Button {
                        profileNameInput = "\(ThinkBookTheme.appearance(for: selectedProfile).title) 副本"
                        showNewProfileSheet = true
                    } label: {
                        Label("复制当前", systemImage: "doc.on.doc")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!store.isConnected)

                    if isCustomSelected {
                        Button {
                            profileNameInput = selectedProfile.name
                            showRenameSheet = true
                        } label: {
                            Label("重命名", systemImage: "pencil")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(!store.isConnected)

                        Button(role: .destructive) {
                            showDeleteConfirm = true
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(!store.isConnected)
                    } else {
                        Button {
                            restoreBuiltInDefaults()
                        } label: {
                            Label("恢复预设默认", systemImage: "arrow.counterclockwise")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(!store.isConnected)
                    }

                    Spacer()
                }
            }
        }
    }

    // MARK: - Interactive Dual Curve Card

    private var curveEditorCard: some View {
        let coop = store.cooperativeStatus
        return TBSectionCard(
            title: "双通道温控曲线编辑器",
            icon: "waveform.path.ecg",
            subtitle: "硬件安全转速范围：\(ThinkBookTheme.plainInt(min(fanLimits.minimum.fan1, fanLimits.minimum.fan2))) – \(ThinkBookTheme.plainInt(max(fanLimits.maximum.fan1, fanLimits.maximum.fan2))) RPM"
        ) {
            VStack(alignment: .leading, spacing: 10) {
                FanCurveEditorView(
                    cpuCurve: Binding(
                        get: { draftCpuCurve },
                        set: {
                            draftCpuCurve = $0
                            isDirty = true
                        }
                    ),
                    gpuCurve: Binding(
                        get: { draftGpuCurve },
                        set: {
                            draftGpuCurve = $0
                            isDirty = true
                        }
                    ),
                    activeChannel: $activeChannel,
                    currentCpuTempC: store.snapshot.ecCpuC,
                    currentGpuTempC: store.snapshot.effectiveGpuC,
                    minRPM: min(fanLimits.minimum.fan1, fanLimits.minimum.fan2),
                    maxRPM: max(fanLimits.maximum.fan1, fanLimits.maximum.fan2),
                    cpuFanIndex: draftSmoothing.cpuFanIndex,
                    cooperativeEnabled: coop.enabled,
                    fan1FeedforwardRPM: coop.fan1FeedforwardRPM,
                    fan2FeedforwardRPM: coop.fan2FeedforwardRPM
                )

                if !isDraftValid {
                    Label("当前曲线或平滑参数超出安全校验范围（需至少 2 个严格递增温度节点）", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.red)
                }
            }
        }
    }

    // MARK: - Smoothing & Cooperative Feedforward Card

    private var smoothingSettingsCard: some View {
        let coop = store.cooperativeStatus
        let regimeColor = ThinkBookTheme.cooperativeRegimeColor(coop.regime)
        let roundedDraftFF = Int(draftMaxFeedforwardRPM.rounded())
        let ffChanged = roundedDraftFF != store.cooperativeConfig.maxFanFeedforwardRPM

        return TBSectionCard(
            title: "闭环平滑、双扇联动与协作前馈",
            icon: "waveform.path",
            subtitle: "ThermalController 实时状态机参数"
        ) {
            VStack(alignment: .leading, spacing: 14) {
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 12) {
                    GridRow {
                        smoothingSlider(
                            title: "滞回温差 (hysteresisC)",
                            value: binding(\.hysteresisC),
                            range: 0...15,
                            step: 1,
                            unit: "°C"
                        )
                        smoothingSlider(
                            title: "降速延时 (fallDelaySec)",
                            value: binding(\.fallDelaySec),
                            range: 0...60,
                            step: 1,
                            unit: "s"
                        )
                    }

                    GridRow {
                        smoothingSlider(
                            title: "升速斜率 (maxRampUp)",
                            value: binding(\.maxRampUpRPMPerSec),
                            range: 100...2000,
                            step: 50,
                            unit: "RPM/s"
                        )
                        smoothingSlider(
                            title: "降速斜率 (maxRampDown)",
                            value: binding(\.maxRampDownRPMPerSec),
                            range: 50...1000,
                            step: 25,
                            unit: "RPM/s"
                        )
                    }

                    GridRow {
                        smoothingSlider(
                            title: "共享热管最大转速差",
                            value: Binding(
                                get: { Double(draftSmoothing.sharedHeatsinkDeltaRPM) },
                                set: {
                                    draftSmoothing.sharedHeatsinkDeltaRPM = Int($0.rounded())
                                    isDirty = true
                                }
                            ),
                            range: 0...2000,
                            step: 100,
                            unit: "RPM"
                        )
                        smoothingSlider(
                            title: "紧急拉满温度阈值",
                            value: binding(\.emergencyTempC),
                            range: 80...96,
                            step: 1,
                            unit: "°C"
                        )
                    }
                }

                Divider().opacity(0.35)

                HStack {
                    Text("CPU 主控风扇索引 (cpuFanIndex)")
                        .font(.system(size: 12, weight: .medium))
                    Spacer()
                    TBSegmentedControl(
                        selection: Binding(
                            get: { draftSmoothing.cpuFanIndex },
                            set: {
                                draftSmoothing.cpuFanIndex = $0
                                isDirty = true
                            }
                        ),
                        controlWidth: 240
                    ) {
                        Text("Fan 1 (通道 0)").tag(0)
                        Text("Fan 2 (通道 1)").tag(1)
                    }
                }

                Divider().opacity(0.35)

                // CPU+GPU Cooperative Feedforward Section
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: TBSpacing.controlGap) {
                        Label("CPU+GPU 协作前馈", systemImage: "arrow.triangle.2.circlepath")
                            .font(.system(size: 12.5, weight: .semibold))
                        TBStatusPill(
                            coop.enabled ? coop.regime.displayName : "协作未开启",
                            icon: coop.enabled ? ThinkBookTheme.cooperativeRegimeIcon(coop.regime) : "circle.slash",
                            color: coop.enabled ? regimeColor : .secondary,
                            compact: true
                        )
                        Spacer()
                        if !coop.enabled {
                            Button("开启协作") {
                                store.setCooperativeEnabled(true, triggerHUD: true)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .tint(.indigo)
                            .disabled(!store.isConnected)
                        }
                        Button {
                            applyFeedforwardLimit()
                        } label: {
                            Label("应用前馈上限", systemImage: "checkmark")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .tint(.indigo)
                        .disabled(!store.isConnected || !ffChanged)
                    }

                    smoothingSlider(
                        title: "最大热导前馈转速上限 (maxFanFeedforwardRPM)",
                        value: Binding(
                            get: { draftMaxFeedforwardRPM },
                            set: {
                                draftMaxFeedforwardRPM = $0
                                isFeedforwardDirty = true
                            }
                        ),
                        range: 0...1200,
                        step: 50,
                        unit: "RPM"
                    )

                    HStack(spacing: 14) {
                        HStack(spacing: 5) {
                            Text("实时前馈增量")
                                .foregroundStyle(.secondary)
                            Text("F1 +\(ThinkBookTheme.plainInt(coop.fan1FeedforwardRPM)) / F2 +\(ThinkBookTheme.plainInt(coop.fan2FeedforwardRPM)) RPM")
                                .fontWeight(.semibold)
                                .foregroundStyle((coop.fan1FeedforwardRPM > 0 || coop.fan2FeedforwardRPM > 0) ? .indigo : .secondary)
                        }

                        Text("·")
                            .foregroundStyle(.tertiary)

                        HStack(spacing: 5) {
                            Text("有效共享热管差")
                                .foregroundStyle(.secondary)
                            if let effectiveDelta = coop.effectiveSharedDeltaRPM {
                                Text("\(ThinkBookTheme.plainInt(effectiveDelta)) RPM")
                                    .fontWeight(.semibold)
                                    .foregroundStyle(regimeColor)
                            } else {
                                Text("\(ThinkBookTheme.plainInt(draftSmoothing.sharedHeatsinkDeltaRPM)) RPM（档位基线）")
                                    .fontWeight(.medium)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Spacer()

                        if coop.enabled && !coop.reason.isEmpty {
                            Text(coop.reason)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                    .font(TBFont.caption)
                    .monospacedDigit()
                }
                .padding(TBSpacing.compactCardPadding)
                .tahoeCard(
                    cornerRadius: TBRadius.nested,
                    tint: coop.enabled ? regimeColor : nil
                )
            }
        }
    }

    private func smoothingSlider(
        title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        unit: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(ThinkBookTheme.plainInt(Int(value.wrappedValue.rounded()))) \(unit)")
                    .font(.system(size: 11.5, weight: .semibold))
                    .monospacedDigit()
            }
            Slider(value: value, in: range, step: step)
                .controlSize(.small)
        }
    }

    // MARK: - Guardrail Card

    private var thermalFuseGuardrailCard: some View {
        TBSectionCard(
            title: "守护进程不可绕过安全护栏（与 UI 存活无关）",
            icon: "shield.checkered",
            tint: .orange,
            highlighted: false
        ) {
            VStack(alignment: .leading, spacing: 5) {
                guardrailBullet("手动定速高温熔断：EC CPU ≥ 92°C 或 GPU ≥ 88°C 时，强制覆盖手动转速并拉升至 ≥90% 最大转速。")
                guardrailBullet("极温直通拉满：CPU ≥ 96°C 或 GPU ≥ 94°C（或低于曲线紧急阈值）时，绕过斜率限制直接下发 5500 RPM。")
                guardrailBullet("失速锁死与内核看门狗：实测转速持续 5 秒低于目标 800 RPM 以上自动锁定故障并交还 EC；ThinkBookFan.kext 每 5 秒无续约自动释放控制权。")
            }
        }
    }

    private func guardrailBullet(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text("•").foregroundStyle(.orange)
            Text(text)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Profile Name Dialog

    private func profileNameDialog(
        title: String,
        subtitle: String,
        confirmLabel: String,
        onConfirm: @escaping (String) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.system(size: 16, weight: .bold))
            Text(subtitle)
                .font(TBFont.body)
                .foregroundStyle(.secondary)

            TextField("输入场景名称（如：夜间编译、静音游戏）", text: $profileNameInput)
                .textFieldStyle(.roundedBorder)

            HStack {
                Spacer()
                Button("取消") {
                    showNewProfileSheet = false
                    showRenameSheet = false
                }
                .keyboardShortcut(.cancelAction)

                Button(confirmLabel) {
                    let trimmed = profileNameInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    showNewProfileSheet = false
                    showRenameSheet = false
                    onConfirm(trimmed)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(profileNameInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(TBSpacing.page)
        .frame(width: 390)
    }

    // MARK: - Helpers

    private var isDraftValid: Bool {
        ScenarioProfile.isValidCurve(draftCpuCurve)
            && ScenarioProfile.isValidCurve(draftGpuCurve)
            && draftSmoothing.isValid
    }

    private func binding(_ keyPath: WritableKeyPath<FanSmoothingConfig, Double>) -> Binding<Double> {
        Binding(
            get: { draftSmoothing[keyPath: keyPath] },
            set: {
                draftSmoothing[keyPath: keyPath] = $0
                isDirty = true
            }
        )
    }

    private func applyFeedforwardLimit() {
        var next = store.cooperativeConfig
        next.maxFanFeedforwardRPM = Int(draftMaxFeedforwardRPM.rounded())
        store.setCooperativeConfig(next.clamped, triggerHUD: true)
        isFeedforwardDirty = false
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
    }

    private func saveDraftToDaemon(andActivate: Bool) {
        store.updateProfileCurve(
            profileID: selectedProfile.id,
            cpuCurve: draftCpuCurve,
            gpuCurve: draftGpuCurve,
            smoothing: draftSmoothing
        )
        isDirty = false
        if andActivate && store.snapshot.profileID != selectedProfile.id {
            store.selectProfile(selectedProfile.id, triggerHUD: true)
        }
    }

    private func restoreBuiltInDefaults() {
        guard let builtIn = ScenarioProfile.builtIns.first(where: { $0.id == selectedProfile.id }) else { return }
        draftCpuCurve = builtIn.cpuCurve
        draftGpuCurve = builtIn.gpuCurve
        draftSmoothing = builtIn.smoothing
        store.updateProfileCurve(
            profileID: builtIn.id,
            cpuCurve: builtIn.cpuCurve,
            gpuCurve: builtIn.gpuCurve,
            smoothing: builtIn.smoothing
        )
        isDirty = false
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
        let uniqueID = "\(prefix)-\(Int(Date().timeIntervalSince1970) % 100000)"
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
        store.saveCustomProfile(newProfile)
        selectedProfileID = uniqueID
        isDirty = false
    }

    private func renameSelectedCustomProfile(to newName: String) {
        var updated = selectedProfile
        updated.name = String(newName.prefix(80))
        updated.cpuCurve = draftCpuCurve
        updated.gpuCurve = draftGpuCurve
        updated.smoothing = draftSmoothing
        store.saveCustomProfile(updated)
        isDirty = false
    }
}
