import AppKit
import SwiftUI

@MainActor
final class MenuBarController: NSObject {
    private let statusItem: NSStatusItem
    private let store: ClipboardStore
    private var panel: NSPanel?
    private var localMonitor: Any?

    init(store: ClipboardStore) {
        self.store = store
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        if let button = statusItem.button {
            button.image = NSImage(
                systemSymbolName: "doc.on.clipboard",
                accessibilityDescription: "SwiftPaste"
            )
            button.action = #selector(statusItemClicked(_:))
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            togglePanel()
            return
        }
        if event.type == .rightMouseUp {
            showContextMenu()
        } else {
            togglePanel()
        }
    }

    func togglePanel() {
        if let panel, panel.isVisible {
            hidePanel()
        } else {
            showPanel()
        }
    }

    func showPanel() {
        let panel = ensurePanel()
        positionPanel(panel)
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        installEscapeMonitor()
    }

    func hidePanel() {
        panel?.orderOut(nil)
        removeEscapeMonitor()
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }

        let root = HistoryRootView(store: store, onClose: { [weak self] in
            self?.hidePanel()
        })
        let hosting = NSHostingController(rootView: root)
        hosting.view.frame = NSRect(x: 0, y: 0, width: 360, height: 440)

        let panel = NSPanel(
            contentRect: hosting.view.frame,
            styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = "SwiftPaste"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .windowBackgroundColor
        panel.contentViewController = hosting
        panel.isReleasedWhenClosed = false
        self.panel = panel
        return panel
    }

    private func positionPanel(_ panel: NSPanel) {
        guard let button = statusItem.button,
              let buttonWindow = button.window else {
            panel.center()
            return
        }
        let buttonRect = button.convert(button.bounds, to: nil)
        let screenRect = buttonWindow.convertToScreen(buttonRect)
        let size = panel.frame.size
        var origin = NSPoint(
            x: screenRect.midX - size.width / 2,
            y: screenRect.minY - size.height - 6
        )
        if let screen = buttonWindow.screen ?? NSScreen.main {
            let visible = screen.visibleFrame
            origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
            if origin.y < visible.minY {
                origin.y = screenRect.maxY + 6
            }
        }
        panel.setFrameOrigin(origin)
    }

    private func showContextMenu() {
        let menu = NSMenu()

        let recordTitle = store.recordingEnabled ? "暂停记录" : "继续记录"
        menu.addItem(NSMenuItem(title: recordTitle, action: #selector(toggleRecording), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: store.hotkeyEnabled ? "关闭快捷键 ⌘⇧C" : "开启快捷键 ⌘⇧C",
                                action: #selector(toggleHotkey), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "清空历史", action: #selector(clearHistory), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "退出", action: #selector(quit), keyEquivalent: "q"))

        for item in menu.items {
            item.target = self
        }
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        // Detach so left-click stays as toggle, not menu.
        DispatchQueue.main.async { [weak self] in
            self?.statusItem.menu = nil
        }
    }

    @objc private func toggleRecording() {
        store.setRecordingEnabled(!store.recordingEnabled)
    }

    @objc private func toggleHotkey() {
        store.hotkeyEnabled.toggle()
    }

    @objc private func clearHistory() {
        store.clearAll()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    private func installEscapeMonitor() {
        removeEscapeMonitor()
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // Esc
                self?.hidePanel()
                return nil
            }
            return event
        }
    }

    private func removeEscapeMonitor() {
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
    }
}
