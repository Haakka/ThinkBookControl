import AppKit
import Foundation
import ThinkBookAppCore
import ThinkBookShared

private enum CardAlertActionKind: Equatable {
    case none
    case reconnect
    case clearFault
    case openDiagnostics
    case trialConfirmCancel
    case openCpuTuning
    case dismissError
}

private struct CardProcessItem: Equatable {
    let pid: Int32
    let name: String
    let cpuText: String
    let memText: String
    let gpuPct: Int
}

private struct CardRenderState: Equatable {
    let isDark: Bool
    let tab: PopoverTab

    let profileID: String
    let profileTitle: String
    let profileIcon: String
    let profileAccentRGBA: UInt32
    let profileSecondaryRGBA: UInt32
    let powerLabel: String

    let alertText: String?
    let alertIcon: String?
    let alertColorRGBA: UInt32
    let alertActionLabel: String?
    let alertActionKind: CardAlertActionKind

    let cpuText: String
    let cpuColorRGBA: UInt32
    let gpuText: String
    let gpuColorRGBA: UInt32
    let fanText: String

    let isConnected: Bool
    let switchBlocked: Bool
    let isCustomOrAuto: Bool
    let customProfileCount: Int

    let coopEnabled: Bool
    let coopPolicyColorRGBA: UInt32
    let turboRemainingSec: Int?
    let canFanOverride: Bool

    let displayLabel: String?
    let hasExternalDisplay: Bool
    let hasSwitchableDisplay: Bool

    // Resources tab
    let memSummary: String
    let memPressureText: String
    let memPressureRGBA: UInt32
    let memFraction: Double

    let diskSummary: String
    let diskRateText: String
    let diskFraction: Double

    let netIface: String
    let netRateText: String

    let topProcesses: [CardProcessItem]
}

@MainActor
final class NativeMenuBarCardViewController: NSViewController {
    static let cardWidth: CGFloat = 344

    private unowned let store: ControlCenterStore
    private let onPreferredHeightChanged: (CGFloat) -> Void

    private var lastState: CardRenderState?
    private var rootCardView: NativeCardCanvasView?
    private var countdownTimer: Timer?

    init(store: ControlCenterStore, onPreferredHeightChanged: @escaping (CGFloat) -> Void) {
        self.store = store
        self.onPreferredHeightChanged = onPreferredHeightChanged
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let state = buildState(now: Date())
        let canvas = NativeCardCanvasView(
            frame: NSRect(x: 0, y: 0, width: Self.cardWidth, height: Self.requiredHeight(for: state)),
            state: state,
            handler: { [weak self] action in
                self?.handleAction(action)
            }
        )
        self.view = canvas
        self.rootCardView = canvas
        self.lastState = state
        reconcileCountdownTimer(for: state)
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        stopCountdownTimer()
    }

    func stopCountdownTimer() {
        countdownTimer?.invalidate()
        countdownTimer = nil
    }

    var preferredHeight: CGFloat {
        let state = lastState ?? buildState(now: Date())
        return Self.requiredHeight(for: state)
    }

    func update(from store: ControlCenterStore) {
        let state = buildState(now: Date())
        reconcileCountdownTimer(for: state)
        guard state != lastState else { return }
        let oldHeight = lastState.map { Self.requiredHeight(for: $0) }
        let newHeight = Self.requiredHeight(for: state)
        lastState = state
        rootCardView?.update(state: state)
        if oldHeight != newHeight {
            onPreferredHeightChanged(newHeight)
        }
    }

    private func reconcileCountdownTimer(for state: CardRenderState) {
        let needs1Hz = state.turboRemainingSec != nil || state.alertActionKind == .trialConfirmCancel
        if needs1Hz {
            if countdownTimer == nil {
                let timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.update(from: self.store)
                    }
                }
                timer.tolerance = 0.15
                countdownTimer = timer
            }
        } else {
            stopCountdownTimer()
        }
    }

    private static func requiredHeight(for state: CardRenderState) -> CGFloat {
        var h: CGFloat = 45 // 44pt header + 1pt divider
        h += 12 // top padding
        if state.alertText != nil {
            h += 32 + 10
        }
        if state.tab == .control {
            h += 54 // telemetry card
            h += 10 + 30 // segmented profiles row
            h += 10 + 30 // quick actions row
        } else {
            h += 138 // 3 subsystem rows * 46pt
            h += 8 + 18 + 6 // section title "实时占用 Top 3"
            let procRows = max(1, state.topProcesses.count)
            h += CGFloat(procRows * 36)
        }
        h += 12 // bottom padding
        return h
    }

    // MARK: - State Projection

    private func buildState(now: Date) -> CardRenderState {
        let isDark: Bool = switch store.preferences.appearanceMode {
        case .dark: true
        case .light: false
        case .system: NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }

        let snap = store.snapshot
        let profile = store.activeProfile
        let appearance = ThinkBookTheme.appearance(for: profile)
        let powerLabel = store.powerSource == .ac ? "AC" : (store.powerSource == .battery ? "电池" : "未知")

        let (accentHex, secondaryHex) = Self.profileColors(for: profile.id)

        // Alert priority matches legacy MenuBarPopoverView verbatim
        var alertText: String?
        var alertIcon: String?
        var alertColor: UInt32 = 0xF59E0B
        var alertBtn: String?
        var alertKind: CardAlertActionKind = .none

        if store.connectionState == .legacyPreview {
            alertText = "只读预览模式 · 启动守护进程解锁控制"
            alertIcon = "eye.fill"
            alertColor = 0xF59E0B
            alertBtn = "重连"
            alertKind = .reconnect
        } else if store.connectionState == .disconnected {
            alertText = store.connectionDetail
            alertIcon = "bolt.slash.fill"
            alertColor = 0xEF4444
            alertBtn = "重连"
            alertKind = .reconnect
        } else if snap.thermalFuseActive {
            alertText = "高温热熔断已触发 · 强制保护拉高转速"
            alertIcon = "flame.fill"
            alertColor = 0xEF4444
        } else if let fault = snap.faultLatched {
            alertText = "风扇故障锁死：\(fault)"
            alertIcon = "exclamationmark.triangle.fill"
            alertColor = 0xEF4444
            alertBtn = store.isConnected ? "解除" : nil
            alertKind = .clearFault
        } else if snap.adminRevoked {
            alertText = "内核风扇控制权已被管理员撤销"
            alertIcon = "lock.shield.fill"
            alertColor = 0xF59E0B
        } else if store.hasHealthWarning {
            let health = store.daemonHealth
            alertText = health.activeWarnings.first ?? health.configRecoveredWarning ?? "驱动健康度为「\(ThinkBookTheme.healthGradeTitle(health.grade))」"
            alertIcon = ThinkBookTheme.healthGradeIcon(health.grade)
            alertColor = health.grade == .faulted ? 0xEF4444 : 0xF59E0B
            alertBtn = "诊断"
            alertKind = .openDiagnostics
        } else if let trial = snap.trialMode {
            let rem = ThinkBookTheme.remainingSeconds(until: trial.expiresAt, now: now)
            alertText = "\(ThinkBookTheme.coSummary(trial.candidate)) 试运行 · 剩余 \(ThinkBookTheme.plainInt(rem))s"
            alertIcon = "timer"
            alertColor = 0x5856D6
            alertActionLabelSet(&alertBtn, kind: &alertKind)
        } else if snap.autoCoProbe.status == .running {
            alertText = "Auto-CO 探测进行中 · CO \(ThinkBookTheme.plainInt(snap.autoCoProbe.candidateCO ?? 0))"
            alertIcon = "waveform.path.ecg"
            alertColor = 0xAF52DE
            alertBtn = "查看"
            alertKind = .openCpuTuning
        } else if snap.autoCoProbe.status == .recoveredAfterReboot {
            let co = snap.autoCoProbe.recommendedCcdOffsets.map(ThinkBookTheme.coSummary)
                ?? "CO \(ThinkBookTheme.plainInt(snap.autoCoProbe.recommendedCO ?? 0))"
            alertText = "重启恢复 · 推荐 \(co)"
            alertIcon = "shield.lefthalf.filled.badge.checkmark"
            alertColor = 0xF59E0B
            alertBtn = "查看"
            alertKind = .openCpuTuning
        } else if let err = store.lastActionError {
            alertText = err
            alertIcon = "xmark.octagon.fill"
            alertColor = 0xEF4444
            alertBtn = "关闭"
            alertKind = .dismissError
        }

        let cpuWatts = snap.cpuPackagePowerW.map { " · \(ThinkBookTheme.compactWatts($0))" } ?? ""
        let gpuWatts = snap.gpuPowerW.map { " · \(ThinkBookTheme.compactWatts($0))" } ?? ""
        let cpuFanIdx = profile.smoothing.cpuFanIndex
        let cFan = ThinkBookTheme.compactRPM(cpuFanIdx == 0 ? snap.fan1RPM : snap.fan2RPM)
        let gFan = ThinkBookTheme.compactRPM(cpuFanIdx == 0 ? snap.fan2RPM : snap.fan1RPM)

        let classicIDs = [ScenarioProfile.eco.id, ScenarioProfile.office.id, ScenarioProfile.smart.id, ScenarioProfile.beast.id]
        let switchBlocked = !store.isConnected || snap.autoCoProbe.status == .running || snap.trialMode != nil
        let isCustomOrAuto = !classicIDs.contains(snap.profileID)
        let canFanOverride = store.isConnected && !profile.isFactoryAuto && snap.faultLatched == nil

        let turboRem = snap.turboBlast.map { ThinkBookTheme.remainingSeconds(until: $0.expiresAt, now: now) }
        let switchableDisplays = store.displayState.displays.filter { !$0.distinctRatesHz.isEmpty }
        let displayLabel = store.displayState.parallelHzString ?? "\(ThinkBookTheme.plainInt(store.displayState.currentRoundedHz))Hz"

        let sys = store.systemResources
        let memPressureColor: UInt32 = switch sys.memory.pressure {
        case .critical: 0xEF4444
        case .warning: 0xF59E0B
        case .normal: 0xAF52DE
        }

        let topProcs = store.topProcesses.prefix(3).map { proc in
            CardProcessItem(
                pid: proc.pid,
                name: proc.name,
                cpuText: String(format: "%.1f%%", proc.cpuPct),
                memText: SystemResourceFormatter.memorySize(proc.memoryBytes),
                gpuPct: proc.maxGpuUtilPct
            )
        }

        return CardRenderState(
            isDark: isDark,
            tab: store.popoverTab,
            profileID: snap.profileID,
            profileTitle: appearance.title,
            profileIcon: appearance.icon,
            profileAccentRGBA: accentHex,
            profileSecondaryRGBA: secondaryHex,
            powerLabel: powerLabel,
            alertText: alertText,
            alertIcon: alertIcon,
            alertColorRGBA: alertColor,
            alertActionLabel: alertBtn,
            alertActionKind: alertKind,
            cpuText: "\(ThinkBookTheme.tempString(snap.ecCpuC))\(cpuWatts)",
            cpuColorRGBA: Self.thermalHex(snap.ecCpuC),
            gpuText: "\(ThinkBookTheme.tempString(snap.effectiveGpuC))\(gpuWatts)",
            gpuColorRGBA: Self.thermalHex(snap.effectiveGpuC),
            fanText: "\(cFan)/\(gFan)",
            isConnected: store.isConnected,
            switchBlocked: switchBlocked,
            isCustomOrAuto: isCustomOrAuto,
            customProfileCount: store.customProfiles.count,
            coopEnabled: snap.cooperative.enabled,
            coopPolicyColorRGBA: Self.policyHex(snap.cooperative.policy),
            turboRemainingSec: turboRem,
            canFanOverride: canFanOverride,
            displayLabel: switchableDisplays.isEmpty ? nil : displayLabel,
            hasExternalDisplay: store.displayState.hasExternalDisplay,
            hasSwitchableDisplay: !switchableDisplays.isEmpty,
            memSummary: "\(SystemResourceFormatter.memorySize(sys.memory.usedBytes)) / \(SystemResourceFormatter.memorySize(sys.memory.totalBytes))",
            memPressureText: sys.memory.pressure.chineseLabel,
            memPressureRGBA: memPressureColor,
            memFraction: sys.memory.usedFraction,
            diskSummary: "\(SystemResourceFormatter.diskSize(sys.disk.usedBytes)) / \(SystemResourceFormatter.diskSize(sys.disk.totalBytes))",
            diskRateText: "写 \(SystemResourceFormatter.rate(sys.disk.writeBytesPerSec, compactZero: true)) · 读 \(SystemResourceFormatter.rate(sys.disk.readBytesPerSec, compactZero: true))",
            diskFraction: sys.disk.usedFraction,
            netIface: sys.network.interfaceName.isEmpty ? "活跃网卡" : sys.network.interfaceName,
            netRateText: "↓ \(SystemResourceFormatter.rate(sys.network.downloadBytesPerSec, compactZero: true)) · ↑ \(SystemResourceFormatter.rate(sys.network.uploadBytesPerSec, compactZero: true))",
            topProcesses: topProcs
        )
    }

    private func alertActionLabelSet(_ label: inout String?, kind: inout CardAlertActionKind) {
        label = "确认"
        kind = .trialConfirmCancel
    }

    // MARK: - Actions & Native Menus

    private func handleAction(_ action: CardInteractionAction) {
        switch action {
        case .selectTab(let tab):
            store.popoverTab = tab
            update(from: store)
        case .openConsole(let tab):
            store.openMainConsole(tab: tab)
        case .alertPrimary:
            switch lastState?.alertActionKind ?? .none {
            case .reconnect: store.reconnect()
            case .clearFault: store.clearFaultLatch(triggerHUD: true)
            case .openDiagnostics: store.openMainConsole(tab: .diagnostics)
            case .trialConfirmCancel: store.confirmTrialMode()
            case .openCpuTuning: store.openMainConsole(tab: .cpuTuning)
            case .dismissError: store.lastActionError = nil
            case .none: break
            }
        case .alertSecondaryCancelTrial:
            store.cancelTrialMode()
        case .selectProfile(let id):
            store.selectProfile(id, triggerHUD: true)
        case .showProfileMenu(let anchorRect):
            showProfileMenu(at: anchorRect)
        case .toggleCoop:
            store.toggleCooperativeMode(triggerHUD: true)
        case .toggleTurbo:
            if store.snapshot.turboBlast != nil {
                store.cancelTurboBlast(triggerHUD: true)
            } else {
                store.triggerTurboBlast(seconds: TurboBlastState.defaultDuration, triggerHUD: true)
            }
        case .showDisplayMenu(let anchorRect):
            showDisplayMenu(at: anchorRect)
        case .openPerformance(let sub):
            store.openPerformance(subsystem: sub)
        case .openProcess(let pid):
            store.selectedProcessPID = pid
            store.openMainConsole(tab: .processes)
        }
    }

    private func showProfileMenu(at rect: NSRect) {
        guard let canvas = rootCardView else { return }
        let menu = NSMenu()

        let autoItem = NSMenuItem(title: "原厂托管 (EC 接管)", action: #selector(menuReleaseAutoEC(_:)), keyEquivalent: "")
        autoItem.target = self
        autoItem.state = store.snapshot.profileID == ScenarioProfile.auto.id ? .on : .off
        autoItem.isEnabled = store.isConnected
        menu.addItem(autoItem)

        if !store.customProfiles.isEmpty {
            menu.addItem(.separator())
            let header = NSMenuItem(title: "自定义档位", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            let blocked = !store.isConnected || store.snapshot.autoCoProbe.status == .running || store.snapshot.trialMode != nil
            for custom in store.customProfiles {
                let item = NSMenuItem(title: custom.name, action: #selector(menuSelectCustomProfile(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = custom.id
                item.state = store.snapshot.profileID == custom.id ? .on : .off
                item.isEnabled = !blocked
                menu.addItem(item)
            }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: rect.minX, y: rect.minY), in: canvas)
    }

    private func showDisplayMenu(at rect: NSRect) {
        guard let canvas = rootCardView else { return }
        let switchable = store.displayState.displays.filter { !$0.distinctRatesHz.isEmpty }
        guard !switchable.isEmpty else { return }

        let menu = NSMenu()
        for display in switchable {
            if switchable.count > 1 {
                let header = NSMenuItem(title: "\(display.shortName) · \(display.resolutionLabel)", action: nil, keyEquivalent: "")
                header.isEnabled = false
                menu.addItem(header)
            }
            for hz in display.distinctRatesHz {
                let item = NSMenuItem(title: "\(ThinkBookTheme.plainInt(hz)) Hz", action: #selector(menuSelectRefreshRate(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = DisplayRatePayload(displayID: display.id, hz: hz)
                item.state = (hz == display.roundedHz) ? .on : .off
                menu.addItem(item)
            }
            if switchable.count > 1 && display.id != switchable.last?.id {
                menu.addItem(.separator())
            }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: rect.minX, y: rect.minY), in: canvas)
    }

    @objc private func menuReleaseAutoEC(_ sender: Any?) {
        store.releaseAutoEC()
    }

    @objc private func menuSelectCustomProfile(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        store.selectProfile(id, triggerHUD: true)
    }

    @objc private func menuSelectRefreshRate(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? DisplayRatePayload else { return }
        store.setDisplayRefreshRate(hz: payload.hz, displayID: payload.displayID, showHUD: true)
    }

    // MARK: - Color Mapping Helpers

    private static func profileColors(for id: String) -> (UInt32, UInt32) {
        switch id {
        case ScenarioProfile.eco.id: (0x22C55E, 0x14B8A6)
        case ScenarioProfile.office.id: (0x007AFF, 0x38BDF8)
        case ScenarioProfile.smart.id: (0x4F46E5, 0x6366F1)
        case ScenarioProfile.beast.id: (0xF97316, 0xEF4444)
        case ScenarioProfile.auto.id: (0x64748B, 0x475569)
        default: (0xAF52DE, 0xEC4899)
        }
    }

    private static func thermalHex(_ c: Double?) -> UInt32 {
        guard let c else { return 0x8A96A8 }
        switch c {
        case ..<58: return 0x0EA5E9
        case 58..<77: return 0x22C55E
        case 77..<89: return 0xF59E0B
        default: return 0xEF4444
        }
    }

    private static func policyHex(_ p: CooperativePolicy) -> UInt32 {
        switch p {
        case .balanced: 0x5856D6
        case .gpuPriority: 0x00B386
        case .cpuPriority: 0x007AFF
        case .quietSkin: 0x14B8A6
        }
    }
}

private final class DisplayRatePayload: NSObject {
    let displayID: CGDirectDisplayID
    let hz: Int
    init(displayID: CGDirectDisplayID, hz: Int) {
        self.displayID = displayID
        self.hz = hz
    }
}

private enum CardInteractionAction {
    case selectTab(PopoverTab)
    case openConsole(ConsoleTab?)
    case alertPrimary
    case alertSecondaryCancelTrial
    case selectProfile(String)
    case showProfileMenu(NSRect)
    case toggleCoop
    case toggleTurbo
    case showDisplayMenu(NSRect)
    case openPerformance(TBSubsystem)
    case openProcess(Int32)
}

// MARK: - Opaque Pure CoreGraphics Card Canvas (Zero SwiftUI / Zero RenderBox / Zero Shadow)

private final class NativeCardCanvasView: TBBitmapCanvasView {
    private struct HitTarget {
        let rect: NSRect
        let enabled: Bool
        let action: CardInteractionAction
    }

    private var state: CardRenderState
    private let handler: (CardInteractionAction) -> Void
    private var hitTargets: [HitTarget] = []

    init(frame: NSRect, state: CardRenderState, handler: @escaping (CardInteractionAction) -> Void) {
        self.state = state
        self.handler = handler
        super.init(frame: frame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var pressedTargetIndex: Int?

    func update(state: CardRenderState) {
        self.state = state
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        pressedTargetIndex = hitTargets.lastIndex(where: { $0.enabled && $0.rect.contains(pt) })
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let hitIdx = hitTargets.lastIndex(where: { $0.enabled && $0.rect.contains(pt) })
        let chosenIdx = hitIdx ?? pressedTargetIndex
        pressedTargetIndex = nil
        if let idx = chosenIdx, hitTargets.indices.contains(idx) {
            let target = hitTargets[idx]
            if target.enabled && target.rect.contains(pt) {
                handler(target.action)
                return
            }
        }
    }

    // MARK: - CoreGraphics Drawing

    override func renderBitmap(in ctx: CGContext, bounds: CGRect) {
        hitTargets.removeAll(keepingCapacity: true)
        let dark = state.isDark

        let bgCanvas = rgb(dark ? 0x16181E : 0xF5F6F9)
        let bgBar = rgb(dark ? 0x1B1E26 : 0xFFFFFF)
        let bgCard = rgb(dark ? 0x1B1E26 : 0xFFFFFF)
        let bgInset = rgb(dark ? 0x242833 : 0xEFF1F5)
        let borderCol = dark ? NSColor(white: 1, alpha: 0.12) : NSColor(white: 0, alpha: 0.10)
        let dividerCol = dark ? NSColor(white: 1, alpha: 0.08) : rgb(0xE2E8F0)
        let textPrimary = rgb(dark ? 0xF3F6FA : 0x111827)
        let textSecondary = rgb(dark ? 0x98A4B8 : 0x526071)
        let textTertiary = rgb(dark ? 0x6B778C : 0x8A96A8)

        bgCanvas.setFill()
        bounds.fill()

        // 44pt Header Bar
        let headerRect = NSRect(x: 0, y: 0, width: bounds.width, height: 44)
        bgBar.setFill()
        headerRect.fill()

        dividerCol.setFill()
        NSRect(x: 0, y: 44, width: bounds.width, height: 1).fill()

        // Header Badge
        let badgeRect = NSRect(x: 12, y: 10, width: 24, height: 24)
        drawGradientRoundedRect(
            badgeRect,
            radius: 7,
            topColor: rgb(state.profileAccentRGBA),
            bottomColor: rgb(state.profileSecondaryRGBA)
        )
        drawSymbol(state.profileIcon, size: 12, color: .white, in: badgeRect)

        // Header Title + Power Source
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .semibold),
            .foregroundColor: textPrimary,
        ]
        let powerAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: textSecondary,
        ]
        let titleNS = state.profileTitle as NSString
        let titleW = ceil(titleNS.size(withAttributes: titleAttrs).width)
        titleNS.draw(at: NSPoint(x: 44, y: 14), withAttributes: titleAttrs)
        (" · \(state.powerLabel)" as NSString).draw(at: NSPoint(x: 44 + titleW, y: 15), withAttributes: powerAttrs)

        // Header Segmented [调控 | 资源] (width 108, x = 186)
        let segRect = NSRect(x: 186, y: 9, width: 108, height: 26)
        drawRoundedRect(segRect, radius: 8, fill: bgInset, stroke: borderCol, lineWidth: 0.75)

        let tab1Rect = NSRect(x: segRect.minX + 3, y: segRect.minY + 3, width: 51, height: 20)
        let tab2Rect = NSRect(x: segRect.minX + 54, y: segRect.minY + 3, width: 51, height: 20)
        if state.tab == .control {
            drawRoundedRect(tab1Rect, radius: 6, fill: bgCard, stroke: borderCol, lineWidth: 0.6)
        } else {
            drawRoundedRect(tab2Rect, radius: 6, fill: bgCard, stroke: borderCol, lineWidth: 0.6)
        }
        drawCenteredText(
            "调控",
            font: .systemFont(ofSize: 11.5, weight: state.tab == .control ? .semibold : .medium),
            color: state.tab == .control ? textPrimary : textSecondary,
            in: tab1Rect
        )
        drawCenteredText(
            "资源",
            font: .systemFont(ofSize: 11.5, weight: state.tab == .resources ? .semibold : .medium),
            color: state.tab == .resources ? textPrimary : textSecondary,
            in: tab2Rect
        )
        hitTargets.append(HitTarget(rect: tab1Rect, enabled: true, action: .selectTab(.control)))
        hitTargets.append(HitTarget(rect: tab2Rect, enabled: true, action: .selectTab(.resources)))

        // Open Main Console Button (26x26 at x=306)
        let winBtnRect = NSRect(x: bounds.width - 38, y: 9, width: 26, height: 26)
        drawRoundedRect(winBtnRect, radius: 7, fill: rgb(dark ? 0x242833 : 0xFFFFFF), stroke: borderCol, lineWidth: 0.75)
        drawSymbol("macwindow", size: 12, color: textPrimary, in: winBtnRect)
        hitTargets.append(HitTarget(rect: winBtnRect, enabled: true, action: .openConsole(nil)))

        // Content Body
        var y: CGFloat = 57
        let innerX: CGFloat = 12
        let innerW = bounds.width - 24

        // Conditional Alert Strip
        if let alertText = state.alertText {
            let alertRect = NSRect(x: innerX, y: y, width: innerW, height: 32)
            let aColor = rgb(state.alertColorRGBA)
            drawRoundedRect(
                alertRect,
                radius: 8,
                fill: aColor.withAlphaComponent(dark ? 0.16 : 0.10),
                stroke: aColor.withAlphaComponent(dark ? 0.36 : 0.25),
                lineWidth: 0.75
            )
            if let icon = state.alertIcon {
                drawSymbol(icon, size: 11.5, color: aColor, in: NSRect(x: alertRect.minX + 8, y: y + 8, width: 16, height: 16))
            }

            var rightEdge = alertRect.maxX - 8
            if let btnTitle = state.alertActionLabel {
                let btnRect = NSRect(x: rightEdge - 42, y: y + 5, width: 42, height: 22)
                drawRoundedRect(btnRect, radius: 6, fill: aColor.withAlphaComponent(0.16), stroke: aColor.withAlphaComponent(0.4), lineWidth: 0.7)
                drawCenteredText(btnTitle, font: .systemFont(ofSize: 10.5, weight: .semibold), color: aColor, in: btnRect)
                hitTargets.append(HitTarget(rect: btnRect, enabled: true, action: .alertPrimary))
                rightEdge -= 48

                if state.alertActionKind == .trialConfirmCancel {
                    let cancelRect = NSRect(x: rightEdge - 42, y: y + 5, width: 42, height: 22)
                    drawRoundedRect(cancelRect, radius: 6, fill: bgCard, stroke: borderCol, lineWidth: 0.7)
                    drawCenteredText("回退", font: .systemFont(ofSize: 10.5, weight: .medium), color: textPrimary, in: cancelRect)
                    hitTargets.append(HitTarget(rect: cancelRect, enabled: true, action: .alertSecondaryCancelTrial))
                    rightEdge -= 48
                }
            }

            let textRect = NSRect(x: alertRect.minX + 28, y: y + 8, width: max(40, rightEdge - (alertRect.minX + 32)), height: 16)
            drawLeftText(alertText, font: .systemFont(ofSize: 11, weight: .medium), color: textPrimary, in: textRect)
            y += 42
        }

        if state.tab == .control {
            // 1. 3-col Telemetry Card
            let teleRect = NSRect(x: innerX, y: y, width: innerW, height: 54)
            drawRoundedRect(teleRect, radius: 12, fill: bgCard, stroke: borderCol, lineWidth: 0.75)

            let colW = innerW / 3.0
            drawTelemetryColumn(
                label: "CPU",
                value: state.cpuText,
                color: rgb(state.cpuColorRGBA),
                labelColor: textSecondary,
                rect: NSRect(x: innerX, y: y, width: colW, height: 54)
            )
            dividerCol.withAlphaComponent(0.6).setFill()
            NSRect(x: innerX + colW, y: y + 14, width: 1, height: 26).fill()
            drawTelemetryColumn(
                label: "GPU",
                value: state.gpuText,
                color: rgb(state.gpuColorRGBA),
                labelColor: textSecondary,
                rect: NSRect(x: innerX + colW, y: y, width: colW, height: 54)
            )
            dividerCol.withAlphaComponent(0.6).setFill()
            NSRect(x: innerX + colW * 2, y: y + 14, width: 1, height: 26).fill()
            drawTelemetryColumn(
                label: "风扇",
                value: state.fanText,
                color: rgb(0x007AFF),
                labelColor: textSecondary,
                rect: NSRect(x: innerX + colW * 2, y: y, width: colW, height: 54)
            )
            y += 64

            // 2. 4-Profile Segmented Bar + [⚙ ▾]
            let menuBtnW: CGFloat = 38
            let barW = innerW - menuBtnW - 6
            let barRect = NSRect(x: innerX, y: y, width: barW, height: 30)
            drawRoundedRect(barRect, radius: 9, fill: bgInset, stroke: borderCol, lineWidth: 0.75)

            let classicProfiles: [(id: String, title: String, icon: String, c1: UInt32, c2: UInt32)] = [
                (ScenarioProfile.eco.id, "省电", "leaf.fill", 0x22C55E, 0x14B8A6),
                (ScenarioProfile.office.id, "办公", "laptopcomputer", 0x007AFF, 0x38BDF8),
                (ScenarioProfile.smart.id, "智能", "gauge.with.dots.needle.50percent", 0x4F46E5, 0x6366F1),
                (ScenarioProfile.beast.id, "野兽", "flame.fill", 0xF97316, 0xEF4444),
            ]
            let segW = (barW - 6) / 4.0
            for (idx, prof) in classicProfiles.enumerated() {
                let itemRect = NSRect(x: barRect.minX + 3 + CGFloat(idx) * segW, y: barRect.minY + 3, width: segW, height: 24)
                let isSelected = state.profileID == prof.id
                if isSelected {
                    drawGradientRoundedRect(itemRect, radius: 7, topColor: rgb(prof.c1), bottomColor: rgb(prof.c2))
                }
                let fg = isSelected ? NSColor.white : (state.switchBlocked ? textTertiary : textSecondary)
                let font = NSFont.systemFont(ofSize: 11.5, weight: isSelected ? .semibold : .medium)
                drawIconTextCentered(icon: prof.icon, iconSize: 10, text: prof.title, font: font, color: fg, in: itemRect)
                hitTargets.append(HitTarget(rect: itemRect, enabled: !state.switchBlocked, action: .selectProfile(prof.id)))
            }

            let autoBtnRect = NSRect(x: barRect.maxX + 6, y: y, width: menuBtnW, height: 30)
            if state.isCustomOrAuto {
                drawGradientRoundedRect(
                    autoBtnRect,
                    radius: 8,
                    topColor: rgb(state.profileAccentRGBA),
                    bottomColor: rgb(state.profileSecondaryRGBA)
                )
            } else {
                drawRoundedRect(autoBtnRect, radius: 8, fill: bgCard, stroke: borderCol, lineWidth: 0.75)
            }
            let autoFg = state.isCustomOrAuto ? NSColor.white : (state.isConnected ? textPrimary : textTertiary)
            let autoIcon = state.profileID == ScenarioProfile.auto.id ? "shield.lefthalf.filled" : "slider.horizontal.3"
            drawSymbol(autoIcon, size: 11, color: autoFg, in: NSRect(x: autoBtnRect.minX + 5, y: autoBtnRect.minY + 7, width: 16, height: 16))
            drawSymbol("chevron.down", size: 8, color: autoFg, in: NSRect(x: autoBtnRect.minX + 22, y: autoBtnRect.minY + 9, width: 11, height: 12))
            hitTargets.append(HitTarget(rect: autoBtnRect, enabled: state.isConnected, action: .showProfileMenu(autoBtnRect)))
            y += 40

            // 3. Quick Action Capsules Row (Coop, Turbo, Display Hz)
            let pillCount: CGFloat = state.hasSwitchableDisplay ? 3 : 2
            let pillGap: CGFloat = 6
            let pillW = (innerW - pillGap * (pillCount - 1)) / pillCount

            // Pill 1: Cooperative
            let p1Rect = NSRect(x: innerX, y: y, width: pillW, height: 30)
            let policyColor = rgb(state.coopPolicyColorRGBA)
            let coopFill = state.coopEnabled ? policyColor.withAlphaComponent(dark ? 0.16 : 0.10) : rgb(dark ? 0x242833 : 0xFFFFFF)
            let coopStroke = state.coopEnabled ? policyColor.withAlphaComponent(dark ? 0.42 : 0.30) : borderCol
            drawRoundedRect(p1Rect, radius: 15, fill: coopFill, stroke: coopStroke, lineWidth: state.coopEnabled ? 1.0 : 0.75)
            let dotColor = state.coopEnabled ? policyColor : textTertiary
            let coopTitle = state.coopEnabled ? "协作 · 开" : "协作 · 关"
            let coopFont = NSFont.systemFont(ofSize: 11.5, weight: .medium)
            let coopTitleW = ceil((coopTitle as NSString).size(withAttributes: [.font: coopFont]).width)
            let coopStartX = p1Rect.midX - (6 + 5 + coopTitleW) / 2.0
            dotColor.setFill()
            NSBezierPath(ovalIn: NSRect(x: coopStartX, y: p1Rect.midY - 3, width: 6, height: 6)).fill()
            drawLeftText(
                coopTitle,
                font: coopFont,
                color: state.switchBlocked ? textTertiary : (state.coopEnabled ? textPrimary : textSecondary),
                in: NSRect(x: coopStartX + 11, y: p1Rect.minY + 8, width: coopTitleW + 4, height: 16)
            )
            hitTargets.append(HitTarget(rect: p1Rect, enabled: !state.switchBlocked, action: .toggleCoop))

            // Pill 2: Turbo 60s
            let p2Rect = NSRect(x: innerX + pillW + pillGap, y: y, width: pillW, height: 30)
            if let rem = state.turboRemainingSec {
                drawGradientRoundedRect(p2Rect, radius: 15, topColor: rgb(0x0EA5E9), bottomColor: rgb(0x2563EB))
                drawIconTextCentered(
                    icon: "wind",
                    iconSize: 11,
                    text: "强冷 \(ThinkBookTheme.plainInt(rem))s",
                    font: .monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold),
                    color: .white,
                    in: p2Rect
                )
            } else {
                drawRoundedRect(p2Rect, radius: 15, fill: rgb(dark ? 0x242833 : 0xFFFFFF), stroke: borderCol, lineWidth: 0.75)
                drawIconTextCentered(
                    icon: "wind",
                    iconSize: 11,
                    text: "强冷 60s",
                    font: .systemFont(ofSize: 11.5, weight: .medium),
                    color: state.canFanOverride ? textPrimary : textTertiary,
                    in: p2Rect
                )
            }
            hitTargets.append(HitTarget(rect: p2Rect, enabled: state.canFanOverride, action: .toggleTurbo))

            // Pill 3: Display Refresh Hz
            if state.hasSwitchableDisplay, let hzText = state.displayLabel {
                let p3Rect = NSRect(x: innerX + (pillW + pillGap) * 2, y: y, width: pillW, height: 30)
                drawRoundedRect(p3Rect, radius: 15, fill: rgb(dark ? 0x242833 : 0xFFFFFF), stroke: borderCol, lineWidth: 0.75)
                drawIconTextCentered(
                    icon: state.hasExternalDisplay ? "display.2" : "display",
                    iconSize: 10.5,
                    text: "\(hzText) ▾",
                    font: .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium),
                    color: textPrimary,
                    in: p3Rect
                )
                hitTargets.append(HitTarget(rect: p3Rect, enabled: true, action: .showDisplayMenu(p3Rect)))
            }
        } else {
            // Tab 2: 资源
            let groupRect = NSRect(x: innerX, y: y, width: innerW, height: 138)
            drawRoundedRect(groupRect, radius: 12, fill: bgCard, stroke: borderCol, lineWidth: 0.75)

            drawResourceRow(
                rect: NSRect(x: innerX, y: y, width: innerW, height: 46),
                icon: "memorychip",
                color: rgb(0xAF52DE),
                title: "内存",
                summary: state.memSummary,
                trailing: state.memPressureText,
                trailingColor: rgb(state.memPressureRGBA),
                progress: state.memFraction,
                trackColor: dividerCol,
                textPrimary: textPrimary,
                textSecondary: textSecondary
            )
            dividerCol.setFill()
            NSRect(x: innerX + 42, y: y + 46, width: innerW - 42, height: 1).fill()
            hitTargets.append(HitTarget(rect: NSRect(x: innerX, y: y, width: innerW, height: 46), enabled: true, action: .openPerformance(.memory)))

            drawResourceRow(
                rect: NSRect(x: innerX, y: y + 46, width: innerW, height: 46),
                icon: "internaldrive.fill",
                color: rgb(0x14B8A6),
                title: "磁盘",
                summary: state.diskSummary,
                trailing: state.diskRateText,
                trailingColor: rgb(0x14B8A6),
                progress: state.diskFraction,
                trackColor: dividerCol,
                textPrimary: textPrimary,
                textSecondary: textSecondary
            )
            dividerCol.setFill()
            NSRect(x: innerX + 42, y: y + 92, width: innerW - 42, height: 1).fill()
            hitTargets.append(HitTarget(rect: NSRect(x: innerX, y: y + 46, width: innerW, height: 46), enabled: true, action: .openPerformance(.disk)))

            drawResourceRow(
                rect: NSRect(x: innerX, y: y + 92, width: innerW, height: 46),
                icon: "network",
                color: rgb(0x5856D6),
                title: "网络",
                summary: state.netIface,
                trailing: state.netRateText,
                trailingColor: rgb(0x5856D6),
                progress: nil,
                trackColor: dividerCol,
                textPrimary: textPrimary,
                textSecondary: textSecondary
            )
            hitTargets.append(HitTarget(rect: NSRect(x: innerX, y: y + 92, width: innerW, height: 46), enabled: true, action: .openPerformance(.network)))
            y += 146

            // Top 3 Processes header
            drawLeftText("实时占用 Top 3", font: .systemFont(ofSize: 11, weight: .semibold), color: textSecondary, in: NSRect(x: innerX, y: y + 2, width: 140, height: 16))
            let allBtnRect = NSRect(x: innerX + innerW - 46, y: y, width: 46, height: 18)
            drawCenteredText("全部 ›", font: .systemFont(ofSize: 11, weight: .medium), color: rgb(0x007AFF), in: allBtnRect)
            hitTargets.append(HitTarget(rect: allBtnRect, enabled: true, action: .openConsole(.processes)))
            y += 24

            let procRows = max(1, state.topProcesses.count)
            let procCardH = CGFloat(procRows * 36)
            let procCard = NSRect(x: innerX, y: y, width: innerW, height: procCardH)
            drawRoundedRect(procCard, radius: 12, fill: bgCard, stroke: borderCol, lineWidth: 0.75)

            if state.topProcesses.isEmpty {
                drawLeftText("正在采样活跃进程...", font: .systemFont(ofSize: 11), color: textSecondary, in: NSRect(x: innerX + 10, y: y + 10, width: innerW - 20, height: 16))
            } else {
                for (idx, proc) in state.topProcesses.enumerated() {
                    let rowY = y + CGFloat(idx * 36)
                    let rowRect = NSRect(x: innerX, y: rowY, width: innerW, height: 36)
                    drawLeftText(proc.name, font: .systemFont(ofSize: 11.5, weight: .medium), color: textPrimary, in: NSRect(x: innerX + 10, y: rowY + 10, width: 148, height: 16))

                    if proc.gpuPct > 0 {
                        let gpuRect = NSRect(x: innerX + 160, y: rowY + 9, width: 48, height: 18)
                        let gpuCol = rgb(0x22C55E)
                        drawRoundedRect(gpuRect, radius: 5, fill: gpuCol.withAlphaComponent(dark ? 0.16 : 0.10), stroke: gpuCol.withAlphaComponent(0.35), lineWidth: 0.6)
                        drawCenteredText("GPU \(proc.gpuPct)%", font: .monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold), color: gpuCol, in: gpuRect)
                    }

                    drawRightText(
                        proc.cpuText,
                        font: .monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
                        color: textPrimary,
                        in: NSRect(x: innerX + innerW - 116, y: rowY + 10, width: 48, height: 16)
                    )
                    drawRightText(
                        proc.memText,
                        font: .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular),
                        color: textSecondary,
                        in: NSRect(x: innerX + innerW - 64, y: rowY + 11, width: 54, height: 15)
                    )
                    if idx < state.topProcesses.count - 1 {
                        dividerCol.setFill()
                        NSRect(x: innerX + 10, y: rowY + 35, width: innerW - 20, height: 1).fill()
                    }
                    hitTargets.append(HitTarget(rect: rowRect, enabled: true, action: .openProcess(proc.pid)))
                }
            }
        }

        // Crisp 1pt frame border inside opaque bounds
        let outerPath = NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5))
        outerPath.lineWidth = 1
        borderCol.setStroke()
        outerPath.stroke()
    }

    // MARK: - Drawing Primitives

    private func rgb(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: alpha
        )
    }

    private func drawRoundedRect(_ rect: NSRect, radius: CGFloat, fill: NSColor, stroke: NSColor? = nil, lineWidth: CGFloat = 0.75) {
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        fill.setFill()
        path.fill()
        if let stroke {
            let inset = lineWidth * 0.5
            let strokePath = NSBezierPath(roundedRect: rect.insetBy(dx: inset, dy: inset), xRadius: max(1, radius - inset), yRadius: max(1, radius - inset))
            strokePath.lineWidth = lineWidth
            stroke.setStroke()
            strokePath.stroke()
        }
    }

    private func drawGradientRoundedRect(_ rect: NSRect, radius: CGFloat, topColor: NSColor, bottomColor: NSColor) {
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        if let gradient = NSGradient(starting: topColor, ending: bottomColor) {
            gradient.draw(in: path, angle: 90)
        } else {
            topColor.setFill()
            path.fill()
        }
    }

    private func drawTelemetryColumn(label: String, value: String, color: NSColor, labelColor: NSColor, rect: NSRect) {
        drawCenteredText(
            label,
            font: .systemFont(ofSize: 10, weight: .semibold),
            color: labelColor,
            in: NSRect(x: rect.minX + 4, y: rect.minY + 9, width: rect.width - 8, height: 14)
        )
        drawCenteredText(
            value,
            font: .monospacedDigitSystemFont(ofSize: 13.5, weight: .semibold),
            color: color,
            in: NSRect(x: rect.minX + 4, y: rect.minY + 26, width: rect.width - 8, height: 20)
        )
    }

    private func drawResourceRow(
        rect: NSRect,
        icon: String,
        color: NSColor,
        title: String,
        summary: String,
        trailing: String,
        trailingColor: NSColor,
        progress: Double?,
        trackColor: NSColor,
        textPrimary: NSColor,
        textSecondary: NSColor
    ) {
        let badge = NSRect(x: rect.minX + 10, y: rect.minY + 11, width: 24, height: 24)
        drawGradientRoundedRect(badge, radius: 6, topColor: color, bottomColor: color.withAlphaComponent(0.84))
        drawSymbol(icon, size: 11.5, color: .white, in: badge)

        drawLeftText(title, font: .systemFont(ofSize: 12, weight: .semibold), color: textPrimary, in: NSRect(x: rect.minX + 42, y: rect.minY + 8, width: 40, height: 16))
        drawLeftText(summary, font: .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular), color: textSecondary, in: NSRect(x: rect.minX + 42, y: rect.minY + 24, width: 132, height: 14))

        drawRightText(trailing, font: .monospacedDigitSystemFont(ofSize: 11, weight: .semibold), color: trailingColor, in: NSRect(x: rect.maxX - 152, y: rect.minY + 8, width: 142, height: 16))

        if let progress {
            let barRect = NSRect(x: rect.maxX - 96, y: rect.minY + 29, width: 86, height: 4)
            drawRoundedRect(barRect, radius: 2, fill: trackColor)
            let clamped = max(0.02, min(1.0, progress))
            let fillW = barRect.width * CGFloat(clamped)
            drawRoundedRect(NSRect(x: barRect.minX, y: barRect.minY, width: fillW, height: 4), radius: 2, fill: trailingColor)
        }
    }

    private func drawSymbol(_ name: String, size: CGFloat, color: NSColor, in rect: NSRect) {
        guard let tinted = TBAppKitTheme.symbolImage(name, pointSize: size, weight: .semibold, color: color) else {
            return
        }
        let s = tinted.size
        let drawRect = NSRect(
            x: rect.midX - s.width / 2.0,
            y: rect.midY - s.height / 2.0,
            width: s.width,
            height: s.height
        )
        tinted.draw(in: drawRect)
    }

    private func drawIconTextCentered(icon: String, iconSize: CGFloat, text: String, font: NSFont, color: NSColor, in rect: NSRect) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
        ]
        let nsText = text as NSString
        let textSize = nsText.size(withAttributes: attrs)
        let tinted = TBAppKitTheme.symbolImage(icon, pointSize: iconSize, weight: .semibold, color: color)
        let iconW = tinted?.size.width ?? 0
        let iconH = tinted?.size.height ?? 0
        let gap: CGFloat = tinted == nil ? 0 : 3.5
        let totalW = iconW + gap + textSize.width
        let startX = rect.midX - totalW / 2.0

        if let tinted {
            tinted.draw(in: NSRect(x: startX, y: rect.midY - iconH / 2.0, width: iconW, height: iconH))
        }
        nsText.draw(at: NSPoint(x: startX + iconW + gap, y: rect.midY - textSize.height / 2.0), withAttributes: attrs)
    }

    private func drawCenteredText(_ text: String, font: NSFont, color: NSColor, in rect: NSRect) {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: style,
        ]
        let h = ceil((text as NSString).size(withAttributes: attrs).height)
        (text as NSString).draw(in: NSRect(x: rect.minX, y: rect.midY - h / 2.0, width: rect.width, height: h), withAttributes: attrs)
    }

    private func drawLeftText(_ text: String, font: NSFont, color: NSColor, in rect: NSRect) {
        let style = NSMutableParagraphStyle()
        style.alignment = .left
        style.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: style,
        ]
        let h = ceil((text as NSString).size(withAttributes: attrs).height)
        (text as NSString).draw(in: NSRect(x: rect.minX, y: rect.midY - h / 2.0, width: rect.width, height: h), withAttributes: attrs)
    }

    private func drawRightText(_ text: String, font: NSFont, color: NSColor, in rect: NSRect) {
        let style = NSMutableParagraphStyle()
        style.alignment = .right
        style.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: style,
        ]
        let h = ceil((text as NSString).size(withAttributes: attrs).height)
        (text as NSString).draw(in: NSRect(x: rect.minX, y: rect.midY - h / 2.0, width: rect.width, height: h), withAttributes: attrs)
    }
}
