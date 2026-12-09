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
        let mainWindowController = MainWindowController(store: store) { [weak statusItemController] in
            statusItemController?.refresh()
        }

        store.onOpenMainConsole = { [weak statusItemController, weak mainWindowController] in
            statusItemController?.closePopover()
            mainWindowController?.showAndActivate()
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

        store.onAppearanceChanged = { [weak mainWindowController, weak statusItemController, weak hudController] mode in
            mainWindowController?.applyAppearance(mode)
            statusItemController?.applyAppearance(mode)
            hudController?.applyAppearance(mode)
        }

        let initialMode = store.preferences.appearanceMode
        mainWindowController.applyAppearance(initialMode)
        statusItemController.applyAppearance(initialMode)
        hudController.applyAppearance(initialMode)

        self.store = store
        self.hudController = hudController
        self.statusItemController = statusItemController
        self.mainWindowController = mainWindowController

        store.start()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            mainWindowController?.showAndActivate()
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        store?.stop(waitForHistoryFlush: true)
    }
}
