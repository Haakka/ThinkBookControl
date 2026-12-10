import AppKit

@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate {
    private let store: ControlCenterStore
    private let onCloseCallback: () -> Void

    init(store: ControlCenterStore, onClose: @escaping () -> Void) {
        self.store = store
        self.onCloseCallback = onClose

        let rootController = MainConsoleViewController(store: store)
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
        window.contentViewController = rootController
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
        let wasAccessory = NSApp.activationPolicy() != .regular
        if wasAccessory {
            NSApp.setActivationPolicy(.regular)
        }
        applyAppearance(store.preferences.appearanceMode)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if wasAccessory {
            DispatchQueue.main.async { [weak self] in
                NSApp.activate(ignoringOtherApps: true)
                self?.window?.makeKeyAndOrderFront(nil)
            }
        }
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
        window?.contentViewController = nil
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
