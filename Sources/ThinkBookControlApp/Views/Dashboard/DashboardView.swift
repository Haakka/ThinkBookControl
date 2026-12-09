import Charts
import SwiftUI
import ThinkBookShared

private enum DashboardChartID: Hashable {
    case temperature
    case fanSpeed
    case power
    case gpuPState
}

struct DashboardView: View {
    @Bindable var store: ControlCenterStore
    @Environment(\.colorScheme) private var colorScheme
    @State private var inspectedTimestamp: Date?
    @State private var hoveredChart: DashboardChartID?
    @State private var containerWidth: CGFloat = 960

    private var kpiColumns: [GridItem] {
        let count = containerWidth >= 840 ? 4 : 2
        return Array(
            repeating: GridItem(.flexible(), spacing: TBSpacing.gridGap, alignment: .top),
            count: count
        )
    }

    var body: some View {
        let samples = store.historySamples
        let xDomain = chartDomain(for: samples)
        let inspectedSample = store.nearestHistorySample(to: inspectedTimestamp, in: samples)

        ScrollView {
            LazyVStack(alignment: .leading, spacing: TBSpacing.section) {
                headerRow
                kpiGrid
                cooperativeBalanceStrip
                chartToolbar(samples: samples, inspected: inspectedSample)
                temperatureChartCard(samples: samples, domain: xDomain, inspected: inspectedSample)
                fanSpeedChartCard(samples: samples, domain: xDomain, inspected: inspectedSample)
                powerChartCard(samples: samples, domain: xDomain, inspected: inspectedSample)
                gpuPStateChartCard(samples: samples, domain: xDomain, inspected: inspectedSample)
            }
            .padding(TBSpacing.page)
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            if width > 0, abs(width - containerWidth) > 1 {
                containerWidth = width
            }
        }
    }

    // MARK: - Unified Header

    private var headerRow: some View {
        let appearance = ThinkBookTheme.appearance(for: store.activeProfile)
        let coop = store.cooperativeStatus
        let regimeColor = ThinkBookTheme.cooperativeRegimeColor(coop.regime)

        return TBPageHeader(
            title: "实时遥测仪表盘",
            subtitle: "Ryzen 9 9955HX · RTX 5060 · ThinkBookFan v2.0.0 闭环监控"
        ) {
            HStack(spacing: TBSpacing.controlGap) {
                Button {
                    store.toggleCooperativeMode(triggerHUD: true)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: coop.enabled ? ThinkBookTheme.cooperativeRegimeIcon(coop.regime) : "arrow.triangle.2.circlepath")
                            .foregroundStyle(coop.enabled ? regimeColor : .secondary)
                        Text(coop.enabled ? "协作 · \(coop.regime.displayName)" : "协作 · 关")
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.plain)
                .tahoeGlassPill(tint: coop.enabled ? regimeColor : nil, interactive: true)
                .disabled(!store.isConnected)
                .help(coop.enabled ? "点击关闭 CPU+GPU 协同热功调度" : "点击开启 CPU+GPU 协同热功调度")

                if store.isConnected {
                    Menu {
                        ForEach(store.profiles) { profile in
                            let itemAppearance = ThinkBookTheme.appearance(for: profile)
                            Button {
                                store.selectProfile(profile.id, triggerHUD: true)
                            } label: {
                                if profile.id == store.snapshot.profileID {
                                    Label(itemAppearance.title, systemImage: "checkmark")
                                } else {
                                    Text("\(itemAppearance.title) · \(ThinkBookTheme.powerSpecSummary(for: profile))")
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: appearance.icon)
                                .foregroundStyle(appearance.accent)
                            Text(appearance.title)
                                .font(.system(size: 12.5, weight: .semibold))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                    }
                    .menuStyle(.borderlessButton)
                    .tahoeGlassPill(tint: appearance.accent, interactive: true)
                }

                if store.snapshot.turboBlast != nil {
                    Button {
                        store.cancelTurboBlast(triggerHUD: true)
                    } label: {
                        Label("取消强冷", systemImage: "wind")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.cyan)
                } else {
                    Button {
                        store.triggerTurboBlast(seconds: TurboBlastState.defaultDuration, triggerHUD: true)
                    } label: {
                        Label("强冷 60s", systemImage: "wind")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .tint(.cyan)
                    .disabled(!store.isConnected || store.activeProfile.isFactoryAuto)
                }
            }
        }
    }

    // MARK: - Equal-Height Responsive KPI Grid

    private var kpiGrid: some View {
        LazyVGrid(columns: kpiColumns, alignment: .leading, spacing: TBSpacing.gridGap) {
            cpuKpiCard
            gpuKpiCard
            fansKpiCard
            DashboardFrameRateKpiView(store: store)
        }
    }

    private var cpuKpiCard: some View {
        let snap = store.snapshot
        let tuning = snap.cpuTuning ?? store.activeProfile.cpuTuning
        let coop = store.cooperativeStatus
        let tempColor = ThinkBookTheme.thermalColor(for: snap.ecCpuC)
        let regimeColor = ThinkBookTheme.cooperativeRegimeColor(coop.regime)

        return TBKpiTile(
            icon: "cpu",
            title: "CPU 处理器",
            heroValue: ThinkBookTheme.tempString(snap.ecCpuC),
            heroColor: tempColor,
            badgeColor: TBSubsystem.cpu.color(colorScheme)
        ) {
            Text("C面 \(ThinkBookTheme.compactTemp(snap.ecCpuSkinC))")
                .font(TBFont.micro)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
        } secondary: {
            if let watts = snap.cpuPackagePowerW {
                VStack(alignment: .trailing, spacing: 1) {
                    Text(ThinkBookTheme.wattsString(watts))
                        .font(.system(size: 14.5, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(.indigo)
                        .lineLimit(1)
                    Text("RAPL 封装")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            } else {
                TBStatusPill("SMU v1.1 解锁 RAPL", color: .secondary, compact: true)
            }
        } footerLeading: {
            if coop.enabled, let targetW = coop.targetCpuStapmW {
                let baseW = coop.baseCpuStapmW ?? tuning?.stapmW
                Text("动态墙 \(ThinkBookTheme.plainInt(targetW))W · 基线 \(ThinkBookTheme.plainInt(baseW))W")
                    .foregroundStyle(regimeColor)
            } else if let tuning {
                Text("墙 \(ThinkBookTheme.plainInt(tuning.stapmW))/\(ThinkBookTheme.plainInt(tuning.slowW))/\(ThinkBookTheme.plainInt(tuning.fastW))W")
            } else {
                Text("当前为原厂固件托管策略")
            }
        } footerTrailing: {
            if coop.enabled, coop.targetCpuStapmW != nil {
                if coop.cpuPowerShiftW != 0 {
                    Text("\(ThinkBookTheme.signedInt(coop.cpuPowerShiftW))W")
                        .fontWeight(.semibold)
                        .foregroundStyle(regimeColor)
                } else if let tctl = coop.targetCpuTctlC ?? tuning?.tctlC {
                    Text("Tctl \(ThinkBookTheme.plainInt(tctl))°")
                }
            } else if let tuning {
                Text("Tctl \(ThinkBookTheme.plainInt(tuning.tctlC))° · \(tuning.biosCoTakeover ? "BIOS" : "CO \(ThinkBookTheme.plainInt(tuning.coAll))")")
            }
        }
    }

    private var gpuKpiCard: some View {
        let snap = store.snapshot
        let tempColor = ThinkBookTheme.thermalColor(for: snap.effectiveGpuC)
        let pStateColor = ThinkBookTheme.pStateColor(snap.gpuPState)
        let powerProgress: Double? = {
            guard let power = snap.gpuPowerW, let limit = snap.gpuPowerLimitW, limit > 0 else { return nil }
            return min(1.0, max(0.0, power / limit))
        }()
        let vramSummary: String? = {
            guard let used = snap.gpuVramUsedBytes, let total = snap.gpuVramTotalBytes, total > 0 else { return nil }
            let usedGB = Double(used) / 1_073_741_824.0
            let totalGB = Double(total) / 1_073_741_824.0
            return String(format: "VRAM %.1f/%.1fG", usedGB, totalGB)
        }()

        return TBKpiTile(
            icon: "display.2",
            title: "RTX 5060",
            heroValue: ThinkBookTheme.tempString(snap.effectiveGpuC),
            heroColor: tempColor,
            badgeColor: TBSubsystem.gpu.color(colorScheme),
            progress: powerProgress,
            progressColor: (powerProgress ?? 0) > 0.8 ? .orange : .teal,
            progressLeadingText: snap.gpuUtilPct.map { "GPU 占用 \($0)%" } ?? "TGP 功率占比",
            progressTrailingText: snap.gpuPowerLimitW.map { "TGP \(Int($0.rounded()))W" }
        ) {
            HStack(spacing: 4) {
                if let pState = snap.gpuPState {
                    TBStatusPill(pState, color: pStateColor, compact: true)
                }
                if let memC = snap.gpuMemoryC {
                    Text("显存 \(Int(memC.rounded()))°")
                        .font(TBFont.micro)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        } secondary: {
            VStack(alignment: .trailing, spacing: 1) {
                if let watts = snap.gpuPowerW {
                    Text(ThinkBookTheme.wattsString(watts))
                        .font(.system(size: 14.5, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(.teal)
                        .lineLimit(1)
                    if let clk = snap.gpuGraphicsClockMHz {
                        Text("\(ThinkBookTheme.plainInt(clk)) MHz")
                            .font(.system(size: 9.5))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else if let avg = snap.gpuPowerAvgW {
                        Text("均值 \(ThinkBookTheme.wattsString(avg))")
                            .font(.system(size: 9.5))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                } else if let age = snap.gpuSampleAgeSec {
                    Text(String(format: "%.1fs 前", age))
                        .font(TBFont.micro)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        } footerLeading: {
            if let vramSummary {
                Text(vramSummary)
            } else {
                Text("EC \(ThinkBookTheme.tempString(snap.ecGpuC))")
            }
        } footerTrailing: {
            if let memClk = snap.gpuMemoryClockMHz, memClk > 0 {
                Text("显频 \(ThinkBookTheme.plainInt(memClk)) MHz")
            } else {
                Text("NVRM \(ThinkBookTheme.tempString(snap.nvrmGpuC))")
            }
        }
    }

    private var fansKpiCard: some View {
        let snap = store.snapshot
        let coop = store.cooperativeStatus
        let leaseProgress = min(1.0, max(0.0, Double(snap.leaseRemainingMs) / 5000.0))
        let maxFeedforward = max(coop.fan1FeedforwardRPM, coop.fan2FeedforwardRPM)
        let cpuIdx = store.activeProfile.smoothing.cpuFanIndex
        let cpuRPM = cpuIdx == 0 ? snap.fan1RPM : snap.fan2RPM
        let gpuRPM = cpuIdx == 0 ? snap.fan2RPM : snap.fan1RPM

        return TBKpiTile(
            icon: "fanblades.fill",
            title: "EC 双涡轮风扇 (CPU/GPU)",
            heroValue: ThinkBookTheme.rpmPair(cpuRPM, gpuRPM),
            heroUnit: "RPM",
            heroColor: .cyan,
            compactHero: true,
            badgeColor: TBSubsystem.network.color(colorScheme),
            progress: leaseProgress,
            progressColor: leaseProgress > 0.35 ? .cyan : .orange,
            progressLeadingText: "EC 共享热管双扇 · 5s 租约",
            progressTrailingText: "\(ThinkBookTheme.plainInt(snap.leaseRemainingMs)) ms"
        ) {
            TBStatusPill(snap.action.rawValue.uppercased(), color: .cyan, compact: true)
        } secondary: {
            if coop.enabled, maxFeedforward > 0 {
                let tag = coop.gpuPowerFeedforwardRPM > 0
                    ? "+\(ThinkBookTheme.plainInt(maxFeedforward)) 功率前馈"
                    : "+\(ThinkBookTheme.plainInt(maxFeedforward)) 预前馈"
                TBStatusPill(tag, color: .indigo, compact: true)
            }
        } footerLeading: {
            Text("目标 \(ThinkBookTheme.rpmPair(snap.requestedRPM.fan1, snap.requestedRPM.fan2))")
        } footerTrailing: {
            Text(snap.reason)
        }
    }

    // MARK: - CPU+GPU Cooperative Thermal/Power Balance Strip

    private var cooperativeBalanceStrip: some View {
        let coop = store.cooperativeStatus
        let config = store.cooperativeConfig

        return Group {
            if coop.enabled {
                activeCooperativeStrip(coop: coop, config: config)
            } else {
                disabledCooperativeStrip(config: config)
            }
        }
    }

    private func activeCooperativeStrip(coop: CooperativeStatus, config: CooperativeConfig) -> some View {
        let regimeColor = ThinkBookTheme.cooperativeRegimeColor(coop.regime)
        let policyColor = ThinkBookTheme.cooperativePolicyColor(coop.policy)
        let baseStapm = coop.baseCpuStapmW ?? store.snapshot.cpuTuning?.stapmW ?? store.activeProfile.cpuTuning?.stapmW ?? 55
        let targetStapm = coop.targetCpuStapmW ?? baseStapm
        let stapmRatio = baseStapm > 0 ? min(1.0, max(0.0, Double(targetStapm) / Double(baseStapm))) : 1.0
        let gpuPressure = min(1.0, max(0.0, coop.gpuThermalPressure))
        let skinTemp = store.snapshot.ecCpuSkinC
        let skinHeadroom = skinTemp.map { config.skinTempTargetC - $0 }
        let skinPressure = min(1.0, max(0.0, coop.skinThermalPressure))

        return TBSectionCard(
            title: "CPU+GPU 协同热功平衡",
            icon: "arrow.triangle.2.circlepath",
            tint: regimeColor,
            padding: TBSpacing.cardPadding
        ) {
            HStack(spacing: TBSpacing.tightGap) {
                TBStatusPill(
                    coop.regime.displayName,
                    icon: ThinkBookTheme.cooperativeRegimeIcon(coop.regime),
                    color: regimeColor,
                    compact: true
                )
                TBStatusPill(
                    coop.policy.displayName,
                    icon: ThinkBookTheme.cooperativePolicyIcon(coop.policy),
                    color: policyColor,
                    compact: true
                )
                if let src = coop.gpuControlSource {
                    TBStatusPill(
                        src == "power" ? "RUSD 功率闭环" : "温控回退",
                        icon: src == "power" ? "bolt.fill" : "thermometer.medium",
                        color: src == "power" ? .teal : .secondary,
                        compact: true
                    )
                }
                if let total = coop.combinedPowerW, let budget = coop.combinedPowerBudgetW {
                    let headroom = coop.combinedPowerHeadroomW ?? (budget - total)
                    Text("合计 \(Int(total.rounded()))/\(Int(budget.rounded()))W（余量 \(ThinkBookTheme.signedInt(Int(headroom.rounded())))W）")
                        .font(.system(size: 10.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(headroom < 0 ? .orange : .teal)
                        .lineLimit(1)
                } else if !coop.reason.isEmpty {
                    Text(coop.reason)
                        .font(TBFont.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        } content: {
            HStack(alignment: .top, spacing: 16) {
                // Column 1: STAPM Power Shift
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("CPU 动态 STAPM 墙")
                            .font(TBFont.micro)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(ThinkBookTheme.plainInt(baseStapm))W → \(ThinkBookTheme.plainInt(targetStapm))W")
                            .font(.system(size: 11, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                        if coop.cpuPowerShiftW != 0 {
                            Text("(\(ThinkBookTheme.signedInt(coop.cpuPowerShiftW))W)")
                                .font(.system(size: 10.5, weight: .bold))
                                .monospacedDigit()
                                .foregroundStyle(regimeColor)
                        }
                    }
                    metricProgressBar(progress: stapmRatio, color: regimeColor)
                }
                .frame(maxWidth: .infinity)

                // Column 2: GPU Pressure & Skin Headroom
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("GPU 热压 / C面余量")
                            .font(TBFont.micro)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("GPU \(ThinkBookTheme.plainInt(Int((gpuPressure * 100).rounded())))%")
                            .font(.system(size: 11, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(gpuPressure >= 0.75 ? .orange : .cyan)
                        Text("·")
                            .foregroundStyle(.tertiary)
                        if let skinHeadroom {
                            let rounded = Int(skinHeadroom.rounded())
                            Text("C面 \(ThinkBookTheme.signedInt(rounded))°C")
                                .font(.system(size: 11, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(skinHeadroom <= 2 ? .red : (skinHeadroom <= 5 ? .orange : .teal))
                        } else {
                            Text("目标 \(ThinkBookTheme.plainInt(Int(config.skinTempTargetC.rounded())))°C")
                                .font(TBFont.micro)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                    HStack(spacing: 6) {
                        metricProgressBar(progress: gpuPressure, color: gpuPressure >= 0.75 ? .orange : .cyan)
                        metricProgressBar(progress: skinPressure, color: skinPressure >= 0.8 ? .red : .purple)
                    }
                }
                .frame(maxWidth: .infinity)

                // Column 3: Fan Feedforward Delta
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("双扇预前馈增量")
                            .font(TBFont.micro)
                            .foregroundStyle(.secondary)
                        Spacer()
                        let ff1 = coop.fan1FeedforwardRPM
                        let ff2 = coop.fan2FeedforwardRPM
                        if ff1 > 0 || ff2 > 0 {
                            Text("+\(ThinkBookTheme.plainInt(ff1)) / +\(ThinkBookTheme.plainInt(ff2)) RPM")
                                .font(.system(size: 11, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(.indigo)
                        } else {
                            Text("0 / 0 RPM")
                                .font(TBFont.micro)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                    let maxCap = max(1, config.maxFanFeedforwardRPM)
                    let ffProgress = min(1.0, Double(max(coop.fan1FeedforwardRPM, coop.fan2FeedforwardRPM)) / Double(maxCap))
                    metricProgressBar(progress: ffProgress, color: .indigo)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func disabledCooperativeStrip(config: CooperativeConfig) -> some View {
        HStack(spacing: 10) {
            Label("CPU+GPU 协同热功调度", systemImage: "arrow.triangle.2.circlepath")
                .font(TBFont.sectionTitle)
                .lineLimit(1)

            TBStatusPill("已关闭", color: .secondary, compact: true)

            Text("策略预设：\(config.policy.displayName) · \(config.policy.summary)")
                .font(TBFont.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 8)

            Button {
                store.setCooperativeEnabled(true, triggerHUD: true)
            } label: {
                Label("开启 CPU+GPU 协作", systemImage: "sparkles")
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .tint(.indigo)
            .disabled(!store.isConnected)
        }
        .padding(.horizontal, TBSpacing.cardPadding)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .tahoeCard(cornerRadius: TBRadius.card)
    }

    private func metricProgressBar(progress: Double, color: Color) -> some View {
        let clamped = min(1.0, max(0.0, progress))
        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(TBColor.track(colorScheme))
                Capsule()
                    .fill(color)
                    .frame(width: max(0, geo.size.width * clamped))
            }
        }
        .frame(height: 5)
    }

    // MARK: - Chart Controls Toolbar

    private func chartToolbar(samples: [TelemetryHistorySample], inspected: TelemetryHistorySample?) -> some View {
        HStack(spacing: 12) {
            TBSegmentedControl(
                label: "时间窗口",
                selection: $store.selectedTimeWindow,
                controlWidth: 164
            ) {
                ForEach(TelemetryTimeWindow.allCases) { window in
                    Text(window.title).tag(window)
                }
            }

            Text("采样 \(ThinkBookTheme.plainInt(store.windowRawSampleCount)) / \(ThinkBookTheme.plainInt(store.selectedTimeWindow.maxSamples)) 帧（总缓存 \(ThinkBookTheme.plainInt(store.totalBufferedSamples))）")
                .font(TBFont.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer(minLength: 8)

            if let inspected {
                HStack(spacing: 8) {
                    Text(inspected.timestamp, format: .dateTime.hour().minute().second())
                        .foregroundStyle(.secondary)
                    Text("CPU \(ThinkBookTheme.tempString(inspected.ecCpuC))")
                        .foregroundStyle(ThinkBookTheme.thermalColor(for: inspected.ecCpuC))
                    Text("GPU \(ThinkBookTheme.tempString(inspected.effectiveGpuC))")
                        .foregroundStyle(ThinkBookTheme.thermalColor(for: inspected.effectiveGpuC))
                    Text("风扇 \(ThinkBookTheme.compactRPM(inspected.fan1RPM))/\(ThinkBookTheme.compactRPM(inspected.fan2RPM))")
                        .foregroundStyle(.cyan)
                    if let w = inspected.cpuPackagePowerW {
                        Text("CPU \(ThinkBookTheme.wattsString(w))")
                            .foregroundStyle(.indigo)
                    }
                    if let gw = inspected.gpuPowerW {
                        Text("GPU \(ThinkBookTheme.wattsString(gw))")
                            .foregroundStyle(.teal)
                    }
                }
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .tahoeGlassPill(interactive: false)
            }
        }
    }

    // MARK: - Chart 1: Core Temperatures (240Hz-Safe Decoupled Plot + Overlay Crosshair)

    private func temperatureChartCard(
        samples: [TelemetryHistorySample],
        domain: ClosedRange<Date>,
        inspected: TelemetryHistorySample?
    ) -> some View {
        let tempValues = samples.flatMap { sample in
            [sample.ecCpuC, sample.effectiveGpuC, sample.ecCpuSkinC].compactMap { $0 }
        }
        let yDomain = ChartYDomain.temperature(values: tempValues, referenceValues: [92])
        let peakBadge = yDomain.peakValue.map { "峰值 \(ThinkBookTheme.plainInt(Int($0.rounded())))°C" }

        return TBChartCard(
            title: "核心温度趋势 (°C)",
            icon: "thermometer.medium",
            badgeColor: .orange,
            peakBadge: peakBadge,
            peakBadgeColor: ThinkBookTheme.thermalColor(for: yDomain.peakValue),
            glitchCount: store.daemonHealth.sensorGlitchesRejected,
            isEmpty: samples.isEmpty,
            emptyMessage: "等待 1Hz 遥测数据写入环形缓冲...",
            emptyHeight: 175
        ) {
            HStack(spacing: 10) {
                TBChartLegendItem(color: .orange, text: "CPU EC")
                TBChartLegendItem(color: TBSubsystem.gpu.color(colorScheme), text: "GPU 有效")
                TBChartLegendItem(color: .purple, text: "C面皮肤", dashed: true)
            }
        } content: {
            TemperatureChartPlot(
                samples: samples,
                domain: domain,
                yDomain: yDomain,
                colorScheme: colorScheme,
                gpuColor: TBSubsystem.gpu.color(colorScheme)
            )
            .equatable()
            .chartOverlay { proxy in
                scrubOverlay(
                    proxy: proxy,
                    domain: domain,
                    chartID: .temperature,
                    inspected: inspected,
                    calloutHalfWidth: 122
                ) { sample in
                    HStack(spacing: 6) {
                        Text(sample.timestamp, format: .dateTime.minute().second())
                            .foregroundStyle(.secondary)
                        Text("CPU \(ThinkBookTheme.tempString(sample.ecCpuC))")
                            .foregroundStyle(.orange)
                        Text("GPU \(ThinkBookTheme.tempString(sample.effectiveGpuC))")
                            .foregroundStyle(TBSubsystem.gpu.color(colorScheme))
                        if let skin = sample.ecCpuSkinC {
                            Text("C面 \(ThinkBookTheme.compactTemp(skin))")
                                .foregroundStyle(.purple)
                        }
                    }
                }
            }
            .transaction { $0.animation = nil }
            .frame(height: 175)
        }
    }

    // MARK: - Chart 2: Dual Fan RPMs

    private func fanSpeedChartCard(
        samples: [TelemetryHistorySample],
        domain: ClosedRange<Date>,
        inspected: TelemetryHistorySample?
    ) -> some View {
        let fanLimits = store.snapshot.fanLimits ?? .reference
        var rpmValues: [Double] = []
        rpmValues.reserveCapacity(samples.count * 4)
        for sample in samples {
            if let f1 = sample.fan1RPM { rpmValues.append(Double(f1)) }
            if let f2 = sample.fan2RPM { rpmValues.append(Double(f2)) }
            if sample.requestedFan1RPM > 0 { rpmValues.append(Double(sample.requestedFan1RPM)) }
            if sample.requestedFan2RPM > 0 { rpmValues.append(Double(sample.requestedFan2RPM)) }
        }
        let minHint = min(1200, min(fanLimits.minimum.fan1, fanLimits.minimum.fan2))
        let maxHint = max(5600, max(fanLimits.maximum.fan1, fanLimits.maximum.fan2))
        let yDomain = ChartYDomain.fanRPM(values: rpmValues, minHint: minHint, maxHint: maxHint)
        let peakBadge = yDomain.peakValue.map { "峰值 \(ThinkBookTheme.plainInt(Int($0.rounded()))) RPM" }

        return TBChartCard(
            title: "双风扇转速闭环 (RPM)",
            icon: "fanblades",
            badgeColor: .cyan,
            peakBadge: peakBadge,
            peakBadgeColor: .cyan,
            isEmpty: samples.isEmpty,
            emptyMessage: "等待风扇转速采样...",
            emptyHeight: 165
        ) {
            HStack(spacing: 10) {
                TBChartLegendItem(color: .cyan, text: "Fan 1")
                TBChartLegendItem(color: .blue, text: "Fan 2")
                TBChartLegendItem(color: .cyan.opacity(0.75), text: "目标 1", dashed: true)
                TBChartLegendItem(color: .blue.opacity(0.75), text: "目标 2", dashed: true)
            }
        } content: {
            FanSpeedChartPlot(samples: samples, domain: domain, yDomain: yDomain, colorScheme: colorScheme)
                .equatable()
                .chartOverlay { proxy in
                    scrubOverlay(
                        proxy: proxy,
                        domain: domain,
                        chartID: .fanSpeed,
                        inspected: inspected,
                        calloutHalfWidth: 132
                    ) { sample in
                        HStack(spacing: 6) {
                            Text(sample.timestamp, format: .dateTime.minute().second())
                                .foregroundStyle(.secondary)
                            Text("实测 \(ThinkBookTheme.rpmPair(sample.fan1RPM, sample.fan2RPM))")
                                .foregroundStyle(.cyan)
                            if sample.requestedFan1RPM > 0 || sample.requestedFan2RPM > 0 {
                                Text("目标 \(ThinkBookTheme.rpmPair(sample.requestedFan1RPM, sample.requestedFan2RPM))")
                                    .foregroundStyle(.secondary)
                            }
                            let maxFF = max(sample.fan1FeedforwardRPM, sample.fan2FeedforwardRPM)
                            if maxFF > 0 {
                                Text("+\(ThinkBookTheme.plainInt(maxFF))")
                                    .foregroundStyle(.indigo)
                            }
                        }
                    }
                }
                .transaction { $0.animation = nil }
                .frame(height: 165)
        }
    }

    // MARK: - Chart 3: CPU + GPU Power & Dynamic Cooperative STAPM

    private func powerChartCard(
        samples: [TelemetryHistorySample],
        domain: ClosedRange<Date>,
        inspected: TelemetryHistorySample?
    ) -> some View {
        let hasRAPL = samples.contains { $0.cpuPackagePowerW != nil }
        let hasGpuPower = samples.contains { $0.gpuPowerW != nil }
        let hasCoopTarget = samples.contains { $0.coopEnabled && $0.coopTargetStapmW != nil }
        var powerValues: [Double] = []
        powerValues.reserveCapacity(samples.count * 2)
        var refValues: [Double] = []
        refValues.reserveCapacity(samples.count * 3)
        for sample in samples {
            if let cpuW = sample.cpuPackagePowerW { powerValues.append(cpuW) }
            if let gpuW = sample.gpuPowerW { powerValues.append(gpuW) }
            if let s = sample.stapmLimitW { refValues.append(Double(s)) }
            if let sl = sample.slowLimitW { refValues.append(Double(sl)) }
            if sample.coopEnabled, let dyn = sample.coopTargetStapmW { refValues.append(Double(dyn)) }
        }
        let yDomain = ChartYDomain.powerWatts(values: powerValues, referenceValues: refValues)
        let peakBadge: String? = {
            let maxCpu = samples.compactMap(\.cpuPackagePowerW).max()
            let maxGpu = samples.compactMap(\.gpuPowerW).max()
            if let c = maxCpu, let g = maxGpu {
                return String(format: "CPU峰 %.0fW · GPU峰 %.0fW", c, g)
            }
            return yDomain.peakValue.map { String(format: "峰值 %.1fW", $0) }
        }()

        return TBChartCard(
            title: "CPU + GPU 实时功耗与动态墙 (W)",
            icon: "bolt.fill",
            badgeColor: TBSubsystem.cpu.color(colorScheme),
            peakBadge: peakBadge,
            peakBadgeColor: hasGpuPower ? TBSubsystem.gpu.color(colorScheme) : .indigo,
            glitchCount: store.daemonHealth.raplGlitchesRejected,
            isEmpty: samples.isEmpty,
            emptyMessage: "等待功耗采样...",
            emptyHeight: 155
        ) {
            HStack(spacing: 10) {
                if hasRAPL {
                    TBChartLegendItem(color: TBSubsystem.cpu.color(colorScheme), text: "CPU RAPL")
                }
                if hasGpuPower {
                    TBChartLegendItem(color: TBSubsystem.gpu.color(colorScheme), text: "GPU RUSD")
                }
                TBChartLegendItem(color: .green, text: "STAPM 墙", dashed: true)
                if hasCoopTarget {
                    TBChartLegendItem(color: .cyan, text: "动态协作 STAPM", dashed: true)
                }
            }
        } content: {
            PowerChartPlot(
                samples: samples,
                domain: domain,
                yDomain: yDomain,
                colorScheme: colorScheme,
                cpuColor: TBSubsystem.cpu.color(colorScheme),
                gpuColor: TBSubsystem.gpu.color(colorScheme)
            )
            .equatable()
            .chartOverlay { proxy in
                scrubOverlay(
                    proxy: proxy,
                    domain: domain,
                    chartID: .power,
                    inspected: inspected,
                    calloutHalfWidth: 158
                ) { sample in
                    HStack(spacing: 6) {
                        Text(sample.timestamp, format: .dateTime.minute().second())
                            .foregroundStyle(.secondary)
                        if let w = sample.cpuPackagePowerW {
                            Text("CPU \(ThinkBookTheme.wattsString(w))")
                                .foregroundStyle(TBSubsystem.cpu.color(colorScheme))
                        }
                        if let gw = sample.gpuPowerW {
                            Text("GPU \(ThinkBookTheme.wattsString(gw))")
                                .foregroundStyle(TBSubsystem.gpu.color(colorScheme))
                        }
                        if let total = sample.combinedPowerW {
                            Text("合 \(Int(total.rounded()))W")
                                .foregroundStyle(.primary)
                        }
                    }
                }
            }
            .transaction { $0.animation = nil }
            .frame(height: 155)
        }
    }

    // MARK: - Chart 4: GPU P-State Timeline

    private func gpuPStateChartCard(
        samples: [TelemetryHistorySample],
        domain: ClosedRange<Date>,
        inspected: TelemetryHistorySample?
    ) -> some View {
        let pStateValues = samples.compactMap { $0.gpuPStateLevel.map(Double.init) }
        let yDomain = ChartYDomain.gpuPState(values: pStateValues)
        let bestLevel = pStateValues.min().map { Int($0.rounded()) }
        let peakBadge = bestLevel.map { "最高性能 P\(ThinkBookTheme.plainInt($0))" }
        let peakColor = bestLevel.map { ThinkBookTheme.pStateColor("P\($0)") } ?? TBSubsystem.gpu.color(colorScheme)

        return TBChartCard(
            title: "RTX 5060 GPU P-State 状态",
            icon: "bolt.horizontal.circle",
            badgeColor: TBSubsystem.gpu.color(colorScheme),
            peakBadge: peakBadge,
            peakBadgeColor: peakColor,
            isEmpty: samples.isEmpty,
            emptyMessage: "等待 GPU P-State 采样...",
            emptyHeight: 92
        ) {
            HStack(spacing: 10) {
                Text("P0 全速 → P8 待机")
                    .font(TBFont.micro)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                TBChartLegendItem(color: .orange, text: "P0–P2 全速")
                TBChartLegendItem(color: .blue, text: "P3–P5 中载")
                TBChartLegendItem(color: .teal, text: "P8+ 待机")
            }
        } content: {
            GpuPStateChartPlot(samples: samples, domain: domain, yDomain: yDomain, colorScheme: colorScheme)
                .equatable()
                .chartOverlay { proxy in
                    scrubOverlay(
                        proxy: proxy,
                        domain: domain,
                        chartID: .gpuPState,
                        inspected: inspected,
                        calloutHalfWidth: 96
                    ) { sample in
                        HStack(spacing: 6) {
                            Text(sample.timestamp, format: .dateTime.minute().second())
                                .foregroundStyle(.secondary)
                            Text(sample.gpuPState ?? "—")
                                .foregroundStyle(ThinkBookTheme.pStateColor(sample.gpuPState))
                            if let util = sample.gpuUtilPct {
                                Text("占用 \(util)%")
                                    .foregroundStyle(.cyan)
                            }
                            if let clk = sample.gpuGraphicsClockMHz {
                                Text("\(ThinkBookTheme.plainInt(clk))MHz")
                                    .foregroundStyle(.indigo)
                            }
                            Text("GPU \(ThinkBookTheme.tempString(sample.effectiveGpuC))")
                                .foregroundStyle(ThinkBookTheme.thermalColor(for: sample.effectiveGpuC))
                        }
                    }
                }
                .transaction { $0.animation = nil }
                .frame(height: 92)
        }
    }

    // MARK: - Scrubbing Overlay with O(1) Crosshair & Anchored Callout

    private func scrubOverlay<Callout: View>(
        proxy: ChartProxy,
        domain: ClosedRange<Date>,
        chartID: DashboardChartID,
        inspected: TelemetryHistorySample?,
        calloutHalfWidth: CGFloat,
        @ViewBuilder callout: @escaping (TelemetryHistorySample) -> Callout
    ) -> some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(.clear)
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            if let plotAnchor = proxy.plotFrame {
                                let frame = geometry[plotAnchor]
                                let relativeX = location.x - frame.origin.x
                                if relativeX >= 0, relativeX <= frame.size.width,
                                   let date = proxy.value(atX: relativeX, as: Date.self) {
                                    let clamped = min(max(date, domain.lowerBound), domain.upperBound)
                                    let snapped = store.nearestHistorySample(to: clamped, in: store.historySamples)?.timestamp ?? clamped
                                    if inspectedTimestamp != snapped {
                                        inspectedTimestamp = snapped
                                    }
                                    if hoveredChart != chartID {
                                        hoveredChart = chartID
                                    }
                                }
                            }
                        case .ended:
                            if hoveredChart == chartID {
                                hoveredChart = nil
                                inspectedTimestamp = nil
                            }
                        }
                    }

                // O(1) Crosshair rendered in overlay so hovering NEVER rebuilds Chart marks at 240Hz
                if let inspected,
                   let plotAnchor = proxy.plotFrame,
                   let posX = proxy.position(forX: inspected.timestamp) {
                    let frame = geometry[plotAnchor]
                    let absX = frame.minX + posX

                    Rectangle()
                        .fill(Color.primary.opacity(0.32))
                        .frame(width: 1, height: frame.height)
                        .position(x: absX, y: frame.midY)
                        .allowsHitTesting(false)

                    if hoveredChart == chartID {
                        let safeHalf = min(calloutHalfWidth, max(40, frame.width * 0.45))
                        let clampedX = min(max(absX, frame.minX + safeHalf), frame.maxX - safeHalf)
                        let clampedY = frame.minY + 16

                        callout(inspected)
                            .font(.system(size: 10.5, weight: .semibold))
                            .monospacedDigit()
                            .lineLimit(1)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .tahoeGlassPill(interactive: false)
                            .frame(maxWidth: max(120, frame.width - 12))
                            .position(x: clampedX, y: clampedY)
                            .allowsHitTesting(false)
                    }
                }
            }
        }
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
}

// MARK: - 240Hz-Safe Equatable Chart Plot Subviews

private struct TemperatureChartPlot: View, Equatable {
    let samples: [TelemetryHistorySample]
    let domain: ClosedRange<Date>
    let yDomain: ChartYDomain
    let colorScheme: ColorScheme
    let gpuColor: Color

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.samples == rhs.samples
            && lhs.domain == rhs.domain
            && lhs.yDomain == rhs.yDomain
            && lhs.colorScheme == rhs.colorScheme
    }

    var body: some View {
        Chart {
            RuleMark(y: .value("熔断红线", 92))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [5, 4]))
                .foregroundStyle(.red.opacity(0.45))

            let cpuSeries = TimeSeriesPoint.series(samples, time: \.timestamp, value: \.ecCpuC)
            let gpuSeries = TimeSeriesPoint.series(samples, time: \.timestamp, value: \.effectiveGpuC)
            let skinSeries = TimeSeriesPoint.series(samples, time: \.timestamp, value: \.ecCpuSkinC)

            AreaPlot(
                cpuSeries,
                x: .value("时间", \.time),
                yStart: .value("Baseline", yDomain.range.lowerBound),
                yEnd: .value("温度", \.value),
                series: .value("传感器", "CPU")
            )
            .foregroundStyle(
                LinearGradient(
                    colors: [.orange.opacity(0.22), .orange.opacity(0.0)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            LinePlot(
                cpuSeries,
                x: .value("时间", \.time),
                y: .value("温度", \.value),
                series: .value("传感器", "CPU")
            )
            .foregroundStyle(.orange)
            .lineStyle(StrokeStyle(lineWidth: 1.75))
            LinePlot(
                gpuSeries,
                x: .value("时间", \.time),
                y: .value("温度", \.value),
                series: .value("传感器", "GPU")
            )
            .foregroundStyle(gpuColor)
            .lineStyle(StrokeStyle(lineWidth: 1.75))
            LinePlot(
                skinSeries,
                x: .value("时间", \.time),
                y: .value("温度", \.value),
                series: .value("传感器", "Skin")
            )
            .foregroundStyle(.purple.opacity(0.8))
            .lineStyle(StrokeStyle(lineWidth: 1.4, dash: [3, 3]))
        }
        .chartXScale(domain: domain)
        .chartYScale(domain: yDomain.range)
        .tbClippedPlot()
        .chartYAxis {
            AxisMarks(values: yDomain.ticks) { val in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                    .foregroundStyle(TBColor.gridLine(colorScheme))
                AxisValueLabel {
                    if let n = val.as(Double.self) {
                        Text("\(ThinkBookTheme.plainInt(Int(n.rounded())))°")
                            .font(.system(size: 10, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(TBColor.textSecondary(colorScheme))
                            .fixedSize()
                            .frame(minWidth: 34, alignment: .trailing)
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 5)) { val in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                    .foregroundStyle(TBColor.gridLine(colorScheme))
                AxisValueLabel(anchor: .top, collisionResolution: .greedy) {
                    if let date = val.as(Date.self) {
                        Text(date, format: .dateTime.minute().second())
                            .font(.system(size: 10, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(TBColor.textSecondary(colorScheme))
                            .fixedSize()
                    }
                }
            }
        }
    }
}

private struct FanSpeedChartPlot: View, Equatable {
    let samples: [TelemetryHistorySample]
    let domain: ClosedRange<Date>
    let yDomain: ChartYDomain
    let colorScheme: ColorScheme

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.samples == rhs.samples
            && lhs.domain == rhs.domain
            && lhs.yDomain == rhs.yDomain
            && lhs.colorScheme == rhs.colorScheme
    }

    var body: some View {
        Chart {
            let f1Series = TimeSeriesPoint.series(samples, time: \.timestamp, value: \.fan1RPM)
            let f2Series = TimeSeriesPoint.series(samples, time: \.timestamp, value: \.fan2RPM)
            let requestedFan1RPMSeries = TimeSeriesPoint.series(samples, time: \.timestamp, value: { $0.requestedFan1RPM > 0 ? $0.requestedFan1RPM : nil })
            let requestedFan2RPMSeries = TimeSeriesPoint.series(samples, time: \.timestamp, value: { $0.requestedFan2RPM > 0 ? $0.requestedFan2RPM : nil })

            LinePlot(
                f1Series,
                x: .value("时间", \.time),
                y: .value("转速", \.value),
                series: .value("风扇", "Fan 1")
            )
            .foregroundStyle(.cyan)
            .lineStyle(StrokeStyle(lineWidth: 1.75))
            LinePlot(
                f2Series,
                x: .value("时间", \.time),
                y: .value("转速", \.value),
                series: .value("风扇", "Fan 2")
            )
            .foregroundStyle(.blue)
            .lineStyle(StrokeStyle(lineWidth: 1.75))
            LinePlot(
                requestedFan1RPMSeries,
                x: .value("时间", \.time),
                y: .value("转速", \.value),
                series: .value("风扇", "目标 1")
            )
            .foregroundStyle(.cyan.opacity(0.6))
            .lineStyle(StrokeStyle(lineWidth: 1.25, dash: [4, 4]))
            LinePlot(
                requestedFan2RPMSeries,
                x: .value("时间", \.time),
                y: .value("转速", \.value),
                series: .value("风扇", "目标 2")
            )
            .foregroundStyle(.blue.opacity(0.6))
            .lineStyle(StrokeStyle(lineWidth: 1.25, dash: [2, 3]))
        }
        .chartXScale(domain: domain)
        .chartYScale(domain: yDomain.range)
        .tbClippedPlot()
        .chartYAxis {
            AxisMarks(values: yDomain.ticks) { val in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                    .foregroundStyle(TBColor.gridLine(colorScheme))
                AxisValueLabel {
                    if let rpm = val.as(Double.self) {
                        Text(ThinkBookTheme.compactRPM(Int(rpm.rounded())))
                            .font(.system(size: 10, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(TBColor.textSecondary(colorScheme))
                            .fixedSize()
                            .frame(minWidth: 34, alignment: .trailing)
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 5)) { val in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                    .foregroundStyle(TBColor.gridLine(colorScheme))
                AxisValueLabel(anchor: .top, collisionResolution: .greedy) {
                    if let date = val.as(Date.self) {
                        Text(date, format: .dateTime.minute().second())
                            .font(.system(size: 10, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(TBColor.textSecondary(colorScheme))
                            .fixedSize()
                    }
                }
            }
        }
    }
}

private struct PowerChartPlot: View, Equatable {
    let samples: [TelemetryHistorySample]
    let domain: ClosedRange<Date>
    let yDomain: ChartYDomain
    let colorScheme: ColorScheme
    let cpuColor: Color
    let gpuColor: Color

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.samples == rhs.samples
            && lhs.domain == rhs.domain
            && lhs.yDomain == rhs.yDomain
            && lhs.colorScheme == rhs.colorScheme
    }

    var body: some View {
        Chart {
            let stapmSeries = TimeSeriesPoint.series(samples, time: \.timestamp, value: \.stapmLimitW)
            let coopStapmSeries = TimeSeriesPoint.series(samples, time: \.timestamp, value: { $0.coopEnabled ? $0.coopTargetStapmW : nil })
            let gpuWSeries = TimeSeriesPoint.series(samples, time: \.timestamp, value: \.gpuPowerW)
            let wattsSeries = TimeSeriesPoint.series(samples, time: \.timestamp, value: \.cpuPackagePowerW)

            LinePlot(
                stapmSeries,
                x: .value("时间", \.time),
                y: .value("功率", \.value),
                series: .value("指标", "STAPM")
            )
            .foregroundStyle(.green.opacity(0.75))
            .lineStyle(StrokeStyle(lineWidth: 1.4, dash: [4, 3]))
            LinePlot(
                coopStapmSeries,
                x: .value("时间", \.time),
                y: .value("功率", \.value),
                series: .value("指标", "动态协作 STAPM")
            )
            .foregroundStyle(.cyan)
            .lineStyle(StrokeStyle(lineWidth: 2, dash: [6, 3]))
            AreaPlot(
                gpuWSeries,
                x: .value("时间", \.time),
                yStart: .value("Baseline", yDomain.range.lowerBound),
                yEnd: .value("功率", \.value),
                series: .value("指标", "GPU")
            )
            .foregroundStyle(
                LinearGradient(
                    colors: [gpuColor.opacity(0.20), gpuColor.opacity(0.0)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            LinePlot(
                gpuWSeries,
                x: .value("时间", \.time),
                y: .value("功率", \.value),
                series: .value("指标", "GPU")
            )
            .foregroundStyle(gpuColor)
            .lineStyle(StrokeStyle(lineWidth: 1.75))
            AreaPlot(
                wattsSeries,
                x: .value("时间", \.time),
                yStart: .value("Baseline", yDomain.range.lowerBound),
                yEnd: .value("功率", \.value),
                series: .value("指标", "RAPL")
            )
            .foregroundStyle(
                LinearGradient(
                    colors: [cpuColor.opacity(0.24), cpuColor.opacity(0.0)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            LinePlot(
                wattsSeries,
                x: .value("时间", \.time),
                y: .value("功率", \.value),
                series: .value("指标", "RAPL")
            )
            .foregroundStyle(cpuColor)
            .lineStyle(StrokeStyle(lineWidth: 1.75))
        }
        .chartXScale(domain: domain)
        .chartYScale(domain: yDomain.range)
        .tbClippedPlot()
        .chartYAxis {
            AxisMarks(values: yDomain.ticks) { val in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                    .foregroundStyle(TBColor.gridLine(colorScheme))
                AxisValueLabel {
                    if let w = val.as(Double.self) {
                        Text("\(ThinkBookTheme.plainInt(Int(w.rounded())))W")
                            .font(.system(size: 10, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(TBColor.textSecondary(colorScheme))
                            .fixedSize()
                            .frame(minWidth: 34, alignment: .trailing)
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 5)) { val in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                    .foregroundStyle(TBColor.gridLine(colorScheme))
                AxisValueLabel(anchor: .top, collisionResolution: .greedy) {
                    if let date = val.as(Date.self) {
                        Text(date, format: .dateTime.minute().second())
                            .font(.system(size: 10, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(TBColor.textSecondary(colorScheme))
                            .fixedSize()
                    }
                }
            }
        }
    }
}

private struct GpuPStateChartPlot: View, Equatable {
    let samples: [TelemetryHistorySample]
    let domain: ClosedRange<Date>
    let yDomain: ChartYDomain
    let colorScheme: ColorScheme

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.samples == rhs.samples
            && lhs.domain == rhs.domain
            && lhs.yDomain == rhs.yDomain
            && lhs.colorScheme == rhs.colorScheme
    }

    private struct StatePoint {
        let time: Date
        let level: Int
        let color: Color
    }

    var body: some View {
        let points = samples.compactMap { sample in
            sample.gpuPStateLevel.map {
                StatePoint(time: sample.timestamp, level: $0, color: ThinkBookTheme.pStateColor(sample.gpuPState))
            }
        }
        Chart {
            PointPlot(points, x: .value("时间", \.time), y: .value("P-State", \.level))
                .foregroundStyle(\.color)
                .symbolSize(20)
        }
        .chartXScale(domain: domain)
        .chartYScale(domain: yDomain.range)
        .tbClippedPlot()
        .chartYAxis {
            AxisMarks(values: yDomain.ticks) { val in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
                    .foregroundStyle(TBColor.gridLine(colorScheme))
                AxisValueLabel {
                    if let p = val.as(Double.self) {
                        Text("P\(ThinkBookTheme.plainInt(Int(p.rounded())))")
                            .font(.system(size: 10, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(TBColor.textSecondary(colorScheme))
                            .fixedSize()
                            .frame(minWidth: 34, alignment: .trailing)
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 5)) { val in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                    .foregroundStyle(TBColor.gridLine(colorScheme))
                AxisValueLabel(anchor: .top, collisionResolution: .greedy) {
                    if let date = val.as(Date.self) {
                        Text(date, format: .dateTime.minute().second())
                            .font(.system(size: 10, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(TBColor.textSecondary(colorScheme))
                            .fixedSize()
                    }
                }
            }
        }
    }
}

private struct DashboardFrameRateKpiView: View {
    @Bindable var store: ControlCenterStore
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let display = store.displayState
        let fps = store.frameRateState
        let fpsMode = store.preferences.menuBar.frameRateMode

        let (heroValue, heroUnit, compact): (String, String, Bool) = {
            if fpsMode == .perDisplayFps && fps.perDisplayActive && !display.displays.isEmpty {
                let vals = display.displays.map { max(0, Int((fps.perDisplayFps[$0.id] ?? 0).rounded())) }
                return (vals.map(String.init).joined(separator: "/"), "FPS", vals.count > 1)
            }
            if let hwFps = fps.roundedHardwareFps {
                return (ThinkBookTheme.plainInt(hwFps), "FPS", false)
            }
            let rates = display.displays.map(\.roundedHz).filter { $0 > 0 }
            if !rates.isEmpty {
                return (rates.map(String.init).joined(separator: "/"), "Hz", rates.count > 1)
            }
            return (ThinkBookTheme.plainInt(display.currentRoundedHz), "Hz", false)
        }()

        TBKpiTile(
            icon: display.hasExternalDisplay ? "display.2" : store.powerSource.icon,
            title: display.hasExternalDisplay ? "实时帧率与多屏" : "实时帧率与屏幕",
            heroValue: heroValue,
            heroUnit: heroUnit,
            heroColor: .primary,
            compactHero: compact,
            badgeColor: TBSubsystem.power.color(colorScheme)
        ) {
            HStack(spacing: 4) {
                TBStatusPill(
                    store.powerSource.shortTitle,
                    color: store.powerSource == .ac ? .green : .orange,
                    compact: true
                )
                if let flipUs = fps.avgFlipUs, flipUs > 0 {
                    Text(String(format: "%.0fµs", flipUs))
                        .font(TBFont.micro)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        } secondary: {
            Text(display.tooltipSummary ?? display.resolutionLabel)
                .font(TBFont.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        } footerLeading: {
            if display.distinctRatesHz.isEmpty {
                Text(display.lastError ?? "仅外接显示器或无内建模式")
            } else {
                HStack(spacing: 4) {
                    ForEach(display.distinctRatesHz, id: \.self) { hz in
                        let current = hz == display.currentRoundedHz
                        Button("\(ThinkBookTheme.plainInt(hz))Hz") {
                            store.setDisplayRefreshRate(hz: hz, showHUD: true)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .tint(current ? .teal : .secondary)
                        .font(.system(size: 10, weight: current ? .bold : .medium))
                    }
                }
            }
        } footerTrailing: {
            if let ext = display.externalDisplays.first {
                Text("外屏 \(ext.roundedHz)Hz")
                    .foregroundStyle(.teal)
            }
        }
    }
}
