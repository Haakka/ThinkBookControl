import Charts
import SwiftUI
import ThinkBookShared

struct AutoCoWizardView: View {
    let store: ControlCenterStore

    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedMode: AutoCoProbeMode = .quick
    @State private var chartMetric: ChartMetric = .temp

    private let modeColumns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
    ]

    private enum ChartMetric: String, CaseIterable, Identifiable {
        case temp
        case power
        case efficiency

        var id: String { rawValue }
        var title: String {
            switch self {
            case .temp: "稳态温度"
            case .power: "封装功耗"
            case .efficiency: "能效 / 吞吐"
            }
        }
    }

    private var probe: AutoCoProbeState {
        store.snapshot.autoCoProbe
    }

    private var biosTakeover: Bool {
        store.biosCoTakeover
    }

    private var canStartProbe: Bool {
        store.isConnected
            && !biosTakeover
            && !store.activeProfile.isFactoryAuto
            && store.snapshot.trialMode == nil
            && probe.status != .running
            && store.snapshot.ecCpuC != nil
            && store.snapshot.ecGpuC != nil
            && !store.snapshot.fullSpeed
    }

    private var allRecordedSteps: [AutoCoStepResult] {
        var list: [AutoCoStepResult] = []
        if let baseline = probe.baseline {
            list.append(baseline)
        }
        list.append(contentsOf: probe.steps)
        return list
    }

    var body: some View {
        TBSectionCard(
            title: "自动负压甜点探测器 (Auto-CO Sweet Spot Finder)",
            icon: "wand.and.stars",
            subtitle: "单核瞬态脉冲抓虚稳 + 全核稳态能效压测；全程仅存运行态日志，异常重启自动归零保护。",
            tint: .purple
        ) {
            if biosTakeover {
                infoBanner(
                    icon: "lock.shield.fill",
                    color: .indigo,
                    title: "已开启「BIOS 负压接管模式」",
                    message: "当前由 BIOS/UMAF 接管 Curve Optimizer，自动负压探测器已安全锁定以避免双端叠加负压。"
                )
            } else if store.activeProfile.isFactoryAuto {
                infoBanner(
                    icon: "shield.lefthalf.filled",
                    color: .gray,
                    title: "当前处于「原厂托管」模式",
                    message: "请先在上方或菜单栏切入任一可控场景档位（如「智能」或「野兽」），确保风扇闭环接管后再启动探测。"
                )
            }

            if probe.status == .recoveredAfterReboot || probe.holdCOAtZero {
                crashRecoveryBanner
            }

            if probe.status == .running {
                runningProgressCard
            } else {
                modeSelectionCard
            }

            if probe.status == .completed, let rec = probe.recommendedCO {
                completedRecommendationCard(recommendedCO: rec)
            } else if probe.status == .aborted, let reason = probe.reason {
                infoBanner(
                    icon: "exclamationmark.circle.fill",
                    color: .orange,
                    title: "探测已中止",
                    message: reason,
                    buttonTitle: "清除状态"
                ) {
                    store.dismissAutoCoResult()
                }
            }

            if !allRecordedSteps.isEmpty {
                resultsChartAndTable
            }
        }
    }

    // MARK: - Crash Recovery Banner

    private var crashRecoveryBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 2) {
                    Text(probe.status == .recoveredAfterReboot
                         ? "检测到上轮探测期间系统异常重启 — 已自动定位体质红线"
                         : "安全保护锁定中（重启恢复后已暂持 CO = 0）")
                        .font(.system(size: 13, weight: .bold))
                    Text("失败档位：CO \(probe.failedCO.map(ThinkBookTheme.plainInt) ?? "未知") · 上次稳定通过：CO \(ThinkBookTheme.plainInt(probe.lastPassedCO)) · 推荐安全甜点：CO \(ThinkBookTheme.plainInt(probe.recommendedCO ?? 0))")
                        .font(TBFont.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            HStack(spacing: 8) {
                if let rec = probe.recommendedCO {
                    Button {
                        store.applyAutoCoRecommendation()
                    } label: {
                        Label("应用推荐甜点值 CO \(ThinkBookTheme.plainInt(rec))", systemImage: "checkmark.seal.fill")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .disabled(!store.isConnected || biosTakeover)
                }

                Button("忽略并清除") {
                    store.dismissAutoCoResult()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!store.isConnected)
            }
        }
        .padding(TBSpacing.compactCardPadding)
        .tahoeCard(cornerRadius: TBRadius.nested, tint: .red, highlighted: true)
    }

    // MARK: - Mode Picker & Start

    private var modeSelectionCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: modeColumns, spacing: 10) {
                modeCard(
                    mode: .quick,
                    title: "快速探测 (~3 分钟)",
                    subtitle: "步进 -10 → -15 → -20 → -25",
                    detail: "每档 20s 单核脉冲 + 25s 全核压测 · 安全余量 +5"
                )
                modeCard(
                    mode: .deep,
                    title: "深度探测 (~10 分钟)",
                    subtitle: "步进 -5 → -10 → -15 → -18 → -20 → -22 → -25",
                    detail: "每档 45s 多核轮询脉冲 + 40s 全核压测 · 安全余量 +3"
                )
            }

            HStack {
                Text("探测期间请保持插电并保持正常散热环境，若硅片触底重启，开机后将自动回退并给出推荐值。")
                    .font(TBFont.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    store.startAutoCoProbe(selectedMode)
                } label: {
                    Label("启动自动探测", systemImage: "play.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.purple)
                .disabled(!canStartProbe)
            }
        }
    }

    private func modeCard(mode: AutoCoProbeMode, title: String, subtitle: String, detail: String) -> some View {
        let selected = selectedMode == mode
        return Button {
            withAnimation(.snappy(duration: 0.2)) {
                selectedMode = mode
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.purple)
                    }
                }
                Text(subtitle)
                    .font(TBFont.caption)
                    .monospacedDigit()
                    .foregroundStyle(selected ? .purple : .primary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail)
                    .font(TBFont.micro)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(TBSpacing.compactCardPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .tahoeCard(cornerRadius: TBRadius.nested, tint: .purple, highlighted: selected, interactive: true)
        }
        .buttonStyle(.plain)
        .frame(maxHeight: .infinity)
    }

    // MARK: - Live Progress

    private var runningProgressCard: some View {
        let mode = probe.mode ?? .quick
        let stepsList = [0] + mode.candidates
        let activeCO = probe.phase == .baseline ? 0 : (probe.candidateCO ?? 0)
        let passedSet = Set(([probe.baseline?.co].compactMap { $0 }) + probe.steps.map(\.co))

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                ProgressView().controlSize(.small)
                Text("正在执行 \(mode == .quick ? "快速" : "深度")探测 · 当前阶段：\(phaseTitle(probe.phase)) (CO \(ThinkBookTheme.plainInt(activeCO)))")
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                Spacer()
                Button("紧急中止", role: .destructive) {
                    store.cancelAutoCoProbe()
                }
                .buttonStyle(.bordered)
                .tint(.red)
                .controlSize(.small)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(stepsList, id: \.self) { co in
                        let isPassed = passedSet.contains(co)
                        let isCurrent = (co == activeCO)
                        HStack(spacing: 4) {
                            if isPassed {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                            } else if isCurrent {
                                Image(systemName: "bolt.circle.fill")
                                    .foregroundStyle(.purple)
                            } else {
                                Image(systemName: "circle")
                                    .foregroundStyle(.secondary)
                            }
                            Text(co == 0 ? "基线 0" : "CO \(ThinkBookTheme.plainInt(co))")
                                .font(.system(size: 11, weight: isCurrent ? .bold : .medium))
                                .monospacedDigit()
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .tahoeCard(
                            cornerRadius: TBRadius.chip,
                            tint: isCurrent ? .purple : (isPassed ? .green : nil),
                            highlighted: isCurrent
                        )
                    }
                }
            }

            HStack(spacing: 14) {
                Text("实时 CPU：\(ThinkBookTheme.tempString(store.snapshot.ecCpuC))")
                    .foregroundStyle(ThinkBookTheme.thermalColor(for: store.snapshot.ecCpuC))
                Text("双扇：\(ThinkBookTheme.compactRPM(store.snapshot.fan1RPM)) / \(ThinkBookTheme.compactRPM(store.snapshot.fan2RPM))")
                    .foregroundStyle(.cyan)
                if let watts = store.snapshot.cpuPackagePowerW {
                    Text("封装功耗：\(ThinkBookTheme.wattsString(watts))")
                        .foregroundStyle(.indigo)
                }
                Spacer()
            }
            .font(.system(size: 11.5, weight: .semibold))
            .monospacedDigit()
        }
        .padding(TBSpacing.compactCardPadding)
        .tahoeCard(cornerRadius: TBRadius.nested, tint: .purple, highlighted: true)
    }

    // MARK: - Completed Recommendation

    private func completedRecommendationCard(recommendedCO: Int) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 22))
                .foregroundStyle(.green)

            VStack(alignment: .leading, spacing: 2) {
                Text("自动探测全部通过！推荐甜点值：CO \(ThinkBookTheme.plainInt(recommendedCO))")
                    .font(.system(size: 13.5, weight: .bold))
                    .monospacedDigit()
                Text("已验证最高稳定档位 CO \(ThinkBookTheme.plainInt(probe.lastPassedCO))，叠加安全余量后推荐长期使用 CO \(ThinkBookTheme.plainInt(recommendedCO))。")
                    .font(TBFont.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button("应用推荐甜点值") {
                store.applyAutoCoRecommendation()
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)
            .disabled(!store.isConnected || biosTakeover)

            Button("收起结果") {
                store.dismissAutoCoResult()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(TBSpacing.compactCardPadding)
        .tahoeCard(cornerRadius: TBRadius.nested, tint: .green, highlighted: true)
    }

    // MARK: - Results Chart + Table

    private var resultsChartAndTable: some View {
        let rows = allRecordedSteps
        let hasPower = rows.contains { $0.meanPackagePowerW != nil }
        let hasPerfPerWatt = rows.contains { $0.performancePerWatt != nil }

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("探测数据量化对比")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                TBSegmentedControl(label: "图表指标", selection: $chartMetric, controlWidth: 260) {
                    ForEach(ChartMetric.allCases) { metric in
                        Text(metric.title).tag(metric)
                    }
                }
            }

            chartLegendRow(hasPower: hasPower, hasPerfPerWatt: hasPerfPerWatt)

            if chartMetric == .power && !hasPower {
                HStack {
                    Spacer()
                    Text("升级 ThinkBookSMU.kext v1.1.0 后可记录各 CO 档位的 RAPL 封装功耗")
                        .font(TBFont.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(height: 150)
            } else {
                resultsChartView(rows: rows, hasPerfPerWatt: hasPerfPerWatt)
            }

            // Metrics Table
            VStack(spacing: 4) {
                HStack {
                    Text("CO")
                        .frame(minWidth: 68, alignment: .leading)
                    Text("单核脉冲").frame(maxWidth: .infinity, alignment: .trailing)
                    Text("全核吞吐").frame(maxWidth: .infinity, alignment: .trailing)
                    Text("稳态温度").frame(maxWidth: .infinity, alignment: .trailing)
                    Text("平均风扇").frame(maxWidth: .infinity, alignment: .trailing)
                    Text("RAPL 功耗").frame(maxWidth: .infinity, alignment: .trailing)
                    Text("Perf/W").frame(maxWidth: .infinity, alignment: .trailing)
                }
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)

                ForEach(rows, id: \.co) { step in
                    let isRecommended = probe.recommendedCO == step.co
                    HStack {
                        Text(step.co == 0 ? "0 (基线)" : ThinkBookTheme.plainInt(step.co))
                            .fontWeight(isRecommended ? .bold : .medium)
                            .foregroundStyle(isRecommended ? .green : .primary)
                            .lineLimit(1)
                            .frame(minWidth: 68, alignment: .leading)
                        Text(step.singleCoreScore.map { String(format: "%.0f", $0) } ?? "—")
                            .frame(maxWidth: .infinity, alignment: .trailing)
                        Text(step.allCoreScore.map { String(format: "%.0f", $0) } ?? "—")
                            .frame(maxWidth: .infinity, alignment: .trailing)
                        Text(step.meanCpuTempC.map { String(format: "%.1f°C", $0) } ?? "—")
                            .foregroundStyle(ThinkBookTheme.thermalColor(for: step.meanCpuTempC))
                            .frame(maxWidth: .infinity, alignment: .trailing)
                        Text(step.meanFanRPM.map { ThinkBookTheme.plainInt(Int($0.rounded())) } ?? "—")
                            .frame(maxWidth: .infinity, alignment: .trailing)
                        Text(step.meanPackagePowerW.map { String(format: "%.1fW", $0) } ?? (hasPower ? "—" : "需 v1.1"))
                            .frame(maxWidth: .infinity, alignment: .trailing)
                        Text(step.performancePerWatt.map { String(format: "%.1f", $0) } ?? "—")
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .tbNestedSurface(cornerRadius: 6, tint: isRecommended ? .green : nil)
                }
            }
        }
        .padding(TBSpacing.compactCardPadding)
        .tbNestedSurface(cornerRadius: TBRadius.nested)
    }

    private func chartLegendRow(hasPower: Bool, hasPerfPerWatt: Bool) -> some View {
        HStack(spacing: 12) {
            switch chartMetric {
            case .temp:
                TBChartLegendItem(color: .orange, text: "稳态平均温度 (°C)")
                Spacer()
                Text("纵轴单位：°C")
                    .font(TBFont.micro)
                    .foregroundStyle(.secondary)
            case .power:
                TBChartLegendItem(color: .indigo, text: "平均封装功耗 (W)")
                Spacer()
                Text(hasPower ? "纵轴单位：W (RAPL)" : "纵轴单位：W")
                    .font(TBFont.micro)
                    .foregroundStyle(.secondary)
            case .efficiency:
                if hasPerfPerWatt {
                    TBChartLegendItem(color: .purple, text: "能效比 Perf/Watt")
                    Spacer()
                    Text("纵轴单位：Perf/W")
                        .font(TBFont.micro)
                        .foregroundStyle(.secondary)
                } else {
                    TBChartLegendItem(color: .teal, text: "全核稳态吞吐分")
                    Spacer()
                    Text("纵轴单位：吞吐分")
                        .font(TBFont.micro)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func resultsChartView(rows: [AutoCoStepResult], hasPerfPerWatt: Bool) -> some View {
        let domain = chartYDomain(rows: rows, hasPerfPerWatt: hasPerfPerWatt)
        let unitSuffix: String = {
            switch chartMetric {
            case .temp: "°C"
            case .power: "W"
            case .efficiency: ""
            }
        }()

        return Chart {
            ForEach(rows, id: \.co) { step in
                let label = step.co == 0 ? "0" : ThinkBookTheme.plainInt(step.co)
                switch chartMetric {
                case .temp:
                    if let temp = step.meanCpuTempC {
                        BarMark(
                            x: .value("CO", label),
                            y: .value("平均温度 (°C)", temp)
                        )
                        .foregroundStyle(ThinkBookTheme.thermalColor(for: temp).gradient)
                        .cornerRadius(4)
                    }
                case .power:
                    if let watts = step.meanPackagePowerW {
                        BarMark(
                            x: .value("CO", label),
                            y: .value("平均功耗 (W)", watts)
                        )
                        .foregroundStyle(.indigo.gradient)
                        .cornerRadius(4)
                    }
                case .efficiency:
                    if hasPerfPerWatt, let perfPerWatt = step.performancePerWatt {
                        BarMark(
                            x: .value("CO", label),
                            y: .value("Perf/Watt", perfPerWatt)
                        )
                        .foregroundStyle(.purple.gradient)
                        .cornerRadius(4)
                    } else if let score = step.allCoreScore {
                        BarMark(
                            x: .value("CO", label),
                            y: .value("全核吞吐", score)
                        )
                        .foregroundStyle(.teal.gradient)
                        .cornerRadius(4)
                    }
                }
            }
        }
        .chartYScale(domain: domain.range)
        .chartYAxis {
            AxisMarks(values: domain.ticks) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                    .foregroundStyle(TBColor.gridLine(colorScheme))
                AxisValueLabel {
                    if let num = value.as(Double.self) {
                        Text("\(ThinkBookTheme.plainInt(Int(num.rounded())))\(unitSuffix)")
                            .font(.system(size: 10, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(TBColor.textSecondary(colorScheme))
                            .fixedSize()
                    }
                }
            }
        }
        .tbClippedPlot()
        .padding(.top, 8)
        .padding(.trailing, 8)
        .frame(height: 162)
    }

    private func chartYDomain(rows: [AutoCoStepResult], hasPerfPerWatt: Bool) -> ChartYDomain {
        switch chartMetric {
        case .temp:
            let vals = rows.compactMap(\.meanCpuTempC)
            let peak = vals.max() ?? 80
            return ChartYDomain.compute(
                values: vals,
                baseline: 0...max(60, peak * 1.15),
                hardBounds: 0...125,
                stepCandidates: [10, 15, 20, 25],
                headroomFraction: 0.15,
                desiredTickCount: 5
            )
        case .power:
            let vals = rows.compactMap(\.meanPackagePowerW)
            let peak = vals.max() ?? 60
            return ChartYDomain.compute(
                values: vals,
                baseline: 0...max(40, peak * 1.15),
                hardBounds: 0...220,
                stepCandidates: [10, 15, 20, 25, 30, 50],
                headroomFraction: 0.15,
                desiredTickCount: 5
            )
        case .efficiency:
            let vals: [Double] = hasPerfPerWatt
                ? rows.compactMap(\.performancePerWatt)
                : rows.compactMap(\.allCoreScore)
            let peak = vals.max() ?? 100
            return ChartYDomain.compute(
                values: vals,
                baseline: 0...max(10, peak * 1.15),
                hardBounds: 0...max(1000, peak * 2.0),
                stepCandidates: [5, 10, 20, 25, 50, 100, 200, 500, 1000, 2000, 5000],
                headroomFraction: 0.15,
                desiredTickCount: 5
            )
        }
    }

    private func phaseTitle(_ phase: AutoCoProbePhase?) -> String {
        switch phase {
        case .baseline: "CO=0 基线"
        case .singleCorePulse: "单核高频脉冲"
        case .allCoreThroughput: "全核稳态压测"
        case nil: "准备中"
        }
    }

    private func infoBanner(
        icon: String,
        color: Color,
        title: String,
        message: String,
        buttonTitle: String? = nil,
        action: (() -> Void)? = nil
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12, weight: .semibold))
                Text(message).font(TBFont.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let buttonTitle, let action {
                Button(buttonTitle, action: action)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(TBSpacing.compactCardPadding)
        .tahoeCard(cornerRadius: TBRadius.nested, tint: color, highlighted: true)
    }
}
