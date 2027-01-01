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
        // Snippets load first so safety backups created by launch cleanup or
        // expiry handling include the current snippet list.
        SnippetStore.shared.bootstrap()
        store.bootstrap()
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
        hotkey.onSnippetTrigger = { id in
            guard let snippet = SnippetStore.shared.snippets.first(where: { $0.id == id }) else { return }
            let clipboard = NSPasteboard.general.string(forType: .string)
            ClipboardStore.shared.copyText(
                SnippetTemplate.expand(snippet.content, clipboard: clipboard)
            )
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
