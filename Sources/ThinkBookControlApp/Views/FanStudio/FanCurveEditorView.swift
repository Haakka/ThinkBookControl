import Charts
import SwiftUI
import ThinkBookShared

enum FanCurveChannel: String, CaseIterable, Identifiable {
    case cpu
    case gpu

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cpu: "CPU 曲线"
        case .gpu: "GPU 曲线"
        }
    }

    var accent: Color {
        switch self {
        case .cpu: .orange
        case .gpu: .teal
        }
    }
}

struct FanCurveEditorView: View {
    @Binding var cpuCurve: [FanCurvePoint]
    @Binding var gpuCurve: [FanCurvePoint]
    @Binding var activeChannel: FanCurveChannel

    let currentCpuTempC: Double?
    let currentGpuTempC: Double?
    let minRPM: Int
    let maxRPM: Int
    var cpuFanIndex: Int = 0
    var cooperativeEnabled: Bool = false
    var fan1FeedforwardRPM: Int = 0
    var fan2FeedforwardRPM: Int = 0

    @Environment(\.colorScheme) private var colorScheme
    @State private var showComparison = true
    @State private var selectedIndex: Int?
    @State private var draggingIndex: Int?

    private let tempRange: ClosedRange<Double> = 35...100

    private var activePoints: [FanCurvePoint] {
        activeChannel == .cpu ? cpuCurve : gpuCurve
    }

    private var inactivePoints: [FanCurvePoint] {
        activeChannel == .cpu ? gpuCurve : cpuCurve
    }

    private var liveTempForChannel: Double? {
        activeChannel == .cpu ? currentCpuTempC : currentGpuTempC
    }

    private var activeFeedforwardRPM: Int {
        guard cooperativeEnabled else { return 0 }
        switch activeChannel {
        case .cpu:
            return cpuFanIndex == 0 ? fan1FeedforwardRPM : fan2FeedforwardRPM
        case .gpu:
            return cpuFanIndex == 0 ? fan2FeedforwardRPM : fan1FeedforwardRPM
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            toolbar
            chartView
            pointChipStrip
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            TBSegmentedControl(
                label: "编辑通道",
                selection: $activeChannel,
                controlWidth: 184
            ) {
                ForEach(FanCurveChannel.allCases) { channel in
                    Text(channel.title).tag(channel)
                }
            }
            .onChange(of: activeChannel) { _, _ in
                selectedIndex = nil
                draggingIndex = nil
            }

            Toggle("叠加对比曲线", isOn: $showComparison)
                .toggleStyle(.checkbox)
                .font(TBFont.body)

            if cooperativeEnabled, (fan1FeedforwardRPM > 0 || fan2FeedforwardRPM > 0) {
                if activeFeedforwardRPM > 0 {
                    TBStatusPill(
                        "协作前馈 +\(ThinkBookTheme.plainInt(activeFeedforwardRPM)) RPM",
                        icon: "sparkles",
                        color: .indigo,
                        compact: true
                    )
                } else {
                    TBStatusPill(
                        "协作前馈 +\(ThinkBookTheme.plainInt(fan1FeedforwardRPM)) / +\(ThinkBookTheme.plainInt(fan2FeedforwardRPM))",
                        icon: "sparkles",
                        color: .indigo,
                        compact: true
                    )
                }
            }

            Spacer(minLength: 8)

            if let selectedIndex, activePoints.indices.contains(selectedIndex) {
                let point = activePoints[selectedIndex]
                Text("已选: \(ThinkBookTheme.plainInt(Int(point.tempC.rounded())))°C → \(ThinkBookTheme.plainInt(point.rpm)) RPM")
                    .font(.system(size: 11.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(activeChannel.accent)
                    .lineLimit(1)

                Button {
                    deletePoint(at: selectedIndex)
                } label: {
                    Label("删除节点", systemImage: "trash")
                        .font(.system(size: 11.5))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(.red)
                .disabled(activePoints.count <= 2)
            } else {
                Text("拖拽节点调节 · 双击空白插点 · 100 RPM 步进")
                    .font(TBFont.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private var chartView: some View {
        let activeColor = activeChannel.accent
        let comparisonColor: Color = activeChannel == .cpu ? .teal : .orange

        let rawTargetRPM = liveTempForChannel.map { interpolateRPM(at: $0, curve: activePoints) }
        let boostedTargetRPM: Int? = {
            guard let rawTargetRPM, activeFeedforwardRPM > 0 else { return nil }
            return min(maxRPM, rawTargetRPM + activeFeedforwardRPM)
        }()

        var allRPMValues: [Double] = activePoints.map { Double($0.rpm) }
        if showComparison {
            allRPMValues.append(contentsOf: inactivePoints.map { Double($0.rpm) })
        }
        if let rawTargetRPM {
            allRPMValues.append(Double(rawTargetRPM))
        }
        if let boostedTargetRPM {
            allRPMValues.append(Double(boostedTargetRPM))
        }

        let lowerHint = min(1200, max(0, minRPM - 200))
        let upperHint = max(5600, maxRPM + 200)
        let yDomain = ChartYDomain.fanRPM(values: allRPMValues, minHint: lowerHint, maxHint: upperHint)
        let yBaseline = yDomain.range.lowerBound

        let points = activePoints
        let filledPoints = points.map { (temperature: $0.tempC, end: max(yBaseline, Double($0.rpm))) }
        return Chart {
            if showComparison {
                LinePlot(
                    inactivePoints,
                    x: .value("温度", \.tempC),
                    y: .value("转速", \.rpm),
                    series: .value("曲线", "对比")
                )
                .foregroundStyle(comparisonColor.opacity(0.32))
                .lineStyle(StrokeStyle(lineWidth: 1.6, dash: [5, 4]))
            }

            AreaPlot(
                filledPoints,
                x: .value("温度", \.temperature),
                yStart: .value("Baseline", yBaseline),
                yEnd: .value("转速", \.end),
                series: .value("曲线", "主编辑")
            )
            .foregroundStyle(
                LinearGradient(
                    colors: [activeColor.opacity(0.24), activeColor.opacity(0.02)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            LinePlot(
                points,
                x: .value("温度", \.tempC),
                y: .value("转速", \.rpm),
                series: .value("曲线", "主编辑")
            )
            .foregroundStyle(activeColor)
            .lineStyle(StrokeStyle(lineWidth: 2.5))

            ForEach(points.indices, id: \.self) { index in
                let point = points[index]
                let isHighlighted = (draggingIndex == index || selectedIndex == index)
                PointMark(
                    x: .value("温度", point.tempC),
                    y: .value("转速", point.rpm)
                )
                .symbol {
                    curveNodeSymbol(activeColor: activeColor, highlighted: isHighlighted)
                }
            }

            if let liveTemp = liveTempForChannel, let rawRPM = rawTargetRPM {
                let clampedTemp = min(max(liveTemp, tempRange.lowerBound), tempRange.upperBound)
                let thermalColor = ThinkBookTheme.thermalColor(for: liveTemp)

                RuleMark(x: .value("实时温度", clampedTemp))
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    .foregroundStyle(thermalColor)

                if let boostedRPM = boostedTargetRPM, boostedRPM > rawRPM {
                    // Dashed vertical boost indicator from raw curve RPM to cooperative boosted RPM
                    LineMark(
                        x: .value("实时温度", clampedTemp),
                        y: .value("前馈增量", rawRPM),
                        series: .value("曲线", "前馈连接")
                    )
                    .foregroundStyle(.indigo)
                    .lineStyle(StrokeStyle(lineWidth: 2, dash: [3, 2]))

                    LineMark(
                        x: .value("实时温度", clampedTemp),
                        y: .value("前馈增量", boostedRPM),
                        series: .value("曲线", "前馈连接")
                    )
                    .foregroundStyle(.indigo)
                    .lineStyle(StrokeStyle(lineWidth: 2, dash: [3, 2]))

                    // Raw curve point
                    PointMark(
                        x: .value("实时温度", clampedTemp),
                        y: .value("曲线目标", rawRPM)
                    )
                    .symbol {
                        Circle()
                            .fill(thermalColor)
                            .frame(width: 9, height: 9)
                            .overlay {
                                Circle().strokeBorder(Color.white.opacity(0.85), lineWidth: 1.5)
                            }
                    }

                    // Cooperative boosted target point with overflow-safe combined annotation
                    PointMark(
                        x: .value("实时温度", clampedTemp),
                        y: .value("协作目标", boostedRPM)
                    )
                    .symbol {
                        ZStack {
                            Circle()
                                .fill(Color.indigo.opacity(0.24))
                                .frame(width: 18, height: 18)
                            Circle()
                                .fill(Color.indigo)
                                .frame(width: 10, height: 10)
                            Circle()
                                .strokeBorder(Color.white, lineWidth: 1.5)
                                .frame(width: 10, height: 10)
                        }
                    }
                    .annotation(
                        position: .top,
                        spacing: 6,
                        overflowResolution: .init(x: .fit(to: .plot), y: .fit(to: .plot))
                    ) {
                        HStack(spacing: 4) {
                            Text("当前 \(ThinkBookTheme.plainInt(Int(liveTemp.rounded())))°C")
                                .foregroundStyle(thermalColor)
                            Text("·")
                                .foregroundStyle(.tertiary)
                            Text("曲线 \(ThinkBookTheme.plainInt(rawRPM))")
                                .foregroundStyle(.secondary)
                            Text("→")
                                .foregroundStyle(.tertiary)
                            Text("协作 \(ThinkBookTheme.plainInt(boostedRPM)) (+\(ThinkBookTheme.plainInt(activeFeedforwardRPM)))")
                                .foregroundStyle(.indigo)
                        }
                        .font(.system(size: 10, weight: .bold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(TBColor.card(colorScheme), in: Capsule())
                        .overlay {
                            Capsule().strokeBorder(Color.indigo.opacity(0.55), lineWidth: 1.0)
                        }
                    }
                } else {
                    PointMark(
                        x: .value("实时温度", clampedTemp),
                        y: .value("目标转速", rawRPM)
                    )
                    .symbol {
                        ZStack {
                            Circle()
                                .fill(thermalColor.opacity(0.22))
                                .frame(width: 16, height: 16)
                            Circle()
                                .fill(thermalColor)
                                .frame(width: 10, height: 10)
                            Circle()
                                .strokeBorder(Color.white.opacity(0.9), lineWidth: 1.5)
                                .frame(width: 10, height: 10)
                        }
                    }
                    .annotation(
                        position: .top,
                        spacing: 6,
                        overflowResolution: .init(x: .fit(to: .plot), y: .fit(to: .plot))
                    ) {
                        Text("当前 \(ThinkBookTheme.plainInt(Int(liveTemp.rounded())))°C · \(ThinkBookTheme.plainInt(rawRPM)) RPM")
                            .font(.system(size: 10, weight: .bold))
                            .monospacedDigit()
                            .lineLimit(1)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(TBColor.card(colorScheme), in: Capsule())
                            .overlay {
                                Capsule().strokeBorder(thermalColor.opacity(0.55), lineWidth: 1.0)
                            }
                    }
                }
            }
        }
        .chartXScale(domain: tempRange)
        .chartYScale(domain: yDomain.range)
        .tbClippedPlot()
        .chartXAxis {
            AxisMarks(values: [35, 45, 55, 65, 75, 85, 95, 100]) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                    .foregroundStyle(TBColor.gridLine(colorScheme))
                AxisValueLabel(anchor: .top) {
                    if let temp = value.as(Int.self) {
                        Text("\(ThinkBookTheme.plainInt(temp))°C")
                            .font(.system(size: 10.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(TBColor.textSecondary(colorScheme))
                            .fixedSize()
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(values: yDomain.ticks) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                    .foregroundStyle(TBColor.gridLine(colorScheme))
                AxisValueLabel {
                    if let rpm = value.as(Double.self) {
                        Text(ThinkBookTheme.plainInt(Int(rpm.rounded())))
                            .font(.system(size: 10.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(TBColor.textSecondary(colorScheme))
                            .fixedSize()
                    }
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                let plotAnchor = proxy.plotFrame
                ZStack(alignment: .topLeading) {
                    Rectangle()
                        .fill(.clear)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    guard let plotAnchor else { return }
                                    let frame = geometry[plotAnchor]
                                    handleDragChanged(value: value, frame: frame, proxy: proxy)
                                }
                                .onEnded { _ in
                                    draggingIndex = nil
                                }
                        )
                        .simultaneousGesture(
                            SpatialTapGesture(count: 2)
                                .onEnded { value in
                                    guard let plotAnchor else { return }
                                    let frame = geometry[plotAnchor]
                                    handleDoubleTap(location: value.location, frame: frame, proxy: proxy)
                                }
                        )

                    if let plotAnchor,
                       let activeIdx = draggingIndex ?? selectedIndex,
                       activePoints.indices.contains(activeIdx),
                       let posX = proxy.position(forX: activePoints[activeIdx].tempC),
                       let posY = proxy.position(forY: activePoints[activeIdx].rpm) {
                        let frame = geometry[plotAnchor]
                        let point = activePoints[activeIdx]
                        let calloutX = min(max(frame.minX + posX, frame.minX + 60), frame.maxX - 60)
                        let calloutY = min(max(frame.minY + posY - 26, frame.minY + 14), frame.maxY - 14)

                        Text("\(ThinkBookTheme.plainInt(Int(point.tempC.rounded())))°C · \(ThinkBookTheme.plainInt(point.rpm)) RPM")
                            .font(.system(size: 11, weight: .bold))
                            .monospacedDigit()
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .foregroundStyle(.primary)
                            .tahoeGlassPill(tint: activeColor, interactive: false)
                            .position(x: calloutX, y: calloutY)
                            .allowsHitTesting(false)
                    }
                }
            }
        }
        .frame(height: 295)
        .padding(.top, 8)
        .padding(.trailing, 10)
    }

    @ViewBuilder
    private func curveNodeSymbol(activeColor: Color, highlighted: Bool) -> some View {
        let isDark = colorScheme == .dark
        if highlighted {
            ZStack {
                Circle()
                    .fill(activeColor.opacity(isDark ? 0.30 : 0.22))
                    .frame(width: 22, height: 22)
                Circle()
                    .fill(TBColor.card(colorScheme))
                    .frame(width: 12, height: 12)
                Circle()
                    .strokeBorder(activeColor, lineWidth: 3)
                    .frame(width: 12, height: 12)
            }
        } else {
            ZStack {
                Circle()
                    .fill(activeColor)
                    .frame(width: 9, height: 9)
                Circle()
                    .strokeBorder(
                        isDark ? Color.black.opacity(0.45) : Color.white.opacity(0.9),
                        lineWidth: 1.5
                    )
                    .frame(width: 9, height: 9)
            }
        }
    }

    private var pointChipStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: TBSpacing.tightGap) {
                ForEach(Array(activePoints.enumerated()), id: \.offset) { index, point in
                    let isSelected = selectedIndex == index || draggingIndex == index
                    HStack(spacing: 5) {
                        Text("\(ThinkBookTheme.plainInt(Int(point.tempC.rounded())))°C")
                            .foregroundStyle(.secondary)
                        Text("·")
                            .foregroundStyle(.tertiary)
                        Text(ThinkBookTheme.plainInt(point.rpm))
                            .fontWeight(.semibold)
                            .foregroundStyle(isSelected ? activeChannel.accent : .primary)
                    }
                    .font(TBFont.caption)
                    .monospacedDigit()
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .tahoeCard(
                        cornerRadius: TBRadius.chip,
                        tint: activeChannel.accent,
                        highlighted: isSelected,
                        interactive: true
                    )
                    .onTapGesture {
                        selectedIndex = (selectedIndex == index) ? nil : index
                    }
                    .contextMenu {
                        Button(role: .destructive) {
                            deletePoint(at: index)
                        } label: {
                            Label("删除节点 (\(ThinkBookTheme.plainInt(Int(point.tempC.rounded())))°C)", systemImage: "trash")
                        }
                        .disabled(activePoints.count <= 2)
                    }
                }
            }
        }
    }

    // MARK: - Drag & Insert Logic

    private func handleDragChanged(value: DragGesture.Value, frame: CGRect, proxy: ChartProxy) {
        if draggingIndex == nil {
            let startLocal = CGPoint(x: value.startLocation.x - frame.origin.x, y: value.startLocation.y - frame.origin.y)
            if let hit = nearestNodeIndex(to: startLocal, proxy: proxy, maxDistance: 28) {
                draggingIndex = hit
                selectedIndex = hit
            } else {
                selectedIndex = nil
                return
            }
        }

        guard let idx = draggingIndex else { return }
        let localX = min(max(value.location.x - frame.origin.x, 0), frame.size.width)
        let localY = min(max(value.location.y - frame.origin.y, 0), frame.size.height)

        guard let rawTemp = proxy.value(atX: localX, as: Double.self),
              let rawRPM = proxy.value(atY: localY, as: Double.self) else {
            return
        }

        updatePoint(at: idx, rawTemp: rawTemp, rawRPM: rawRPM)
    }

    private func handleDoubleTap(location: CGPoint, frame: CGRect, proxy: ChartProxy) {
        let localX = location.x - frame.origin.x
        let localY = location.y - frame.origin.y
        guard localX >= 0, localX <= frame.size.width, localY >= 0, localY <= frame.size.height else { return }
        guard nearestNodeIndex(to: CGPoint(x: localX, y: localY), proxy: proxy, maxDistance: 22) == nil else {
            return
        }
        guard activePoints.count < 24,
              let rawTemp = proxy.value(atX: localX, as: Double.self),
              let rawRPM = proxy.value(atY: localY, as: Double.self) else {
            return
        }

        let snappedTemp = min(max(rawTemp.rounded(), tempRange.lowerBound), tempRange.upperBound)
        guard !activePoints.contains(where: { abs($0.tempC - snappedTemp) < 2.0 }) else { return }

        var next = activePoints
        let snappedRPM = quantizeRPM(rawRPM)
        let insertIndex = next.firstIndex(where: { $0.tempC > snappedTemp }) ?? next.endIndex
        let leftRPM = insertIndex > 0 ? next[insertIndex - 1].rpm : minRPM
        let rightRPM = insertIndex < next.count ? next[insertIndex].rpm : maxRPM
        let clampedRPM = min(max(snappedRPM, leftRPM), rightRPM)

        next.insert(FanCurvePoint(snappedTemp, clampedRPM), at: insertIndex)
        commitPoints(next)
        selectedIndex = insertIndex
    }

    private func updatePoint(at index: Int, rawTemp: Double, rawRPM: Double) {
        var next = activePoints
        guard next.indices.contains(index) else { return }

        let minAllowedTemp = index > 0 ? next[index - 1].tempC + 2.0 : tempRange.lowerBound
        let maxAllowedTemp = index + 1 < next.count ? next[index + 1].tempC - 2.0 : tempRange.upperBound
        let clampedTemp = min(max(rawTemp.rounded(), minAllowedTemp), maxAllowedTemp)

        let minAllowedRPM = index > 0 ? max(minRPM, next[index - 1].rpm) : minRPM
        let maxAllowedRPM = index + 1 < next.count ? min(maxRPM, next[index + 1].rpm) : maxRPM
        let snappedRPM = quantizeRPM(rawRPM)
        let clampedRPM = min(max(snappedRPM, minAllowedRPM), maxAllowedRPM)

        next[index] = FanCurvePoint(clampedTemp, clampedRPM)
        commitPoints(next)
    }

    private func deletePoint(at index: Int) {
        var next = activePoints
        guard next.count > 2, next.indices.contains(index) else { return }
        next.remove(at: index)
        commitPoints(next)
        selectedIndex = nil
        draggingIndex = nil
    }

    private func commitPoints(_ points: [FanCurvePoint]) {
        if activeChannel == .cpu {
            cpuCurve = points
        } else {
            gpuCurve = points
        }
    }

    private func nearestNodeIndex(to localPoint: CGPoint, proxy: ChartProxy, maxDistance: CGFloat) -> Int? {
        var bestIndex: Int?
        var bestDist = maxDistance
        for (index, point) in activePoints.enumerated() {
            guard let px = proxy.position(forX: point.tempC),
                  let py = proxy.position(forY: point.rpm) else { continue }
            let dist = hypot(px - localPoint.x, py - localPoint.y)
            if dist <= bestDist {
                bestDist = dist
                bestIndex = index
            }
        }
        return bestIndex
    }

    private func quantizeRPM(_ rpm: Double) -> Int {
        let snapped = Int((rpm / 100.0).rounded()) * 100
        return min(max(snapped, minRPM), maxRPM)
    }

    private func interpolateRPM(at temp: Double, curve: [FanCurvePoint]) -> Int {
        guard let first = curve.first, let last = curve.last else { return minRPM }
        if temp <= first.tempC { return first.rpm }
        if temp >= last.tempC { return last.rpm }
        for (lower, upper) in zip(curve, curve.dropFirst()) where lower.tempC <= temp && temp <= upper.tempC {
            let fraction = (temp - lower.tempC) / max(1, upper.tempC - lower.tempC)
            let raw = Double(lower.rpm) + fraction * Double(upper.rpm - lower.rpm)
            return quantizeRPM(raw)
        }
        return last.rpm
    }
}
