import AppKit
import CoreText
import SwiftUI
import ThinkBookAppCore
import ThinkBookShared

private enum ProcessViewMode: String, CaseIterable, Hashable {
    case flat = "扁平"
    case tree = "树状"
}

private enum ProcessSortColumn: String, Hashable {
    case name
    case pid
    case cpu
    case memory
    case disk
    case gpu
}

private struct ProcessDisplayRow: Equatable, Identifiable {
    let entry: ProcessEntry
    let depth: Int
    let hasChildren: Bool
    let isCollapsed: Bool

    var id: Int32 { entry.pid }
}

struct ProcessesView: View {
    @Bindable var store: ControlCenterStore
    @Environment(\.colorScheme) private var colorScheme

    @State private var searchText = ""
    @State private var viewMode: ProcessViewMode = .flat
    @State private var gpuOnlyFilter = false
    @State private var sortColumn: ProcessSortColumn = .cpu
    @State private var sortDescending = true
    @State private var collapsedPIDs: Set<Int32> = []
    @State private var forceQuitTarget: (pid: Int32, name: String, startTime: Date?)?
    @State private var showForceQuitConfirm = false

    private var filteredEntries: [ProcessEntry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let gpuOnly = gpuOnlyFilter
        let column = sortColumn
        let descending = sortDescending
        let base = store.processes.filter { entry in
            if gpuOnly && entry.maxGpuUtilPct <= 0 {
                return false
            }
            if query.isEmpty {
                return true
            }
            return entry.name.lowercased().contains(query)
                || String(entry.pid).contains(query)
                || entry.executablePath.lowercased().contains(query)
        }
        return base.sorted { lhs, rhs in
            let ordered: Bool
            switch column {
            case .name:
                let cmp = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
                ordered = descending ? (cmp == .orderedDescending) : (cmp == .orderedAscending)
                if cmp == .orderedSame { return lhs.pid < rhs.pid }
            case .pid:
                ordered = descending ? (lhs.pid > rhs.pid) : (lhs.pid < rhs.pid)
            case .cpu:
                if lhs.cpuPct != rhs.cpuPct {
                    ordered = descending ? (lhs.cpuPct > rhs.cpuPct) : (lhs.cpuPct < rhs.cpuPct)
                } else {
                    ordered = lhs.memoryBytes > rhs.memoryBytes
                }
            case .memory:
                if lhs.memoryBytes != rhs.memoryBytes {
                    ordered = descending ? (lhs.memoryBytes > rhs.memoryBytes) : (lhs.memoryBytes < rhs.memoryBytes)
                } else {
                    ordered = lhs.cpuPct > rhs.cpuPct
                }
            case .disk:
                let lDisk = lhs.diskReadBytesPerSec + lhs.diskWriteBytesPerSec
                let rDisk = rhs.diskReadBytesPerSec + rhs.diskWriteBytesPerSec
                if lDisk != rDisk {
                    ordered = descending ? (lDisk > rDisk) : (lDisk < rDisk)
                } else {
                    ordered = lhs.cpuPct > rhs.cpuPct
                }
            case .gpu:
                if lhs.maxGpuUtilPct != rhs.maxGpuUtilPct {
                    ordered = descending ? (lhs.maxGpuUtilPct > rhs.maxGpuUtilPct) : (lhs.maxGpuUtilPct < rhs.maxGpuUtilPct)
                } else {
                    ordered = lhs.cpuPct > rhs.cpuPct
                }
            }
            return ordered
        }
    }

    private func displayRows(from filteredEntries: [ProcessEntry]) -> [ProcessDisplayRow] {
        if viewMode == .flat {
            return filteredEntries.map {
                ProcessDisplayRow(entry: $0, depth: 0, hasChildren: false, isCollapsed: false)
            }
        }
        return ProcessScanner.buildTree(from: filteredEntries, collapsedPIDs: collapsedPIDs).map { node in
            ProcessDisplayRow(
                entry: node.entry,
                depth: node.depth,
                hasChildren: node.hasChildren,
                isCollapsed: collapsedPIDs.contains(node.entry.pid)
            )
        }
    }

    private var selectedEntry: ProcessEntry? {
        guard let pid = store.selectedProcessPID else { return nil }
        return store.processes.first(where: { $0.pid == pid })
    }

    var body: some View {
        let entries = filteredEntries
        let rows = displayRows(from: entries)

        return HStack(spacing: 0) {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    ProcessSummaryPillsBar(
                        store: store,
                        filteredCount: entries.count,
                        sortColumn: $sortColumn,
                        sortDescending: $sortDescending
                    )
                    filterControlsBar
                }
                .padding(.horizontal, TBSpacing.page)
                .padding(.top, 14)
                .padding(.bottom, 10)

                tableHeaderRow
                    .padding(.horizontal, TBSpacing.page)

                Rectangle()
                    .fill(TBColor.divider(colorScheme))
                    .frame(height: 1)

                processListBody(rows: rows)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(TBColor.canvas(colorScheme))

            if let entry = selectedEntry {
                Rectangle()
                    .fill(TBColor.divider(colorScheme))
                    .frame(width: 1)

                detailDrawer(for: entry)
                    .frame(width: 268)
                    .background(TBColor.sidebar(colorScheme))
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.84), value: store.selectedProcessPID != nil)
        .alert("强制结束进程「\(forceQuitTarget?.name ?? "")」？", isPresented: $showForceQuitConfirm) {
            Button("取消", role: .cancel) {
                forceQuitTarget = nil
            }
            Button("强制结束 (SIGKILL)", role: .destructive) {
                if let target = forceQuitTarget {
                    store.terminateProcess(pid: target.pid, force: true, expectedStartTime: target.startTime)
                }
                forceQuitTarget = nil
            }
        } message: {
            Text("将向 PID \(forceQuitTarget.map { String($0.pid) } ?? "") 发送 SIGKILL，未保存数据可能会丢失。")
        }
    }

    // MARK: - Filter Controls

    private var filterControlsBar: some View {
        let gpuColor = TBSubsystem.gpu.color(colorScheme)
        return HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5))
                    .foregroundStyle(TBColor.textTertiary(colorScheme))
                TextField("搜索进程名称、PID 或路径…", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(TBFont.body)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(TBColor.textTertiary(colorScheme))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(TBColor.card(colorScheme), in: RoundedRectangle(cornerRadius: TBRadius.nested, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: TBRadius.nested, style: .continuous)
                    .strokeBorder(TBColor.border(colorScheme), lineWidth: 0.75)
            }

            Toggle(isOn: $gpuOnlyFilter) {
                HStack(spacing: 4) {
                    Image(systemName: "display.2")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(gpuColor)
                    Text("仅看 GPU 活跃")
                        .font(.system(size: 11.5, weight: .medium))
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)

            TBSegmentedPill(
                options: ProcessViewMode.allCases,
                selection: $viewMode,
                horizontalPadding: 10,
                verticalPadding: 4
            ) { mode, isSelected in
                Text(mode.rawValue)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
            }
            .frame(width: 116)
        }
    }

    // MARK: - Table Header & Native AppKit 240Hz List

    private var tableHeaderRow: some View {
        HStack(spacing: 8) {
            sortHeaderButton("进程名称", column: .name, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)

            sortHeaderButton("PID", column: .pid, alignment: .trailing)
                .frame(width: 62, alignment: .trailing)

            sortHeaderButton("CPU%", column: .cpu, alignment: .trailing)
                .frame(width: 66, alignment: .trailing)

            sortHeaderButton("内存", column: .memory, alignment: .trailing)
                .frame(width: 82, alignment: .trailing)

            sortHeaderButton("磁盘 I/O", column: .disk, alignment: .trailing)
                .frame(width: 86, alignment: .trailing)

            sortHeaderButton("GPU%", column: .gpu, alignment: .trailing)
                .frame(width: 72, alignment: .trailing)
        }
        .frame(height: 26)
        .padding(.horizontal, 8)
        .font(TBFont.caption)
        .foregroundStyle(TBColor.textSecondary(colorScheme))
    }

    private func sortHeaderButton(_ title: String, column: ProcessSortColumn, alignment: Alignment) -> some View {
        let isSorted = sortColumn == column
        return Button {
            toggleSort(column)
        } label: {
            HStack(spacing: 3) {
                if alignment == .trailing && isSorted {
                    Image(systemName: sortDescending ? "chevron.down" : "chevron.up")
                        .font(.system(size: 8.5, weight: .bold))
                }
                Text(title)
                    .fontWeight(isSorted ? .bold : .medium)
                if alignment == .leading && isSorted {
                    Image(systemName: sortDescending ? "chevron.down" : "chevron.up")
                        .font(.system(size: 8.5, weight: .bold))
                }
            }
            .foregroundStyle(isSorted ? TBColor.textPrimary(colorScheme) : TBColor.textSecondary(colorScheme))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func toggleSort(_ column: ProcessSortColumn) {
        if sortColumn == column {
            sortDescending.toggle()
        } else {
            sortColumn = column
            sortDescending = column != .name
        }
    }

    @ViewBuilder
    private func processListBody(rows: [ProcessDisplayRow]) -> some View {
        if store.processes.isEmpty {
            VStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在扫描进程与 GPU 占用...")
                    .font(TBFont.body)
                    .foregroundStyle(TBColor.textSecondary(colorScheme))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if rows.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "line.3.horizontal.decrease.circle")
                    .font(.system(size: 24))
                    .foregroundStyle(TBColor.textTertiary(colorScheme))
                Text("没有匹配的进程")
                    .font(TBFont.body)
                    .foregroundStyle(TBColor.textSecondary(colorScheme))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ProcessTableViewRepresentable(
                rows: rows,
                selectedPID: store.selectedProcessPID,
                isTreeMode: viewMode == .tree,
                isDark: colorScheme == .dark,
                onSelectPID: { pid in
                    store.selectedProcessPID = (store.selectedProcessPID == pid) ? nil : pid
                },
                onToggleCollapse: { pid in
                    if collapsedPIDs.contains(pid) {
                        collapsedPIDs.remove(pid)
                    } else {
                        collapsedPIDs.insert(pid)
                    }
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Detail Drawer (268pt)

    private func detailDrawer(for entry: ProcessEntry) -> some View {
        let hist = store.selectedProcessHistory
        let cpuColor = TBSubsystem.cpu.color(colorScheme)
        let memColor = TBSubsystem.memory.color(colorScheme)
        let gpuColor = TBSubsystem.gpu.color(colorScheme)

        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(nsImage: ProcessIconCache.detailIcon(for: entry))
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 34, height: 34)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.name)
                            .font(.system(size: 13.5, weight: .bold))
                            .lineLimit(1)
                        Text("PID \(String(entry.pid)) · \(entry.userName)")
                            .font(TBFont.caption)
                            .monospacedDigit()
                            .foregroundStyle(TBColor.textSecondary(colorScheme))
                    }

                    Spacer()

                    Button {
                        store.selectedProcessPID = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(TBColor.textSecondary(colorScheme))
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.plain)
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("CPU 走势")
                            .font(TBFont.micro)
                            .foregroundStyle(TBColor.textSecondary(colorScheme))
                        Spacer()
                        Text(String(format: "%.1f%%", entry.cpuPct))
                            .font(.system(size: 11.5, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(cpuColor)
                    }
                    TBSparkline(
                        values: hist.pid == entry.pid ? hist.cpu : [],
                        color: cpuColor,
                        minBound: 0,
                        lineWidth: 1.5
                    )
                    .equatable()
                    .frame(height: 44)
                }
                .padding(9)
                .tahoeCard(cornerRadius: TBRadius.nested)

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("内存占用")
                            .font(TBFont.micro)
                            .foregroundStyle(TBColor.textSecondary(colorScheme))
                        Spacer()
                        Text(SystemResourceFormatter.memorySize(entry.memoryBytes))
                            .font(.system(size: 11.5, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(memColor)
                    }
                    TBSparkline(
                        values: hist.pid == entry.pid ? hist.memMB : [],
                        color: memColor,
                        minBound: 0,
                        lineWidth: 1.5
                    )
                    .equatable()
                    .frame(height: 44)
                }
                .padding(9)
                .tahoeCard(cornerRadius: TBRadius.nested)

                if entry.maxGpuUtilPct > 0 {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("RTX 5060 RUSD 引擎占用")
                            .font(TBFont.micro)
                            .foregroundStyle(TBColor.textSecondary(colorScheme))
                        HStack(spacing: 8) {
                            drawerMetric("图形", "\(entry.gpuUtilPct)%", color: gpuColor)
                            drawerMetric("显存", "\(entry.gpuMemUtilPct)%", color: gpuColor)
                            drawerMetric("编码", "\(entry.gpuEncUtilPct)%", color: cpuColor)
                            drawerMetric("解码", "\(entry.gpuDecUtilPct)%", color: TBSubsystem.disk.color(colorScheme))
                        }
                    }
                    .padding(9)
                    .tahoeCard(cornerRadius: TBRadius.nested)
                }

                VStack(alignment: .leading, spacing: 6) {
                    drawerMetaRow("进程 PID", String(entry.pid))
                    HStack {
                        Text("父进程 PPID")
                            .font(TBFont.caption)
                            .foregroundStyle(TBColor.textSecondary(colorScheme))
                        Spacer()
                        if entry.ppid > 0 && store.processes.contains(where: { $0.pid == entry.ppid }) {
                            Button(String(entry.ppid)) {
                                store.selectedProcessPID = entry.ppid
                            }
                            .buttonStyle(.link)
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        } else {
                            Text(String(entry.ppid))
                                .font(TBFont.caption)
                                .monospacedDigit()
                        }
                    }
                    drawerMetaRow("子进程数", String(entry.childCount))
                    drawerMetaRow("架构", entry.architecture)
                    drawerMetaRow("磁盘读取", SystemResourceFormatter.rate(entry.diskReadBytesPerSec, compactZero: true))
                    drawerMetaRow("磁盘写入", SystemResourceFormatter.rate(entry.diskWriteBytesPerSec, compactZero: true))
                    if let start = entry.startTime {
                        drawerMetaRow("启动时间", start.formatted(.dateTime.hour().minute().second()))
                    }
                    if !entry.executablePath.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("可执行路径")
                                .font(TBFont.micro)
                                .foregroundStyle(TBColor.textSecondary(colorScheme))
                            Text(entry.executablePath)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(TBColor.textPrimary(colorScheme))
                                .textSelection(.enabled)
                        }
                    }
                }
                .padding(10)
                .tahoeCard(cornerRadius: TBRadius.nested)

                VStack(spacing: 6) {
                    if !entry.executablePath.isEmpty {
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: entry.executablePath)])
                        } label: {
                            Label("在访达中显示", systemImage: "folder")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    HStack(spacing: 6) {
                        Button {
                            store.terminateProcess(pid: entry.pid, force: false, expectedStartTime: entry.startTime)
                        } label: {
                            Text("退出进程")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(!entry.isCurrentUserOwned)

                        Button {
                            forceQuitTarget = (entry.pid, entry.name, entry.startTime)
                            showForceQuitConfirm = true
                        } label: {
                            Text("强制结束")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .controlSize(.small)
                        .disabled(!entry.isCurrentUserOwned)
                    }

                    if !entry.isCurrentUserOwned {
                        Text("系统或其它用户进程（\(entry.userName)）受权限边界保护，不允许用户态终止。")
                            .font(.system(size: 10))
                            .foregroundStyle(TBColor.textSecondary(colorScheme))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(12)
        }
    }

    private func drawerMetric(_ title: String, _ value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.system(size: 9.5))
                .foregroundStyle(TBColor.textSecondary(colorScheme))
            Text(value)
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func drawerMetaRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(TBFont.caption)
                .foregroundStyle(TBColor.textSecondary(colorScheme))
            Spacer()
            Text(value)
                .font(TBFont.caption)
                .monospacedDigit()
                .foregroundStyle(TBColor.textPrimary(colorScheme))
        }
    }
}

// MARK: - Isolated 1Hz Summary Pills Bar (Prevents 419-row Re-evaluation)

private struct ProcessSummaryPillsBar: View {
    @Bindable var store: ControlCenterStore
    let filteredCount: Int
    @Binding var sortColumn: ProcessSortColumn
    @Binding var sortDescending: Bool

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let gpuActiveCount = store.processes.lazy.filter { $0.maxGpuUtilPct > 0 }.count
        let totalCpu = store.processes.reduce(0.0) { $0 + $1.cpuPct }
        let sys = store.systemResources
        let gpuColor = TBSubsystem.gpu.color(colorScheme)

        HStack(spacing: 8) {
            summaryPill(
                title: "CPU",
                value: String(format: "%.0f%%", min(3200, totalCpu)),
                color: TBSubsystem.cpu.color(colorScheme),
                active: sortColumn == .cpu
            ) { toggleSort(.cpu) }

            summaryPill(
                title: "内存",
                value: "\(sys.memory.usedPercentInt)%",
                color: TBSubsystem.memory.color(colorScheme),
                active: sortColumn == .memory
            ) { toggleSort(.memory) }

            summaryPill(
                title: "磁盘",
                value: SystemResourceFormatter.rate(sys.disk.readBytesPerSec + sys.disk.writeBytesPerSec, compactZero: true),
                color: TBSubsystem.disk.color(colorScheme),
                active: sortColumn == .disk
            ) { toggleSort(.disk) }

            summaryPill(
                title: "网络",
                value: "↓\(SystemResourceFormatter.rate(sys.network.downloadBytesPerSec, compactZero: true))",
                color: TBSubsystem.network.color(colorScheme),
                active: false
            ) { store.openPerformance(subsystem: .network) }

            summaryPill(
                title: "RTX 5060",
                value: gpuActiveCount > 0 ? "\(gpuActiveCount) 活跃" : "待机",
                color: gpuColor,
                active: sortColumn == .gpu
            ) { toggleSort(.gpu) }

            Spacer(minLength: 4)

            Text("共 \(ThinkBookTheme.plainInt(filteredCount)) 个进程")
                .font(TBFont.caption)
                .monospacedDigit()
                .foregroundStyle(TBColor.textSecondary(colorScheme))
        }
    }

    private func toggleSort(_ column: ProcessSortColumn) {
        if sortColumn == column {
            sortDescending.toggle()
        } else {
            sortColumn = column
            sortDescending = column != .name
        }
    }

    private func summaryPill(
        title: String,
        value: String,
        color: Color,
        active: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Circle()
                    .fill(color)
                    .frame(width: 6, height: 6)
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(TBColor.textSecondary(colorScheme))
                Text(value)
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(active ? color : TBColor.textPrimary(colorScheme))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .tahoeGlassPill(tint: active ? color : nil, interactive: true)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Native Recycled AppKit TableView (240Hz Opaque CoreGraphics Cells)

private struct ProcessTableViewRepresentable: NSViewRepresentable {
    let rows: [ProcessDisplayRow]
    let selectedPID: Int32?
    let isTreeMode: Bool
    let isDark: Bool
    let onSelectPID: (Int32) -> Void
    let onToggleCollapse: (Int32) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onSelectPID: onSelectPID, onToggleCollapse: onToggleCollapse)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: .zero)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = Self.canvasColor(isDark: isDark)

        let tableView = NSTableView()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("ProcessRow"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.headerView = nil
        tableView.rowHeight = 30
        tableView.usesAutomaticRowHeights = false
        tableView.intercellSpacing = .zero
        tableView.selectionHighlightStyle = .none
        tableView.style = .plain
        tableView.backgroundColor = Self.canvasColor(isDark: isDark)
        tableView.focusRingType = .none
        tableView.delegate = context.coordinator
        tableView.dataSource = context.coordinator
        tableView.target = context.coordinator
        tableView.action = #selector(Coordinator.handleTableClick(_:))

        scrollView.documentView = tableView
        context.coordinator.configure(scrollView: scrollView, tableView: tableView)
        context.coordinator.apply(
            rows: rows,
            selectedPID: selectedPID,
            isTreeMode: isTreeMode,
            isDark: isDark
        )
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.onSelectPID = onSelectPID
        context.coordinator.onToggleCollapse = onToggleCollapse
        let bg = Self.canvasColor(isDark: isDark)
        if nsView.backgroundColor != bg {
            nsView.backgroundColor = bg
        }
        context.coordinator.apply(
            rows: rows,
            selectedPID: selectedPID,
            isTreeMode: isTreeMode,
            isDark: isDark
        )
    }

    static func canvasColor(isDark: Bool) -> NSColor {
        isDark
            ? NSColor(srgbRed: 17 / 255.0, green: 19 / 255.0, blue: 24 / 255.0, alpha: 1)
            : NSColor(srgbRed: 245 / 255.0, green: 246 / 255.0, blue: 249 / 255.0, alpha: 1)
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        private static let cellID = NSUserInterfaceItemIdentifier("ProcessTableRowCell")

        var onSelectPID: (Int32) -> Void
        var onToggleCollapse: (Int32) -> Void

        private weak var scrollView: NSScrollView?
        private weak var tableView: NSTableView?

        private var rows: [ProcessDisplayRow] = []
        private var selectedPID: Int32?
        private var isTreeMode: Bool = false
        private var isDark: Bool = false

        private var isLiveScrolling = false
        private var pendingRows: [ProcessDisplayRow]?
        private var willStartObserver: NSObjectProtocol?
        private var didEndObserver: NSObjectProtocol?

        init(onSelectPID: @escaping (Int32) -> Void, onToggleCollapse: @escaping (Int32) -> Void) {
            self.onSelectPID = onSelectPID
            self.onToggleCollapse = onToggleCollapse
        }

        deinit {
            let center = NotificationCenter.default
            if let willStartObserver { center.removeObserver(willStartObserver) }
            if let didEndObserver { center.removeObserver(didEndObserver) }
        }

        func configure(scrollView: NSScrollView, tableView: NSTableView) {
            self.scrollView = scrollView
            self.tableView = tableView
            let center = NotificationCenter.default
            willStartObserver = center.addObserver(
                forName: NSScrollView.willStartLiveScrollNotification,
                object: scrollView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isLiveScrolling = true
                }
            }
            didEndObserver = center.addObserver(
                forName: NSScrollView.didEndLiveScrollNotification,
                object: scrollView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isLiveScrolling = false
                    if let deferred = self.pendingRows {
                        self.pendingRows = nil
                        self.updateRows(deferred)
                    }
                }
            }
        }

        func apply(rows nextRows: [ProcessDisplayRow], selectedPID nextSelected: Int32?, isTreeMode nextTree: Bool, isDark nextDark: Bool) {
            let appearanceChanged = isDark != nextDark
            let treeChanged = isTreeMode != nextTree
            let oldSelected = selectedPID
            selectedPID = nextSelected
            isTreeMode = nextTree
            isDark = nextDark

            if let tableView, appearanceChanged {
                tableView.backgroundColor = ProcessTableViewRepresentable.canvasColor(isDark: nextDark)
            }

            if isLiveScrolling && !treeChanged && !appearanceChanged {
                pendingRows = nextRows
            } else {
                pendingRows = nil
                if nextRows != rows || treeChanged || appearanceChanged {
                    updateRows(nextRows)
                    return
                }
            }
            if oldSelected != nextSelected { configureAvailableCells() }
        }

        private func updateRows(_ nextRows: [ProcessDisplayRow]) {
            let countChanged = rows.count != nextRows.count
            rows = nextRows
            if countChanged {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0
                    tableView?.noteNumberOfRowsChanged()
                }
            }
            configureAvailableCells()
        }

        private func configureAvailableCells() {
            tableView?.enumerateAvailableRowViews { rowView, index in
                guard self.rows.indices.contains(index),
                      let cell = rowView.view(atColumn: 0) as? ProcessTableRowCellView else { return }
                self.configure(cell, at: index)
            }
        }

        @objc func handleTableClick(_ sender: NSTableView) {
            let row = sender.clickedRow
            guard row >= 0, row < rows.count else { return }
            onSelectPID(rows[row].entry.pid)
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            rows.count
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row rowIndex: Int) -> NSView? {
            guard rowIndex >= 0, rowIndex < rows.count else { return nil }
            let cell = (tableView.makeView(withIdentifier: Self.cellID, owner: nil) as? ProcessTableRowCellView)
                ?? ProcessTableRowCellView(identifier: Self.cellID)
            configure(cell, at: rowIndex)
            return cell
        }

        private func configure(_ cell: ProcessTableRowCellView, at index: Int) {
            let row = rows[index]
            cell.configure(row: row, isSelected: selectedPID == row.id, isTreeMode: isTreeMode, isDark: isDark)
            cell.onChevronTap = { [weak self] in self?.onToggleCollapse(row.id) }
        }
    }
}

private final class ProcessTableRowCellView: NSView {
    private var rowModel: ProcessDisplayRow?
    private var isSelectedRow = false
    private var isTreeMode = false
    private var isDark = false
    private var chevronHitRect: NSRect?
    var onChevronTap: (() -> Void)?
    private var icon: NSImage?
    private var iconKey: String?

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 30))
        self.identifier = identifier
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    func configure(row: ProcessDisplayRow, isSelected: Bool, isTreeMode: Bool, isDark: Bool) {
        guard rowModel != row || isSelectedRow != isSelected || self.isTreeMode != isTreeMode || self.isDark != isDark else { return }
        rowModel = row
        isSelectedRow = isSelected
        self.isTreeMode = isTreeMode
        self.isDark = isDark
        let key = ProcessIconCache.key(for: row.entry)
        if iconKey != key {
            iconKey = key
            icon = ProcessIconCache.cachedIcon(for: row.entry, key: key) { [weak self] image in
                guard let self, self.iconKey == key else { return }
                self.icon = image
                self.needsDisplay = true
            }
        }
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        if let chevronHitRect {
            let pt = convert(event.locationInWindow, from: nil)
            if chevronHitRect.contains(pt) {
                onChevronTap?()
                return
            }
        }
        super.mouseDown(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let row = rowModel else { return }
        let entry = row.entry
        let dark = isDark

        let canvas = ProcessTableViewRepresentable.canvasColor(isDark: dark)
        canvas.setFill()
        bounds.fill()

        let edgeInset: CGFloat = TBSpacing.page // 20pt matching tableHeaderRow
        let innerInset = edgeInset + 8          // 28pt matching header's internal .padding(.horizontal, 8)
        let rowBgRect = NSRect(x: edgeInset, y: 0, width: max(0, bounds.width - edgeInset * 2), height: 29)
        if isSelectedRow {
            let cpuCol = rgb(0x007AFF)
            let path = NSBezierPath(roundedRect: rowBgRect, xRadius: 8, yRadius: 8)
            cpuCol.withAlphaComponent(dark ? 0.16 : 0.10).setFill()
            path.fill()
        }

        // Hairline bottom divider
        let dividerCol = dark ? NSColor(white: 1, alpha: 0.08) : rgb(0xE2E8F0)
        dividerCol.withAlphaComponent(0.5).setFill()
        NSRect(x: edgeInset, y: 29, width: max(0, bounds.width - edgeInset * 2), height: 1).fill()

        let textPrimary = rgb(dark ? 0xF3F6FA : 0x111827)
        let textSecondary = rgb(dark ? 0x98A4B8 : 0x526071)
        let textTertiary = rgb(dark ? 0x6B778C : 0x8A96A8)
        let cpuColor = rgb(0x007AFF)
        let gpuColor = rgb(0x22C55E)

        // Right-aligned fixed columns (total = 8+62+8+66+8+82+8+86+8+72 = 408pt from right innerInset)
        var rightCursor = bounds.width - innerInset
        let gpuRect = NSRect(x: rightCursor - 72, y: 5, width: 72, height: 20)
        rightCursor -= 72 + 8
        let diskRect = NSRect(x: rightCursor - 86, y: 7, width: 86, height: 16)
        rightCursor -= 86 + 8
        let memRect = NSRect(x: rightCursor - 82, y: 7, width: 82, height: 16)
        rightCursor -= 82 + 8
        let cpuRect = NSRect(x: rightCursor - 66, y: 7, width: 66, height: 16)
        rightCursor -= 66 + 8
        let pidRect = NSRect(x: rightCursor - 62, y: 7, width: 62, height: 16)
        let nameMaxRight = pidRect.minX - 8

        // Left: Tree indent + chevron + pre-rasterized 16x16 icon + name + optional user
        var x = innerInset
        if isTreeMode && row.depth > 0 {
            x += CGFloat(min(row.depth, 5) * 14)
        }
        if isTreeMode && row.hasChildren {
            let chevRect = NSRect(x: x - 2, y: 5, width: 16, height: 20)
            chevronHitRect = chevRect
            let chevron = NSBezierPath()
            if row.isCollapsed {
                chevron.move(to: NSPoint(x: x + 4, y: 11))
                chevron.line(to: NSPoint(x: x + 8, y: 15))
                chevron.line(to: NSPoint(x: x + 4, y: 19))
            } else {
                chevron.move(to: NSPoint(x: x + 2, y: 13))
                chevron.line(to: NSPoint(x: x + 6, y: 17))
                chevron.line(to: NSPoint(x: x + 10, y: 13))
            }
            chevron.lineWidth = 1.5
            textSecondary.setStroke()
            chevron.stroke()
            x += 18
        } else {
            chevronHitRect = nil
            if isTreeMode {
                x += 18
            }
        }

        icon?.draw(in: NSRect(x: x, y: 7, width: 16, height: 16))
        x += 22

        if nameMaxRight > x + 16 {
            let available = nameMaxRight - x
            let name = RowText.name.line(entry.name)
            RowText.draw(name, at: x, width: available, color: textPrimary)
            if !entry.isCurrentUserOwned {
                let owner = RowText.owner.line(entry.userName)
                let offset = ceil(name.width) + 6
                if offset + owner.width <= available {
                    RowText.draw(owner, at: x + offset, width: available - offset, color: textTertiary)
                }
            }
        }

        RowText.pid.drawRight(String(entry.pid), in: pidRect, color: textSecondary)
        let cpuText = entry.cpuPct >= 10 ? RowText.emphasized : RowText.metric
        cpuText.drawRight(String(format: "%.1f%%", entry.cpuPct), in: cpuRect, color: entry.cpuPct >= 10 ? cpuColor : textPrimary)
        RowText.metric.drawRight(SystemResourceFormatter.memorySize(entry.memoryBytes), in: memRect, color: textPrimary)

        let diskRate = entry.diskReadBytesPerSec + entry.diskWriteBytesPerSec
        let diskStr = diskRate >= 1_024 ? SystemResourceFormatter.rate(diskRate, compactZero: true) : "—"
        RowText.metric.drawRight(diskStr, in: diskRect, color: diskRate >= 1_024 ? textPrimary : textTertiary)

        let gpuPct = entry.maxGpuUtilPct
        if gpuPct > 0 {
            let gpuStr = "\(gpuPct)%"
            let gFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
            let w = min(gpuRect.width, ceil((gpuStr as NSString).size(withAttributes: [.font: gFont]).width) + 12)
            let pillRect = NSRect(x: gpuRect.maxX - w, y: gpuRect.minY + 1, width: w, height: 18)
            let path = NSBezierPath(roundedRect: pillRect, xRadius: 9, yRadius: 9)
            gpuColor.withAlphaComponent(dark ? 0.16 : 0.10).setFill()
            path.fill()
            let stroke = NSBezierPath(roundedRect: pillRect.insetBy(dx: 0.4, dy: 0.4), xRadius: 8.6, yRadius: 8.6)
            stroke.lineWidth = 0.75
            gpuColor.withAlphaComponent(dark ? 0.42 : 0.30).setStroke()
            stroke.stroke()

            let style = NSMutableParagraphStyle()
            style.alignment = .center
            (gpuStr as NSString).draw(
                in: NSRect(x: pillRect.minX, y: pillRect.minY + 2, width: pillRect.width, height: 14),
                withAttributes: [.font: gFont, .foregroundColor: gpuColor, .paragraphStyle: style]
            )
        } else {
            RowText.metric.drawRight("—", in: gpuRect, color: textTertiary)
        }
    }

    private func rgb(_ hex: UInt32) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: 1
        )
    }

}

// Shape repeated table values once. Color comes from the drawing context so cached lines
// are reusable across rows, selection changes, and appearances.
@MainActor
private final class RowText {
    struct Line {
        let text: CTLine
        let width: CGFloat
    }

    static let name = RowText(.systemFont(ofSize: 12.5))
    static let owner = RowText(.systemFont(ofSize: 9.5, weight: .medium))
    static let pid = RowText(.monospacedDigitSystemFont(ofSize: 11, weight: .medium))
    static let metric = RowText(.monospacedDigitSystemFont(ofSize: 11, weight: .regular))
    static let emphasized = RowText(.monospacedDigitSystemFont(ofSize: 11, weight: .semibold))
    private let attributes: [NSAttributedString.Key: Any]
    private var lines: [String: Line] = [:]

    private init(_ font: NSFont) {
        attributes = [.font: font, NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true]
    }

    func line(_ value: String) -> Line {
        if let cached = lines[value] { return cached }
        let text = CTLineCreateWithAttributedString(NSAttributedString(string: value, attributes: attributes))
        let result = Line(text: text, width: CGFloat(CTLineGetTypographicBounds(text, nil, nil, nil)))
        if lines.count >= 4096 { lines.removeAll(keepingCapacity: true) }
        lines[value] = result
        return result
    }

    func drawRight(_ value: String, in rect: NSRect, color: NSColor) {
        let shaped = line(value)
        Self.draw(shaped, at: max(rect.minX, rect.maxX - ceil(shaped.width)), width: rect.width, color: color)
    }

    static func draw(_ line: Line, at x: CGFloat, width: CGFloat, color: NSColor) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let text: CTLine
        if line.width <= width {
            text = line.text
        } else {
            guard let truncated = CTLineCreateTruncatedLine(line.text, width, .end, name.line("…").text) else { return }
            text = truncated
        }
        context.saveGState()
        context.translateBy(x: x, y: 19)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        context.textPosition = .zero
        color.setFill()
        CTLineDraw(text, context)
        context.restoreGState()
    }
}

// MARK: - Non-Blocking Async 16x16 Pre-Rasterized Icon Cache

@MainActor
private enum ProcessIconCache {
    private static let cache16: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 1024
        return c
    }()

    private static var inFlight: [String: [(NSImage) -> Void]] = [:]
    private static let workerQueue = DispatchQueue(label: "local.thinkbook.process-icons", qos: .utility)

    private static let genericExec16: NSImage = {
        rasterize(NSWorkspace.shared.icon(for: .unixExecutable), size: NSSize(width: 16, height: 16))
    }()

    static func key(for entry: ProcessEntry) -> String {
        entry.executablePath.isEmpty ? "pid:\(entry.pid)" : entry.executablePath
    }

    static func cachedIcon(for entry: ProcessEntry, key keyStr: String, onLoaded: @escaping (NSImage) -> Void) -> NSImage {
        if let cached = cache16.object(forKey: keyStr as NSString) {
            return cached
        }
        if inFlight[keyStr] != nil {
            inFlight[keyStr]?.append(onLoaded)
        } else {
            inFlight[keyStr] = [onLoaded]
            let pid = entry.pid
            let execPath = entry.executablePath
            workerQueue.async {
                let raw: NSImage
                if let bundlePath = appBundlePath(from: execPath) {
                    raw = NSWorkspace.shared.icon(forFile: bundlePath)
                } else if let running = NSRunningApplication(processIdentifier: pid), let icon = running.icon {
                    raw = icon
                } else if !execPath.isEmpty {
                    raw = NSWorkspace.shared.icon(forFile: execPath)
                } else {
                    raw = NSWorkspace.shared.icon(for: .unixExecutable)
                }
                let small = rasterize(raw, size: NSSize(width: 16, height: 16))
                DispatchQueue.main.async {
                    cache16.setObject(small, forKey: keyStr as NSString)
                    let listeners = inFlight.removeValue(forKey: keyStr) ?? []
                    for listener in listeners { listener(small) }
                }
            }
        }
        return genericExec16
    }

    private nonisolated static func appBundlePath(from executablePath: String) -> String? {
        guard let range = executablePath.range(of: ".app/") else { return nil }
        return String(executablePath[..<range.upperBound].dropLast())
    }

    static func detailIcon(for entry: ProcessEntry) -> NSImage {
        let keyStr = entry.executablePath.isEmpty ? "pid:\(entry.pid)" : entry.executablePath
        if let running = NSRunningApplication(processIdentifier: entry.pid), let icon = running.icon {
            return icon
        }
        if !entry.executablePath.isEmpty {
            return NSWorkspace.shared.icon(forFile: entry.executablePath)
        }
        return cache16.object(forKey: keyStr as NSString) ?? genericExec16
    }

    private nonisolated static func rasterize(_ source: NSImage, size: NSSize) -> NSImage {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width * 2),
            pixelsHigh: Int(size.height * 2),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
        guard let rep else { return source }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        source.draw(
            in: NSRect(origin: .zero, size: size),
            from: .zero,
            operation: .copy,
            fraction: 1.0
        )
        NSGraphicsContext.restoreGraphicsState()
        let out = NSImage(size: size)
        out.addRepresentation(rep)
        return out
    }
}
