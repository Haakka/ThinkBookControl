import AppKit
import ThinkBookAppCore
import ThinkBookShared

private enum TBProcessSortColumn: CaseIterable {
    case name
    case pid
    case cpu
    case memory
    case disk
    case gpu
}

private enum TBProcessViewMode: Int, CaseIterable {
    case flat = 0
    case tree = 1

    var title: String {
        switch self {
        case .flat: return "平铺"
        case .tree: return "树状"
        }
    }
}

private struct TBProcessDisplayRow {
    let entry: ProcessEntry
    let depth: Int
    let hasChildren: Bool
    let isExpanded: Bool
}

@MainActor
final class ProcessesViewController: NSViewController {
    private let store: ControlCenterStore

    private var sortColumn: TBProcessSortColumn = .cpu
    private var sortDescending: Bool = true
    private var viewMode: TBProcessViewMode = .flat
    private var searchText: String = ""
    private var gpuOnlyFilter: Bool = false
    private var collapsedPIDs: Set<Int32> = []

    private var displayedRows: [TBProcessDisplayRow] = []
    private var pendingRows: [TBProcessDisplayRow]?
    private var isLiveScrolling: Bool = false
    private var lastTableDataKey: Int = 0

    private static let startTimeFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "HH:mm:ss"
        return fmt
    }()

    // Root views (direct Auto Layout constraints — leftPane fills 100% width when drawer is closed)
    private let rootAppearanceView = TBProcessRootView()
    private let leftPane = NSView()
    private let drawerDivider = NSView()
    private var drawerDividerWidthConstraint: NSLayoutConstraint!
    private let detailDrawer = NSView()
    private var detailDrawerWidthConstraint: NSLayoutConstraint!

    // Top summary pills
    private let summaryBar = NSStackView()
    private var cpuPill: TBProcessSummaryPillButton!
    private var memPill: TBProcessSummaryPillButton!
    private var diskPill: TBProcessSummaryPillButton!
    private var gpuPill: TBProcessSummaryPillButton!
    private let countLabel = TBAppKitTheme.makeLabel("共 0 个进程", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary, alignment: .right)

    // Filter controls
    private let searchField = NSSearchField()
    private let gpuOnlySwitch = NSSwitch()
    private let gpuOnlyLabel = TBAppKitTheme.makeLabel("仅看 GPU 活跃", font: NSFont.systemFont(ofSize: 11.5, weight: .medium))
    private let gpuOnlyIconView = NSImageView()
    private let modeSegment = NSSegmentedControl(labels: ["平铺", "树状"], trackingMode: .selectOne, target: nil, action: nil)

    // Sortable table header
    private var headerButtons: [TBProcessSortColumn: TBProcessHeaderButton] = [:]

    // Table & empty states
    private let scrollView = NSScrollView()
    private let tableView = TBProcessTableView()
    private let emptyContainer = NSView()
    private let emptySpinner = NSProgressIndicator()
    private let emptyIconView = NSImageView()
    private let emptyTitleLabel = TBAppKitTheme.makeLabel("正在扫描进程与 GPU 占用...", font: TBAppKitFont.body, color: TBAppKitColor.textSecondary, alignment: .center)

    // Detail drawer controls
    private let drawerScrollView = NSScrollView()
    private let drawerContentView = TBFlippedView()
    private let drawerIconView = NSImageView()
    private let drawerNameLabel = TBAppKitTheme.makeLabel("", font: NSFont.systemFont(ofSize: 13.5, weight: .bold))
    private let drawerSubLabel = TBAppKitTheme.makeLabel("", font: TBAppKitFont.monoDigits11, color: TBAppKitColor.textSecondary)
    private let drawerCpuValueLabel = TBAppKitTheme.makeLabel("0.0%", font: TBAppKitFont.monoDigits11, color: TBAppKitColor.cpuAccent, alignment: .right)
    private let drawerCpuSparkline = TBSparklineView()
    private let drawerMemValueLabel = TBAppKitTheme.makeLabel("0 MB", font: TBAppKitFont.monoDigits11, color: TBSubsystem.memory.nsColor, alignment: .right)
    private let drawerMemSparkline = TBSparklineView()
    private let drawerGpuCard = TBCardView(cornerRadius: TBAppKitRadius.nested)
    private let drawerGpuGraphicsVal = TBAppKitTheme.makeLabel("0%", font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .bold), color: TBAppKitColor.gpuAccent)
    private let drawerGpuMemVal = TBAppKitTheme.makeLabel("0%", font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .bold), color: TBAppKitColor.gpuAccent)
    private let drawerGpuEncVal = TBAppKitTheme.makeLabel("0%", font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .bold), color: TBAppKitColor.cpuAccent)
    private let drawerGpuDecVal = TBAppKitTheme.makeLabel("0%", font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .bold), color: TBSubsystem.disk.nsColor)
    private let drawerPidVal = TBAppKitTheme.makeLabel("", font: TBAppKitFont.monoDigits11)
    private let drawerPpidButton = NSButton(title: "", target: nil, action: nil)
    private let drawerPpidVal = TBAppKitTheme.makeLabel("", font: TBAppKitFont.monoDigits11)
    private var currentDetailPPID: Int32 = 0
    private let drawerChildVal = TBAppKitTheme.makeLabel("", font: TBAppKitFont.monoDigits11)
    private let drawerArchVal = TBAppKitTheme.makeLabel("", font: TBAppKitFont.monoDigits11)
    private let drawerReadVal = TBAppKitTheme.makeLabel("", font: TBAppKitFont.monoDigits11)
    private let drawerWriteVal = TBAppKitTheme.makeLabel("", font: TBAppKitFont.monoDigits11)
    private let drawerStartRow = NSStackView()
    private let drawerStartVal = TBAppKitTheme.makeLabel("", font: TBAppKitFont.monoDigits11)
    private let drawerPathContainer = NSStackView()
    private let drawerPathLabel = TBAppKitTheme.makeLabel("", font: NSFont.monospacedSystemFont(ofSize: 10, weight: .regular))
    private let revealFinderButton = NSButton(title: "在访达中显示", target: nil, action: nil)
    private let termButton = NSButton(title: "退出进程", target: nil, action: nil)
    private let killButton = NSButton(title: "强制结束", target: nil, action: nil)
    private let permWarningLabel = TBAppKitTheme.makeLabel("", font: NSFont.systemFont(ofSize: 10), color: TBAppKitColor.textSecondary)

    private var iconObserver: NSObjectProtocol?
    private var liveScrollStartObserver: NSObjectProtocol?
    private var liveScrollEndObserver: NSObjectProtocol?

    init(store: ControlCenterStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        rootAppearanceView.wantsLayer = true
        rootAppearanceView.onAppearanceChanged = { [weak self] in
            self?.refreshAppearance()
        }
        view = rootAppearanceView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        buildUI()
        refreshAppearance()
        reloadFromStore()

        iconObserver = NotificationCenter.default.addObserver(
            forName: TBProcessIconCache.didResolveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let visibleRows = self.tableView.rows(in: self.tableView.visibleRect)
                if visibleRows.length > 0 {
                    let rowSet = IndexSet(integersIn: visibleRows.location ..< (visibleRows.location + visibleRows.length))
                    self.tableView.reloadData(forRowIndexes: rowSet, columnIndexes: IndexSet(integer: 0))
                }
                self.updateDetailDrawer()
            }
        }

        liveScrollStartObserver = NotificationCenter.default.addObserver(
            forName: NSScrollView.willStartLiveScrollNotification,
            object: scrollView,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isLiveScrolling = true
            }
        }

        liveScrollEndObserver = NotificationCenter.default.addObserver(
            forName: NSScrollView.didEndLiveScrollNotification,
            object: scrollView,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isLiveScrolling = false
                if let pending = self.pendingRows {
                    self.pendingRows = nil
                    self.applyDisplayedRows(pending)
                }
            }
        }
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

    deinit {
        if let iconObserver { NotificationCenter.default.removeObserver(iconObserver) }
        if let liveScrollStartObserver { NotificationCenter.default.removeObserver(liveScrollStartObserver) }
        if let liveScrollEndObserver { NotificationCenter.default.removeObserver(liveScrollEndObserver) }
    }

    // MARK: - Build UI

    private func buildUI() {
        leftPane.translatesAutoresizingMaskIntoConstraints = false
        drawerDivider.wantsLayer = true
        drawerDivider.translatesAutoresizingMaskIntoConstraints = false
        detailDrawer.wantsLayer = true
        detailDrawer.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(leftPane)
        view.addSubview(drawerDivider)
        view.addSubview(detailDrawer)

        drawerDividerWidthConstraint = drawerDivider.widthAnchor.constraint(equalToConstant: 0)
        detailDrawerWidthConstraint = detailDrawer.widthAnchor.constraint(equalToConstant: 0)

        NSLayoutConstraint.activate([
            leftPane.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            leftPane.topAnchor.constraint(equalTo: view.topAnchor),
            leftPane.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            drawerDivider.leadingAnchor.constraint(equalTo: leftPane.trailingAnchor),
            drawerDivider.topAnchor.constraint(equalTo: view.topAnchor),
            drawerDivider.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            drawerDividerWidthConstraint,

            detailDrawer.leadingAnchor.constraint(equalTo: drawerDivider.trailingAnchor),
            detailDrawer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            detailDrawer.topAnchor.constraint(equalTo: view.topAnchor),
            detailDrawer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            detailDrawerWidthConstraint,
        ])

        drawerDivider.isHidden = true
        detailDrawer.isHidden = true

        buildLeftPane()
        buildDetailDrawer()
    }

    private func buildLeftPane() {
        // Summary pills bar
        summaryBar.orientation = .horizontal
        summaryBar.alignment = .centerY
        summaryBar.distribution = .fill
        summaryBar.spacing = 8
        summaryBar.translatesAutoresizingMaskIntoConstraints = false

        cpuPill = TBProcessSummaryPillButton(title: "CPU", color: TBAppKitColor.cpuAccent) { [weak self] in
            self?.toggleSort(.cpu)
        }
        memPill = TBProcessSummaryPillButton(title: "内存", color: TBSubsystem.memory.nsColor) { [weak self] in
            self?.toggleSort(.memory)
        }
        diskPill = TBProcessSummaryPillButton(title: "磁盘", color: TBSubsystem.disk.nsColor) { [weak self] in
            self?.toggleSort(.disk)
        }
        gpuPill = TBProcessSummaryPillButton(title: "RTX 5060", color: TBAppKitColor.gpuAccent) { [weak self] in
            self?.toggleSort(.gpu)
        }

        let summarySpacer = NSView()
        summarySpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        summaryBar.addArrangedSubview(cpuPill)
        summaryBar.addArrangedSubview(memPill)
        summaryBar.addArrangedSubview(diskPill)
        summaryBar.addArrangedSubview(gpuPill)
        summaryBar.addArrangedSubview(summarySpacer)
        summaryBar.addArrangedSubview(countLabel)

        // Filter bar
        let filterBar = NSStackView()
        filterBar.orientation = .horizontal
        filterBar.alignment = .centerY
        filterBar.distribution = .fill
        filterBar.spacing = 10
        filterBar.translatesAutoresizingMaskIntoConstraints = false

        searchField.placeholderString = "搜索进程名称、PID 或路径…"
        searchField.font = TBAppKitFont.body
        searchField.sendsSearchStringImmediately = true
        searchField.target = self
        searchField.action = #selector(searchChanged)
        searchField.setContentHuggingPriority(.defaultLow, for: .horizontal)

        gpuOnlySwitch.controlSize = .small
        gpuOnlySwitch.target = self
        gpuOnlySwitch.action = #selector(gpuFilterChanged)

        gpuOnlyIconView.image = TBAppKitTheme.symbolImage("display.2", pointSize: 11, weight: .semibold, color: TBAppKitColor.gpuAccent)
        gpuOnlyIconView.translatesAutoresizingMaskIntoConstraints = false
        gpuOnlyIconView.widthAnchor.constraint(equalToConstant: 14).isActive = true
        gpuOnlyIconView.heightAnchor.constraint(equalToConstant: 14).isActive = true

        let gpuSwitchGroup = NSStackView(views: [gpuOnlySwitch, gpuOnlyIconView, gpuOnlyLabel])
        gpuSwitchGroup.orientation = .horizontal
        gpuSwitchGroup.alignment = .centerY
        gpuSwitchGroup.spacing = 4

        modeSegment.segmentStyle = .rounded
        modeSegment.controlSize = .small
        modeSegment.selectedSegment = 0
        modeSegment.target = self
        modeSegment.action = #selector(viewModeChanged)
        modeSegment.widthAnchor.constraint(equalToConstant: 116).isActive = true

        filterBar.addArrangedSubview(searchField)
        filterBar.addArrangedSubview(gpuSwitchGroup)
        filterBar.addArrangedSubview(modeSegment)

        // Header bar
        let headerRow = NSStackView()
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.distribution = .fill
        headerRow.spacing = 8
        headerRow.translatesAutoresizingMaskIntoConstraints = false

        let nameBtn = TBProcessHeaderButton(title: "进程名称", column: .name, alignment: .left) { [weak self] col in self?.toggleSort(col) }
        let pidBtn = TBProcessHeaderButton(title: "PID", column: .pid, alignment: .right) { [weak self] col in self?.toggleSort(col) }
        let cpuBtn = TBProcessHeaderButton(title: "CPU%", column: .cpu, alignment: .right) { [weak self] col in self?.toggleSort(col) }
        let memBtn = TBProcessHeaderButton(title: "内存", column: .memory, alignment: .right) { [weak self] col in self?.toggleSort(col) }
        let diskBtn = TBProcessHeaderButton(title: "磁盘 I/O", column: .disk, alignment: .right) { [weak self] col in self?.toggleSort(col) }
        let gpuBtn = TBProcessHeaderButton(title: "GPU%", column: .gpu, alignment: .right) { [weak self] col in self?.toggleSort(col) }

        headerButtons = [
            .name: nameBtn,
            .pid: pidBtn,
            .cpu: cpuBtn,
            .memory: memBtn,
            .disk: diskBtn,
            .gpu: gpuBtn,
        ]

        nameBtn.setContentHuggingPriority(.defaultLow, for: .horizontal)
        nameBtn.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        pidBtn.widthAnchor.constraint(equalToConstant: 62).isActive = true
        cpuBtn.widthAnchor.constraint(equalToConstant: 66).isActive = true
        memBtn.widthAnchor.constraint(equalToConstant: 82).isActive = true
        diskBtn.widthAnchor.constraint(equalToConstant: 86).isActive = true
        gpuBtn.widthAnchor.constraint(equalToConstant: 72).isActive = true

        headerRow.addArrangedSubview(nameBtn)
        headerRow.addArrangedSubview(pidBtn)
        headerRow.addArrangedSubview(cpuBtn)
        headerRow.addArrangedSubview(memBtn)
        headerRow.addArrangedSubview(diskBtn)
        headerRow.addArrangedSubview(gpuBtn)

        let headerDivider = NSView()
        headerDivider.wantsLayer = true
        headerDivider.translatesAutoresizingMaskIntoConstraints = false
        headerDivider.layer?.backgroundColor = TBAppKitColor.divider.cgColor

        // TableView
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("process"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.rowHeight = 30
        tableView.intercellSpacing = NSSize(width: 0, height: 1)
        tableView.selectionHighlightStyle = .regular
        tableView.style = .plain
        tableView.backgroundColor = .clear
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.allowsEmptySelection = true
        tableView.allowsMultipleSelection = false
        tableView.focusRingType = .none
        tableView.delegate = self
        tableView.dataSource = self
        tableView.target = self
        tableView.action = #selector(tableClicked)
        tableView.onSpaceOrReturn = { [weak self] in
            self?.toggleCollapseForSelectedRow()
        }

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        // Empty container
        emptyContainer.translatesAutoresizingMaskIntoConstraints = false
        emptySpinner.style = .spinning
        emptySpinner.controlSize = .small
        emptySpinner.translatesAutoresizingMaskIntoConstraints = false

        emptyIconView.image = TBAppKitTheme.symbolImage("line.3.horizontal.decrease.circle", pointSize: 24, weight: .regular, color: TBAppKitColor.textTertiary)
        emptyIconView.translatesAutoresizingMaskIntoConstraints = false
        emptyIconView.isHidden = true

        let emptyStack = NSStackView(views: [emptySpinner, emptyIconView, emptyTitleLabel])
        emptyStack.orientation = .vertical
        emptyStack.alignment = .centerX
        emptyStack.spacing = 8
        emptyStack.translatesAutoresizingMaskIntoConstraints = false
        emptyContainer.addSubview(emptyStack)
        NSLayoutConstraint.activate([
            emptyStack.centerXAnchor.constraint(equalTo: emptyContainer.centerXAnchor),
            emptyStack.centerYAnchor.constraint(equalTo: emptyContainer.centerYAnchor),
        ])

        leftPane.addSubview(summaryBar)
        leftPane.addSubview(filterBar)
        leftPane.addSubview(headerRow)
        leftPane.addSubview(headerDivider)
        leftPane.addSubview(scrollView)
        leftPane.addSubview(emptyContainer)

        NSLayoutConstraint.activate([
            summaryBar.leadingAnchor.constraint(equalTo: leftPane.leadingAnchor, constant: 16),
            summaryBar.trailingAnchor.constraint(equalTo: leftPane.trailingAnchor, constant: -16),
            summaryBar.topAnchor.constraint(equalTo: leftPane.topAnchor, constant: 10),

            filterBar.leadingAnchor.constraint(equalTo: leftPane.leadingAnchor, constant: 16),
            filterBar.trailingAnchor.constraint(equalTo: leftPane.trailingAnchor, constant: -16),
            filterBar.topAnchor.constraint(equalTo: summaryBar.bottomAnchor, constant: 10),

            headerRow.leadingAnchor.constraint(equalTo: leftPane.leadingAnchor, constant: 16),
            headerRow.trailingAnchor.constraint(equalTo: leftPane.trailingAnchor, constant: -16),
            headerRow.topAnchor.constraint(equalTo: filterBar.bottomAnchor, constant: 8),
            headerRow.heightAnchor.constraint(equalToConstant: 26),

            headerDivider.leadingAnchor.constraint(equalTo: leftPane.leadingAnchor),
            headerDivider.trailingAnchor.constraint(equalTo: leftPane.trailingAnchor),
            headerDivider.topAnchor.constraint(equalTo: headerRow.bottomAnchor),
            headerDivider.heightAnchor.constraint(equalToConstant: 1),

            scrollView.leadingAnchor.constraint(equalTo: leftPane.leadingAnchor, constant: 8),
            scrollView.trailingAnchor.constraint(equalTo: leftPane.trailingAnchor, constant: -8),
            scrollView.topAnchor.constraint(equalTo: headerDivider.bottomAnchor),
            scrollView.bottomAnchor.constraint(equalTo: leftPane.bottomAnchor),

            emptyContainer.leadingAnchor.constraint(equalTo: leftPane.leadingAnchor),
            emptyContainer.trailingAnchor.constraint(equalTo: leftPane.trailingAnchor),
            emptyContainer.topAnchor.constraint(equalTo: headerDivider.bottomAnchor),
            emptyContainer.bottomAnchor.constraint(equalTo: leftPane.bottomAnchor),
        ])
    }

    private func buildDetailDrawer() {
        drawerScrollView.drawsBackground = false
        drawerScrollView.hasVerticalScroller = true
        drawerScrollView.borderType = .noBorder
        drawerScrollView.translatesAutoresizingMaskIntoConstraints = false

        drawerContentView.translatesAutoresizingMaskIntoConstraints = false
        drawerScrollView.documentView = drawerContentView
        detailDrawer.addSubview(drawerScrollView)

        NSLayoutConstraint.activate([
            drawerScrollView.leadingAnchor.constraint(equalTo: detailDrawer.leadingAnchor),
            drawerScrollView.trailingAnchor.constraint(equalTo: detailDrawer.trailingAnchor),
            drawerScrollView.topAnchor.constraint(equalTo: detailDrawer.topAnchor),
            drawerScrollView.bottomAnchor.constraint(equalTo: detailDrawer.bottomAnchor),

            drawerContentView.widthAnchor.constraint(equalTo: drawerScrollView.contentView.widthAnchor),
        ])

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        drawerContentView.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: drawerContentView.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: drawerContentView.trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: drawerContentView.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: drawerContentView.bottomAnchor, constant: -16),
        ])

        // Header
        drawerIconView.translatesAutoresizingMaskIntoConstraints = false
        drawerIconView.imageScaling = .scaleProportionallyUpOrDown
        NSLayoutConstraint.activate([
            drawerIconView.widthAnchor.constraint(equalToConstant: 34),
            drawerIconView.heightAnchor.constraint(equalToConstant: 34),
        ])
        drawerNameLabel.lineBreakMode = .byTruncatingTail
        drawerNameLabel.maximumNumberOfLines = 1
        drawerSubLabel.lineBreakMode = .byTruncatingTail

        let titleCol = NSStackView(views: [drawerNameLabel, drawerSubLabel])
        titleCol.orientation = .vertical
        titleCol.alignment = .leading
        titleCol.spacing = 2
        titleCol.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let closeBtn = NSButton(image: TBAppKitTheme.symbolImage("xmark", pointSize: 10.5, weight: .semibold, color: TBAppKitColor.textSecondary) ?? NSImage(), target: self, action: #selector(closeDrawerClicked))
        closeBtn.isBordered = false
        closeBtn.translatesAutoresizingMaskIntoConstraints = false
        closeBtn.widthAnchor.constraint(equalToConstant: 22).isActive = true
        closeBtn.heightAnchor.constraint(equalToConstant: 22).isActive = true

        let header = NSStackView(views: [drawerIconView, titleCol, closeBtn])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 10
        stack.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // CPU Sparkline card
        drawerCpuSparkline.strokeColor = TBAppKitColor.cpuAccent
        let cpuCard = makeSparklineCard(title: "CPU 走势", valueLabel: drawerCpuValueLabel, sparkline: drawerCpuSparkline)
        stack.addArrangedSubview(cpuCard)
        cpuCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // Mem Sparkline card
        drawerMemSparkline.strokeColor = TBSubsystem.memory.nsColor
        let memCard = makeSparklineCard(title: "内存占用", valueLabel: drawerMemValueLabel, sparkline: drawerMemSparkline)
        stack.addArrangedSubview(memCard)
        memCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // GPU Card
        let gpuStack = NSStackView()
        gpuStack.orientation = .vertical
        gpuStack.alignment = .leading
        gpuStack.spacing = 6
        gpuStack.translatesAutoresizingMaskIntoConstraints = false
        drawerGpuCard.addSubview(gpuStack)
        NSLayoutConstraint.activate([
            gpuStack.leadingAnchor.constraint(equalTo: drawerGpuCard.leadingAnchor, constant: 9),
            gpuStack.trailingAnchor.constraint(equalTo: drawerGpuCard.trailingAnchor, constant: -9),
            gpuStack.topAnchor.constraint(equalTo: drawerGpuCard.topAnchor, constant: 9),
            gpuStack.bottomAnchor.constraint(equalTo: drawerGpuCard.bottomAnchor, constant: -9),
        ])
        let gpuTitle = TBAppKitTheme.makeLabel("RTX 5060 RUSD 引擎占用", font: TBAppKitFont.micro, color: TBAppKitColor.textSecondary)
        let gpuGrid = NSStackView(views: [
            makeMiniMetric(title: "图形", valueLabel: drawerGpuGraphicsVal),
            makeMiniMetric(title: "显存", valueLabel: drawerGpuMemVal),
            makeMiniMetric(title: "编码", valueLabel: drawerGpuEncVal),
            makeMiniMetric(title: "解码", valueLabel: drawerGpuDecVal),
        ])
        gpuGrid.orientation = .horizontal
        gpuGrid.distribution = .fillEqually
        gpuGrid.spacing = 6
        gpuStack.addArrangedSubview(gpuTitle)
        gpuStack.addArrangedSubview(gpuGrid)
        gpuGrid.widthAnchor.constraint(equalTo: gpuStack.widthAnchor).isActive = true
        stack.addArrangedSubview(drawerGpuCard)
        drawerGpuCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // Meta card
        let metaCard = TBCardView(cornerRadius: TBAppKitRadius.nested)
        let metaStack = NSStackView()
        metaStack.orientation = .vertical
        metaStack.alignment = .leading
        metaStack.spacing = 6
        metaStack.translatesAutoresizingMaskIntoConstraints = false
        metaCard.addSubview(metaStack)
        NSLayoutConstraint.activate([
            metaStack.leadingAnchor.constraint(equalTo: metaCard.leadingAnchor, constant: 10),
            metaStack.trailingAnchor.constraint(equalTo: metaCard.trailingAnchor, constant: -10),
            metaStack.topAnchor.constraint(equalTo: metaCard.topAnchor, constant: 10),
            metaStack.bottomAnchor.constraint(equalTo: metaCard.bottomAnchor, constant: -10),
        ])

        metaStack.addArrangedSubview(makeMetaRow(label: "进程 PID", trailingView: drawerPidVal, parent: metaStack))

        drawerPpidButton.isBordered = false
        drawerPpidButton.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .semibold)
        drawerPpidButton.contentTintColor = .linkColor
        drawerPpidButton.target = self
        drawerPpidButton.action = #selector(ppidClicked)
        let ppidTrail = NSStackView(views: [drawerPpidButton, drawerPpidVal])
        ppidTrail.orientation = .horizontal
        ppidTrail.spacing = 0
        metaStack.addArrangedSubview(makeMetaRow(label: "父进程 PPID", trailingView: ppidTrail, parent: metaStack))

        metaStack.addArrangedSubview(makeMetaRow(label: "子进程数", trailingView: drawerChildVal, parent: metaStack))
        metaStack.addArrangedSubview(makeMetaRow(label: "架构", trailingView: drawerArchVal, parent: metaStack))
        metaStack.addArrangedSubview(makeMetaRow(label: "磁盘读取", trailingView: drawerReadVal, parent: metaStack))
        metaStack.addArrangedSubview(makeMetaRow(label: "磁盘写入", trailingView: drawerWriteVal, parent: metaStack))

        let startLabel = TBAppKitTheme.makeLabel("启动时间", font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary)
        let startSpacer = NSView()
        startSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        drawerStartRow.orientation = .horizontal
        drawerStartRow.alignment = .centerY
        drawerStartRow.addArrangedSubview(startLabel)
        drawerStartRow.addArrangedSubview(startSpacer)
        drawerStartRow.addArrangedSubview(drawerStartVal)
        metaStack.addArrangedSubview(drawerStartRow)
        drawerStartRow.widthAnchor.constraint(equalTo: metaStack.widthAnchor).isActive = true

        drawerPathContainer.orientation = .vertical
        drawerPathContainer.alignment = .leading
        drawerPathContainer.spacing = 2
        let pathTitle = TBAppKitTheme.makeLabel("可执行路径", font: TBAppKitFont.micro, color: TBAppKitColor.textSecondary)
        drawerPathLabel.isSelectable = true
        drawerPathLabel.maximumNumberOfLines = 4
        drawerPathLabel.lineBreakMode = .byCharWrapping
        drawerPathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        drawerPathContainer.addArrangedSubview(pathTitle)
        drawerPathContainer.addArrangedSubview(drawerPathLabel)
        metaStack.addArrangedSubview(drawerPathContainer)
        drawerPathContainer.widthAnchor.constraint(equalTo: metaStack.widthAnchor).isActive = true

        stack.addArrangedSubview(metaCard)
        metaCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // Action buttons
        let actionsStack = NSStackView()
        actionsStack.orientation = .vertical
        actionsStack.alignment = .leading
        actionsStack.spacing = 6

        revealFinderButton.bezelStyle = .rounded
        revealFinderButton.controlSize = .small
        revealFinderButton.image = TBAppKitTheme.symbolImage("folder", pointSize: 11, weight: .medium)
        revealFinderButton.imagePosition = .imageLeading
        revealFinderButton.target = self
        revealFinderButton.action = #selector(revealFinderClicked)
        actionsStack.addArrangedSubview(revealFinderButton)
        revealFinderButton.widthAnchor.constraint(equalTo: actionsStack.widthAnchor).isActive = true

        termButton.bezelStyle = .rounded
        termButton.controlSize = .small
        termButton.target = self
        termButton.action = #selector(terminateClicked)

        killButton.bezelStyle = .rounded
        killButton.controlSize = .small
        killButton.bezelColor = .systemRed
        killButton.contentTintColor = .white
        killButton.target = self
        killButton.action = #selector(forceKillClicked)

        let killRow = NSStackView(views: [termButton, killButton])
        killRow.orientation = .horizontal
        killRow.distribution = .fillEqually
        killRow.spacing = 6
        actionsStack.addArrangedSubview(killRow)
        killRow.widthAnchor.constraint(equalTo: actionsStack.widthAnchor).isActive = true

        permWarningLabel.maximumNumberOfLines = 0
        permWarningLabel.lineBreakMode = .byWordWrapping
        permWarningLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        actionsStack.addArrangedSubview(permWarningLabel)
        permWarningLabel.widthAnchor.constraint(equalTo: actionsStack.widthAnchor).isActive = true

        stack.addArrangedSubview(actionsStack)
        actionsStack.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func makeSparklineCard(title: String, valueLabel: NSTextField, sparkline: TBSparklineView) -> TBCardView {
        let card = TBCardView(cornerRadius: TBAppKitRadius.nested)
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 9),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -9),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 9),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -9),
        ])

        let top = NSStackView()
        top.orientation = .horizontal
        top.alignment = .centerY
        let titleLbl = TBAppKitTheme.makeLabel(title, font: TBAppKitFont.micro, color: TBAppKitColor.textSecondary)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        top.addArrangedSubview(titleLbl)
        top.addArrangedSubview(spacer)
        top.addArrangedSubview(valueLabel)
        stack.addArrangedSubview(top)
        top.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        sparkline.heightAnchor.constraint(equalToConstant: 44).isActive = true
        stack.addArrangedSubview(sparkline)
        sparkline.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        return card
    }

    private func makeMiniMetric(title: String, valueLabel: NSTextField) -> NSStackView {
        let titleLbl = TBAppKitTheme.makeLabel(title, font: NSFont.systemFont(ofSize: 9.5), color: TBAppKitColor.textSecondary)
        let col = NSStackView(views: [titleLbl, valueLabel])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 1
        return col
    }

    private func makeMetaRow(label: String, trailingView: NSView, parent: NSStackView) -> NSStackView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        let lbl = TBAppKitTheme.makeLabel(label, font: TBAppKitFont.caption, color: TBAppKitColor.textSecondary)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(lbl)
        row.addArrangedSubview(spacer)
        row.addArrangedSubview(trailingView)
        row.translatesAutoresizingMaskIntoConstraints = false
        parent.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: parent.widthAnchor).isActive = true
        return row
    }

    // MARK: - Actions & Sorting

    @objc private func searchChanged() {
        searchText = searchField.stringValue
        reloadFromStore()
    }

    @objc private func gpuFilterChanged() {
        gpuOnlyFilter = (gpuOnlySwitch.state == .on)
        reloadFromStore()
    }

    @objc private func viewModeChanged() {
        viewMode = TBProcessViewMode(rawValue: modeSegment.selectedSegment) ?? .flat
        reloadFromStore()
    }

    @objc private func closeDrawerClicked() {
        store.selectedProcessPID = nil
        reloadFromStore()
    }

    @objc private func ppidClicked() {
        guard currentDetailPPID > 0 else { return }
        store.selectedProcessPID = currentDetailPPID
        reloadFromStore()
    }

    @objc private func revealFinderClicked() {
        guard let entry = selectedEntry(), !entry.executablePath.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: entry.executablePath)])
    }

    @objc private func terminateClicked() {
        guard let entry = selectedEntry(), entry.isCurrentUserOwned else { return }
        store.terminateProcess(pid: entry.pid, force: false, expectedStartTime: entry.startTime)
    }

    @objc private func forceKillClicked() {
        guard let entry = selectedEntry(), entry.isCurrentUserOwned else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "强制结束进程「\(entry.name)」？"
        alert.informativeText = "将向 PID \(entry.pid) 发送 SIGKILL，未保存数据可能会丢失。"
        alert.addButton(withTitle: "强制结束 (SIGKILL)")
        alert.addButton(withTitle: "取消")
        if let window = view.window {
            alert.beginSheetModal(for: window) { [weak self] response in
                if response == .alertFirstButtonReturn {
                    self?.store.terminateProcess(pid: entry.pid, force: true, expectedStartTime: entry.startTime)
                }
            }
        } else if alert.runModal() == .alertFirstButtonReturn {
            store.terminateProcess(pid: entry.pid, force: true, expectedStartTime: entry.startTime)
        }
    }

    @objc private func tableClicked() {
        let rowIdx = tableView.clickedRow
        guard rowIdx >= 0, rowIdx < displayedRows.count else { return }
        let pid = displayedRows[rowIdx].entry.pid
        store.selectedProcessPID = (store.selectedProcessPID == pid) ? nil : pid
        reloadFromStore()
    }

    private func toggleSort(_ column: TBProcessSortColumn) {
        if sortColumn == column {
            sortDescending.toggle()
        } else {
            sortColumn = column
            sortDescending = (column != .name)
        }
        reloadFromStore()
    }

    private func toggleCollapseForSelectedRow() {
        guard viewMode == .tree else { return }
        let idx = tableView.selectedRow
        guard idx >= 0, idx < displayedRows.count else { return }
        let row = displayedRows[idx]
        guard row.hasChildren else { return }
        toggleCollapse(pid: row.entry.pid)
    }

    private func toggleCollapse(pid: Int32) {
        if collapsedPIDs.contains(pid) {
            collapsedPIDs.remove(pid)
        } else {
            collapsedPIDs.insert(pid)
        }
        reloadFromStore()
    }

    // MARK: - Data & Filtering

    private func computeRows() -> [TBProcessDisplayRow] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseEntries = store.processes.filter { entry in
            if gpuOnlyFilter && entry.maxGpuUtilPct == 0 { return false }
            if query.isEmpty { return true }
            if entry.name.localizedCaseInsensitiveContains(query) { return true }
            if String(entry.pid).contains(query) { return true }
            if entry.executablePath.localizedCaseInsensitiveContains(query) { return true }
            return false
        }

        if viewMode == .tree && query.isEmpty && !gpuOnlyFilter {
            let treeNodes = ProcessScanner.buildTree(from: baseEntries, collapsedPIDs: collapsedPIDs)
            return treeNodes.map { node in
                TBProcessDisplayRow(
                    entry: node.entry,
                    depth: node.depth,
                    hasChildren: node.hasChildren,
                    isExpanded: !collapsedPIDs.contains(node.entry.pid)
                )
            }
        }

        let sorted = baseEntries.sorted { lhs, rhs in
            compareEntries(lhs, rhs)
        }
        return sorted.map { TBProcessDisplayRow(entry: $0, depth: 0, hasChildren: false, isExpanded: true) }
    }

    private func compareEntries(_ lhs: ProcessEntry, _ rhs: ProcessEntry) -> Bool {
        let desc = sortDescending
        switch sortColumn {
        case .name:
            let order = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if order != .orderedSame {
                return desc ? (order == .orderedDescending) : (order == .orderedAscending)
            }
            return lhs.pid < rhs.pid
        case .pid:
            return desc ? (lhs.pid > rhs.pid) : (lhs.pid < rhs.pid)
        case .cpu:
            if lhs.cpuPct != rhs.cpuPct { return desc ? (lhs.cpuPct > rhs.cpuPct) : (lhs.cpuPct < rhs.cpuPct) }
            return lhs.memoryBytes > rhs.memoryBytes
        case .memory:
            if lhs.memoryBytes != rhs.memoryBytes { return desc ? (lhs.memoryBytes > rhs.memoryBytes) : (lhs.memoryBytes < rhs.memoryBytes) }
            return lhs.cpuPct > rhs.cpuPct
        case .disk:
            let ld = lhs.diskReadBytesPerSec + lhs.diskWriteBytesPerSec
            let rd = rhs.diskReadBytesPerSec + rhs.diskWriteBytesPerSec
            if ld != rd { return desc ? (ld > rd) : (ld < rd) }
            return lhs.cpuPct > rhs.cpuPct
        case .gpu:
            let lg = lhs.maxGpuUtilPct
            let rg = rhs.maxGpuUtilPct
            if lg != rg { return desc ? (lg > rg) : (lg < rg) }
            return lhs.cpuPct > rhs.cpuPct
        }
    }

    private func selectedEntry() -> ProcessEntry? {
        guard let pid = store.selectedProcessPID else { return nil }
        return store.processes.first(where: { $0.pid == pid })
    }

    private func reloadFromStore() {
        var hasher = Hasher()
        hasher.combine(store.processes.count)
        for p in store.processes {
            hasher.combine(p.pid)
            hasher.combine(Int((p.cpuPct * 10).rounded()))
            hasher.combine(p.memoryBytes)
            hasher.combine(Int(p.diskReadBytesPerSec + p.diskWriteBytesPerSec))
            hasher.combine(p.maxGpuUtilPct)
        }
        hasher.combine(sortColumn)
        hasher.combine(sortDescending)
        hasher.combine(viewMode.rawValue)
        hasher.combine(searchText)
        hasher.combine(gpuOnlyFilter)
        hasher.combine(collapsedPIDs)
        hasher.combine(store.selectedProcessPID)
        let dataKey = hasher.finalize()

        if dataKey != lastTableDataKey || displayedRows.isEmpty && !store.processes.isEmpty {
            lastTableDataKey = dataKey
            let rows = computeRows()
            updateSummaryBar(filteredCount: rows.count)
            updateSortHeaders()

            if isLiveScrolling {
                pendingRows = rows
            } else {
                applyDisplayedRows(rows)
            }
        } else {
            updateSummaryBar(filteredCount: displayedRows.count)
        }

        updateDetailDrawer()
    }

    private func applyDisplayedRows(_ rows: [TBProcessDisplayRow]) {
        displayedRows = rows

        if store.processes.isEmpty {
            scrollView.isHidden = true
            emptyContainer.isHidden = false
            emptySpinner.isHidden = false
            emptySpinner.startAnimation(nil)
            emptyIconView.isHidden = true
            emptyTitleLabel.stringValue = "正在扫描进程与 GPU 占用..."
        } else if rows.isEmpty {
            scrollView.isHidden = true
            emptyContainer.isHidden = false
            emptySpinner.stopAnimation(nil)
            emptySpinner.isHidden = true
            emptyIconView.isHidden = false
            emptyTitleLabel.stringValue = "没有匹配的进程"
        } else {
            scrollView.isHidden = false
            emptyContainer.isHidden = true
            emptySpinner.stopAnimation(nil)

            let savedOrigin = scrollView.contentView.bounds.origin
            tableView.reloadData()
            let maxY = max(0, tableView.frame.height - scrollView.contentView.bounds.height)
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: min(savedOrigin.y, maxY)))
            scrollView.reflectScrolledClipView(scrollView.contentView)

            if let targetPID = store.selectedProcessPID,
               let idx = displayedRows.firstIndex(where: { $0.entry.pid == targetPID }) {
                if tableView.selectedRow != idx {
                    tableView.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
                }
            } else if tableView.selectedRow >= 0 {
                tableView.deselectAll(nil)
            }
        }
    }

    private func updateSummaryBar(filteredCount: Int) {
        let gpuActiveCount = store.processes.lazy.filter { $0.maxGpuUtilPct > 0 }.count
        let totalCpu = store.processes.reduce(0.0) { $0 + $1.cpuPct }
        let sys = store.systemResources

        cpuPill.setValue(String(format: "%.0f%%", min(3200, totalCpu)), active: sortColumn == .cpu)
        memPill.setValue("\(sys.memory.usedPercentInt)%", active: sortColumn == .memory)
        diskPill.setValue(SystemResourceFormatter.rate(sys.disk.readBytesPerSec + sys.disk.writeBytesPerSec, compactZero: true), active: sortColumn == .disk)
        gpuPill.setValue(gpuActiveCount > 0 ? "\(gpuActiveCount) 活跃" : "待机", active: sortColumn == .gpu)
        countLabel.stringValue = "共 \(ThinkBookTheme.plainInt(filteredCount)) 个进程"
    }

    private func updateSortHeaders() {
        for (col, btn) in headerButtons {
            btn.updateState(isSorted: sortColumn == col, descending: sortDescending)
        }
    }

    private func updateDetailDrawer() {
        guard let entry = selectedEntry() else {
            drawerDivider.isHidden = true
            detailDrawer.isHidden = true
            drawerDividerWidthConstraint.constant = 0
            detailDrawerWidthConstraint.constant = 0
            return
        }

        drawerDivider.isHidden = false
        detailDrawer.isHidden = false
        drawerDividerWidthConstraint.constant = 1
        detailDrawerWidthConstraint.constant = 276

        drawerIconView.image = TBProcessIconCache.detailIcon(for: entry)
        drawerNameLabel.stringValue = entry.name
        drawerSubLabel.stringValue = "PID \(entry.pid) · \(entry.userName)"

        let hist = store.selectedProcessHistory
        drawerCpuValueLabel.stringValue = String(format: "%.1f%%", entry.cpuPct)
        drawerCpuSparkline.values = (hist.pid == entry.pid) ? hist.cpu : []

        drawerMemValueLabel.stringValue = SystemResourceFormatter.memorySize(entry.memoryBytes)
        drawerMemSparkline.values = (hist.pid == entry.pid) ? hist.memMB : []

        if entry.maxGpuUtilPct > 0 {
            drawerGpuCard.isHidden = false
            drawerGpuGraphicsVal.stringValue = "\(entry.gpuUtilPct)%"
            drawerGpuMemVal.stringValue = "\(entry.gpuMemUtilPct)%"
            drawerGpuEncVal.stringValue = "\(entry.gpuEncUtilPct)%"
            drawerGpuDecVal.stringValue = "\(entry.gpuDecUtilPct)%"
        } else {
            drawerGpuCard.isHidden = true
        }

        drawerPidVal.stringValue = String(entry.pid)
        currentDetailPPID = entry.ppid
        if entry.ppid > 0 && store.processes.contains(where: { $0.pid == entry.ppid }) {
            drawerPpidButton.title = String(entry.ppid)
            drawerPpidButton.isHidden = false
            drawerPpidVal.isHidden = true
        } else {
            drawerPpidButton.isHidden = true
            drawerPpidVal.isHidden = false
            drawerPpidVal.stringValue = String(entry.ppid)
        }

        drawerChildVal.stringValue = String(entry.childCount)
        drawerArchVal.stringValue = entry.architecture
        drawerReadVal.stringValue = SystemResourceFormatter.rate(entry.diskReadBytesPerSec, compactZero: true)
        drawerWriteVal.stringValue = SystemResourceFormatter.rate(entry.diskWriteBytesPerSec, compactZero: true)

        if let start = entry.startTime {
            drawerStartRow.isHidden = false
            drawerStartVal.stringValue = Self.startTimeFormatter.string(from: start)
        } else {
            drawerStartRow.isHidden = true
        }

        if entry.executablePath.isEmpty {
            drawerPathContainer.isHidden = true
            revealFinderButton.isHidden = true
        } else {
            drawerPathContainer.isHidden = false
            drawerPathLabel.stringValue = entry.executablePath
            revealFinderButton.isHidden = false
        }

        termButton.isEnabled = entry.isCurrentUserOwned
        killButton.isEnabled = entry.isCurrentUserOwned
        if entry.isCurrentUserOwned {
            permWarningLabel.isHidden = true
        } else {
            permWarningLabel.isHidden = false
            permWarningLabel.stringValue = "系统或其它用户进程（\(entry.userName)）受权限边界保护，不允许用户态终止。"
        }
    }

    private func refreshAppearance() {
        rootAppearanceView.effectiveAppearance.performAsCurrentDrawingAppearance {
            rootAppearanceView.layer?.backgroundColor = TBAppKitColor.canvas.cgColor
            detailDrawer.layer?.backgroundColor = TBAppKitColor.sidebar.cgColor
            drawerDivider.layer?.backgroundColor = TBAppKitColor.divider.cgColor
        }
        tableView.reloadData()
    }
}

// MARK: - NSTableViewDataSource & NSTableViewDelegate

extension ProcessesViewController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        displayedRows.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < displayedRows.count else { return nil }
        let id = NSUserInterfaceItemIdentifier("TBProcessRowCell")
        let cell: TBProcessRowCellView
        if let reused = tableView.makeView(withIdentifier: id, owner: self) as? TBProcessRowCellView {
            cell = reused
        } else {
            cell = TBProcessRowCellView()
            cell.identifier = id
        }

        let item = displayedRows[row]
        cell.onToggleCollapse = { [weak self] pid in
            self?.toggleCollapse(pid: pid)
        }
        cell.configure(
            row: item,
            isTreeMode: viewMode == .tree,
            isSelected: store.selectedProcessPID == item.entry.pid,
            isAlternate: (row % 2) == 1
        )
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let idx = tableView.selectedRow
        if idx >= 0, idx < displayedRows.count {
            let pid = displayedRows[idx].entry.pid
            if store.selectedProcessPID != pid {
                store.selectedProcessPID = pid
                reloadFromStore()
            }
        }
    }
}

// MARK: - Subviews

private final class TBProcessRootView: NSView {
    var onAppearanceChanged: (() -> Void)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChanged?()
    }
}

private final class TBProcessTableView: NSTableView {
    var onSpaceOrReturn: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76 {
            onSpaceOrReturn?()
            return
        }
        super.keyDown(with: event)
    }
}

private final class TBProcessSummaryPillButton: NSView {
    private let dotLayer = CALayer()
    private let titleLabel: NSTextField
    private let valueLabel: NSTextField
    private let accentColor: NSColor
    private let action: () -> Void
    private var isActive = false

    init(title: String, color: NSColor, action: @escaping () -> Void) {
        self.accentColor = color
        self.action = action
        self.titleLabel = TBAppKitTheme.makeLabel(title, font: NSFont.systemFont(ofSize: 11, weight: .medium), color: TBAppKitColor.textSecondary)
        self.valueLabel = TBAppKitTheme.makeLabel("—", font: TBAppKitFont.monoDigits11)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.borderWidth = 0.75
        translatesAutoresizingMaskIntoConstraints = false

        let dotView = NSView()
        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 3
        dotView.translatesAutoresizingMaskIntoConstraints = false
        dotView.widthAnchor.constraint(equalToConstant: 6).isActive = true
        dotView.heightAnchor.constraint(equalToConstant: 6).isActive = true
        dotLayer.frame = CGRect(x: 0, y: 0, width: 6, height: 6)
        dotLayer.cornerRadius = 3
        dotView.layer?.addSublayer(dotLayer)

        let stack = NSStackView(views: [dotView, titleLabel, valueLabel])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
        ])
        refreshColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var lastValue: String = ""
    private var lastActive: Bool?

    func setValue(_ value: String, active: Bool) {
        if lastValue == value && lastActive == active { return }
        lastValue = value
        lastActive = active
        if valueLabel.stringValue != value {
            valueLabel.stringValue = value
        }
        isActive = active
        refreshColors()
    }

    override func mouseDown(with event: NSEvent) {
        action()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        lastActive = nil
        refreshColors()
    }

    private func refreshColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            dotLayer.backgroundColor = accentColor.cgColor
            valueLabel.textColor = isActive ? accentColor : TBAppKitColor.textPrimary
            if isActive {
                layer?.backgroundColor = accentColor.withAlphaComponent(0.14).cgColor
                layer?.borderColor = accentColor.withAlphaComponent(0.45).cgColor
            } else {
                layer?.backgroundColor = TBAppKitColor.card.cgColor
                layer?.borderColor = TBAppKitColor.border.cgColor
            }
        }
    }
}

private final class TBProcessHeaderButton: NSButton {
    let sortCol: TBProcessSortColumn
    private let baseTitle: String
    private let colAlignment: NSTextAlignment
    private let onTap: (TBProcessSortColumn) -> Void

    init(title: String, column: TBProcessSortColumn, alignment: NSTextAlignment, onTap: @escaping (TBProcessSortColumn) -> Void) {
        self.sortCol = column
        self.baseTitle = title
        self.colAlignment = alignment
        self.onTap = onTap
        super.init(frame: .zero)
        isBordered = false
        self.alignment = alignment
        target = self
        action = #selector(handleClick)
        translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func updateState(isSorted: Bool, descending: Bool) {
        let arrow = isSorted ? (descending ? " ▼" : " ▲") : ""
        if colAlignment == .right && isSorted {
            title = (descending ? "▼ " : "▲ ") + baseTitle
        } else if isSorted {
            title = baseTitle + arrow
        } else {
            title = baseTitle
        }
        font = NSFont.systemFont(ofSize: 11, weight: isSorted ? .bold : .medium)
        contentTintColor = isSorted ? TBAppKitColor.textPrimary : TBAppKitColor.textSecondary
    }

    @objc private func handleClick() {
        onTap(sortCol)
    }
}

private final class TBProcessRowCellView: TBBitmapCanvasView {
    var onToggleCollapse: ((Int32) -> Void)?

    private var pid: Int32 = 0
    private var processName: String = ""
    private var pidText: String = ""
    private var cpuText: String = ""
    private var memText: String = ""
    private var diskText: String = ""
    private var gpuText: String = "—"
    private var depth: Int = 0
    private var hasChildren: Bool = false
    private var isExpanded: Bool = true
    private var isTreeMode: Bool = false
    private var isSelected: Bool = false
    private var isAlternate: Bool = false
    private var cpuPct: Double = 0
    private var gpuPct: Int = 0
    private var iconImage: NSImage?
    private var lastConfigKey: String = ""

    override var isOpaque: Bool { true }

    func configure(
        row: TBProcessDisplayRow,
        isTreeMode: Bool,
        isSelected: Bool,
        isAlternate: Bool
    ) {
        let entry = row.entry
        let nextCpuText = entry.cpuPct >= 0.1 ? String(format: "%.1f%%", entry.cpuPct) : "0%"
        let nextMemText = SystemResourceFormatter.memorySize(entry.memoryBytes)
        let nextDiskText = SystemResourceFormatter.rate(entry.diskReadBytesPerSec + entry.diskWriteBytesPerSec, compactZero: true)
        let nextGpuText = entry.maxGpuUtilPct > 0 ? "\(entry.maxGpuUtilPct)%" : "—"
        let nextIcon = TBProcessIconCache.icon(for: entry)
        let configKey = "\(entry.pid)|\(entry.name)|\(nextCpuText)|\(nextMemText)|\(nextDiskText)|\(nextGpuText)|\(row.depth)|\(row.hasChildren)|\(row.isExpanded)|\(isTreeMode)|\(isSelected)|\(isAlternate)|\(ObjectIdentifier(nextIcon))"
        if configKey == lastConfigKey { return }
        lastConfigKey = configKey

        self.pid = entry.pid
        self.processName = entry.name
        self.pidText = String(entry.pid)
        self.cpuText = nextCpuText
        self.memText = nextMemText
        self.diskText = nextDiskText
        self.gpuText = nextGpuText
        self.depth = row.depth
        self.hasChildren = row.hasChildren
        self.isExpanded = row.isExpanded
        self.isTreeMode = isTreeMode
        self.isSelected = isSelected
        self.isAlternate = isAlternate
        self.cpuPct = entry.cpuPct
        self.gpuPct = entry.maxGpuUtilPct
        self.iconImage = nextIcon
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        if isTreeMode && hasChildren {
            let local = convert(event.locationInWindow, from: nil)
            let indent = CGFloat(min(depth, 5) * 14)
            let chevronZone = CGRect(x: 4 + indent, y: 0, width: 22, height: bounds.height)
            if chevronZone.contains(local) {
                onToggleCollapse?(pid)
                return
            }
        }
        super.mouseDown(with: event)
    }

    override func renderBitmap(in ctx: CGContext, bounds: CGRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let bgColor: NSColor
        if isSelected {
            bgColor = isDark
                ? NSColor.controlAccentColor.withAlphaComponent(0.24)
                : NSColor.controlAccentColor.withAlphaComponent(0.14)
        } else if isAlternate {
            bgColor = isDark
                ? NSColor(white: 1, alpha: 0.025)
                : NSColor(white: 0, alpha: 0.022)
        } else {
            bgColor = TBAppKitColor.canvas
        }
        ctx.setFillColor(bgColor.cgColor)
        ctx.fill(bounds)

        let h = bounds.height
        let indent = isTreeMode ? CGFloat(min(depth, 5) * 14) : 0
        var x: CGFloat = 8 + indent

        if isTreeMode && hasChildren {
            let chevron = isExpanded ? "▾" : "▸"
            TBRowText.draw(
                chevron,
                in: CGRect(x: x, y: (h - 14) / 2, width: 12, height: 14),
                font: NSFont.systemFont(ofSize: 10, weight: .bold),
                color: TBAppKitColor.textSecondary,
                alignment: .center
            )
        }
        if isTreeMode {
            x += 16
        }

        if let iconImage {
            iconImage.draw(
                in: CGRect(x: x, y: (h - 18) / 2, width: 18, height: 18),
                from: .zero,
                operation: .sourceOver,
                fraction: 1.0
            )
        }
        x += 24

        // Columns: pid 62, cpu 66, mem 82, disk 86, gpu 72
        let colGap: CGFloat = 8
        let rightPad: CGFloat = 8
        let gpuX = bounds.width - rightPad - 72
        let diskX = gpuX - colGap - 86
        let memX = diskX - colGap - 82
        let cpuX = memX - colGap - 66
        let pidX = cpuX - colGap - 62

        var nameRight = pidX - 6
        if gpuPct > 0 {
            let badgeRect = CGRect(x: nameRight - 28, y: (h - 14) / 2, width: 28, height: 14)
            if badgeRect.minX > x + 40 {
                let gpuColor = TBAppKitColor.gpuAccent
                ctx.saveGState()
                let path = CGPath(roundedRect: badgeRect, cornerWidth: 3.5, cornerHeight: 3.5, transform: nil)
                ctx.setFillColor(gpuColor.withAlphaComponent(0.14).cgColor)
                ctx.addPath(path)
                ctx.fillPath()
                ctx.restoreGState()
                TBRowText.draw(
                    "GPU",
                    in: CGRect(x: badgeRect.minX, y: badgeRect.minY + 1.5, width: 28, height: 11),
                    font: NSFont.systemFont(ofSize: 8.5, weight: .bold),
                    color: gpuColor,
                    alignment: .center
                )
                nameRight = badgeRect.minX - 6
            }
        }

        let nameW = max(20, nameRight - x)
        TBRowText.draw(
            processName,
            in: CGRect(x: x, y: (h - 15) / 2, width: nameW, height: 15),
            font: NSFont.systemFont(ofSize: 12, weight: isSelected ? .semibold : .medium),
            color: TBAppKitColor.textPrimary,
            alignment: .left
        )

        let monoFont = TBAppKitFont.monoDigits11
        let textY = (h - 14) / 2

        TBRowText.draw(pidText, in: CGRect(x: pidX, y: textY, width: 62, height: 14), font: monoFont, color: TBAppKitColor.textSecondary, alignment: .right)

        let cpuColor: NSColor
        if cpuPct >= 80 { cpuColor = .systemRed }
        else if cpuPct >= 25 { cpuColor = .systemOrange }
        else { cpuColor = TBAppKitColor.textPrimary }
        TBRowText.draw(cpuText, in: CGRect(x: cpuX, y: textY, width: 66, height: 14), font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: cpuPct >= 10 ? .semibold : .regular), color: cpuColor, alignment: .right)

        TBRowText.draw(memText, in: CGRect(x: memX, y: textY, width: 82, height: 14), font: monoFont, color: TBAppKitColor.textPrimary, alignment: .right)

        let diskActive = (diskText != "0 B/s" && diskText != "—")
        TBRowText.draw(diskText, in: CGRect(x: diskX, y: textY, width: 86, height: 14), font: monoFont, color: diskActive ? TBSubsystem.disk.nsColor : TBAppKitColor.textSecondary, alignment: .right)

        let gpuColColor = gpuPct > 0 ? TBAppKitColor.gpuAccent : TBAppKitColor.textTertiary
        TBRowText.draw(gpuText, in: CGRect(x: gpuX, y: textY, width: 72, height: 14), font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: gpuPct > 0 ? .bold : .regular), color: gpuColColor, alignment: .right)
    }
}

private enum TBRowText {
    private static var styleCache: [NSTextAlignment: NSParagraphStyle] = [:]

    private static func paragraphStyle(_ alignment: NSTextAlignment) -> NSParagraphStyle {
        if let existing = styleCache[alignment] { return existing }
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byTruncatingTail
        styleCache[alignment] = style
        return style
    }

    static func draw(_ string: String, in rect: CGRect, font: NSFont, color: NSColor, alignment: NSTextAlignment) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraphStyle(alignment),
        ]
        NSAttributedString(string: string, attributes: attrs).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}

@MainActor
private enum TBProcessIconCache {
    static let didResolveNotification = Notification.Name("ThinkBookControl.TBProcessIconCacheDidResolve")

    private static var cache: [String: NSImage] = [:]
    private static var pendingPaths: Set<String> = []
    private static var notificationScheduled = false
    private static let maxCachedIcons = 160
    private static let fallbackIcon: NSImage = downsampledIcon(from: NSWorkspace.shared.icon(forFile: "/bin/ls"), pointSize: 18)

    static func icon(for entry: ProcessEntry) -> NSImage {
        let path = entry.executablePath
        guard !path.isEmpty else { return fallbackIcon }
        let key = appBundlePath(from: path) ?? path
        if let hit = cache[key] { return hit }

        if !pendingPaths.contains(key) {
            pendingPaths.insert(key)
            DispatchQueue.global(qos: .utility).async {
                let raw = NSWorkspace.shared.icon(forFile: key)
                let resolved = downsampledIcon(from: raw, pointSize: 18)
                DispatchQueue.main.async {
                    if cache.count >= maxCachedIcons {
                        cache.removeAll(keepingCapacity: true)
                    }
                    cache[key] = resolved
                    pendingPaths.remove(key)
                    scheduleNotification()
                }
            }
        }
        return fallbackIcon
    }

    private nonisolated static func downsampledIcon(from source: NSImage, pointSize: CGFloat) -> NSImage {
        let px = max(1, Int((pointSize * 2.0).rounded()))
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: px,
            height: px,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo
        ) else {
            source.size = NSSize(width: pointSize, height: pointSize)
            return source
        }
        ctx.interpolationQuality = .high
        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        let prev = NSGraphicsContext.current
        NSGraphicsContext.current = nsCtx
        source.draw(in: NSRect(x: 0, y: 0, width: px, height: px), from: .zero, operation: .copy, fraction: 1.0)
        NSGraphicsContext.current = prev
        guard let cgImage = ctx.makeImage() else {
            source.size = NSSize(width: pointSize, height: pointSize)
            return source
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: pointSize, height: pointSize))
    }

    static func detailIcon(for entry: ProcessEntry) -> NSImage {
        let path = entry.executablePath
        guard !path.isEmpty else { return fallbackIcon }
        let key = appBundlePath(from: path) ?? path
        return NSWorkspace.shared.icon(forFile: key)
    }

    private static func scheduleNotification() {
        guard !notificationScheduled else { return }
        notificationScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            notificationScheduled = false
            NotificationCenter.default.post(name: didResolveNotification, object: nil)
        }
    }

    private static func appBundlePath(from executablePath: String) -> String? {
        guard let range = executablePath.range(of: ".app/Contents/") else { return nil }
        return String(executablePath[..<range.lowerBound]) + ".app"
    }
}
