import AppKit
import SwiftUI

@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate {
    private let store: ControlCenterStore
    private let onCloseCallback: () -> Void

    init(store: ControlCenterStore, onClose: @escaping () -> Void) {
        self.store = store
        self.onCloseCallback = onClose

        let rootView = MainConsoleView(store: store)
        let hostingController = NSHostingController(rootView: rootView)
        // The window owns its size. Scrolling and telemetry must not trigger ideal-size measurements.
        hostingController.sizingOptions = []

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1160, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "ThinkBook Control"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isOpaque = true
        window.isMovableByWindowBackground = false
        window.minSize = NSSize(width: 960, height: 660)
        window.isReleasedWhenClosed = false
        window.contentViewController = hostingController
        window.appearance = store.preferences.appearanceMode.nsAppearance
        window.backgroundColor = TBColor.canvasNSColor(for: store.preferences.appearanceMode)
        window.center()
        window.setFrameAutosaveName("ThinkBookMainConsole")

        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyAppearance(_ mode: AppAppearanceMode) {
        guard let window else { return }
        window.appearance = mode.nsAppearance
        window.backgroundColor = TBColor.canvasNSColor(for: mode)
    }

    func showAndActivate() {
        NSApp.setActivationPolicy(.regular)
        applyAppearance(store.preferences.appearanceMode)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        store.setMainConsoleVisible(true)
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        updateVisibility()
    }

    func windowDidMiniaturize(_ notification: Notification) {
        store.setMainConsoleVisible(false)
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        updateVisibility()
    }

    func windowWillClose(_ notification: Notification) {
        store.setMainConsoleVisible(false)
        NSApp.setActivationPolicy(.accessory)
        onCloseCallback()
    }

    private func updateVisibility() {
        guard let window else {
            store.setMainConsoleVisible(false)
            return
        }
        let visible = window.isVisible
            && !window.isMiniaturized
            && window.occlusionState.contains(.visible)
        store.setMainConsoleVisible(visible)
    }
}
