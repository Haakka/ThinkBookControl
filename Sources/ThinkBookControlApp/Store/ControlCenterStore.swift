import AppKit
import Foundation
import Observation
import SwiftUI
import ThinkBookAppCore
import ThinkBookShared

enum ConsoleSidebarSection: String, CaseIterable, Identifiable, Sendable {
    case monitoring
    case control
    case system

    var id: String { rawValue }

    var title: String {
        switch self {
        case .monitoring: "监控"
        case .control: "调控"
        case .system: "系统"
        }
    }

    var tabs: [ConsoleTab] {
        switch self {
        case .monitoring: [.dashboard, .performance, .processes, .history]
        case .control: [.fanStudio, .cpuTuning]
        case .system: [.diagnostics, .settings]
        }
    }
}

enum ConsoleTab: String, CaseIterable, Identifiable, Sendable {
    case dashboard
    case performance
    case processes
    case history
    case fanStudio
    case cpuTuning
    case diagnostics
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dashboard: "总览"
        case .performance: "性能"
        case .processes: "进程"
        case .history: "历史"
        case .fanStudio: "风扇工坊"
        case .cpuTuning: "CPU 与协同"
        case .diagnostics: "驱动诊断"
        case .settings: "设置"
        }
    }

    var icon: String {
        switch self {
        case .dashboard: "gauge.with.dots.needle.67percent"
        case .performance: "chart.xyaxis.line"
        case .processes: "list.bullet.rectangle.portrait"
        case .history: "clock.arrow.trianglehead.counterclockwise.rotate.90"
        case .fanStudio: "waveform.path.ecg"
        case .cpuTuning: "cpu.fill"
        case .diagnostics: "stethoscope"
        case .settings: "gearshape.fill"
        }
    }
}

enum PopoverTab: String, CaseIterable, Identifiable, Sendable {
    case control
    case resources

    var id: String { rawValue }

    var title: String {
        switch self {
        case .control: "调控"
        case .resources: "资源"
        }
    }
}

struct HUDPayload: Equatable, Sendable {
    let icon: String
    let title: String
    let subtitle: String
    let accent: Color
    var badge: String? = nil
}

@MainActor
@Observable
final class ControlCenterStore {
    var connectionState: DaemonConnectionState = .connecting
    var connectionDetail: String = "正在连接 thinkbook-controld..."
    var snapshot: TelemetrySnapshot = .init(profileID: ScenarioProfile.smart.id, observeOnly: false)
    var profiles: [ScenarioProfile] = ScenarioProfile.builtIns
    var cooperativeConfig: CooperativeConfig = .init()
    var ipcReconnectCount: Int = 0
    var selectedTimeWindow: TelemetryTimeWindow = .fiveMinutes
    var selectedTab: ConsoleTab = .dashboard {
        didSet {
            if selectedTab == .dashboard && isMainConsoleVisible {
                historyRevision &+= 1
            }
            reconcileOnDemandMonitors()
        }
    }
    var selectedPerformanceSubsystem: TBSubsystem = .cpu {
        didSet {
            if isMainConsoleVisible && selectedTab == .performance { updateResourceDetail() }
        }
    }
    var popoverTab: PopoverTab = .control {
        didSet {
            reconcileOnDemandMonitors()
        }
    }
    var isPopoverOpen: Bool = false {
        didSet {
            reconcileOnDemandMonitors()
        }
    }
    var isMainConsoleVisible: Bool = false {
        didSet {
            reconcileOnDemandMonitors()
        }
    }
    var powerSource: PowerSourceKind = .unknown
    var batterySystemWatts: Double? = nil
    var displayState: DisplayRefreshState = .init()
    var frameRateState: LiveFrameRateState = .init()
    var systemResources: SystemResourceSnapshot = .init()
    var perCoreCpu: CpuLoadSnapshot = .init()
    var batteryDetail: BatteryDetailSnapshot? = nil
    var batteryPowerHistory: [Double] = []
    var gpuUtilHistory: [Double] = []
    var gpuPowerHistory: [Double] = []
    var gpuClockHistory: [Double] = []
    var processes: [ProcessEntry] = []
    var topProcesses: [ProcessEntry] = []
    var selectedProcessPID: Int32? = nil {
        didSet {
            if oldValue != selectedProcessPID {
                selectedProcessHistory = (selectedProcessPID ?? 0, [], [])
            }
        }
    }
    var selectedProcessHistory: (pid: Int32, cpu: [Double], memMB: [Double]) = (0, [], [])
    var preferences: AppPreferences {
        didSet {
            guard preferences != oldValue else { return }
            preferences.save()
            if preferences.hotkeysEnabled != oldValue.hotkeysEnabled || preferences.hotkeyBindings != oldValue.hotkeyBindings {
                applyHotkeyConfiguration()
            }
            let effectiveFrameMode: MenuBarFrameRateMode = preferences.unifiedMenuBar.enabledModules.contains(.frameRate)
                ? preferences.menuBar.frameRateMode
                : .hidden
            let oldFrameMode: MenuBarFrameRateMode = oldValue.unifiedMenuBar.enabledModules.contains(.frameRate)
                ? oldValue.menuBar.frameRateMode
                : .hidden
            if oldFrameMode != effectiveFrameMode {
                frameRateMonitor?.updateMode(effectiveFrameMode, requestPermissionIfNeeded: true)
            }
            if oldValue.unifiedMenuBar != preferences.unifiedMenuBar
                || oldValue.systemMenuBar.fetchPublicIP != preferences.systemMenuBar.fetchPublicIP {
                reconcileOnDemandMonitors()
            }
            if oldValue.history != preferences.history, let recorder = historyRecorder {
                let nextHistory = preferences.history
                Task { await recorder.updatePreferences(nextHistory) }
            }
            notifyStatusItemChanged()
            if oldValue.appearanceMode != preferences.appearanceMode {
                onAppearanceChanged?(preferences.appearanceMode)
            }
        }
    }

    var loginItemStatus: LoginItemStatusKind = LoginItemManager.status
    var loginItemError: String?
    var hotkeyErrors: [HotkeyAction: String] = [:]
    var lastActionError: String?
    var busyAction: String?
    var historyRevision: Int = 0
    var lastExportSuccessURL: URL?

    @ObservationIgnored private var ringBuffer = TelemetryRingBuffer()
    @ObservationIgnored private var cachedHistorySamples: [TelemetryHistorySample] = []
    @ObservationIgnored private var cachedHistoryRevision: Int = -1
    @ObservationIgnored private var cachedHistoryWindow: TelemetryTimeWindow = .fiveMinutes
    @ObservationIgnored private var client: DaemonClient?
    @ObservationIgnored private var powerMonitor: PowerSourceMonitor?
    @ObservationIgnored private var displayController: DisplayRefreshController?
    @ObservationIgnored private var frameRateMonitor: LiveFrameRateMonitor?
    @ObservationIgnored private var systemResourceMonitor: SystemResourceMonitor?
    @ObservationIgnored private var hotkeyManager: HotkeyManager?
    @ObservationIgnored private var historyRecorder: HistoryRecorder?
    @ObservationIgnored private var isSystemResourceMonitorActive = false
    @ObservationIgnored private let collectorQueue = DispatchQueue(label: "local.thinkbook.collectors", qos: .utility)
    @ObservationIgnored private let collectors = CollectorBox()
    @ObservationIgnored private var performanceTimer: Timer?
    @ObservationIgnored private var processTimer: Timer?
    @ObservationIgnored private var isProcessScanInFlight = false
    @ObservationIgnored private var processScanGeneration: UInt64 = 0

    @ObservationIgnored var onOpenMainConsole: (() -> Void)?
    @ObservationIgnored var onShowHUD: ((HUDPayload) -> Void)?
    @ObservationIgnored var onQuitApp: (() -> Void)?
    @ObservationIgnored private var statusRefreshPending = false
    @ObservationIgnored var onStatusBarNeedsRefresh: (() -> Void)?
    @ObservationIgnored var onSystemStatusBarNeedsRefresh: (() -> Void)?
    @ObservationIgnored var onBeforeOpenThermalPopover: (() -> Void)?
    @ObservationIgnored var onBeforeOpenSystemPopover: (() -> Void)?
    @ObservationIgnored var onAppearanceChanged: ((AppAppearanceMode) -> Void)?

    init() {
        self.preferences = AppPreferences.load()
        setupServices()
    }

    // MARK: - Computed Properties

    var activeProfile: ScenarioProfile {
        profiles.first(where: { $0.id == snapshot.profileID })
            ?? ScenarioProfile.builtIns.first(where: { $0.id == snapshot.profileID })
            ?? .smart
    }

    var classicFourProfiles: [ScenarioProfile] {
        let ids = [ScenarioProfile.eco.id, ScenarioProfile.office.id, ScenarioProfile.smart.id, ScenarioProfile.beast.id]
        return ids.compactMap { id in profiles.first(where: { $0.id == id }) }
    }

    var customProfiles: [ScenarioProfile] {
        let builtInIDs = Set(ScenarioProfile.builtIns.map(\.id))
        return profiles.filter { !builtInIDs.contains($0.id) }
    }

    var managedProfiles: [ScenarioProfile] {
        profiles.filter { !$0.isFactoryAuto }
    }

    var isConnected: Bool { connectionState == .connected }
    var isLegacyPreview: Bool { connectionState == .legacyPreview }

    var cooperativeStatus: CooperativeStatus { snapshot.cooperative }
    var daemonHealth: DaemonHealth { snapshot.health }
    var isCooperativeEnabled: Bool { snapshot.cooperative.enabled }

    var hasHealthWarning: Bool {
        snapshot.health.grade != .healthy
            || snapshot.faultLatched != nil
            || snapshot.thermalFuseActive
            || snapshot.adminRevoked
            || !snapshot.health.activeWarnings.isEmpty
    }

    var biosCoTakeover: Bool {
        snapshot.cpuTuning?.biosCoTakeover
            ?? activeProfile.cpuTuning?.biosCoTakeover
            ?? profiles.first(where: { !$0.isFactoryAuto })?.cpuTuning?.biosCoTakeover
            ?? false
    }

    var historySamples: [TelemetryHistorySample] {
        let rev = historyRevision
        let win = selectedTimeWindow
        if cachedHistoryRevision != rev || cachedHistoryWindow != win {
            cachedHistorySamples = ringBuffer.samples(window: win)
            cachedHistoryRevision = rev
            cachedHistoryWindow = win
        }
        return cachedHistorySamples
    }

    var windowRawSampleCount: Int {
        _ = historyRevision
        return ringBuffer.rawSampleCount(window: selectedTimeWindow)
    }

    var totalBufferedSamples: Int {
        _ = historyRevision
        return ringBuffer.count
    }

    func setMainConsoleVisible(_ visible: Bool) {
        guard isMainConsoleVisible != visible else { return }
        isMainConsoleVisible = visible
        if visible {
            historyRevision &+= 1
        }
    }

    var menuBarDisplayString: String {
        preferences.menuBar.formattedText(
            snapshot: snapshot,
            profile: activeProfile,
            displayState: displayState,
            frameRateState: frameRateState,
            batterySystemWatts: batterySystemWatts
        )
    }

    var menuBarThermalPowerText: String {
        preferences.menuBar.formattedThermalPowerText(
            snapshot: snapshot,
            profile: activeProfile,
            displayState: displayState,
            frameRateState: frameRateState,
            batterySystemWatts: batterySystemWatts,
            includeFrameRate: false,
            includeEmptyFallback: false
        )
    }

    func setPopoverOpen(_ open: Bool) {
        isPopoverOpen = open
    }

    func openPerformance(subsystem: TBSubsystem) {
        selectedPerformanceSubsystem = subsystem
        openMainConsole(tab: .performance)
    }

    private func updateResourceDetail() {
        guard isMainConsoleVisible && selectedTab == .performance else {
            systemResourceMonitor?.setDetail(.none)
            return
        }
        switch selectedPerformanceSubsystem {
        case .disk: systemResourceMonitor?.setDetail(.volumes)
        case .network: systemResourceMonitor?.setDetail(.interfaces)
        default: systemResourceMonitor?.setDetail(.none)
        }
    }

    private func reconcileOnDemandMonitors() {
        let neededForMenuBar = preferences.unifiedMenuBar.needsSystemResourceMonitor
        let neededForPopover = isPopoverOpen && popoverTab == .resources
        let neededForPerfOrProc = isMainConsoleVisible && (selectedTab == .performance || selectedTab == .processes)
        let shouldRunSystemResource = neededForMenuBar || neededForPopover || neededForPerfOrProc
        isSystemResourceMonitorActive = shouldRunSystemResource

        updateResourceDetail()
        if shouldRunSystemResource {
            systemResourceMonitor?.start(fetchPublicIP: preferences.systemMenuBar.fetchPublicIP)
        } else {
            systemResourceMonitor?.stop()
        }

        let needPerformance = isMainConsoleVisible && selectedTab == .performance
        if needPerformance {
            if performanceTimer == nil {
                samplePerformanceOnce()
                let timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.samplePerformanceOnce()
                    }
                }
                timer.tolerance = 0.12
                performanceTimer = timer
            }
        } else if performanceTimer != nil {
            performanceTimer?.invalidate()
            performanceTimer = nil
            let box = collectors
            collectorQueue.async { box.cpu.reset() }
        }

        let needProcesses = (isMainConsoleVisible && selectedTab == .processes) || (isPopoverOpen && popoverTab == .resources)
        if needProcesses {
            if processTimer == nil {
                sampleProcessesOnce()
                let timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.sampleProcessesOnce()
                    }
                }
                timer.tolerance = 0.2
                processTimer = timer
            }
        } else if processTimer != nil {
            processTimer?.invalidate()
            processTimer = nil
            processScanGeneration &+= 1
            isProcessScanInFlight = false
            let box = collectors
            collectorQueue.async { box.scanner.reset() }
        }
    }

    private func samplePerformanceOnce() {
        guard isMainConsoleVisible && selectedTab == .performance else { return }
        let box = collectors
        collectorQueue.async { [weak self] in
            let cpu = box.cpu.sample()
            let battery = BatteryDetailReader.read()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isMainConsoleVisible, self.selectedTab == .performance else { return }
                self.perCoreCpu = cpu
                self.batteryDetail = battery
            }
        }
    }

    func sampleProcessesOnce() {
        let stillNeeded = (isMainConsoleVisible && selectedTab == .processes) || (isPopoverOpen && popoverTab == .resources)
        guard stillNeeded, !isProcessScanInFlight else { return }
        isProcessScanInFlight = true
        let scanGeneration = processScanGeneration

        let connected = isConnected
        let activeClient = client
        let box = collectors
        let queue = collectorQueue

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.processScanGeneration == scanGeneration {
                    self.isProcessScanInFlight = false
                }
            }

            let gpuProcs: [GpuProcessUsage]
            if connected, let activeClient {
                gpuProcs = (try? await activeClient.getGpuProcesses()) ?? []
            } else {
                gpuProcs = []
            }

            guard self.processScanGeneration == scanGeneration,
                  (self.isMainConsoleVisible && self.selectedTab == .processes) || (self.isPopoverOpen && self.popoverTab == .resources) else {
                return
            }

            let (scanned, top): ([ProcessEntry], [ProcessEntry]) = await withCheckedContinuation { continuation in
                queue.async {
                    let scanned = box.scanner.scan(gpuProcesses: gpuProcs)
                    let top = scanned.sorted { lhs, rhs in
                        let lhsScore = max(lhs.cpuPct, Double(lhs.maxGpuUtilPct) * 1.2)
                        let rhsScore = max(rhs.cpuPct, Double(rhs.maxGpuUtilPct) * 1.2)
                        if lhsScore != rhsScore { return lhsScore > rhsScore }
                        if lhs.memoryBytes != rhs.memoryBytes { return lhs.memoryBytes > rhs.memoryBytes }
                        return lhs.pid < rhs.pid
                    }
                    continuation.resume(returning: (scanned, Array(top.prefix(3))))
                }
            }

            let checkStillNeeded = (self.isMainConsoleVisible && self.selectedTab == .processes)
                || (self.isPopoverOpen && self.popoverTab == .resources)
            guard self.processScanGeneration == scanGeneration, checkStillNeeded else { return }

            self.processes = scanned
            self.topProcesses = top

            if let selectedPID = self.selectedProcessPID,
               let match = scanned.first(where: { $0.pid == selectedPID }) {
                var history = self.selectedProcessHistory
                if history.pid != selectedPID {
                    history = (selectedPID, [], [])
                }
                history.cpu.append(match.cpuPct)
                history.memMB.append(Double(match.memoryBytes) / 1_048_576.0)
                if history.cpu.count > 60 { history.cpu.removeFirst(history.cpu.count - 60) }
                if history.memMB.count > 60 { history.memMB.removeFirst(history.memMB.count - 60) }
                self.selectedProcessHistory = history
            }
        }
    }

    func terminateProcess(pid: Int32, force: Bool, expectedStartTime: Date? = nil) {
        lastActionError = nil
        if let expectedStartTime,
           let live = processes.first(where: { $0.pid == pid }),
           live.startTime != expectedStartTime {
            lastActionError = "结束进程失败：PID \(pid) 已被新进程复用，已中止操作。"
            return
        }
        do {
            try ProcessScanner.terminate(pid: pid, force: force)
            sampleProcessesOnce()
        } catch {
            lastActionError = "结束进程 (PID \(pid)) 失败：\(error.localizedDescription)"
        }
    }

    func nearestHistorySample(to timestamp: Date?, in samples: [TelemetryHistorySample]) -> TelemetryHistorySample? {
        TelemetryRingBuffer.nearestSample(to: timestamp, in: samples)
    }

    func loadHistory(from: Date, to: Date, maxPoints: Int = 360) async -> HistoryQueryResult {
        guard let recorder = historyRecorder else { return .empty }
        do {
            return try await recorder.query(from: from, to: to, maxPoints: maxPoints)
        } catch {
            lastActionError = "读取历史数据失败：\(error.localizedDescription)"
            return .empty
        }
    }

    func historyDatabaseSizeBytes() async -> UInt64 {
        guard let recorder = historyRecorder else { return 0 }
        return await recorder.databaseSizeBytes()
    }

    func exportHistoryCSV(from: Date, to: Date, to url: URL) async throws {
        guard let recorder = historyRecorder else {
            throw IPCError.unavailable("历史数据库不可用")
        }
        try await recorder.exportCSV(from: from, to: to, to: url)
    }

    func exportHistoryJSON(from: Date, to: Date, to url: URL) async throws {
        guard let recorder = historyRecorder else {
            throw IPCError.unavailable("历史数据库不可用")
        }
        try await recorder.exportJSON(from: from, to: to, to: url)
    }

    func clearHistory() async throws {
        guard let recorder = historyRecorder else {
            throw IPCError.unavailable("历史数据库不可用")
        }
        try await recorder.clearAll()
    }

    func flushHistoryNow() async {
        await historyRecorder?.flushNow()
    }

    // MARK: - Lifecycle

    func start() {
        loginItemStatus = LoginItemManager.status
        client?.start()
        if let monitor = powerMonitor {
            powerSource = monitor.start()
        }
        if let displayController {
            displayState = displayController.start()
        }
        let initialFrameMode: MenuBarFrameRateMode = preferences.unifiedMenuBar.enabledModules.contains(.frameRate)
            ? preferences.menuBar.frameRateMode
            : .hidden
        frameRateMonitor?.start(mode: initialFrameMode, displays: displayState.displays)
        reconcileOnDemandMonitors()
        applyHotkeyConfiguration()
        onAppearanceChanged?(preferences.appearanceMode)
        notifyStatusItemChanged()
    }

    func stop(waitForHistoryFlush: Bool = false) {
        performanceTimer?.invalidate()
        performanceTimer = nil
        processTimer?.invalidate()
        processTimer = nil
        processScanGeneration &+= 1
        isProcessScanInFlight = false
        client?.stop()
        powerMonitor?.stop()
        displayController?.stop()
        frameRateMonitor?.stop()
        systemResourceMonitor?.stop()
        hotkeyManager?.unregisterAll()
        if let recorder = historyRecorder {
            if waitForHistoryFlush {
                let semaphore = DispatchSemaphore(value: 0)
                Task.detached(priority: .userInitiated) {
                    await recorder.flushNow()
                    semaphore.signal()
                }
                _ = semaphore.wait(timeout: .now() + 0.5)
            } else {
                Task { await recorder.flushNow() }
            }
        }
    }

    func refreshPublicIP() {
        systemResourceMonitor?.refreshPublicIPNow()
    }

    func requestScreenCaptureForPerDisplayFps() {
        frameRateMonitor?.requestScreenCapturePermissionAndRetry()
    }

    func reconnect() {
        lastActionError = nil
        client?.reconnectImmediately()
    }

    func openMainConsole(tab: ConsoleTab? = nil) {
        if let tab { selectedTab = tab }
        onOpenMainConsole?()
    }

    func quitApp() {
        onQuitApp?()
    }

    private func setupServices() {
        client = DaemonClient(
            handlers: DaemonEventHandlers(
                onConnectionState: { [weak self] state, detail in
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        self.connectionState = state
                        if let detail { self.connectionDetail = detail }
                        self.notifyStatusItemChanged()
                    }
                },
                onTelemetry: { [weak self] telemetry, updatedProfiles in
                    DispatchQueue.main.async { [weak self] in
                        self?.ingestTelemetry(telemetry, updatedProfiles: updatedProfiles)
                    }
                },
                onConfig: { [weak self] config in
                    DispatchQueue.main.async { [weak self] in
                        self?.hydrateConfig(config)
                    }
                },
                onReconnectCountChanged: { [weak self] count in
                    DispatchQueue.main.async { [weak self] in
                        self?.ipcReconnectCount = count
                    }
                }
            )
        )

        powerMonitor = PowerSourceMonitor { [weak self] newKind in
            Task { @MainActor [weak self] in
                self?.handlePowerSourceChanged(newKind)
            }
        }

        displayController = DisplayRefreshController { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.displayState = state
                self.frameRateMonitor?.updateDisplays(state.displays)
                self.notifyStatusItemChanged()
            }
        }

        frameRateMonitor = LiveFrameRateMonitor { [weak self] state in
            guard let self else { return }
            self.frameRateState = state
            self.notifyStatusItemChanged()
        }

        systemResourceMonitor = SystemResourceMonitor { [weak self] snapshot in
            guard let self else { return }
            self.systemResources = snapshot
            self.notifyStatusItemChanged()
        }

        hotkeyManager = HotkeyManager { [weak self] action in
            Task { @MainActor [weak self] in
                self?.handleHotkeyTriggered(action)
            }
        }

        do {
            let db = try HistoryDatabase()
            let queue = collectorQueue
            let weakStore = WeakStoreBox(store: self)
            historyRecorder = HistoryRecorder(
                database: db,
                preferences: preferences.history,
                snapshotProvider: {
                    let connInfo: (connected: Bool, client: DaemonClient?) = await MainActor.run {
                        guard let store = weakStore.store else { return (false, nil) }
                        return (store.isConnected, store.client)
                    }
                    let gpuProcs: [GpuProcessUsage]
                    if connInfo.connected, let activeClient = connInfo.client {
                        gpuProcs = (try? await activeClient.getGpuProcesses()) ?? []
                    } else {
                        gpuProcs = []
                    }
                    let entries: [ProcessEntry] = await withCheckedContinuation { continuation in
                        queue.async {
                            continuation.resume(returning: ProcessScanner.captureTopSnapshot(limit: 5, gpuProcesses: gpuProcs))
                        }
                    }
                    return entries.enumerated().map { idx, entry in
                        HistoryProcessSnapshotRecord(
                            rank: idx + 1,
                            pid: entry.pid,
                            name: entry.name,
                            cpuPct: entry.cpuPct,
                            memMB: Int(entry.memoryBytes / 1_048_576),
                            gpuUtilPct: entry.maxGpuUtilPct
                        )
                    }
                }
            )
        } catch {
            lastActionError = "历史数据库初始化失败：\(error.localizedDescription)"
        }
    }

    private func hydrateConfig(_ config: DaemonConfig) {
        cooperativeConfig = config.cooperative.clamped
    }

    private func ingestTelemetry(
        _ telemetry: TelemetrySnapshot,
        updatedProfiles: [ScenarioProfile]?,
        updatedConfig: DaemonConfig? = nil
    ) {
        if let updatedProfiles, !updatedProfiles.isEmpty, updatedProfiles != profiles {
            profiles = updatedProfiles
        }
        if let updatedConfig {
            hydrateConfig(updatedConfig)
        } else {
            // Keep top-level cooperative enabled/policy mirrors synced with live telemetry
            if cooperativeConfig.enabled != telemetry.cooperative.enabled {
                cooperativeConfig.enabled = telemetry.cooperative.enabled
            }
            if cooperativeConfig.policy != telemetry.cooperative.policy {
                cooperativeConfig.policy = telemetry.cooperative.policy
            }
        }
        snapshot = telemetry
        batterySystemWatts = (powerSource == .battery || telemetry.powerSource == .battery)
            ? PowerSourceMonitor.readBatteryDischargeWatts()
            : nil
        appendBounded(&gpuUtilHistory, value: Double(telemetry.gpuUtilPct ?? 0))
        appendBounded(&gpuPowerHistory, value: telemetry.gpuPowerW ?? 0)
        appendBounded(&gpuClockHistory, value: Double(telemetry.gpuGraphicsClockMHz ?? 0))
        let totalW = batterySystemWatts ?? ((telemetry.cpuPackagePowerW ?? 0) + (telemetry.gpuPowerW ?? 0))
        appendBounded(&batteryPowerHistory, value: totalW)
        let sample = TelemetryHistorySample(snapshot: telemetry, activeProfile: activeProfile)
        ringBuffer.append(sample)
        if let recorder = historyRecorder {
            let liveSys = isSystemResourceMonitorActive ? systemResources : nil
            let cpuUtil = performanceTimer != nil ? perCoreCpu.totalPct : nil
            let memUsedMB = liveSys.map { Int($0.memory.usedBytes / 1_048_576) }
            let memPressure = liveSys?.memory.pressure.rawValue
            let diskRWMbps = liveSys.map { ($0.disk.readBytesPerSec + $0.disk.writeBytesPerSec) / 1_048_576.0 }
            let netRWMbps = liveSys.map { ($0.network.uploadBytesPerSec + $0.network.downloadBytesPerSec) / 1_048_576.0 }
            let input = HistoryIngestInput(
                timestamp: telemetry.timestamp,
                snapshot: telemetry,
                cpuUtilPct: cpuUtil,
                memUsedMB: memUsedMB,
                memPressure: memPressure,
                diskRWMbps: diskRWMbps,
                netRWMbps: netRWMbps
            )
            Task { await recorder.ingest(input) }
        }
        if isMainConsoleVisible && selectedTab == .dashboard {
            historyRevision &+= 1
        }
        notifyStatusItemChanged()
    }

    private func appendBounded(_ array: inout [Double], value: Double, capacity: Int = 60) {
        array.append(value.isFinite ? value : 0)
        if array.count > capacity {
            array.removeFirst(array.count - capacity)
        }
    }

    private func notifyStatusItemChanged() {
        guard !statusRefreshPending else { return }
        statusRefreshPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.statusRefreshPending = false
            self.onStatusBarNeedsRefresh?()
        }
    }

    // MARK: - Automation & Hotkeys

    private func applyHotkeyConfiguration() {
        guard let hotkeyManager else { return }
        hotkeyErrors = hotkeyManager.configure(
            enabled: preferences.hotkeysEnabled,
            bindings: preferences.hotkeyBindings
        )
    }

    func resetDefaultHotkeys() {
        preferences.hotkeyBindings = AppPreferences.defaultBindings
    }

    private func handleHotkeyTriggered(_ action: HotkeyAction) {
        switch action {
        case .eco:
            selectProfile(ScenarioProfile.eco.id, triggerHUD: true)
        case .office:
            selectProfile(ScenarioProfile.office.id, triggerHUD: true)
        case .smart:
            selectProfile(ScenarioProfile.smart.id, triggerHUD: true)
        case .beast:
            selectProfile(ScenarioProfile.beast.id, triggerHUD: true)
        case .turboBlast:
            if snapshot.turboBlast != nil {
                cancelTurboBlast(triggerHUD: true)
            } else {
                triggerTurboBlast(seconds: TurboBlastState.defaultDuration, triggerHUD: true)
            }
        case .toggleCooperative:
            toggleCooperativeMode(triggerHUD: true)
        }
    }

    private func handlePowerSourceChanged(_ next: PowerSourceKind) {
        powerSource = next
        if preferences.autoSwitchRefreshRateOnBattery {
            let targetHz = next == .battery ? preferences.batteryRefreshHz : preferences.acRefreshHz
            setDisplayRefreshRate(hz: targetHz, showHUD: false)
        }
        guard isConnected else { return }
        if preferences.autoSwitchOnPowerChange {
            let targetID = next == .battery ? preferences.batteryProfileID : preferences.acProfileID
            if targetID != snapshot.profileID {
                selectProfile(targetID, triggerHUD: true)
            }
        }
        if preferences.autoCooperativeOnPowerChange {
            let targetCoop = next == .battery ? preferences.batteryCooperativeEnabled : preferences.acCooperativeEnabled
            if targetCoop != isCooperativeEnabled {
                setCooperativeEnabled(targetCoop, triggerHUD: true)
            }
        }
    }

    func setDisplayRefreshRate(hz: Int, displayID: CGDirectDisplayID? = nil, showHUD: Bool = true) {
        guard let displayController else { return }
        let nextState = displayController.setRefreshRate(hz: hz, displayID: displayID)
        displayState = nextState
        notifyStatusItemChanged()
        if let err = nextState.lastError {
            lastActionError = err
        } else if showHUD, preferences.hudEnabled {
            let targetDisplay = displayID.flatMap { id in nextState.displays.first(where: { $0.id == id }) }
                ?? nextState.builtinDisplay
            let label = targetDisplay?.shortName ?? "屏幕"
            let res = targetDisplay?.resolutionLabel ?? nextState.resolutionLabel
            let actualHz = targetDisplay?.roundedHz ?? nextState.currentRoundedHz
            onShowHUD?(
                HUDPayload(
                    icon: "display",
                    title: "\(label)刷新率 · \(actualHz) Hz",
                    subtitle: "\(res) · 会话安全切换",
                    accent: .cyan
                )
            )
        }
    }

    func toggleLaunchAtLogin(_ enabled: Bool) {
        loginItemError = nil
        do {
            try LoginItemManager.setEnabled(enabled)
        } catch {
            loginItemError = error.localizedDescription
        }
        loginItemStatus = LoginItemManager.status
    }

    func testHUD() {
        let appearance = ThinkBookTheme.appearance(for: activeProfile)
        onShowHUD?(
            HUDPayload(
                icon: appearance.icon,
                title: "场景模式 · \(appearance.title)",
                subtitle: ThinkBookTheme.powerSpecSummary(for: activeProfile),
                accent: appearance.accent,
                badge: isCooperativeEnabled ? cooperativeStatus.regime.displayName : nil
            )
        )
    }

    // MARK: - Daemon IPC Commands

    func selectProfile(_ id: String, triggerHUD: Bool = false) {
        runCommand(label: "切换模式") { [self] in
            let ack = try await requireClient().call(.setProfile, params: .init(profileID: id))
            ingestTelemetry(ack.status, updatedProfiles: ack.profiles, updatedConfig: ack.config)
            if self.preferences.autoSwitchRefreshRateOnBattery,
               let targetProfile = self.profiles.first(where: { $0.id == id }) {
                if self.powerSource == .battery, id == ScenarioProfile.eco.id {
                    self.setDisplayRefreshRate(hz: self.preferences.batteryRefreshHz, showHUD: false)
                } else if let hz = targetProfile.batteryHz, self.powerSource == .ac {
                    _ = hz
                }
            }
            if triggerHUD, self.preferences.hudEnabled,
               let profile = self.profiles.first(where: { $0.id == id }) {
                let appearance = ThinkBookTheme.appearance(for: profile)
                self.onShowHUD?(
                    HUDPayload(
                        icon: appearance.icon,
                        title: "已切换 · \(appearance.title)",
                        subtitle: ThinkBookTheme.powerSpecSummary(for: profile),
                        accent: appearance.accent
                    )
                )
            }
        }
    }

    func setCooperativeConfig(_ config: CooperativeConfig, triggerHUD: Bool = false) {
        let clamped = config.clamped
        runCommand(label: "更新 CPU+GPU 协作模式") { [self] in
            let ack = try await requireClient().setCooperativeConfig(clamped)
            self.cooperativeConfig = (ack.config?.cooperative ?? clamped).clamped
            ingestTelemetry(ack.status, updatedProfiles: ack.profiles, updatedConfig: ack.config)
            if triggerHUD, self.preferences.hudEnabled {
                let enabled = ack.status.cooperative.enabled
                let policy = ack.status.cooperative.policy
                let accent = enabled ? ThinkBookTheme.cooperativePolicyColor(policy) : Color.secondary
                self.onShowHUD?(
                    HUDPayload(
                        icon: enabled ? ThinkBookTheme.cooperativePolicyIcon(policy) : "circle.slash",
                        title: enabled ? "CPU+GPU 协作 · \(policy.displayName)" : "CPU+GPU 协作 · 已关闭",
                        subtitle: enabled
                            ? "下限 \(ThinkBookTheme.plainInt(clamped.minCpuStapmW))W · C面目标 \(ThinkBookTheme.plainInt(Int(clamped.skinTempTargetC.rounded())))°C · 前馈 +\(ThinkBookTheme.plainInt(clamped.maxFanFeedforwardRPM))"
                            : "恢复各场景默认固定功耗墙与风扇曲线",
                        accent: accent,
                        badge: enabled ? ack.status.cooperative.regime.displayName : "OFF"
                    )
                )
            }
        }
    }

    func setCooperativeEnabled(_ enabled: Bool, triggerHUD: Bool = true) {
        var next = cooperativeConfig
        next.enabled = enabled
        setCooperativeConfig(next, triggerHUD: triggerHUD)
    }

    func setCooperativePolicy(_ policy: CooperativePolicy, triggerHUD: Bool = false) {
        var next = cooperativeConfig
        next.policy = policy
        setCooperativeConfig(next, triggerHUD: triggerHUD)
    }

    func toggleCooperativeMode(triggerHUD: Bool = true) {
        setCooperativeEnabled(!isCooperativeEnabled, triggerHUD: triggerHUD)
    }

    func clearFaultLatch(triggerHUD: Bool = true) {
        runCommand(label: "解除故障锁定") { [self] in
            let ack = try await requireClient().clearFaultLatch()
            ingestTelemetry(ack.status, updatedProfiles: ack.profiles, updatedConfig: ack.config)
            if triggerHUD, self.preferences.hudEnabled {
                self.onShowHUD?(
                    HUDPayload(
                        icon: "checkmark.shield.fill",
                        title: "已解除风扇故障锁死",
                        subtitle: "传感器状态正常，已恢复闭环温控监控",
                        accent: .green
                    )
                )
            }
        }
    }

    func releaseAutoEC() {
        runCommand(label: "还权 EC") { [self] in
            let ack = try await requireClient().call(.releaseAutoEC)
            ingestTelemetry(ack.status, updatedProfiles: ack.profiles, updatedConfig: ack.config)
            if self.preferences.hudEnabled {
                self.onShowHUD?(
                    HUDPayload(
                        icon: "shield.lefthalf.filled",
                        title: "原厂托管 · EC 已接管",
                        subtitle: "已释放内核风扇控制租约",
                        accent: .gray
                    )
                )
            }
        }
    }

    func triggerTurboBlast(seconds: TimeInterval = TurboBlastState.defaultDuration, triggerHUD: Bool = true) {
        runCommand(label: "启动强冷") { [self] in
            let ack = try await requireClient().call(.triggerTurboBlast, params: .init(seconds: seconds))
            ingestTelemetry(ack.status, updatedProfiles: ack.profiles, updatedConfig: ack.config)
            if triggerHUD, self.preferences.hudEnabled {
                self.onShowHUD?(
                    HUDPayload(
                        icon: "wind",
                        title: "一键强冷 · 5500 RPM",
                        subtitle: "全速吹扫 \(Int(seconds)) 秒后自动恢复曲线",
                        accent: .cyan
                    )
                )
            }
        }
    }

    func cancelTurboBlast(triggerHUD: Bool = false) {
        runCommand(label: "取消强冷") { [self] in
            let ack = try await requireClient().call(.cancelTurboBlast)
            ingestTelemetry(ack.status, updatedProfiles: ack.profiles, updatedConfig: ack.config)
            if triggerHUD, self.preferences.hudEnabled {
                let appearance = ThinkBookTheme.appearance(for: self.activeProfile)
                self.onShowHUD?(
                    HUDPayload(
                        icon: appearance.icon,
                        title: "已恢复温控曲线",
                        subtitle: appearance.title,
                        accent: appearance.accent
                    )
                )
            }
        }
    }

    func setManualFan(fan1: Int, fan2: Int, seconds: TimeInterval?) {
        runCommand(label: "手动定速") { [self] in
            let ack = try await requireClient().call(
                .setManualFan,
                params: .init(fan1RPM: fan1, fan2RPM: fan2, seconds: seconds)
            )
            ingestTelemetry(ack.status, updatedProfiles: ack.profiles, updatedConfig: ack.config)
        }
    }

    func clearManualFan() {
        runCommand(label: "恢复曲线") { [self] in
            let ack = try await requireClient().call(.clearManualFan)
            ingestTelemetry(ack.status, updatedProfiles: ack.profiles, updatedConfig: ack.config)
        }
    }

    func updateProfileCurve(
        profileID: String,
        cpuCurve: [FanCurvePoint]?,
        gpuCurve: [FanCurvePoint]?,
        smoothing: FanSmoothingConfig?
    ) {
        runCommand(label: "更新曲线") { [self] in
            let ack = try await requireClient().call(
                .updateProfileCurve,
                params: .init(
                    profileID: profileID,
                    cpuCurve: cpuCurve,
                    gpuCurve: gpuCurve,
                    smoothing: smoothing
                )
            )
            ingestTelemetry(ack.status, updatedProfiles: ack.profiles, updatedConfig: ack.config)
        }
    }

    func saveCustomProfile(_ profile: ScenarioProfile) {
        runCommand(label: "保存自定义档位") { [self] in
            let ack = try await requireClient().call(.saveCustomProfile, params: .init(profile: profile))
            ingestTelemetry(ack.status, updatedProfiles: ack.profiles, updatedConfig: ack.config)
        }
    }

    func deleteCustomProfile(_ id: String) {
        runCommand(label: "删除自定义档位") { [self] in
            let ack = try await requireClient().call(.deleteCustomProfile, params: .init(profileID: id))
            ingestTelemetry(ack.status, updatedProfiles: ack.profiles, updatedConfig: ack.config)
        }
    }

    func applyCpuTuning(_ tuning: CpuTuningConfig) {
        runCommand(label: "下发 CPU 参数") { [self] in
            let ack = try await requireClient().call(.applyCpuTuning, params: .init(cpuTuning: tuning))
            ingestTelemetry(ack.status, updatedProfiles: ack.profiles, updatedConfig: ack.config)
            await refreshProfilesFromDaemon()
        }
    }

    func confirmTrialMode() {
        runCommand(label: "确认试运行参数") { [self] in
            let ack = try await requireClient().call(.confirmTrialMode)
            ingestTelemetry(ack.status, updatedProfiles: ack.profiles, updatedConfig: ack.config)
            await refreshProfilesFromDaemon()
        }
    }

    func cancelTrialMode() {
        runCommand(label: "取消试运行") { [self] in
            let ack = try await requireClient().call(.cancelTrialMode)
            ingestTelemetry(ack.status, updatedProfiles: ack.profiles, updatedConfig: ack.config)
            await refreshProfilesFromDaemon()
        }
    }

    func setBiosCoTakeover(_ enabled: Bool) {
        runCommand(label: "切换 BIOS 负压接管") { [self] in
            let ack = try await requireClient().call(.setBiosCoTakeover, params: .init(enabled: enabled))
            ingestTelemetry(ack.status, updatedProfiles: ack.profiles, updatedConfig: ack.config)
            await refreshProfilesFromDaemon()
        }
    }

    func startAutoCoProbe(_ mode: AutoCoProbeMode) {
        runCommand(label: "启动 Auto-CO 探测") { [self] in
            let ack = try await requireClient().call(.startAutoCoProbe, params: .init(mode: mode))
            ingestTelemetry(ack.status, updatedProfiles: ack.profiles, updatedConfig: ack.config)
        }
    }

    func cancelAutoCoProbe() {
        runCommand(label: "中止 Auto-CO 探测") { [self] in
            let ack = try await requireClient().call(.cancelAutoCoProbe)
            ingestTelemetry(ack.status, updatedProfiles: ack.profiles, updatedConfig: ack.config)
        }
    }

    func applyAutoCoRecommendation() {
        runCommand(label: "应用推荐负压值") { [self] in
            let ack = try await requireClient().call(.applyAutoCoRecommendation)
            ingestTelemetry(ack.status, updatedProfiles: ack.profiles, updatedConfig: ack.config)
            await refreshProfilesFromDaemon()
        }
    }

    func dismissAutoCoResult() {
        runCommand(label: "清除探测结果") { [self] in
            let ack = try await requireClient().call(.dismissAutoCoResult)
            ingestTelemetry(ack.status, updatedProfiles: ack.profiles, updatedConfig: ack.config)
        }
    }

    func resetCpuCoZero() {
        runCommand(label: "重置 CO 归零") { [self] in
            let ack = try await requireClient().call(.resetCpuCoZero)
            ingestTelemetry(ack.status, updatedProfiles: ack.profiles, updatedConfig: ack.config)
            await refreshProfilesFromDaemon()
        }
    }

    func refreshStatusFromDaemon() {
        runCommand(label: "刷新守护状态") { [self] in
            let ack = try await requireClient().call(.getStatus)
            ingestTelemetry(ack.status, updatedProfiles: ack.profiles, updatedConfig: ack.config)
        }
    }

    func exportDiagnostics(to destinationURL: URL) async -> Bool {
        busyAction = "导出诊断包"
        lastActionError = nil
        defer { busyAction = nil }

        var daemonExportJSON: Data?
        if isConnected, let client {
            if let ack = try? await client.call(.exportDiagnostics) {
                if let cfg = ack.config {
                    hydrateConfig(cfg)
                }
                let encoder = IPCWire.encoder()
                encoder.outputFormatting.insert(.prettyPrinted)
                daemonExportJSON = try? encoder.encode(ack)
            }
        }

        let currentSnapshot = snapshot
        let history = ringBuffer.allSamples()
        let currentPower = powerSource
        let currentDisplay = displayState
        let currentConnection = connectionState
        let currentReconnects = ipcReconnectCount

        do {
            try await Task.detached(priority: .userInitiated) {
                try DiagnosticsPackager.createArchive(
                    to: destinationURL,
                    daemonExportJSON: daemonExportJSON,
                    snapshot: currentSnapshot,
                    history: history,
                    powerSource: currentPower,
                    displayState: currentDisplay,
                    connectionState: currentConnection,
                    ipcReconnectCount: currentReconnects
                )
            }.value
            lastExportSuccessURL = destinationURL
            return true
        } catch {
            lastActionError = "导出诊断包失败：\(error.localizedDescription)"
            return false
        }
    }

    private func refreshProfilesFromDaemon() async {
        guard let client else { return }
        if let ack = try? await client.call(.getStatus) {
            ingestTelemetry(ack.status, updatedProfiles: ack.profiles, updatedConfig: ack.config)
        }
    }

    private func requireClient() throws -> DaemonClient {
        guard let client, isConnected else {
            throw IPCError.unavailable("守护进程 thinkbook-controld 未连接（当前为\(connectionState.label)）")
        }
        return client
    }

    private func runCommand(label: String, _ operation: @escaping () async throws -> Void) {
        lastActionError = nil
        busyAction = label
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.busyAction = nil }
            do {
                try await operation()
            } catch {
                self.lastActionError = "\(label)失败：\(error.localizedDescription)"
            }
        }
    }
}

private final class CollectorBox: @unchecked Sendable {
    let cpu = PerCoreCpuMonitor()
    let scanner = ProcessScanner()
}

private final class WeakStoreBox: @unchecked Sendable {
    weak var store: ControlCenterStore?
    init(store: ControlCenterStore) {
        self.store = store
    }
}

private enum DiagnosticsPackager {
    static func createArchive(
        to destinationURL: URL,
        daemonExportJSON: Data?,
        snapshot: TelemetrySnapshot,
        history: [TelemetryHistorySample],
        powerSource: PowerSourceKind,
        displayState: DisplayRefreshState,
        connectionState: DaemonConnectionState,
        ipcReconnectCount: Int
    ) throws {
        let fm = FileManager.default
        let stagingDir = fm.temporaryDirectory.appendingPathComponent("thinkbook-diag-\(UUID().uuidString)")
        let bundleDir = stagingDir.appendingPathComponent("ThinkBook-Diagnostics")
        try fm.createDirectory(at: bundleDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagingDir) }

        if let daemonExportJSON {
            try daemonExportJSON.write(to: bundleDir.appendingPathComponent("daemon-ipc-export.json"))
        }

        let encoder = IPCWire.encoder()
        encoder.outputFormatting.insert(.prettyPrinted)
        if let snapData = try? encoder.encode(snapshot) {
            try snapData.write(to: bundleDir.appendingPathComponent("ui-latest-snapshot.json"))
        }

        if let legacyData = try? IPCWire.readDaemonFile(at: DaemonConfig.legacyStatusPath) {
            try legacyData.write(to: bundleDir.appendingPathComponent("legacy-thermald-status.json"))
        }

        let coProbePath = DaemonConfig.directory + "/co-probe-state.json"
        if let probeData = try? IPCWire.readDaemonFile(at: coProbePath) {
            try probeData.write(to: bundleDir.appendingPathComponent("co-probe-state.json"))
        } else {
            let note = "co-probe-state.json requires root read permissions or does not exist at \(coProbePath)\n"
            try note.data(using: .utf8)?.write(to: bundleDir.appendingPathComponent("co-probe-state.note.txt"))
        }

        let summaryText = """
        ThinkBook Control Diagnostics Summary
        Connection: \(connectionState.label) (IPC reconnects: \(ipcReconnectCount))
        Power Source: \(powerSource.title)
        Display: \(displayState.tooltipSummary ?? "\(displayState.resolutionLabel) @ \(displayState.currentRoundedHz)Hz")
        GPU Telemetry: source=\(snapshot.gpuTelemetrySource ?? "none"), powerW=\(snapshot.gpuPowerW.map { String(format: "%.1f", $0) } ?? "n/a"), limitW=\(snapshot.gpuPowerLimitW.map { String(format: "%.0f", $0) } ?? "n/a"), utilPct=\(snapshot.gpuUtilPct.map(String.init) ?? "n/a")
        Buffered Samples: \(history.count)
        Profile: \(snapshot.profileID)
        Reason: \(snapshot.reason)
        Cooperative: enabled=\(snapshot.cooperative.enabled), policy=\(snapshot.cooperative.policy.rawValue), regime=\(snapshot.cooperative.regime.rawValue), shiftW=\(snapshot.cooperative.cpuPowerShiftW)
        Health: grade=\(snapshot.health.grade.rawValue), sensorGlitches=\(snapshot.health.sensorGlitchesRejected), raplGlitches=\(snapshot.health.raplGlitchesRejected), smuFailures=\(snapshot.health.smuFailureCount)
        """
        try summaryText.data(using: .utf8)?.write(to: bundleDir.appendingPathComponent("app-summary.txt"))

        var csv = "timestamp,ecCpuC,ecGpuC,nvrmGpuC,effectiveGpuC,ecCpuSkinC,fan1RPM,fan2RPM,reqFan1,reqFan2,cpuPackagePowerW,cpuPackagePowerRawW,gpuPState,coopRegime,coopTargetStapmW,fan1FeedforwardRPM,fan2FeedforwardRPM,healthGrade\n"
        let iso = ISO8601DateFormatter()
        for item in history {
            let fields: [String] = [
                iso.string(from: item.timestamp),
                formatOptDouble(item.ecCpuC, "%.1f"),
                formatOptDouble(item.ecGpuC, "%.1f"),
                formatOptDouble(item.nvrmGpuC, "%.1f"),
                formatOptDouble(item.effectiveGpuC, "%.1f"),
                formatOptDouble(item.ecCpuSkinC, "%.1f"),
                item.fan1RPM.map(String.init) ?? "",
                item.fan2RPM.map(String.init) ?? "",
                String(item.requestedFan1RPM),
                String(item.requestedFan2RPM),
                formatOptDouble(item.cpuPackagePowerW, "%.2f"),
                formatOptDouble(item.cpuPackagePowerRawW, "%.2f"),
                item.gpuPState ?? "",
                item.coopRegime.rawValue,
                item.coopTargetStapmW.map(String.init) ?? "",
                String(item.fan1FeedforwardRPM),
                String(item.fan2FeedforwardRPM),
                item.healthGrade.rawValue,
            ]
            csv.append(fields.joined(separator: ","))
            csv.append("\n")
        }
        try csv.data(using: .utf8)?.write(to: bundleDir.appendingPathComponent("telemetry-history.csv"))

        let commands: [(String, String, [String])] = [
            ("sw_vers.txt", "/usr/bin/sw_vers", []),
            ("ioreg-fan.txt", "/usr/sbin/ioreg", ["-r", "-c", "LocalThinkBookFan", "-d", "4"]),
            ("ioreg-smu.txt", "/usr/sbin/ioreg", ["-r", "-c", "LocalThinkBookSMU", "-d", "4"]),
            ("kextstat.txt", "/usr/sbin/kextstat", ["-l"]),
            ("pmset.txt", "/usr/bin/pmset", ["-g", "everything"]),
        ]
        for (filename, execPath, args) in commands {
            let output = runCommandOutput(executable: execPath, arguments: args)
            try output.data(using: .utf8)?.write(to: bundleDir.appendingPathComponent(filename))
        }

        if fm.fileExists(atPath: destinationURL.path) {
            try fm.removeItem(at: destinationURL)
        }
        let tarProcess = Process()
        tarProcess.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tarProcess.arguments = ["-czf", destinationURL.path, "-C", stagingDir.path, "ThinkBook-Diagnostics"]
        try tarProcess.run()
        tarProcess.waitUntilExit()
        guard tarProcess.terminationStatus == 0 else {
            throw IPCError.unavailable("tar 打包失败 (exit \(tarProcess.terminationStatus))")
        }
    }

    private static func formatOptDouble(_ value: Double?, _ format: String) -> String {
        guard let value else { return "" }
        return String(format: format, value)
    }

    private static func runCommandOutput(executable: String, arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
            try? pipe.fileHandleForWriting.close()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(decoding: data, as: UTF8.self)
        } catch {
            return "Failed to execute \(executable): \(error.localizedDescription)\n"
        }
    }
}
