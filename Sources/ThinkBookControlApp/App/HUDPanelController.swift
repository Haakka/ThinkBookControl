import AppKit

@MainActor
final class HUDPanelController {
    private var panel: NSPanel?
    private var hudView: HUDContentNSView?
    private var hideWork: DispatchWorkItem?
    private var appearanceMode: AppAppearanceMode = .light

    func applyAppearance(_ mode: AppAppearanceMode) {
        appearanceMode = mode
        panel?.appearance = mode.nsAppearance
        hudView?.needsDisplay = true
    }

    func show(_ payload: HUDPayload) {
        if panel == nil {
            let newPanel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 320, height: 74),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            newPanel.isFloatingPanel = true
            newPanel.level = .statusBar
            newPanel.isOpaque = false
            newPanel.backgroundColor = .clear
            newPanel.hasShadow = true
            newPanel.ignoresMouseEvents = true
            newPanel.hidesOnDeactivate = false
            newPanel.appearance = appearanceMode.nsAppearance
            newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]

            let content = HUDContentNSView()
            newPanel.contentView = content
            self.panel = newPanel
            self.hudView = content
        } else {
            panel?.appearance = appearanceMode.nsAppearance
        }

        guard let panel, let hudView else { return }
        hudView.update(payload: payload)
        hudView.layoutSubtreeIfNeeded()
        let fitting = hudView.fittingSize
        let width = max(260, min(460, fitting.width))
        let height = max(66, fitting.height)

        let screen = targetScreen()
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = NSPoint(
            x: visible.midX - width / 2,
            y: visible.minY + 92
        )
        panel.setFrame(NSRect(origin: origin, size: NSSize(width: width, height: height)), display: true)

        hideWork?.cancel()
        panel.alphaValue = 0
        panel.orderFrontRegardless()

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }

        let work = DispatchWorkItem { [weak self] in
            self?.fadeOut()
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: work)
    }

    private func fadeOut() {
        guard let panel else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.25
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak panel] in
            Task { @MainActor in
                if let panel, panel.alphaValue <= 0.01 {
                    panel.orderOut(nil)
                }
            }
        })
    }

    private func targetScreen() -> NSScreen? {
        let mouseLocation = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }
}

private final class HUDContentNSView: NSView {
    private let iconBadge = NSView()
    private let iconImageView = NSImageView()
    private let titleLabel = TBAppKitTheme.makeLabel("", font: NSFont.systemFont(ofSize: 14, weight: .semibold))
    private let badgePill = TBStatusPillView()
    private let subtitleLabel = TBAppKitTheme.makeLabel("", font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium), color: TBAppKitColor.textSecondary)
    private var accentColor: NSColor = TBAppKitColor.cpuAccent
    private var iconName: String = "gauge"

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 18
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1.0

        iconBadge.translatesAutoresizingMaskIntoConstraints = false
        iconBadge.wantsLayer = true
        iconBadge.layer?.cornerRadius = 20

        iconImageView.translatesAutoresizingMaskIntoConstraints = false
        iconImageView.imageScaling = .scaleProportionallyDown
        iconBadge.addSubview(iconImageView)

        let titleRow = NSStackView(views: [titleLabel, badgePill])
        titleRow.orientation = .horizontal
        titleRow.alignment = .centerY
        titleRow.spacing = 7

        let textStack = NSStackView(views: [titleRow, subtitleLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 3

        let root = NSStackView(views: [iconBadge, textStack])
        root.orientation = .horizontal
        root.alignment = .centerY
        root.spacing = 14
        root.translatesAutoresizingMaskIntoConstraints = false
        addSubview(root)

        NSLayoutConstraint.activate([
            iconBadge.widthAnchor.constraint(equalToConstant: 40),
            iconBadge.heightAnchor.constraint(equalToConstant: 40),
            iconImageView.centerXAnchor.constraint(equalTo: iconBadge.centerXAnchor),
            iconImageView.centerYAnchor.constraint(equalTo: iconBadge.centerYAnchor),
            root.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            root.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            root.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            root.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(payload: HUDPayload) {
        iconName = payload.icon
        accentColor = payload.nsAccent
        titleLabel.stringValue = payload.title
        subtitleLabel.stringValue = payload.subtitle
        if let badge = payload.badge {
            badgePill.isHidden = false
            badgePill.update(text: badge, color: accentColor)
        } else {
            badgePill.isHidden = true
        }
        refreshColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColors()
    }

    private func refreshColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            layer?.backgroundColor = TBAppKitColor.card.cgColor
            layer?.borderColor = (isDark ? NSColor.white.withAlphaComponent(0.14) : NSColor.black.withAlphaComponent(0.10)).cgColor
            iconBadge.layer?.backgroundColor = accentColor.withAlphaComponent(isDark ? 0.24 : 0.14).cgColor
            iconImageView.image = TBAppKitTheme.symbolImage(iconName, pointSize: 18, weight: .semibold, color: accentColor)
        }
    }
}
