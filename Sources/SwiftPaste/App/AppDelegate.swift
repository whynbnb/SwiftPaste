import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var menuBar: MenuBarController?
    private let monitor = ClipboardMonitor.shared
    private let hotkey = HotkeyManager.shared

    func applicationDidFinishLaunching(_ notification: Notification) {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        AppLog.shared.log("launched v\(version) pid=\(ProcessInfo.processInfo.processIdentifier)")
        let store = ClipboardStore.shared
        store.bootstrap()
        SnippetStore.shared.bootstrap()
        AppPreferences.shared.bootstrap()
        BackupScheduler.shared.start()
        menuBar = MenuBarController(store: store)
        monitor.start()
        hotkey.onTrigger = { [weak self] in
            AppLog.shared.log("hotkey triggered")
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
        ClipboardStore.shared.prepareForTermination()
    }
}
