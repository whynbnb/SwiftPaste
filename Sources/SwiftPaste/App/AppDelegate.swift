import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var menuBar: MenuBarController?
    private let monitor = ClipboardMonitor.shared
    private let hotkey = HotkeyManager.shared

    func applicationDidFinishLaunching(_ notification: Notification) {
        let store = ClipboardStore.shared
        store.bootstrap()
        AppPreferences.shared.bootstrap()
        menuBar = MenuBarController(store: store)
        monitor.start()
        hotkey.onTrigger = { [weak self] in
            Task { @MainActor in
                self?.menuBar?.togglePanel(anchor: .mouseCursor)
            }
        }
        hotkey.applyFromSettings()
    }

    func applicationDidResignActive(_ notification: Notification) {
        menuBar?.handleAppResignActive()
    }

    func applicationWillTerminate(_ notification: Notification) {
        monitor.stop()
        hotkey.unregister()
    }
}
