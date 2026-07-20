import AppKit
import SwiftUI

@MainActor
final class MenuBarController: NSObject, NSWindowDelegate {
    private let statusItem: NSStatusItem
    private let store: ClipboardStore
    private var panel: NSPanel?
    private var localKeyMonitor: Any?
    private var localMouseMonitor: Any?
    private var globalMouseMonitor: Any?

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
        installDismissMonitors()
    }

    func hidePanel() {
        guard panel?.isVisible == true else {
            removeDismissMonitors()
            return
        }
        panel?.orderOut(nil)
        removeDismissMonitors()
    }

    /// App lost focus (e.g. switched to another app) — hide immediately.
    func handleAppResignActive() {
        hidePanel()
    }

    // MARK: - NSWindowDelegate

    func windowDidResignKey(_ notification: Notification) {
        // Clicking the status item also resigns key; ignore that so toggle still works.
        if isEventOnStatusItem() { return }
        hidePanel()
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
        panel.hidesOnDeactivate = true
        panel.backgroundColor = .windowBackgroundColor
        panel.contentViewController = hosting
        panel.isReleasedWhenClosed = false
        panel.delegate = self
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
        hidePanel()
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

    // MARK: - Dismiss monitors

    private func installDismissMonitors() {
        removeDismissMonitors()

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // Esc
                self?.hidePanel()
                return nil
            }
            return event
        }

        // Clicks inside our app but outside the panel (e.g. desktop of same app).
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            self?.handleLocalMouseDown(event)
            return event
        }

        // Clicks in other apps — hide immediately.
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                self?.hidePanel()
            }
        }
    }

    private func removeDismissMonitors() {
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        if let localMouseMonitor {
            NSEvent.removeMonitor(localMouseMonitor)
            self.localMouseMonitor = nil
        }
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
            self.globalMouseMonitor = nil
        }
    }

    private func handleLocalMouseDown(_ event: NSEvent) {
        guard let panel, panel.isVisible else { return }
        if event.window === panel { return }
        if event.window === statusItem.button?.window { return }
        hidePanel()
    }

    private func isEventOnStatusItem() -> Bool {
        guard let event = NSApp.currentEvent else { return false }
        guard let button = statusItem.button, let buttonWindow = button.window else { return false }
        if event.window === buttonWindow { return true }
        // Mouse may already be reported in screen coords after resign.
        let screenPoint = NSEvent.mouseLocation
        let buttonRect = button.convert(button.bounds, to: nil)
        let screenRect = buttonWindow.convertToScreen(buttonRect)
        return screenRect.insetBy(dx: -4, dy: -4).contains(screenPoint)
    }
}
