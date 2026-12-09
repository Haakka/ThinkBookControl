import AppKit
import SwiftUI

@MainActor
final class HUDPanelController {
    private var panel: NSPanel?
    private var hostingView: NSHostingView<HUDContentView>?
    private var hideWork: DispatchWorkItem?
    private var appearanceMode: AppAppearanceMode = .light

    func applyAppearance(_ mode: AppAppearanceMode) {
        appearanceMode = mode
        panel?.appearance = mode.nsAppearance
        if let hostingView {
            let currentPayload = hostingView.rootView.payload
            hostingView.rootView = HUDContentView(payload: currentPayload, appearanceMode: mode)
        }
    }

    func show(_ payload: HUDPayload) {
        let contentView = HUDContentView(payload: payload, appearanceMode: appearanceMode)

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

            let host = NSHostingView(rootView: contentView)
            newPanel.contentView = host
            self.panel = newPanel
            self.hostingView = host
        } else {
            panel?.appearance = appearanceMode.nsAppearance
            hostingView?.rootView = contentView
        }

        guard let panel, let hostingView else { return }
        hostingView.layoutSubtreeIfNeeded()
        let fitting = hostingView.fittingSize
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

private struct HUDContentView: View {
    let payload: HUDPayload
    let appearanceMode: AppAppearanceMode
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        let isDark = colorScheme == .dark
        HStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(payload.accent.opacity(isDark ? 0.24 : 0.14))
                    .frame(width: 40, height: 40)
                Image(systemName: payload.icon)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(payload.accent)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(payload.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(TBColor.textPrimary(colorScheme))
                        .lineLimit(1)
                    if let badge = payload.badge {
                        TBStatusPill(badge, color: payload.accent, compact: true)
                    }
                }
                Text(payload.subtitle)
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(TBColor.textSecondary(colorScheme))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .frame(minWidth: 260)
        .background(TBColor.card(colorScheme), in: shape)
        .overlay {
            shape.strokeBorder(
                isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.10),
                lineWidth: 1.0
            )
        }
        .preferredColorScheme(appearanceMode.colorScheme)
    }
}
