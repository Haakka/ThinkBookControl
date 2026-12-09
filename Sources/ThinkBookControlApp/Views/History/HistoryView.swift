import Charts
import Foundation
import SwiftUI
import ThinkBookAppCore
import ThinkBookShared

private enum HistoryWindowPreset: String, CaseIterable, Identifiable {
    case oneHour
    case sixHours
    case twentyFourHours
    case sevenDays
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .oneHour: "近 1 小时"
        case .sixHours: "近 6 小时"
        case .twentyFourHours: "近 24 小时"
        case .sevenDays: "近 7 天"
        case .custom: "自定义"
        }
    }

    var durationSeconds: TimeInterval? {
        switch self {
        case .oneHour: 3_600
        case .sixHours: 21_600
        case .twentyFourHours: 86_400
        case .sevenDays: 604_800
        case .custom: nil
        }
    }
}

private enum HistoryEventFilter: String, CaseIterable, Identifiable {
    case all
    case thermal
    case throttle
    case profile
    case coopPower

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "全部"
        case .thermal: "温控告警"
        case .throttle: "限频"
        case .profile: "切档"
        case .coopPower: "协作与供电"
        }
    }

    func matches(_ kind: HistoryEventKind) -> Bool {
        switch self {
        case .all: true
        case .thermal: kind.category == .thermal
        case .throttle: kind.category == .throttle
        case .profile: kind.category == .profile
        case .coopPower: kind.category == .coopPower
        }
    }
}

private struct HistoryPlotPoint: Identifiable, Equatable {
    let ts: Int64
    let date: Date
    let cpuC: Double?
    let gpuC: Double?
    let cpuW: Double?
    let gpuW: Double?
    let fan1RPM: Int?
    let fan2RPM: Int?
    let cpuUtilPct: Double?
    let gpuUtilPct: Int?

    var id: Int64 { ts }

    init(_ record: HistorySampleRecord) {
        self.ts = record.ts
        self.date = Date(timeIntervalSince1970: TimeInterval(record.ts))
        self.cpuC = record.cpuC
        self.gpuC = record.gpuC
        self.cpuW = record.cpuW
        self.gpuW = record.gpuW
        self.fan1RPM = record.fan1RPM
        self.fan2RPM = record.fan2RPM
        self.cpuUtilPct = record.cpuUtilPct
        self.gpuUtilPct = record.gpuUtilPct
    }
}

struct HistoryView: View {
    @Bindable var store: ControlCenterStore
    @Environment(\.colorScheme) private var colorScheme

    @State private var preset: HistoryWindowPreset = .oneHour
    @State private var customFrom: Date = Date().addingTimeInterval(-3_600)
    @State private var customTo: Date = Date()
    @State private var showCustomPopover = false

    @State private var eventFilter: HistoryEventFilter = .all
    @State private var result: HistoryQueryResult = .empty
    @State private var plotPoints: [HistoryPlotPoint] = []
    @State private var cachedTempDomain: ChartYDomain = ChartYDomain.temperature(values: [])
    @State private var cachedPowerDomain: ChartYDomain = ChartYDomain.powerWatts(values: [])
    @State private var cachedFanDomain: ChartYDomain = ChartYDomain.fanRPM(values: [])
    @State private var selectedEventID: Int64?
    @State private var hoveredPoint: HistoryPlotPoint?
    @State private var isLoading = false
    @State private var containerWidth: CGFloat = 960

    private var kpiColumns: [GridItem] {
        let count = containerWidth >= 840 ? 4 : 2
        return Array(
            repeating: GridItem(.flexible(), spacing: TBSpacing.gridGap, alignment: .top),
            count: count
        )
    }

    private var filteredEvents: [HistoryEventRecord] {
        result.events.filter { eventFilter.matches($0.kind) }
    }

    private var selectedEvent: HistoryEventRecord? {
        if let selectedEventID,
           let match = filteredEvents.first(where: { $0.id == selectedEventID }) {
            return match
        }
        return filteredEvents.first
    }

    private var selectedEventDate: Date? {
        selectedEvent.map { Date(timeIntervalSince1970: TimeInterval($0.ts)) }
    }

    private var xDomain: ClosedRange<Date> {
        if let first = plotPoints.first?.date, let last = plotPoints.last?.date {
            if last.timeIntervalSince(first) < 30 {
                return first...first.addingTimeInterval(30)
            }
            return first...last
        }
        let range = effectiveRange()
        if range.to.timeIntervalSince(range.from) < 30 {
            return range.from...range.from.addingTimeInterval(30)
        }
        return range.from...range.to
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: TBSpacing.section) {
                headerRow
                kpiGrid
                readoutAndChartsSection
                eventsAndSnapshotSection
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
        .task {
            await refresh()
        }
        .onChange(of: preset) { _, next in
            if next == .custom {
                showCustomPopover = true
            } else {
                showCustomPopover = false
                Task { await refresh() }
            }
        }
    }

    // MARK: - Header & Window Controls

    private var headerRow: some View {
        TBPageHeader(
            title: "历史趋势与异常回溯",
            subtitle: "本地 SQLite WAL 5 秒粒度持久化 · 异常瞬间 Top 5 进程快照"
        ) {
            HStack(spacing: TBSpacing.controlGap) {
                TBSegmentedPill(
                    options: HistoryWindowPreset.allCases,
                    selection: $preset,
                    horizontalPadding: 9,
                    verticalPadding: 5
                ) { option, isSelected in
                    Text(option.title)
                        .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                        .lineLimit(1)
                }
                .fixedSize()
                .popover(isPresented: $showCustomPopover, arrowEdge: .bottom) {
                    customRangePopover
                }

                Button {
                    Task { await refresh() }
                } label: {
                    Label(isLoading ? "加载中" : "刷新", systemImage: "arrow.clockwise")
                        .font(.system(size: 11.5, weight: .semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.plain)
                .tahoeGlassPill(interactive: true)
                .disabled(isLoading)
            }
        }
    }

    private var customRangePopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("自定义查询区间")
                .font(TBFont.sectionTitle)

            DatePicker("开始时间", selection: $customFrom, displayedComponents: [.date, .hourAndMinute])
                .datePickerStyle(.field)
            DatePicker("结束时间", selection: $customTo, displayedComponents: [.date, .hourAndMinute])
                .datePickerStyle(.field)

            HStack {
                Spacer()
                Button("取消") {
                    showCustomPopover = false
                }
                Button("应用并查询") {
                    if customTo <= customFrom {
                        customTo = customFrom.addingTimeInterval(300)
                    }
                    showCustomPopover = false
                    Task { await refresh() }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(14)
        .frame(width: 300)
    }

    // MARK: - KPI Cards

    private var kpiGrid: some View {
        let stats = result.stats
        let peakTempValue: String = {
            switch (stats.maxCpuC, stats.maxGpuC) {
            case let (c?, g?):
                return "\(Int(c.rounded()))° / \(Int(g.rounded()))°"
            case let (c?, nil):
                return "\(Int(c.rounded())) °C"
            case let (nil, g?):
                return "\(Int(g.rounded())) °C"
            case (nil, nil):
                return "—"
            }
        }()
        let hottestTemp = [stats.maxCpuC, stats.maxGpuC].compactMap { $0 }.max()
        let avgPowerText = stats.avgTotalPowerW.map { String(format: "%.1f W", $0) } ?? "—"
        let avgFanText = stats.avgFanRPM.map { "\(ThinkBookTheme.plainInt($0)) RPM" } ?? "—"

        return LazyVGrid(columns: kpiColumns, spacing: TBSpacing.gridGap) {
            historyKpiCard(
                title: "区间最高温度",
                icon: "thermometer.high",
                badgeColor: ThinkBookTheme.thermalColor(for: hottestTemp),
                value: peakTempValue,
                subtitle: "CPU 峰值 / GPU 峰值"
            )
            historyKpiCard(
                title: "平均总功耗",
                icon: "bolt.fill",
                badgeColor: TBSubsystem.power.color(colorScheme),
                value: avgPowerText,
                subtitle: "CPU Package + RTX 5060"
            )
            historyKpiCard(
                title: "平均风扇转速",
                icon: "wind",
                badgeColor: TBSubsystem.disk.color(colorScheme),
                value: avgFanText,
                subtitle: "双风扇平均转速 · \(ThinkBookTheme.plainInt(stats.sampleCount)) 样本"
            )
            historyKpiCard(
                title: "记录事件数",
                icon: "clock.badge.exclamationmark.fill",
                badgeColor: TBSubsystem.gpu.color(colorScheme),
                value: ThinkBookTheme.plainInt(stats.eventCount),
                subtitle: "含异常告警与状态切换"
            )
        }
    }

    private func historyKpiCard(
        title: String,
        icon: String,
        badgeColor: Color,
        value: String,
        subtitle: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TBIconBadge(symbol: icon, color: badgeColor, size: 26, cornerRadius: 7)
                Text(title)
                    .font(TBFont.caption)
                    .foregroundStyle(TBColor.textSecondary(colorScheme))
                    .lineLimit(1)
                Spacer()
            }
            Text(value)
                .font(.system(size: 20, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(TBColor.textPrimary(colorScheme))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(subtitle)
                .font(TBFont.micro)
                .foregroundStyle(TBColor.textTertiary(colorScheme))
                .lineLimit(1)
        }
        .padding(14)
        .tahoeCard(cornerRadius: TBRadius.card)
    }

    // MARK: - Synchronized 4-Track Charts

    private var readoutAndChartsSection: some View {
        let domain = xDomain
        let tempDomain = cachedTempDomain
        let powerDomain = cachedPowerDomain
        let fanDomain = cachedFanDomain
        let utilDomain = ChartYDomain(
            range: 0...100,
            ticks: [0, 25, 50, 75, 100],
            peakValue: nil,
            didExpand: false,
            clampedOutlierCount: 0
        )

        return VStack(alignment: .leading, spacing: TBSpacing.gridGap) {
            readoutBar

            if plotPoints.isEmpty {
                TBSectionCard(title: "历史趋势图表", icon: "chart.xyaxis.line", badgeColor: TBSubsystem.cpu.color(colorScheme)) {
                    EmptyView()
                } content: {
                    HStack {
                        Spacer()
                        VStack(spacing: 8) {
                            Image(systemName: store.preferences.history.enabled ? "clock.arrow.trianglehead.counterclockwise.rotate.90" : "pause.circle")
                                .font(.system(size: 26))
                                .foregroundStyle(TBColor.textTertiary(colorScheme))
                            Text(store.preferences.history.enabled ? "当前时间窗口内暂无持久化遥测记录" : "历史记录已关闭，可在「设置 → 数据与历史」开启")
                                .font(TBFont.body)
                                .foregroundStyle(TBColor.textSecondary(colorScheme))
                        }
                        .padding(.vertical, 36)
                        Spacer()
                    }
                }
            } else {
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: TBSpacing.gridGap, alignment: .top),
                        GridItem(.flexible(), spacing: TBSpacing.gridGap, alignment: .top),
                    ],
                    spacing: TBSpacing.gridGap
                ) {
                    chartTrackCard(title: "温度轨迹", icon: "thermometer.medium", badgeColor: TBColor.rgb(239, 68, 68)) {
                        HistoryTempChartPlot(
                            points: plotPoints,
                            domain: domain,
                            yDomain: tempDomain,
                            selectedEventDate: selectedEventDate,
                            colorScheme: colorScheme
                        )
                        .equatable()
                        .frame(height: 150)
                        .chartOverlay { proxy in
                            historyHoverOverlay(proxy: proxy, domain: domain)
                        }
                    }

                    chartTrackCard(title: "功耗分布", icon: "bolt.fill", badgeColor: TBSubsystem.power.color(colorScheme)) {
                        HistoryPowerChartPlot(
                            points: plotPoints,
                            domain: domain,
                            yDomain: powerDomain,
                            selectedEventDate: selectedEventDate,
                            colorScheme: colorScheme
                        )
                        .equatable()
                        .frame(height: 150)
                        .chartOverlay { proxy in
                            historyHoverOverlay(proxy: proxy, domain: domain)
                        }
                    }

                    chartTrackCard(title: "风扇转速", icon: "wind", badgeColor: TBSubsystem.disk.color(colorScheme)) {
                        HistoryFanChartPlot(
                            points: plotPoints,
                            domain: domain,
                            yDomain: fanDomain,
                            selectedEventDate: selectedEventDate,
                            colorScheme: colorScheme
                        )
                        .equatable()
                        .frame(height: 150)
                        .chartOverlay { proxy in
                            historyHoverOverlay(proxy: proxy, domain: domain)
                        }
                    }

                    chartTrackCard(title: "CPU / GPU 利用率", icon: "gauge.with.dots.needle.67percent", badgeColor: TBSubsystem.cpu.color(colorScheme)) {
                        HistoryUtilChartPlot(
                            points: plotPoints,
                            domain: domain,
                            yDomain: utilDomain,
                            selectedEventDate: selectedEventDate,
                            colorScheme: colorScheme
                        )
                        .equatable()
                        .frame(height: 150)
                        .chartOverlay { proxy in
                            historyHoverOverlay(proxy: proxy, domain: domain)
                        }
                    }
                }
            }
        }
    }

    private var readoutBar: some View {
        let point = hoveredPoint ?? plotPoints.last
        return HStack(spacing: 14) {
            if let point {
                Text(point.date, format: .dateTime.month().day().hour().minute().second())
                    .font(.system(size: 11.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(TBColor.textPrimary(colorScheme))

                readoutChip("CPU", value: point.cpuC.map { "\(Int($0.rounded()))°C" } ?? "—", color: .red)
                readoutChip("GPU", value: point.gpuC.map { "\(Int($0.rounded()))°C" } ?? "—", color: TBSubsystem.gpu.color(colorScheme))
                readoutChip("功耗", value: totalWattsText(point), color: TBSubsystem.power.color(colorScheme))
                readoutChip("风扇", value: "\(ThinkBookTheme.compactRPM(point.fan1RPM))/\(ThinkBookTheme.compactRPM(point.fan2RPM))", color: TBSubsystem.disk.color(colorScheme))
                readoutChip(
                    "负载",
                    value: "\(point.cpuUtilPct.map { String(format: "%.0f%%", $0) } ?? "—") / \(point.gpuUtilPct.map { "\($0)%" } ?? "—")",
                    color: TBSubsystem.cpu.color(colorScheme)
                )
            } else {
                Text("悬停任意图表可同步联动检视全部 4 路历史轨迹")
                    .font(TBFont.caption)
                    .foregroundStyle(TBColor.textSecondary(colorScheme))
            }
            Spacer()
            if hoveredPoint != nil {
                Text("同步指针锁定")
                    .font(TBFont.micro)
                    .foregroundStyle(TBColor.textTertiary(colorScheme))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .tahoeCard(cornerRadius: TBRadius.card)
    }

    private func readoutChip(_ label: String, value: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label)
                .font(TBFont.micro)
                .foregroundStyle(TBColor.textSecondary(colorScheme))
            Text(value)
                .font(.system(size: 11.5, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(TBColor.textPrimary(colorScheme))
        }
    }

    private func chartTrackCard<Content: View>(
        title: String,
        icon: String,
        badgeColor: Color,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TBIconBadge(symbol: icon, color: badgeColor, size: 22, cornerRadius: 6)
                Text(title)
                    .font(TBFont.sectionTitle)
                Spacer()
            }
            content()
        }
        .padding(14)
        .tahoeCard(cornerRadius: TBRadius.card)
    }

    private func historyHoverOverlay(
        proxy: ChartProxy,
        domain: ClosedRange<Date>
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
                                    let snapped = nearestPoint(
                                        toTS: Int64(clamped.timeIntervalSince1970.rounded()),
                                        in: plotPoints
                                    )
                                    if hoveredPoint?.ts != snapped?.ts {
                                        hoveredPoint = snapped
                                    }
                                }
                            }
                        case .ended:
                            hoveredPoint = nil
                        }
                    }

                if let hoveredPoint,
                   let plotAnchor = proxy.plotFrame,
                   let posX = proxy.position(forX: hoveredPoint.date) {
                    let frame = geometry[plotAnchor]
                    Rectangle()
                        .fill(Color.primary.opacity(0.32))
                        .frame(width: 1, height: frame.height)
                        .position(x: frame.minX + posX, y: frame.midY)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    // MARK: - Events Timeline & Top 5 Snapshot Drawer

    private var eventsAndSnapshotSection: some View {
        HStack(alignment: .top, spacing: TBSpacing.section) {
            TBSectionCard(
                title: "异常与状态事件时间轴",
                icon: "list.bullet.below.rectangle",
                badgeColor: TBSubsystem.network.color(colorScheme)
            ) {
                TBSegmentedPill(
                    options: HistoryEventFilter.allCases,
                    selection: $eventFilter,
                    horizontalPadding: 8,
                    verticalPadding: 4
                ) { item, selected in
                    Text(item.title)
                        .font(.system(size: 11, weight: selected ? .semibold : .medium))
                }
                .fixedSize()
            } content: {
                if filteredEvents.isEmpty {
                    Text("所选时间窗口与分类下暂无异常或切档事件。")
                        .font(TBFont.body)
                        .foregroundStyle(TBColor.textSecondary(colorScheme))
                        .padding(.vertical, 20)
                } else {
                    LazyVStack(spacing: 6) {
                        ForEach(filteredEvents) { event in
                            eventRow(event)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity)

            TBSectionCard(
                title: "异常瞬间 Top 5 进程快照",
                icon: "cpu.fill",
                badgeColor: TBSubsystem.gpu.color(colorScheme)
            ) {
                if let selectedEvent {
                    TBStatusPill(
                        selectedEvent.kind.title,
                        color: severityColor(selectedEvent.severity),
                        compact: true
                    )
                }
            } content: {
                snapshotInspectorContent
            }
            .frame(width: 360)
        }
    }

    private func eventRow(_ event: HistoryEventRecord) -> some View {
        let isSelected = selectedEvent?.id == event.id
        let sevColor = severityColor(event.severity)
        return Button {
            selectedEventID = event.id
        } label: {
            HStack(spacing: 10) {
                Circle()
                    .fill(sevColor)
                    .frame(width: 8, height: 8)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(event.title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(TBColor.textPrimary(colorScheme))
                        Text(Date(timeIntervalSince1970: TimeInterval(event.ts)), format: .dateTime.month().day().hour().minute().second())
                            .font(TBFont.micro)
                            .monospacedDigit()
                            .foregroundStyle(TBColor.textTertiary(colorScheme))
                    }
                    if !event.detail.isEmpty {
                        Text(event.detail)
                            .font(TBFont.caption)
                            .foregroundStyle(TBColor.textSecondary(colorScheme))
                            .lineLimit(2)
                    }
                }

                Spacer(minLength: 8)

                if !event.snapshots.isEmpty {
                    TBStatusPill("Top \(event.snapshots.count)", color: sevColor, compact: true)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                isSelected ? sevColor.opacity(colorScheme == .dark ? 0.16 : 0.10) : TBColor.inset(colorScheme),
                in: RoundedRectangle(cornerRadius: TBRadius.nested, style: .continuous)
            )
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: TBRadius.nested, style: .continuous)
                        .strokeBorder(sevColor.opacity(0.45), lineWidth: 1)
                }
            }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var snapshotInspectorContent: some View {
        if let event = selectedEvent {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text(Date(timeIntervalSince1970: TimeInterval(event.ts)), format: .dateTime.year().month().day().hour().minute().second())
                        .font(TBFont.caption)
                        .monospacedDigit()
                        .foregroundStyle(TBColor.textSecondary(colorScheme))
                    Spacer()
                }
                if !event.detail.isEmpty {
                    Text(event.detail)
                        .font(TBFont.caption)
                        .foregroundStyle(TBColor.textPrimary(colorScheme))
                }

                if event.snapshots.isEmpty {
                    Text("此类状态事件未采集进程快照（仅温控告警 / 限频 / 内存压力异常会自动抓取 Top 5 进程）。")
                        .font(TBFont.caption)
                        .foregroundStyle(TBColor.textSecondary(colorScheme))
                        .padding(.vertical, 12)
                } else {
                    VStack(spacing: 6) {
                        ForEach(event.snapshots) { proc in
                            HStack(spacing: 8) {
                                Text("#\(proc.rank)")
                                    .font(.system(size: 11, weight: .bold))
                                    .monospacedDigit()
                                    .foregroundStyle(TBColor.textTertiary(colorScheme))
                                    .frame(width: 22, alignment: .leading)

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(proc.name)
                                        .font(.system(size: 12, weight: .semibold))
                                        .lineLimit(1)
                                    Text("PID \(ThinkBookTheme.plainInt(Int(proc.pid))) · \(ThinkBookTheme.plainInt(proc.memMB)) MB")
                                        .font(TBFont.micro)
                                        .monospacedDigit()
                                        .foregroundStyle(TBColor.textTertiary(colorScheme))
                                }

                                Spacer()

                                Text(String(format: "%.1f%%", proc.cpuPct))
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(TBSubsystem.cpu.color(colorScheme))

                                if proc.gpuUtilPct > 0 {
                                    TBStatusPill(
                                        "GPU \(ThinkBookTheme.plainInt(proc.gpuUtilPct))%",
                                        color: TBSubsystem.gpu.color(colorScheme),
                                        compact: true
                                    )
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .tbNestedSurface(cornerRadius: TBRadius.nested)
                        }
                    }
                }
            }
        } else {
            Text("选择左侧事件即可在图表中高亮定位并查看异常瞬间进程占用。")
                .font(TBFont.body)
                .foregroundStyle(TBColor.textSecondary(colorScheme))
                .padding(.vertical, 20)
        }
    }

    // MARK: - Helpers

    private func effectiveRange() -> (from: Date, to: Date) {
        if let duration = preset.durationSeconds {
            let now = Date()
            return (now.addingTimeInterval(-duration), now)
        }
        return (customFrom, max(customTo, customFrom.addingTimeInterval(60)))
    }

    private func refresh() async {
        isLoading = true
        defer { isLoading = false }
        let range = effectiveRange()
        let loaded = await store.loadHistory(from: range.from, to: range.to, maxPoints: 360)
        result = loaded
        let nextPoints = loaded.samples.map(HistoryPlotPoint.init)
        plotPoints = nextPoints
        hoveredPoint = nil
        cachedTempDomain = ChartYDomain.temperature(
            values: nextPoints.flatMap { [$0.cpuC, $0.gpuC].compactMap { $0 } }
        )
        cachedPowerDomain = ChartYDomain.powerWatts(
            values: nextPoints.flatMap { p in
                var list: [Double] = []
                if let c = p.cpuW { list.append(c) }
                if let g = p.gpuW { list.append(g) }
                if let c = p.cpuW, let g = p.gpuW { list.append(c + g) }
                return list
            }
        )
        cachedFanDomain = ChartYDomain.fanRPM(
            values: nextPoints.flatMap { [$0.fan1RPM, $0.fan2RPM].compactMap { $0.map(Double.init) } }
        )
        if let currentID = selectedEventID,
           loaded.events.contains(where: { $0.id == currentID }) {
            return
        }
        selectedEventID = loaded.events.first?.id
    }

    private func nearestPoint(toTS ts: Int64, in list: [HistoryPlotPoint]) -> HistoryPlotPoint? {
        guard !list.isEmpty else { return nil }
        var low = 0
        var high = list.count - 1
        while low < high {
            let mid = (low + high) / 2
            if list[mid].ts < ts {
                low = mid + 1
            } else {
                high = mid
            }
        }
        if low == 0 { return list[0] }
        let prev = list[low - 1]
        let curr = list[low]
        return abs(prev.ts - ts) <= abs(curr.ts - ts) ? prev : curr
    }

    private func totalWattsText(_ point: HistoryPlotPoint) -> String {
        switch (point.cpuW, point.gpuW) {
        case let (c?, g?):
            return String(format: "%.1f W", c + g)
        case let (c?, nil):
            return String(format: "%.1f W", c)
        case let (nil, g?):
            return String(format: "%.1f W", g)
        case (nil, nil):
            return "—"
        }
    }

    private func severityColor(_ severity: HistoryEventSeverity) -> Color {
        switch severity {
        case .info: TBSubsystem.cpu.color(colorScheme)
        case .warning: TBSubsystem.power.color(colorScheme)
        case .critical: TBColor.rgb(239, 68, 68)
        }
    }
}

// MARK: - 240Hz-Safe Equatable Chart Plots (Zero Hover State Dependency)

private struct HistoryTempChartPlot: View, Equatable {
    let points: [HistoryPlotPoint]
    let domain: ClosedRange<Date>
    let yDomain: ChartYDomain
    let selectedEventDate: Date?
    let colorScheme: ColorScheme

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.points == rhs.points
            && lhs.domain == rhs.domain
            && lhs.yDomain == rhs.yDomain
            && lhs.selectedEventDate == rhs.selectedEventDate
            && lhs.colorScheme == rhs.colorScheme
    }

    var body: some View {
        Chart {
            if let selectedEventDate {
                RuleMark(x: .value("事件", selectedEventDate))
                    .foregroundStyle(Color.orange.opacity(0.65))
                    .lineStyle(StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
            }
            let cpuCSeries = TimeSeriesPoint.series(points, time: \.date, value: \.cpuC)
            let gpuCSeries = TimeSeriesPoint.series(points, time: \.date, value: \.gpuC)

            LinePlot(
                cpuCSeries,
                x: .value("时间", \.time),
                y: .value("温度", \.value),
                series: .value("传感器", "CPU")
            )
            .foregroundStyle(.red)
            .lineStyle(StrokeStyle(lineWidth: 1.75))
            LinePlot(
                gpuCSeries,
                x: .value("时间", \.time),
                y: .value("温度", \.value),
                series: .value("传感器", "GPU")
            )
            .foregroundStyle(TBSubsystem.gpu.color(colorScheme))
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
                    if let c = val.as(Double.self) {
                        Text("\(ThinkBookTheme.plainInt(Int(c.rounded())))°")
                            .font(.system(size: 10, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(TBColor.textSecondary(colorScheme))
                            .frame(minWidth: 30, alignment: .trailing)
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { val in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                    .foregroundStyle(TBColor.gridLine(colorScheme))
                AxisValueLabel(anchor: .top, collisionResolution: .greedy) {
                    if let date = val.as(Date.self) {
                        Text(date, format: .dateTime.hour().minute())
                            .font(.system(size: 10, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(TBColor.textSecondary(colorScheme))
                    }
                }
            }
        }
    }
}

private struct HistoryPowerChartPlot: View, Equatable {
    let points: [HistoryPlotPoint]
    let domain: ClosedRange<Date>
    let yDomain: ChartYDomain
    let selectedEventDate: Date?
    let colorScheme: ColorScheme

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.points == rhs.points
            && lhs.domain == rhs.domain
            && lhs.yDomain == rhs.yDomain
            && lhs.selectedEventDate == rhs.selectedEventDate
            && lhs.colorScheme == rhs.colorScheme
    }

    var body: some View {
        Chart {
            if let selectedEventDate {
                RuleMark(x: .value("事件", selectedEventDate))
                    .foregroundStyle(Color.orange.opacity(0.65))
                    .lineStyle(StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
            }
            let cpuWSeries = TimeSeriesPoint.series(points, time: \.date, value: \.cpuW)
            let gpuWSeries = TimeSeriesPoint.series(points, time: \.date, value: \.gpuW)

            LinePlot(
                cpuWSeries,
                x: .value("时间", \.time),
                y: .value("功耗", \.value),
                series: .value("通道", "CPU W")
            )
            .foregroundStyle(TBSubsystem.power.color(colorScheme))
            .lineStyle(StrokeStyle(lineWidth: 1.75))
            LinePlot(
                gpuWSeries,
                x: .value("时间", \.time),
                y: .value("功耗", \.value),
                series: .value("通道", "GPU W")
            )
            .foregroundStyle(TBSubsystem.gpu.color(colorScheme))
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
                            .frame(minWidth: 32, alignment: .trailing)
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { val in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                    .foregroundStyle(TBColor.gridLine(colorScheme))
                AxisValueLabel(anchor: .top, collisionResolution: .greedy) {
                    if let date = val.as(Date.self) {
                        Text(date, format: .dateTime.hour().minute())
                            .font(.system(size: 10, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(TBColor.textSecondary(colorScheme))
                    }
                }
            }
        }
    }
}

private struct HistoryFanChartPlot: View, Equatable {
    let points: [HistoryPlotPoint]
    let domain: ClosedRange<Date>
    let yDomain: ChartYDomain
    let selectedEventDate: Date?
    let colorScheme: ColorScheme

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.points == rhs.points
            && lhs.domain == rhs.domain
            && lhs.yDomain == rhs.yDomain
            && lhs.selectedEventDate == rhs.selectedEventDate
            && lhs.colorScheme == rhs.colorScheme
    }

    var body: some View {
        Chart {
            if let selectedEventDate {
                RuleMark(x: .value("事件", selectedEventDate))
                    .foregroundStyle(Color.orange.opacity(0.65))
                    .lineStyle(StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
            }
            let f1Series = TimeSeriesPoint.series(points, time: \.date, value: \.fan1RPM)
            let f2Series = TimeSeriesPoint.series(points, time: \.date, value: \.fan2RPM)

            LinePlot(
                f1Series,
                x: .value("时间", \.time),
                y: .value("转速", \.value),
                series: .value("风扇", "Fan 1")
            )
            .foregroundStyle(TBSubsystem.disk.color(colorScheme))
            .lineStyle(StrokeStyle(lineWidth: 1.75))
            LinePlot(
                f2Series,
                x: .value("时间", \.time),
                y: .value("转速", \.value),
                series: .value("风扇", "Fan 2")
            )
            .foregroundStyle(TBSubsystem.cpu.color(colorScheme))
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
                    if let rpm = val.as(Double.self) {
                        Text(ThinkBookTheme.compactRPM(Int(rpm.rounded())))
                            .font(.system(size: 10, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(TBColor.textSecondary(colorScheme))
                            .frame(minWidth: 32, alignment: .trailing)
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { val in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                    .foregroundStyle(TBColor.gridLine(colorScheme))
                AxisValueLabel(anchor: .top, collisionResolution: .greedy) {
                    if let date = val.as(Date.self) {
                        Text(date, format: .dateTime.hour().minute())
                            .font(.system(size: 10, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(TBColor.textSecondary(colorScheme))
                    }
                }
            }
        }
    }
}

private struct HistoryUtilChartPlot: View, Equatable {
    let points: [HistoryPlotPoint]
    let domain: ClosedRange<Date>
    let yDomain: ChartYDomain
    let selectedEventDate: Date?
    let colorScheme: ColorScheme

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.points == rhs.points
            && lhs.domain == rhs.domain
            && lhs.yDomain == rhs.yDomain
            && lhs.selectedEventDate == rhs.selectedEventDate
            && lhs.colorScheme == rhs.colorScheme
    }

    var body: some View {
        Chart {
            if let selectedEventDate {
                RuleMark(x: .value("事件", selectedEventDate))
                    .foregroundStyle(Color.orange.opacity(0.65))
                    .lineStyle(StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
            }
            let cpuUtilSeries = TimeSeriesPoint.series(points, time: \.date, value: \.cpuUtilPct)
            let gpuUtilSeries = TimeSeriesPoint.series(points, time: \.date, value: \.gpuUtilPct)

            LinePlot(
                cpuUtilSeries,
                x: .value("时间", \.time),
                y: .value("利用率", \.value),
                series: .value("子系统", "CPU %")
            )
            .foregroundStyle(TBSubsystem.cpu.color(colorScheme))
            .lineStyle(StrokeStyle(lineWidth: 1.75))
            LinePlot(
                gpuUtilSeries,
                x: .value("时间", \.time),
                y: .value("利用率", \.value),
                series: .value("子系统", "GPU %")
            )
            .foregroundStyle(TBSubsystem.gpu.color(colorScheme))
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
                    if let pct = val.as(Double.self) {
                        Text("\(ThinkBookTheme.plainInt(Int(pct.rounded())))%")
                            .font(.system(size: 10, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(TBColor.textSecondary(colorScheme))
                            .frame(minWidth: 30, alignment: .trailing)
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { val in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                    .foregroundStyle(TBColor.gridLine(colorScheme))
                AxisValueLabel(anchor: .top, collisionResolution: .greedy) {
                    if let date = val.as(Date.self) {
                        Text(date, format: .dateTime.hour().minute())
                            .font(.system(size: 10, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(TBColor.textSecondary(colorScheme))
                    }
                }
            }
        }
    }
}
