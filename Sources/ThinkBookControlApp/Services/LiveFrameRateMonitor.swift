import CoreGraphics
import CoreMedia
import Foundation
import os
import ScreenCaptureKit

enum MenuBarFrameRateMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case hidden
    case hardwareFps
    case perDisplayFps
    case panelHz

    var id: String { rawValue }

    var title: String {
        switch self {
        case .hidden: "隐藏"
        case .hardwareFps: "实时帧率 (硬件翻页)"
        case .perDisplayFps: "多屏独立帧率 (分屏 FPS)"
        case .panelHz: "面板刷新率 (Hz)"
        }
    }

    var shortHint: String {
        switch self {
        case .hidden: "不在状态栏显示帧率或刷新率"
        case .hardwareFps: "直读 NullMoth NVRMFB 内核硬件翻页计数，免录屏权限、零 GPU 开销（双屏时为两屏合计翻页 FPS）"
        case .perDisplayFps: "单内屏优先读取硬件翻页计数。多屏或硬件计数不可用时，通过屏幕录制权限分屏统计 FPS。"
        case .panelHz: "显示各在线显示器的配置刷新率上限（如 240/75Hz）"
        }
    }
}

struct LiveFrameRateState: Equatable, Sendable {
    var hardwareFps: Double?
    var avgFlipUs: Double?
    var hardwareAvailable: Bool = false
    /// Per-display actual rendered FPS keyed by CGDirectDisplayID (populated in `.perDisplayFps` mode).
    var perDisplayFps: [UInt32: Double] = [:]
    var perDisplayActive: Bool = false
    var screenCapturePermissionGranted: Bool = false
    var lastError: String?

    func usesSinglePanelCounter(for displays: [DisplayInfo]) -> Bool {
        hardwareAvailable && displays.count == 1 && displays[0].isBuiltin
    }

    var roundedHardwareFps: Int? {
        hardwareFps.map { max(0, Int($0.rounded())) }
    }

    func formattedMenuBarText(
        mode: MenuBarFrameRateMode,
        displayState: DisplayRefreshState
    ) -> String? {
        switch mode {
        case .hidden:
            return nil
        case .panelHz:
            return displayState.parallelHzString
        case .hardwareFps:
            if let fps = roundedHardwareFps {
                return "\(fps) FPS"
            }
            return nil
        case .perDisplayFps:
            if perDisplayActive {
                let ordered = displayState.displays
                if !ordered.isEmpty {
                    let values = ordered.map { display -> Int in
                        let raw = perDisplayFps[display.id] ?? 0
                        return max(0, Int(raw.rounded()))
                    }
                    return values.map(String.init).joined(separator: "/") + " FPS"
                }
            }
            // Graceful fallback to hardware FPS if permission not granted yet or stream starting.
            if let fps = roundedHardwareFps {
                return "\(fps) FPS"
            }
            return nil
        }
    }

    func tooltipSummary(mode: MenuBarFrameRateMode, displayState: DisplayRefreshState) -> String? {
        switch mode {
        case .perDisplayFps where perDisplayActive && !displayState.displays.isEmpty:
            let parts = displayState.displays.map { display in
                let fps = max(0, Int((perDisplayFps[display.id] ?? 0).rounded()))
                let role = display.isBuiltin ? "内建" : display.shortName
                return "\(role) \(fps) FPS (\(display.roundedHz)Hz)"
            }
            return parts.joined(separator: " / ")
        default:
            if let fps = roundedHardwareFps {
                let flipInfo = avgFlipUs.map { String(format: " · 翻页 %.0fµs", $0) } ?? ""
                let suffix = displayState.hasExternalDisplay ? "（双屏合计）" : ""
                return "实时 \(fps) FPS\(suffix)\(flipInfo)"
            }
            return nil
        }
    }
}

private final class AtomicFrameCounter: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: UInt64(0))

    func increment() {
        lock.withLock { $0 &+= 1 }
    }

    func readAndReset() -> UInt64 {
        lock.withLock { count in
            let current = count
            count = 0
            return current
        }
    }
}

private final class DisplayFrameStreamOutput: NSObject, SCStreamOutput, @unchecked Sendable {
    private let counter: AtomicFrameCounter

    init(counter: AtomicFrameCounter) {
        self.counter = counter
    }

    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard type == .screen, sampleBuffer.isValid else { return }
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let statusRaw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: statusRaw) else {
            return
        }
        if status == .complete {
            counter.increment()
        }
    }
}

@MainActor
final class LiveFrameRateMonitor {
    private struct HardwareSample {
        let timestamp: TimeInterval
        let flipCount: UInt64
        let flipUsSum: UInt64
    }

    private struct StreamSession {
        let displayID: CGDirectDisplayID
        let stream: SCStream
        let output: DisplayFrameStreamOutput
        let counter: AtomicFrameCounter
        let queue: DispatchQueue
    }

    private let onStateChanged: (LiveFrameRateState) -> Void
    private var state = LiveFrameRateState()
    private var mode: MenuBarFrameRateMode = .hardwareFps
    private var knownDisplays: [DisplayInfo] = []

    private var timer: Timer?
    private var hwHistory: [HardwareSample] = []
    private var lastPerDisplayTick: TimeInterval?
    private var streamSessions: [CGDirectDisplayID: StreamSession] = [:]
    private var streamSetupTask: Task<Void, Never>?
    private var active = false

    init(onStateChanged: @escaping (LiveFrameRateState) -> Void) {
        self.onStateChanged = onStateChanged
    }

    func start(mode: MenuBarFrameRateMode, displays: [DisplayInfo]) {
        self.mode = mode
        self.knownDisplays = displays
        self.active = true
        state.screenCapturePermissionGranted = CGPreflightScreenCaptureAccess()
        seedHardwareSample()
        configureTimer()
        reconcileCaptureStreams()
        onStateChanged(state)
    }

    func stop() {
        active = false
        timer?.invalidate()
        timer = nil
        tearDownCaptureStreams()
    }

    func updateMode(_ newMode: MenuBarFrameRateMode, requestPermissionIfNeeded: Bool = false) {
        let changed = (mode != newMode)
        mode = newMode
        state.screenCapturePermissionGranted = CGPreflightScreenCaptureAccess()
        if newMode == .perDisplayFps && requestPermissionIfNeeded
            && !state.usesSinglePanelCounter(for: knownDisplays) && !state.screenCapturePermissionGranted {
            CGRequestScreenCaptureAccess()
            state.screenCapturePermissionGranted = CGPreflightScreenCaptureAccess()
        }
        if changed || newMode == .perDisplayFps {
            configureTimer()
            reconcileCaptureStreams()
            onStateChanged(state)
        }
    }

    func updateDisplays(_ displays: [DisplayInfo]) {
        let usedSinglePanelCounter = state.usesSinglePanelCounter(for: knownDisplays)
        let oldIDs = knownDisplays.map(\.id)
        let newIDs = displays.map(\.id)
        let oldRates = knownDisplays.map(\.roundedHz)
        let newRates = displays.map(\.roundedHz)
        knownDisplays = displays
        if active && mode == .perDisplayFps && (oldIDs != newIDs || oldRates != newRates || usedSinglePanelCounter != state.usesSinglePanelCounter(for: displays)) {
            reconcileCaptureStreams()
        }
    }

    func requestScreenCapturePermissionAndRetry() {
        CGRequestScreenCaptureAccess()
        state.screenCapturePermissionGranted = CGPreflightScreenCaptureAccess()
        if mode == .perDisplayFps {
            reconcileCaptureStreams()
        }
        onStateChanged(state)
    }

    // MARK: - Polling Timer

    private func configureTimer() {
        timer?.invalidate()
        timer = nil
        guard active else { return }
        // Poll hardware counter for both `.hardwareFps` and `.perDisplayFps` (and Dashboard readout).
        // Even in `.panelHz` / `.hidden`, keep lightweight 1s hardware polling only when needed.
        let interval: TimeInterval = (mode == .hardwareFps || mode == .perDisplayFps) ? 0.5 : 1.5
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tick()
            }
        }
        timer?.tolerance = 0.08
    }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        let previouslyUsedCounter = state.usesSinglePanelCounter(for: knownDisplays)
        sampleHardwareFps(now: now)

        if mode == .perDisplayFps {
            let useCounter = state.usesSinglePanelCounter(for: knownDisplays)
            if useCounter != previouslyUsedCounter { reconcileCaptureStreams() }
            if !useCounter { samplePerDisplayFps(now: now) }
        }
        onStateChanged(state)
    }

    // MARK: - Zero-Permission NVRMFB Hardware Flip Counter

    private func seedHardwareSample() {
        hwHistory.removeAll()
        let now = ProcessInfo.processInfo.systemUptime
        if let flipN = readSysctlUInt64("debug.nvrmfb_flip_n") {
            let flipUs = readSysctlUInt64("debug.nvrmfb_flip_us_sum") ?? 0
            hwHistory.append(.init(timestamp: now, flipCount: flipN, flipUsSum: flipUs))
            state.hardwareAvailable = true
        } else {
            state.hardwareAvailable = false
        }
    }

    private func sampleHardwareFps(now: TimeInterval) {
        guard let flipN = readSysctlUInt64("debug.nvrmfb_flip_n") else {
            state.hardwareAvailable = false
            state.hardwareFps = nil
            state.avgFlipUs = nil
            return
        }
        let flipUs = readSysctlUInt64("debug.nvrmfb_flip_us_sum") ?? 0
        state.hardwareAvailable = true

        // Reset history on counter wrap/reset or long sleep gap.
        if let last = hwHistory.last, flipN < last.flipCount || (now - last.timestamp) > 5.0 {
            hwHistory.removeAll()
        }

        hwHistory.append(.init(timestamp: now, flipCount: flipN, flipUsSum: flipUs))
        // Keep ~1.0s sliding window (2-3 samples at 0.5s cadence) for smooth yet responsive FPS.
        while hwHistory.count > 3, let first = hwHistory.first, (now - first.timestamp) > 1.25 {
            hwHistory.removeFirst()
        }

        guard let oldest = hwHistory.first, hwHistory.count >= 2 else { return }
        let dt = now - oldest.timestamp
        guard dt >= 0.25 else { return }

        let deltaFlips = flipN >= oldest.flipCount ? (flipN - oldest.flipCount) : 0
        let fps = Double(deltaFlips) / dt
        state.hardwareFps = fps.isFinite ? max(0, fps) : nil

        if deltaFlips > 0 && flipUs >= oldest.flipUsSum {
            state.avgFlipUs = Double(flipUs - oldest.flipUsSum) / Double(deltaFlips)
        } else {
            state.avgFlipUs = nil
        }
    }

    private func readSysctlUInt64(_ name: String) -> UInt64? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        if size == MemoryLayout<UInt64>.size {
            var value: UInt64 = 0
            guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
            return value
        } else if size == MemoryLayout<UInt32>.size {
            var value: UInt32 = 0
            guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
            return UInt64(value)
        } else if size == MemoryLayout<Int64>.size {
            var value: Int64 = 0
            guard sysctlbyname(name, &value, &size, nil, 0) == 0, value >= 0 else { return nil }
            return UInt64(value)
        } else if size == MemoryLayout<Int32>.size {
            var value: Int32 = 0
            guard sysctlbyname(name, &value, &size, nil, 0) == 0, value >= 0 else { return nil }
            return UInt64(value)
        }
        return nil
    }

    // MARK: - Optional Per-Display ScreenCaptureKit Frame Counter

    private func samplePerDisplayFps(now: TimeInterval) {
        guard !streamSessions.isEmpty else {
            state.perDisplayActive = false
            return
        }
        guard let last = lastPerDisplayTick else {
            lastPerDisplayTick = now
            for session in streamSessions.values {
                _ = session.counter.readAndReset()
            }
            return
        }
        let dt = now - last
        guard dt >= 0.45 else { return }
        lastPerDisplayTick = now

        var updated: [UInt32: Double] = [:]
        for (displayID, session) in streamSessions {
            let frames = session.counter.readAndReset()
            let instantFps = Double(frames) / dt
            // Light EMA smoothing on rapid 0.5s ticks while still snapping cleanly to 0 when idle.
            if frames == 0 {
                let prev = state.perDisplayFps[displayID] ?? 0
                updated[displayID] = prev < 2.0 ? 0 : prev * 0.35
            } else if let prev = state.perDisplayFps[displayID], prev > 0 {
                updated[displayID] = prev * 0.3 + instantFps * 0.7
            } else {
                updated[displayID] = instantFps
            }
        }
        state.perDisplayFps = updated
        state.perDisplayActive = true
    }

    private func reconcileCaptureStreams() {
        streamSetupTask?.cancel()
        streamSetupTask = nil

        guard active && mode == .perDisplayFps else {
            tearDownCaptureStreams()
            return
        }

        if state.usesSinglePanelCounter(for: knownDisplays) {
            tearDownCaptureStreams()
            state.lastError = nil
            return
        }

        let granted = CGPreflightScreenCaptureAccess()
        state.screenCapturePermissionGranted = granted
        guard granted else {
            tearDownCaptureStreams()
            state.lastError = "未授予「屏幕录制」权限，当前已自动回退至免权限硬件帧率"
            onStateChanged(state)
            return
        }

        state.lastError = nil
        let targetRates = Dictionary(uniqueKeysWithValues: knownDisplays.map { ($0.id, max(60, $0.roundedHz)) })

        streamSetupTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard !Task.isCancelled, self.active, self.mode == .perDisplayFps else { return }

                let activeIDs = Set(content.displays.map(\.displayID))
                // Stop removed displays
                for existingID in Array(self.streamSessions.keys) where !activeIDs.contains(existingID) {
                    if let removed = self.streamSessions.removeValue(forKey: existingID) {
                        try? await removed.stream.stopCapture()
                    }
                    self.state.perDisplayFps.removeValue(forKey: existingID)
                }

                // Start newly connected displays
                for scDisplay in content.displays {
                    guard !Task.isCancelled else { return }
                    let id = scDisplay.displayID
                    if self.streamSessions[id] != nil { continue }

                    let filter = SCContentFilter(display: scDisplay, excludingWindows: [])
                    let cfg = SCStreamConfiguration()
                    // Minimal 64x64 surface: we only count `.complete` frame deliveries, zero encoding.
                    cfg.width = 64
                    cfg.height = 64
                    let capHz = max(60, min(240, targetRates[id] ?? 240))
                    cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(capHz))
                    cfg.queueDepth = 1
                    cfg.showsCursor = false
                    cfg.capturesAudio = false

                    let counter = AtomicFrameCounter()
                    let output = DisplayFrameStreamOutput(counter: counter)
                    let queue = DispatchQueue(label: "thinkbook.fps.display.\(id)", qos: .utility)
                    let stream = SCStream(filter: filter, configuration: cfg, delegate: nil)
                    try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: queue)
                    try await stream.startCapture()

                    guard !Task.isCancelled, self.active, self.mode == .perDisplayFps else {
                        try? await stream.stopCapture()
                        return
                    }
                    self.streamSessions[id] = StreamSession(
                        displayID: id,
                        stream: stream,
                        output: output,
                        counter: counter,
                        queue: queue
                    )
                }

                self.lastPerDisplayTick = ProcessInfo.processInfo.systemUptime
                self.state.perDisplayActive = !self.streamSessions.isEmpty
                self.state.lastError = nil
                self.onStateChanged(self.state)
            } catch {
                guard !Task.isCancelled else { return }
                self.tearDownCaptureStreams()
                self.state.lastError = "分屏帧率启动失败（\(error.localizedDescription)），已回退硬件帧率"
                self.onStateChanged(self.state)
            }
        }
    }

    private func tearDownCaptureStreams() {
        streamSetupTask?.cancel()
        streamSetupTask = nil
        let sessions = Array(streamSessions.values)
        streamSessions.removeAll()
        lastPerDisplayTick = nil
        state.perDisplayActive = false
        state.perDisplayFps.removeAll()
        if !sessions.isEmpty {
            Task.detached(priority: .utility) {
                for session in sessions {
                    try? await session.stream.stopCapture()
                }
            }
        }
    }
}
