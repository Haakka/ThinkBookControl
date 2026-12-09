import AppKit
import ThinkBookAppCore
import ThinkBookShared

@MainActor
final class UnifiedStatusItemController: NSObject, NSMenuDelegate {
    private struct RenderKey: Equatable {
        let moduleOrder: [UnifiedMenuBarModule]
        let enabledModules: Set<UnifiedMenuBarModule>
        let symbolName: String?
        let symbolTintKind: Int // 0 = normal primary ink, 1 = orange, 2 = red
        let thermalPowerText: String
        let frameRateText: String?
        let memoryPct: Int
        let diskPct: Int
        let uploadText: String
        let downloadText: String
        let uploadActive: Bool
        let downloadActive: Bool
        let fallbackTitle: String
        let isDarkBar: Bool
    }

    private let store: ControlCenterStore
    private let statusItem: NSStatusItem
    private var panel: NSPanel?
    private var cardController: NativeMenuBarCardViewController?
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var localKeyMonitor: Any?
    private var lastRenderKey: RenderKey?
    private var lastToolTip: String?
    private var isPopoverShown = false
    private let popoverWidth: CGFloat = NativeMenuBarCardViewController.cardWidth

    init(store: ControlCenterStore) {
        self.store = store
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        configureButton()
        refresh()
    }

    deinit {
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
        }
        if let localMouseMonitor {
            NSEvent.removeMonitor(localMouseMonitor)
        }
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
        }
    }

    func refresh() {
        guard let button = statusItem.button else { return }

        let prefs = store.preferences.menuBar
        let unified = store.preferences.unifiedMenuBar
        let appearance = ThinkBookTheme.appearance(for: store.activeProfile)
        let coop = store.cooperativeStatus
        let health = store.daemonHealth

        let showHealthAlertIcon = prefs.showHealthAlert && store.hasHealthWarning
        let isSevereFault = health.grade == .faulted
            || store.snapshot.thermalFuseActive
            || store.snapshot.faultLatched != nil

        let iconEnabled = unified.enabledModules.contains(.modeIcon) || showHealthAlertIcon
        let symbolName: String? = if iconEnabled {
            if showHealthAlertIcon {
                isSevereFault ? "exclamationmark.triangle.fill" : "exclamationmark.shield.fill"
            } else if store.snapshot.turboBlast != nil {
                "wind"
            } else {
                appearance.icon
            }
        } else {
            nil
        }
        let symbolTintKind: Int = showHealthAlertIcon ? (isSevereFault ? 2 : 1) : 0

        let thermalPowerText = unified.enabledModules.contains(.thermalPower)
            ? store.menuBarThermalPowerText
            : ""

        let frameRateText: String? = unified.enabledModules.contains(.frameRate)
            ? store.frameRateState.formattedMenuBarText(mode: prefs.frameRateMode, displayState: store.displayState)
            : nil

        let sys = store.systemResources
        let memEnabled = unified.enabledModules.contains(.memoryBar)
        let diskEnabled = unified.enabledModules.contains(.diskBar)
        let netEnabled = unified.enabledModules.contains(.networkSpeed)
        let memPct = memEnabled ? sys.memory.usedPercentInt : 0
        let diskPct = diskEnabled ? sys.disk.usedPercentInt : 0
        let upText = netEnabled ? SystemResourceFormatter.rate(sys.network.uploadBytesPerSec, compactZero: true) : ""
        let downText = netEnabled ? SystemResourceFormatter.rate(sys.network.downloadBytesPerSec, compactZero: true) : ""
        let upActive = netEnabled && sys.network.uploadBytesPerSec >= 1_000
        let downActive = netEnabled && sys.network.downloadBytesPerSec >= 1_000

        let hasAnyVisibleContent = symbolName != nil
            || !thermalPowerText.isEmpty
            || (frameRateText != nil && !(frameRateText?.isEmpty ?? true))
            || unified.enabledModules.contains(.memoryBar)
            || unified.enabledModules.contains(.diskBar)
            || unified.enabledModules.contains(.networkSpeed)

        let fallbackTitle = hasAnyVisibleContent ? "" : appearance.title
        let isDarkBar = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua

        var tooltipParts = ["ThinkBook Control — \(appearance.title) (\(store.connectionState.label))"]
        if let sysW = store.batterySystemWatts {
            tooltipParts.append("整机 \(Int(sysW.rounded()))W")
        } else if let cpuW = store.snapshot.cpuPackagePowerW, let gpuW = store.snapshot.gpuPowerW {
            tooltipParts.append("CPU+GPU \(Int((cpuW + gpuW).rounded()))W")
        }
        if let fpsSummary = store.frameRateState.tooltipSummary(mode: prefs.frameRateMode, displayState: store.displayState) {
            tooltipParts.append(fpsSummary)
        }
        if unified.needsSystemResourceMonitor {
            tooltipParts.append("内存 \(sys.memory.usedPercentInt)% · 磁盘 \(sys.disk.usedPercentInt)% · ↓\(SystemResourceFormatter.rate(sys.network.downloadBytesPerSec, compactZero: true)) ↑\(SystemResourceFormatter.rate(sys.network.uploadBytesPerSec, compactZero: true))")
        }
        if coop.enabled {
            tooltipParts.append("协作：\(coop.policy.displayName) · \(coop.regime.displayName)")
        }
        if store.hasHealthWarning {
            tooltipParts.append("状态：\(ThinkBookTheme.healthGradeTitle(health.grade))")
        }
        let toolTip = tooltipParts.joined(separator: " · ")
        if toolTip != lastToolTip {
            lastToolTip = toolTip
            button.toolTip = toolTip
        }

        if isPopoverShown {
            cardController?.update(from: store)
        }

        let key = RenderKey(
            moduleOrder: unified.moduleOrder,
            enabledModules: unified.enabledModules,
            symbolName: symbolName,
            symbolTintKind: symbolTintKind,
            thermalPowerText: thermalPowerText,
            frameRateText: frameRateText,
            memoryPct: memPct,
            diskPct: diskPct,
            uploadText: upText,
            downloadText: downText,
            uploadActive: upActive,
            downloadActive: downActive,
            fallbackTitle: fallbackTitle,
            isDarkBar: isDarkBar
        )
        guard key != lastRenderKey else { return }
        lastRenderKey = key

        button.image = renderStatusImage(key: key)
        button.imagePosition = .imageOnly
        button.title = ""
    }

    func closePopover() {
        guard isPopoverShown else { return }
        isPopoverShown = false
        removeMonitors()
        cardController?.stopCountdownTimer()
        panel?.orderOut(nil)
        panel?.contentViewController = nil
        cardController = nil
        store.setPopoverOpen(false)
    }

    func applyAppearance(_ mode: AppAppearanceMode) {
        panel?.appearance = mode.nsAppearance
        panel?.backgroundColor = TBColor.popoverCanvasNSColor(for: mode)
        lastRenderKey = nil
        refresh()
    }

    // MARK: - Setup

    private func configureButton() {
        guard let button = statusItem.button else { return }
        button.target = self
        button.action = #selector(handleStatusItemClick(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    @objc private func handleStatusItemClick(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let isRightClick = event?.type == .rightMouseUp
            || (event?.modifierFlags.contains(.control) == true)

        if isRightClick {
            closePopover()
            showQuickMenu(from: sender)
        } else {
            togglePopover(from: sender)
        }
    }

    private func togglePopover(from button: NSStatusBarButton) {
        if isPopoverShown {
            closePopover()
        } else {
            openPopover(from: button)
        }
    }

    private func openPopover(from button: NSStatusBarButton) {
        store.setPopoverOpen(true)
        refresh()

        let popoverPanel = ensurePanel()
        popoverPanel.appearance = store.preferences.appearanceMode.nsAppearance
        popoverPanel.backgroundColor = TBColor.popoverCanvasNSColor(for: store.preferences.appearanceMode)

        let controller = NativeMenuBarCardViewController(store: store) { [weak self] _ in
            self?.repositionPanelKeepingTopEdge(relativeTo: button)
        }
        popoverPanel.contentViewController = controller
        self.cardController = controller
        controller.update(from: store)

        let size = NSSize(width: popoverWidth, height: controller.preferredHeight)
        positionPanel(popoverPanel, relativeTo: button, contentSize: size)

        popoverPanel.alphaValue = 1
        popoverPanel.orderFrontRegardless()
        isPopoverShown = true
        installMonitors()
    }

    private func ensurePanel() -> NSPanel {
        if let panel {
            return panel
        }
        let newPanel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: popoverWidth, height: 223),
            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        newPanel.titleVisibility = .hidden
        newPanel.titlebarAppearsTransparent = true
        newPanel.isMovable = false
        newPanel.isMovableByWindowBackground = false
        newPanel.standardWindowButton(.closeButton)?.isHidden = true
        newPanel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        newPanel.standardWindowButton(.zoomButton)?.isHidden = true
        newPanel.isFloatingPanel = true
        newPanel.level = .popUpMenu
        newPanel.isOpaque = true
        newPanel.backgroundColor = TBColor.popoverCanvasNSColor(for: store.preferences.appearanceMode)
        newPanel.hasShadow = false
        newPanel.hidesOnDeactivate = false
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        newPanel.appearance = store.preferences.appearanceMode.nsAppearance
        self.panel = newPanel
        return newPanel
    }

    private func repositionPanelKeepingTopEdge(relativeTo button: NSStatusBarButton) {
        guard isPopoverShown, let panel, let controller = cardController else { return }
        let size = NSSize(width: popoverWidth, height: controller.preferredHeight)
        positionPanel(panel, relativeTo: button, contentSize: size)
    }

    private func positionPanel(_ panel: NSPanel, relativeTo button: NSStatusBarButton, contentSize: NSSize) {
        guard let buttonWindow = button.window else { return }
        let buttonInWindow = button.convert(button.bounds, to: nil)
        let buttonOnScreen = buttonWindow.convertToScreen(buttonInWindow)
        let screen = buttonWindow.screen ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        var x = buttonOnScreen.midX - contentSize.width / 2.0
        x = max(visible.minX + 8, min(x, visible.maxX - contentSize.width - 8))
        let y = min(visible.maxY - contentSize.height - 4, buttonOnScreen.minY - contentSize.height - 6)

        let target = NSRect(x: round(x), y: round(y), width: contentSize.width, height: contentSize.height)
        if panel.frame != target {
            panel.setFrame(target, display: true)
        }
    }

    private func installMonitors() {
        removeMonitors()
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.closePopover()
            }
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            guard let self, self.isPopoverShown else { return event }
            if event.window != self.panel, event.window != self.statusItem.button?.window {
                self.closePopover()
            }
            return event
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isPopoverShown else { return event }
            if event.keyCode == 53 { // Esc
                self.closePopover()
                return nil
            }
            return event
        }
    }

    private func removeMonitors() {
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
            self.globalMouseMonitor = nil
        }
        if let localMouseMonitor {
            NSEvent.removeMonitor(localMouseMonitor)
            self.localMouseMonitor = nil
        }
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
    }

    // MARK: - Unified Retina Vector Rendering

    private func renderStatusImage(key: RenderKey) -> NSImage {
        let height: CGFloat = 22
        let primaryInk: NSColor = key.isDarkBar ? .white : NSColor(white: 0.12, alpha: 1.0)
        let secondaryInk: NSColor = key.isDarkBar
            ? NSColor.white.withAlphaComponent(0.75)
            : NSColor(white: 0.25, alpha: 0.85)
        let textFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        let fpsFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        let netFont = NSFont.monospacedSystemFont(ofSize: 8.5, weight: .medium)

        let textAttrs: [NSAttributedString.Key: Any] = [
            .font: textFont,
            .foregroundColor: primaryInk,
        ]
        let fpsAttrs: [NSAttributedString.Key: Any] = [
            .font: fpsFont,
            .foregroundColor: secondaryInk,
        ]
        let netParagraph = NSMutableParagraphStyle()
        netParagraph.alignment = .right
        netParagraph.lineBreakMode = .byClipping
        let netAttrs: [NSAttributedString.Key: Any] = [
            .font: netFont,
            .foregroundColor: primaryInk,
            .paragraphStyle: netParagraph,
        ]

        enum Segment {
            case icon(NSImage, CGFloat)
            case text(String, [NSAttributedString.Key: Any], CGFloat)
            case bar(Int, NSColor)
            case netSpeed
        }

        var segments: [Segment] = []
        let barW: CGFloat = 8.5
        let barH: CGFloat = 14.0
        let dotColW: CGFloat = 6.5
        let speedColW: CGFloat = 44.0

        for module in key.moduleOrder {
            switch module {
            case .modeIcon:
                if let symbolName = key.symbolName,
                   let baseSymbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: "ThinkBook Control")?
                    .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)) {
                    let tint: NSColor = switch key.symbolTintKind {
                    case 2: .systemRed
                    case 1: .systemOrange
                    default: primaryInk
                    }
                    let tinted = baseSymbol.tinted(with: tint)
                    segments.append(.icon(tinted, max(14, ceil(tinted.size.width))))
                }
            case .thermalPower:
                if key.enabledModules.contains(.thermalPower), !key.thermalPowerText.isEmpty {
                    let w = ceil((key.thermalPowerText as NSString).size(withAttributes: textAttrs).width)
                    segments.append(.text(key.thermalPowerText, textAttrs, w))
                }
            case .frameRate:
                if key.enabledModules.contains(.frameRate), let fps = key.frameRateText, !fps.isEmpty {
                    let w = ceil((fps as NSString).size(withAttributes: fpsAttrs).width)
                    segments.append(.text(fps, fpsAttrs, w))
                }
            case .memoryBar:
                if key.enabledModules.contains(.memoryBar) {
                    let color: NSColor = key.memoryPct >= 88
                        ? TBColor.nsRGB(239, 68, 68)
                        : (key.memoryPct >= 75
                            ? TBColor.nsRGB(245, 158, 11)
                            : (key.isDarkBar ? TBColor.nsRGB(162, 123, 255) : TBColor.nsRGB(124, 77, 255)))
                    segments.append(.bar(key.memoryPct, color))
                }
            case .diskBar:
                if key.enabledModules.contains(.diskBar) {
                    let color: NSColor = key.diskPct >= 92
                        ? TBColor.nsRGB(239, 68, 68)
                        : (key.isDarkBar ? TBColor.nsRGB(255, 184, 48) : TBColor.nsRGB(245, 158, 11))
                    segments.append(.bar(key.diskPct, color))
                }
            case .networkSpeed:
                if key.enabledModules.contains(.networkSpeed) {
                    segments.append(.netSpeed)
                }
            }
        }

        if segments.isEmpty && !key.fallbackTitle.isEmpty {
            let w = ceil((key.fallbackTitle as NSString).size(withAttributes: textAttrs).width)
            segments.append(.text(key.fallbackTitle, textAttrs, w))
        }

        let gap: CGFloat = 6.0
        var totalWidth: CGFloat = 3.0
        for (idx, segment) in segments.enumerated() {
            if idx > 0 { totalWidth += gap }
            switch segment {
            case .icon(_, let w): totalWidth += w
            case .text(_, _, let w): totalWidth += w
            case .bar: totalWidth += barW
            case .netSpeed: totalWidth += dotColW + 2.5 + speedColW
            }
        }
        totalWidth += 3.0

        let image = NSImage(size: NSSize(width: max(20, ceil(totalWidth)), height: height), flipped: false) { rect in
            let barTrackFill: NSColor = key.isDarkBar
                ? NSColor.white.withAlphaComponent(0.16)
                : NSColor.black.withAlphaComponent(0.08)
            let barBorder: NSColor = key.isDarkBar
                ? NSColor.white.withAlphaComponent(0.55)
                : NSColor.black.withAlphaComponent(0.32)

            var x: CGFloat = 3.0
            for (idx, segment) in segments.enumerated() {
                if idx > 0 { x += gap }
                switch segment {
                case .icon(let iconImage, let w):
                    let sz = iconImage.size
                    let drawRect = NSRect(
                        x: x + (w - sz.width) * 0.5,
                        y: (rect.height - sz.height) * 0.5,
                        width: sz.width,
                        height: sz.height
                    )
                    iconImage.draw(in: drawRect)
                    x += w

                case .text(let str, let attrs, let w):
                    let strSize = (str as NSString).size(withAttributes: attrs)
                    let drawRect = NSRect(
                        x: x,
                        y: floor((rect.height - strSize.height) * 0.5),
                        width: w + 1,
                        height: strSize.height
                    )
                    (str as NSString).draw(in: drawRect, withAttributes: attrs)
                    x += w

                case .bar(let percent, let fillColor):
                    let barY = (rect.height - barH) * 0.5
                    let barRect = NSRect(x: x, y: barY, width: barW, height: barH)
                    let outerPath = NSBezierPath(roundedRect: barRect, xRadius: 2.5, yRadius: 2.5)
                    barTrackFill.setFill()
                    outerPath.fill()

                    let innerRect = barRect.insetBy(dx: 1.0, dy: 1.0)
                    let clamped = CGFloat(min(100, max(0, percent))) / 100.0
                    if clamped > 0.01 {
                        let fillH = max(1.8, innerRect.height * clamped)
                        let fillRect = NSRect(x: innerRect.minX, y: innerRect.minY, width: innerRect.width, height: fillH)
                        NSGraphicsContext.saveGraphicsState()
                        NSBezierPath(roundedRect: innerRect, xRadius: 1.6, yRadius: 1.6).addClip()
                        fillColor.setFill()
                        NSBezierPath(rect: fillRect).fill()
                        NSGraphicsContext.restoreGraphicsState()
                    }
                    barBorder.setStroke()
                    outerPath.lineWidth = 0.85
                    outerPath.stroke()
                    x += barW

                case .netSpeed:
                    let dotSize: CGFloat = 4.6
                    let dotX = x + (dotColW - dotSize) * 0.5
                    let upDot = NSRect(x: dotX, y: rect.midY + 1.5, width: dotSize, height: dotSize)
                    let downDot = NSRect(x: dotX, y: rect.midY - 1.5 - dotSize, width: dotSize, height: dotSize)

                    let upColor = TBColor.nsRGB(14, 165, 233).withAlphaComponent(key.uploadActive ? 1.0 : 0.48)
                    let downColor = TBColor.nsRGB(16, 185, 129).withAlphaComponent(key.downloadActive ? 1.0 : 0.48)
                    upColor.setFill()
                    NSBezierPath(ovalIn: upDot).fill()
                    downColor.setFill()
                    NSBezierPath(ovalIn: downDot).fill()

                    x += dotColW + 2.5
                    let upRect = NSRect(x: x, y: rect.midY - 0.2, width: speedColW, height: 10.5)
                    let downRect = NSRect(x: x, y: rect.midY - 10.1, width: speedColW, height: 10.5)
                    (key.uploadText as NSString).draw(in: upRect, withAttributes: netAttrs)
                    (key.downloadText as NSString).draw(in: downRect, withAttributes: netAttrs)
                    x += speedColW
                }
            }
            return true
        }
        image.isTemplate = false
        return image
    }

    // MARK: - Right-Click Context NSMenu

    private func showQuickMenu(from button: NSStatusBarButton) {
        let menu = buildContextMenu()
        menu.delegate = self
        statusItem.menu = menu
        button.performClick(nil)
    }

    func menuDidClose(_ menu: NSMenu) {
        statusItem.menu = nil
    }

    private func buildContextMenu() -> NSMenu {
        let menu = NSMenu()
        let snap = store.snapshot
        let cpuPowerTag = snap.cpuPackagePowerW.map { " \(Int($0.rounded()))W" } ?? ""
        let gpuPowerTag = snap.gpuPowerW.map { " \(Int($0.rounded()))W" } ?? ""
        let cpuFanIdx = store.activeProfile.smoothing.cpuFanIndex
        let cpuRPM = cpuFanIdx == 0 ? snap.fan1RPM : snap.fan2RPM
        let gpuRPM = cpuFanIdx == 0 ? snap.fan2RPM : snap.fan1RPM

        let header = NSMenuItem(
            title: "CPU \(ThinkBookTheme.tempString(snap.ecCpuC))\(cpuPowerTag) · GPU \(ThinkBookTheme.tempString(snap.effectiveGpuC))\(gpuPowerTag) · 风扇 C \(ThinkBookTheme.compactRPM(cpuRPM)) / G \(ThinkBookTheme.compactRPM(gpuRPM))",
            action: nil,
            keyEquivalent: ""
        )
        header.isEnabled = false
        menu.addItem(header)

        if snap.faultLatched != nil {
            let clearFaultItem = NSMenuItem(
                title: "解除风扇故障锁死",
                action: #selector(clearFaultLatchMenuItem),
                keyEquivalent: ""
            )
            clearFaultItem.target = self
            clearFaultItem.isEnabled = store.isConnected
            menu.addItem(clearFaultItem)
        }

        menu.addItem(.separator())

        for profile in store.profiles {
            let appearance = ThinkBookTheme.appearance(for: profile)
            let item = NSMenuItem(
                title: "\(appearance.title) (\(ThinkBookTheme.powerSpecSummary(for: profile)))",
                action: #selector(selectProfileMenuItem(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = profile.id
            item.state = (profile.id == store.snapshot.profileID) ? .on : .off
            item.isEnabled = store.isConnected
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let coop = store.cooperativeStatus
        let coopItem = NSMenuItem(
            title: coop.enabled ? "CPU+GPU 协作（\(coop.regime.displayName)）" : "开启 CPU+GPU 协作",
            action: #selector(toggleCooperativeMenuItem),
            keyEquivalent: ""
        )
        coopItem.target = self
        coopItem.state = coop.enabled ? .on : .off
        coopItem.isEnabled = store.isConnected
            && store.snapshot.autoCoProbe.status != .running
            && store.snapshot.trialMode == nil
        menu.addItem(coopItem)

        let isTurbo = store.snapshot.turboBlast != nil
        let turboItem = NSMenuItem(
            title: isTurbo ? "取消一键强冷" : "一键强冷 60s (5500 RPM)",
            action: #selector(toggleTurboMenuItem),
            keyEquivalent: ""
        )
        turboItem.target = self
        turboItem.isEnabled = store.isConnected && !store.activeProfile.isFactoryAuto
        menu.addItem(turboItem)

        let switchableDisplays = store.displayState.displays.filter { !$0.distinctRatesHz.isEmpty }
        if !switchableDisplays.isEmpty {
            let rateMenu = NSMenu()
            for (idx, display) in switchableDisplays.enumerated() {
                if switchableDisplays.count > 1 {
                    if idx > 0 { rateMenu.addItem(.separator()) }
                    let labelItem = NSMenuItem(
                        title: "\(display.shortName) · \(display.resolutionLabel) (\(ThinkBookTheme.plainInt(display.roundedHz)) Hz)",
                        action: nil,
                        keyEquivalent: ""
                    )
                    labelItem.isEnabled = false
                    rateMenu.addItem(labelItem)
                }
                for hz in display.distinctRatesHz {
                    let rateItem = NSMenuItem(
                        title: "\(ThinkBookTheme.plainInt(hz)) Hz",
                        action: #selector(selectRefreshRateMenuItem(_:)),
                        keyEquivalent: ""
                    )
                    rateItem.target = self
                    rateItem.tag = hz
                    rateItem.representedObject = NSNumber(value: display.id)
                    rateItem.state = (hz == display.roundedHz) ? .on : .off
                    rateMenu.addItem(rateItem)
                }
            }
            let summaryHz = store.displayState.parallelHzString ?? "\(ThinkBookTheme.plainInt(store.displayState.currentRoundedHz))Hz"
            let rateParent = NSMenuItem(title: "屏幕刷新率 (\(summaryHz))", action: nil, keyEquivalent: "")
            rateParent.submenu = rateMenu
            menu.addItem(rateParent)
        }

        if !store.activeProfile.isFactoryAuto && store.isConnected {
            let releaseItem = NSMenuItem(
                title: "一键还权 EC（原厂托管）",
                action: #selector(releaseAutoECMenuItem),
                keyEquivalent: ""
            )
            releaseItem.target = self
            menu.addItem(releaseItem)
        }

        menu.addItem(.separator())

        let openItem = NSMenuItem(title: "打开主控制台…", action: #selector(openConsoleMenuItem), keyEquivalent: ",")
        openItem.target = self
        menu.addItem(openItem)

        let quitItem = NSMenuItem(title: "退出 ThinkBook Control", action: #selector(quitMenuItem), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        return menu
    }

    @objc private func selectProfileMenuItem(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        store.selectProfile(id, triggerHUD: true)
    }

    @objc private func toggleCooperativeMenuItem() {
        store.toggleCooperativeMode(triggerHUD: true)
    }

    @objc private func clearFaultLatchMenuItem() {
        store.clearFaultLatch(triggerHUD: true)
    }

    @objc private func toggleTurboMenuItem() {
        if store.snapshot.turboBlast != nil {
            store.cancelTurboBlast(triggerHUD: true)
        } else {
            store.triggerTurboBlast(seconds: TurboBlastState.defaultDuration, triggerHUD: true)
        }
    }

    @objc private func selectRefreshRateMenuItem(_ sender: NSMenuItem) {
        let displayID = (sender.representedObject as? NSNumber).map { CGDirectDisplayID($0.uint32Value) }
        store.setDisplayRefreshRate(hz: sender.tag, displayID: displayID, showHUD: true)
    }

    @objc private func releaseAutoECMenuItem() {
        store.releaseAutoEC()
    }

    @objc private func openConsoleMenuItem() {
        store.openMainConsole()
    }

    @objc private func quitMenuItem() {
        store.quitApp()
    }
}

private extension NSImage {
    func tinted(with color: NSColor) -> NSImage {
        let img = NSImage(size: size, flipped: false) { rect in
            self.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        img.isTemplate = false
        return img
    }
}
