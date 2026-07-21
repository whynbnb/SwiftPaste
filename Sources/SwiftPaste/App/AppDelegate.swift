import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var menuBar: MenuBarController?
    private let monitor = ClipboardMonitor.shared
    private let hotkey = HotkeyManager.shared

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            let store = ClipboardStore.shared
            store.bootstrap()
            AppPreferences.shared.bootstrap()
            self.menuBar = MenuBarController(store: store)
            self.monitor.start()
            self.hotkey.onTrigger = { [weak self] in
                Task { @MainActor in
                    self?.menuBar?.togglePanel(anchor: .mouseCursor)
                }
            }
            self.hotkey.applyFromSettings()
        }
    }

    func applicationDidResignActive(_ notification: Notification) {
        Task { @MainActor in
            self.menuBar?.handleAppResignActive()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        monitor.stop()
        hotkey.unregister()
    }
}
