import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var store: ControlCenterStore?
    private var statusItemController: UnifiedStatusItemController?
    private var mainWindowController: MainWindowController?
    private var hudController: HUDPanelController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        let store = ControlCenterStore()
        let hudController = HUDPanelController()
        let statusItemController = UnifiedStatusItemController(store: store)

        store.onOpenMainConsole = { [weak self] in
            self?.openMainConsole()
        }

        store.onShowHUD = { [weak hudController] payload in
            hudController?.show(payload)
        }

        store.onQuitApp = {
            NSApp.terminate(nil)
        }

        store.onStatusBarNeedsRefresh = { [weak statusItemController] in
            statusItemController?.refresh()
        }

        store.onAppearanceChanged = { [weak self, weak statusItemController, weak hudController] mode in
            self?.mainWindowController?.applyAppearance(mode)
            statusItemController?.applyAppearance(mode)
            hudController?.applyAppearance(mode)
        }

        let initialMode = store.preferences.appearanceMode
        statusItemController.applyAppearance(initialMode)
        hudController.applyAppearance(initialMode)

        self.store = store
        self.hudController = hudController
        self.statusItemController = statusItemController

        store.start()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            openMainConsole()
        } else {
            mainWindowController?.showAndActivate()
        }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let store else { return .terminateNow }
        Task {
            await store.stop()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func openMainConsole() {
        statusItemController?.closePopover()
        if let existing = mainWindowController {
            existing.showAndActivate()
            return
        }
        guard let store else { return }
        let controller = MainWindowController(store: store) { [weak self] in
            Task { @MainActor [weak self] in
                self?.mainWindowController = nil
                self?.statusItemController?.refresh()
            }
        }
        self.mainWindowController = controller
        controller.showAndActivate()
    }
}
