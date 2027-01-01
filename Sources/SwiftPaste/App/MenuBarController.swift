import AppKit
import SwiftUI
import Combine
import LocalAuthentication

@MainActor
final class MenuBarController: NSObject, NSWindowDelegate {
    private let statusItem: NSStatusItem
    private let store: ClipboardStore
    private let router = PanelRouter()

    private static var appVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.4"
    }
    private var panel: NSPanel?
    /// Window controller for the list panel; also owns the system Quick Look
    /// preview session.
    private var panelWindowController: QuickLookController?
    private var detailPopover: NSPopover?
    /// App that was frontmost before the panel activated SwiftPaste, so focus
    /// can be returned on close and the user can paste straight away.
    private var previousApp: NSRunningApplication?
    /// Bundle identifier of the most recent non-SwiftPaste app, used by the
    /// settings screen to offer the app the user came from.
    private(set) static var lastExternalBundleID: String?
    private var hoveredItemID: UUID?
    private var localKeyMonitor: Any?
    private var localMouseMonitor: Any?
    private var globalMouseMonitor: Any?
    private var panelDensityCancellable: AnyCancellable?
    private var panelSizeCancellables: [AnyCancellable] = []
    private var menuBarIconCancellable: AnyCancellable?
    private var recordingCancellable: AnyCancellable?
    private var hoverPreviewCancellable: AnyCancellable?
    private var localizationCancellable: AnyCancellable?
    private var isAuthenticating = false
    /// Snapshot used by the status-menu recent-items submenu.
    private var recentMenuSnapshot: [ClipboardItem] = []

    /// Diagnostics routed to the optional file logger.
    private func trace(_ message: String) {
        AppLog.shared.log(message)
    }

    init(store: ClipboardStore) {
        self.store = store
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        if let button = statusItem.button {
            button.action = #selector(statusItemClicked(_:))
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        applyMenuBarIcon()

        panelDensityCancellable = AppPreferences.shared.$panelDensity
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor in self?.applyPanelSize() }
            }
        panelSizeCancellables = [
            AppPreferences.shared.$useCustomPanelSize
                .dropFirst()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    Task { @MainActor in self?.applyPanelSize() }
                },
            AppPreferences.shared.$panelWidth
                .dropFirst()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    Task { @MainActor in self?.applyPanelSize() }
                },
            AppPreferences.shared.$panelHeight
                .dropFirst()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    Task { @MainActor in self?.applyPanelSize() }
                }
        ]

        menuBarIconCancellable = AppPreferences.shared.$menuBarIcon
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor in self?.applyMenuBarIcon() }
            }

        recordingCancellable = store.$recordingEnabled
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor in self?.applyMenuBarIcon() }
            }

        hoverPreviewCancellable = AppPreferences.shared.$hoverPreviewEnabled
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] enabled in
                guard !enabled else { return }
                Task { @MainActor in self?.closeDetailPopover() }
            }

        localizationCancellable = AppPreferences.shared.$localizationRevision
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor in self?.applyMenuBarIcon() }
            }
    }

    /// Draws the selected preset symbol as a template image in the menu bar.
    /// While recording is paused the icon gets a slash so it reads at a glance.
    private func applyMenuBarIcon() {
        let icon = AppPreferences.shared.menuBarIcon
        let paused = !store.recordingEnabled
        statusItem.button?.image = makeMenuBarImage(symbolName: icon.symbolName, paused: paused)
        statusItem.button?.appearsDisabled = paused
        statusItem.button?.toolTip = paused
            ? "\(L10n.t("app.name")) · \(L10n.t("recording.off"))"
            : L10n.t("app.name")
    }

    private func makeMenuBarImage(symbolName: String, paused: Bool) -> NSImage? {
        guard let base = NSImage(
            systemSymbolName: symbolName,
            accessibilityDescription: L10n.t("app.name")
        ) else { return nil }
        base.isTemplate = true
        guard paused else { return base }

        let padding: CGFloat = 1
        let size = NSSize(width: base.size.width + padding * 2, height: base.size.height + padding * 2)
        let image = NSImage(size: size, flipped: false) { rect in
            base.draw(in: rect.insetBy(dx: padding, dy: padding))

            let inset: CGFloat = 0.5
            let fullStart = NSPoint(x: rect.minX + inset, y: rect.maxY - inset)
            let fullEnd = NSPoint(x: rect.maxX - inset, y: rect.minY + inset)
            let mid = NSPoint(x: (fullStart.x + fullEnd.x) / 2, y: (fullStart.y + fullEnd.y) / 2)
            // Keep the slash short: trim a third off each end.
            let trim: CGFloat = 0.34
            let start = NSPoint(
                x: fullStart.x + (mid.x - fullStart.x) * trim,
                y: fullStart.y + (mid.y - fullStart.y) * trim
            )
            let end = NSPoint(
                x: fullEnd.x + (mid.x - fullEnd.x) * trim,
                y: fullEnd.y + (mid.y - fullEnd.y) * trim
            )
            let dx = end.x - start.x
            let dy = end.y - start.y
            let length = max(0.001, (dx * dx + dy * dy).squareRoot())
            let ux = dx / length
            let uy = dy / length
            let gap: CGFloat = 2

            let path = NSBezierPath()
            path.lineWidth = 1.5
            path.lineCapStyle = .round
            path.move(to: start)
            path.line(to: NSPoint(x: mid.x - ux * gap / 2, y: mid.y - uy * gap / 2))
            path.move(to: NSPoint(x: mid.x + ux * gap / 2, y: mid.y + uy * gap / 2))
            path.line(to: end)
            NSColor.black.setStroke()
            path.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }

    /// Resize the visible panel when the density or custom size setting changes,
    /// keeping its top edge and clamping it inside the visible screen.
    private func applyPanelSize() {
        guard let panel else { return }
        let prefs = AppPreferences.shared
        let width = prefs.resolvedPanelWidth
        let height = prefs.resolvedPanelHeight
        var frame = panel.frame
        let widthChanged = abs(frame.width - width) > 0.5
        let heightChanged = abs(frame.height - height) > 0.5
        guard widthChanged || heightChanged else { return }
        let top = frame.maxY
        let centerX = frame.midX
        frame.size = NSSize(width: width, height: height)
        frame.origin.y = top - height
        frame.origin.x = centerX - width / 2
        if let screen = panel.screen ?? NSScreen.main {
            let visible = screen.visibleFrame
            let minY = visible.minY + 8
            let maxY = max(minY, visible.maxY - height - 8)
            frame.origin.y = min(max(frame.origin.y, minY), maxY)
            frame.origin.x = min(
                max(frame.origin.x, visible.minX + 8),
                max(visible.minX + 8, visible.maxX - width - 8)
            )
        }
        panel.setFrame(frame, display: true, animate: true)
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        trace("statusItemClicked type=\(NSApp.currentEvent?.type.rawValue ?? 0)")
        rememberFrontmostApp()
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

    /// Records the app the user came from, before SwiftPaste takes focus.
    private func rememberFrontmostApp() {
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
        previousApp = front
        Self.lastExternalBundleID = front.bundleIdentifier
    }

    enum PanelAnchor {
        case statusItem
        case mouseCursor
    }

    func togglePanel(anchor: PanelAnchor = .statusItem) {
        trace("togglePanel visible=\(panel?.isVisible ?? false) anchor=\(anchor)")
        if let panel, panel.isVisible {
            hidePanel(restoreFocus: true)
        } else {
            showPanel(anchor: anchor)
        }
    }

    func showPanel(anchor: PanelAnchor = .statusItem, preserveRoute: Bool = false) {
        if AppSettings.lockPanel, panel?.isVisible != true {
            guard !isAuthenticating else { return }
            rememberFrontmostApp()
            authenticateToOpen { [weak self] in
                self?.presentPanel(anchor: anchor, preserveRoute: preserveRoute, rememberFront: false)
            }
            return
        }
        presentPanel(anchor: anchor, preserveRoute: preserveRoute, rememberFront: true)
    }

    private func authenticateToOpen(_ completion: @escaping @MainActor () -> Void) {
        isAuthenticating = true
        let context = LAContext()
        let policy = LAPolicy.deviceOwnerAuthentication
        var error: NSError?
        guard context.canEvaluatePolicy(policy, error: &error) else {
            // Never lock the user out if authentication is unavailable.
            isAuthenticating = false
            AppLog.shared.log("panel lock unavailable: \(error?.localizedDescription ?? "unknown")")
            completion()
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        context.evaluatePolicy(policy, localizedReason: L10n.t("lock.reason")) { [weak self] success, error in
            Task { @MainActor in
                self?.isAuthenticating = false
                guard success else {
                    AppLog.shared.log("panel unlock cancelled: \(error?.localizedDescription ?? "cancelled")")
                    return
                }
                completion()
            }
        }
    }

    private func presentPanel(anchor: PanelAnchor, preserveRoute: Bool, rememberFront: Bool) {
        if !preserveRoute {
            // The hotkey and status-item toggles always return to history, so
            // closing the panel while in Settings/Snippets doesn't strand the
            // next invocation on that page.
            router.route = .main
        }
        // Remember who had focus so we can give it back when the panel closes.
        if rememberFront {
            rememberFrontmostApp()
        }
        let panel = ensurePanel()
        store.refreshStorageLimitStatusIfNeeded()
        router.presentationCount &+= 1
        switch anchor {
        case .statusItem:
            positionPanelNearStatusItem(panel)
        case .mouseCursor:
            positionPanelNearMouse(panel)
        }
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        trace("show: isActive=\(NSApp.isActive) visible=\(panel.isVisible) key=\(panel.isKeyWindow) frame=\(panel.frame)")
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panel else { return }
            self.trace("show+1: isActive=\(NSApp.isActive) visible=\(panel.isVisible) key=\(panel.isKeyWindow)")
        }
        installDismissMonitors()
    }

    /// Hide the panel. Pass `restoreFocus: true` when the close was triggered
    /// from within the app (paste, Esc, status-item toggle) so the previously
    /// active app gets focus back. Clicks into another app already move focus,
    /// so those use the default `false`.
    func hidePanel(restoreFocus: Bool = false) {
        closeDetailPopover()
        store.releaseImageCaches()
        NSCursor.arrow.set()
        // Ensure an in-progress shortcut recording can't leave key handling off.
        router.keyboardNavigationEnabled = true
        guard panel?.isVisible == true else {
            panelWindowController?.hide()
            removeDismissMonitors()
            return
        }
        trace("hide restoreFocus=\(restoreFocus)")
        panel?.orderOut(nil)
        panelWindowController?.hide()
        removeDismissMonitors()
        if restoreFocus, let app = previousApp,
           app.bundleIdentifier != Bundle.main.bundleIdentifier,
           !app.isTerminated {
            previousApp = nil
            _ = app.activate()
        }
    }

    func handleAppResignActive() {
        // Clicking the system Quick Look panel can briefly deactivate this
        // accessory app even though the click belongs to our own preview UI.
        if isQuickLookVisible,
           panelWindowController?.isPointInsidePreview(NSEvent.mouseLocation) == true {
            return
        }
        trace("appResignActive -> hide")
        hidePanel()
    }

    // MARK: - NSWindowDelegate

    func windowDidResignKey(_ notification: Notification) {
        if isEventOnStatusItem() { return }
        // Popover becomes key briefly / steals focus — keep list open.
        if isDetailPopoverVisible { return }
        // Quick Look becomes key while previewing a clip — keep list open.
        if isQuickLookVisible { return }
        // Defer: if popover appears in the same event cycle, keep panel.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.isDetailPopoverVisible { return }
            if self.isQuickLookVisible { return }
            if self.panel?.isKeyWindow == true { return }
            if self.isEventOnStatusItem() { return }
            // A save/open panel, sheet, or modal alert is up — keep the list
            // behind it instead of dismissing it out from under the dialog.
            if self.panel?.attachedSheet != nil { return }
            if let keyWindow = NSApp.keyWindow,
               keyWindow is NSSavePanel
                   || keyWindow.sheetParent === self.panel
                   || keyWindow.level == .modalPanel {
                return
            }
            self.trace("windowDidResignKey -> hide (isActive=\(NSApp.isActive))")
            self.hidePanel()
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard notification.object as? NSWindow === panel else { return }
        // Clicking back into the list dismisses any lingering Quick Look panel.
        if isQuickLookVisible {
            panelWindowController?.hide()
        }
    }

    private var isQuickLookVisible: Bool {
        panelWindowController?.isPreviewVisible == true
    }

    /// Presents the selected clip in the system Quick Look panel.
    private func showQuickLook(for item: ClipboardItem) {
        let items = QuickLookContent.items(for: item)
        guard !items.isEmpty else { return }
        closeDetailPopover()
        // Keep the list on screen if showing Quick Look briefly deactivates
        // the accessory app; it is hidden explicitly when the user clicks
        // outside both panels.
        panel?.hidesOnDeactivate = false
        panelWindowController?.show(items)
    }

    // MARK: - Detail popover (system positions / flips)

    /// How long the pointer must rest on a row before its preview opens, so
    /// sweeping across rows doesn't build a detail pane for every one.
    private static let hoverPreviewDelay = Duration.milliseconds(100)
    private var hoverTask: Task<Void, Never>?

    private func handleHoverItem(_ item: ClipboardItem?) {
        // Any new hover cancels the pending preview from the previous row.
        hoverTask?.cancel()
        hoverTask = nil

        guard AppPreferences.shared.hoverPreviewEnabled else {
            closeDetailPopover()
            return
        }
        guard let item else {
            closeDetailPopover()
            return
        }
        // Already showing this entry's preview.
        if hoveredItemID == item.id, detailPopover?.isShown == true { return }

        hoverTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.hoverPreviewDelay)
            guard !Task.isCancelled, let self else { return }
            self.showDetailPopover(for: item)
        }
    }

    private func showDetailPopover(for item: ClipboardItem) {
        guard let panel, let contentView = panel.contentView else { return }

        if hoveredItemID == item.id, detailPopover?.isShown == true {
            return
        }
        hoveredItemID = item.id

        let hosting = NSHostingController(rootView: ItemDetailPane(
            item: item,
            store: store,
            onClose: { [weak self] id in
                guard let self, self.hoveredItemID == id else { return }
                self.closeDetailPopover()
            }
        ))
        hosting.view.frame = NSRect(
            x: 0, y: 0,
            width: PanelMetrics.detailWidth,
            height: PanelMetrics.detailHeight
        )

        if let popover = detailPopover, popover.isShown {
            // Swap content without re-anchoring when possible.
            popover.contentViewController = hosting
            popover.contentSize = NSSize(width: PanelMetrics.detailWidth, height: PanelMetrics.detailHeight)
            return
        }

        closeDetailPopover()

        let popover = NSPopover()
        popover.contentSize = NSSize(width: PanelMetrics.detailWidth, height: PanelMetrics.detailHeight)
        popover.behavior = .applicationDefined
        popover.animates = true
        popover.contentViewController = hosting
        // Preferred right of list; AppKit flips if not enough room.
        popover.show(relativeTo: contentView.bounds, of: contentView, preferredEdge: .maxX)
        detailPopover = popover
    }

    private func closeDetailPopover() {
        hoverTask?.cancel()
        hoverTask = nil
        // Detach the hosting controller before closing so its image preview
        // state can be released immediately instead of with the popover window.
        detailPopover?.contentViewController = nil
        detailPopover?.performClose(nil)
        detailPopover = nil
        hoveredItemID = nil
    }

    private var isDetailPopoverVisible: Bool {
        detailPopover?.isShown == true
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }

        let prefs = AppPreferences.shared
        let size = NSSize(width: prefs.resolvedPanelWidth, height: prefs.resolvedPanelHeight)
        let root = HistoryRootView(
            store: store,
            prefs: AppPreferences.shared,
            router: router,
            onClose: { [weak self] in
                self?.hidePanel(restoreFocus: true)
            },
            onHoverItem: { [weak self] item in
                self?.handleHoverItem(item)
            },
            onQuickLook: { [weak self] item in
                self?.showQuickLook(for: item)
            }
        )
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.autoresizingMask = [.width, .height]
        // Content runs edge-to-edge; the transparent titlebar is drag-only.
        hosting.safeAreaRegions = []

        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = L10n.t("app.name")
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.titlebarSeparatorStyle = .none
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.contentView = makePanelBackdrop(
            hosting: hosting,
            size: size,
            cornerRadius: windowCornerRadius(for: panel)
        )
        hideTitlebarButtons(panel)
        let windowController = QuickLookController(window: panel)
        windowController.onClose = { [weak self] in
            guard let self else { return }
            self.panel?.hidesOnDeactivate = true
            guard let panel = self.panel, panel.isVisible else { return }
            // Return keyboard focus to the list after Quick Look closes.
            panel.makeKeyAndOrderFront(nil)
        }
        panelWindowController = windowController
        self.panel = panel
        return panel
    }

    /// The system radius of the window's rounded frame, so the glass matches it exactly.
    private func windowCornerRadius(for panel: NSPanel) -> CGFloat {
        let selector = NSSelectorFromString("cornerRadius")
        if let frame = panel.contentView?.superview,
           frame.responds(to: selector),
           let value = frame.value(forKey: "cornerRadius") as? CGFloat,
           value > 0 {
            return value
        }
        return PanelMetrics.cornerRadius
    }

    /// Liquid Glass backdrop on macOS 26+, blurred popover material otherwise.
    private func makePanelBackdrop(hosting: NSView, size: NSSize, cornerRadius: CGFloat) -> NSView {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: NSRect(origin: .zero, size: size))
            glass.style = .regular
            glass.cornerRadius = cornerRadius
            glass.autoresizingMask = [.width, .height]
            hosting.frame = glass.bounds
            hosting.autoresizingMask = [.width, .height]
            glass.contentView = hosting
            return glass
        } else {
            let effect = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
            effect.material = .popover
            effect.blendingMode = .behindWindow
            effect.state = .active
            effect.wantsLayer = true
            effect.layer?.cornerRadius = cornerRadius
            effect.layer?.masksToBounds = true
            effect.autoresizingMask = [.width, .height]
            hosting.frame = effect.bounds
            hosting.autoresizingMask = [.width, .height]
            effect.addSubview(hosting)
            return effect
        }
    }

    private func hideTitlebarButtons(_ panel: NSPanel) {
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
    }

    private func positionPanelNearStatusItem(_ panel: NSPanel) {
        guard let button = statusItem.button,
              let buttonWindow = button.window else {
            positionPanelNearMouse(panel)
            return
        }
        let buttonRect = button.convert(button.bounds, to: nil)
        let screenRect = buttonWindow.convertToScreen(buttonRect)
        let size = panel.frame.size
        var origin = NSPoint(
            x: screenRect.midX - size.width / 2,
            y: screenRect.minY - size.height - 6
        )
        let screen = buttonWindow.screen ?? screenContaining(screenRect.origin) ?? NSScreen.main
        if let screen {
            origin = clampOrigin(origin, size: size, in: screen.visibleFrame)
            if origin.y < screen.visibleFrame.minY {
                origin.y = min(screenRect.maxY + 6, screen.visibleFrame.maxY - size.height - 8)
            }
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }

    /// Place panel near the mouse/cursor for hotkey invocation.
    private func positionPanelNearMouse(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let size = panel.frame.size
        // Prefer just below-right of the cursor; flip if needed.
        var origin = NSPoint(
            x: mouse.x + 12,
            y: mouse.y - size.height - 12
        )
        let screen = screenContaining(mouse) ?? NSScreen.main
        if let screen {
            let visible = screen.visibleFrame
            // If not enough room below, place above the cursor.
            if origin.y < visible.minY + 8 {
                origin.y = mouse.y + 12
            }
            // If not enough room to the right, place to the left.
            if origin.x + size.width > visible.maxX - 8 {
                origin.x = mouse.x - size.width - 12
            }
            origin = clampOrigin(origin, size: size, in: visible)
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }

    private func clampOrigin(_ origin: NSPoint, size: NSSize, in visible: NSRect) -> NSPoint {
        var o = origin
        o.x = min(max(o.x, visible.minX + 8), max(visible.minX + 8, visible.maxX - size.width - 8))
        o.y = min(max(o.y, visible.minY + 8), max(visible.minY + 8, visible.maxY - size.height - 8))
        return o
    }

    private func screenContaining(_ point: NSPoint) -> NSScreen? {
        NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) }
    }

    private func showContextMenu() {
        hidePanel()
        let menu = NSMenu()
        // Manage enablement ourselves so the launch-at-login item can be shown
        // disabled in builds that don't support it (SwiftPM).
        menu.autoenablesItems = false

        let recordItem = NSMenuItem(
            title: L10n.t("settings.recording"),
            action: #selector(toggleRecording),
            keyEquivalent: ""
        )
        recordItem.state = store.recordingEnabled ? .on : .off
        menu.addItem(recordItem)

        let timedItem = NSMenuItem(
            title: L10n.t("recording.pause_timed"),
            action: nil,
            keyEquivalent: ""
        )
        let timedMenu = NSMenu()
        timedMenu.autoenablesItems = false
        for minutes in [5, 15, 60] {
            let item = NSMenuItem(
                title: L10n.format("recording.pause_minutes", minutes),
                action: #selector(pauseRecordingTimed(_:)),
                keyEquivalent: ""
            )
            item.tag = minutes
            item.target = self
            timedMenu.addItem(item)
        }
        timedItem.submenu = timedMenu
        timedItem.state = store.pauseUntil == nil ? .off : .on
        menu.addItem(timedItem)

        let loginItem = NSMenuItem(
            title: L10n.t("settings.launch_at_login"),
            action: #selector(toggleLaunchAtLogin),
            keyEquivalent: ""
        )
        loginItem.state = LaunchAtLogin.status.isOn ? .on : .off
        loginItem.isEnabled = LaunchAtLogin.isSupported
        menu.addItem(loginItem)

        menu.addItem(.separator())

        let recentItem = NSMenuItem(
            title: L10n.t("menu.recent"),
            action: nil,
            keyEquivalent: ""
        )
        let recentMenu = NSMenu()
        recentMenu.autoenablesItems = false
        recentMenuSnapshot = Array(store.items.prefix(8))
        if recentMenuSnapshot.isEmpty {
            let empty = NSMenuItem(
                title: L10n.t("menu.recent_empty"),
                action: nil,
                keyEquivalent: ""
            )
            empty.isEnabled = false
            recentMenu.addItem(empty)
        } else {
            for (index, item) in recentMenuSnapshot.enumerated() {
                let label = item.preview
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let title = String(label.prefix(42))
                let entry = NSMenuItem(
                    title: title.isEmpty ? L10n.t("row.current") : title,
                    action: #selector(copyRecentItem(_:)),
                    keyEquivalent: ""
                )
                entry.tag = index
                entry.toolTip = item.preview
                entry.target = self
                recentMenu.addItem(entry)
            }
        }
        recentItem.submenu = recentMenu
        menu.addItem(recentItem)

        menu.addItem(NSMenuItem(title: L10n.t("menu.clear"), action: #selector(clearHistory), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: L10n.t("snippets.title"), action: #selector(showSnippets), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: L10n.t("action.settings"), action: #selector(showSettings), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: L10n.format("about.menu", Self.appVersion), action: #selector(showAbout), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: L10n.t("menu.restart"), action: #selector(restart), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: L10n.t("action.quit"), action: #selector(quit), keyEquivalent: ""))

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

    @objc private func pauseRecordingTimed(_ sender: NSMenuItem) {
        store.pauseRecording(for: TimeInterval(sender.tag) * 60)
    }

    @objc private func toggleLaunchAtLogin() {
        let prefs = AppPreferences.shared
        prefs.setLaunchAtLogin(!prefs.launchAtLogin.isOn)
    }

    @objc private func copyRecentItem(_ sender: NSMenuItem) {
        guard recentMenuSnapshot.indices.contains(sender.tag) else { return }
        let snapshot = recentMenuSnapshot[sender.tag]
        let item = store.items.first { $0.id == snapshot.id } ?? snapshot
        _ = store.paste(item)
        recentMenuSnapshot = []
    }

    @objc private func clearHistory() {
        let alert = NSAlert()
        alert.messageText = L10n.t("settings.clear_history_confirm_title")
        alert.informativeText = L10n.t("settings.clear_history_confirm_message")
        alert.alertStyle = .warning
        alert.addButton(withTitle: L10n.t("action.cancel"))
        alert.addButton(withTitle: L10n.t("action.confirm"))
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        store.clearAll()
    }

    @objc private func showAbout() {
        router.route = .about
        showPanel(preserveRoute: true)
    }

    @objc private func showSettings() {
        router.route = .settings
        showPanel(preserveRoute: true)
    }

    @objc private func showSnippets() {
        router.route = .snippets
        showPanel(preserveRoute: true)
    }

    @objc private func restart() {
        AppLog.shared.log("restart requested")
        let bundleURL = Bundle.main.bundleURL
        if bundleURL.pathExtension == "app" {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.createsNewApplicationInstance = true
            NSWorkspace.shared.openApplication(at: bundleURL, configuration: configuration) { app, error in
                guard app != nil, error == nil else {
                    AppLog.shared.log("restart failed: \(error?.localizedDescription ?? "unknown error")")
                    return
                }
                Task { @MainActor in NSApp.terminate(nil) }
            }
        } else {
            // SwiftPM bare executable: relaunch the same binary, then exit.
            let executable = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
            let process = Process()
            process.executableURL = executable
            do {
                try process.run()
                NSApp.terminate(nil)
            } catch {
                AppLog.shared.log("restart failed: \(error.localizedDescription)")
            }
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    // MARK: - Dismiss monitors

    private func installDismissMonitors() {
        removeDismissMonitors()

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            // While a modal alert is up, let it keep Return/arrow keys.
            guard self.router.keyboardNavigationEnabled else { return event }
            // Save/open panels and alerts get their own keys; only the main
            // panel's events belong to list navigation. Esc still closes the
            // panel from the hover preview.
            guard let panel = self.panel else { return event }
            let popoverWindow = self.detailPopover?.contentViewController?.view.window
            let isQuickLookWindow = self.panelWindowController?.isPreviewPanelWindow(event.window) == true
            if event.keyCode == 53 { // Esc
                if event.window === panel || event.window === popoverWindow {
                    self.hidePanel(restoreFocus: true)
                    return nil
                }
                if isQuickLookWindow {
                    self.panelWindowController?.hide()
                    return nil
                }
                return event
            }
            if isQuickLookWindow {
                // Space toggles the system preview closed, matching Finder.
                let modifiers = event.modifierFlags.intersection([.command, .control, .option, .function])
                if event.keyCode == 49, modifiers.isEmpty {
                    if !event.isARepeat {
                        self.panelWindowController?.hide()
                    }
                    return nil
                }
                return event
            }
            if event.window === popoverWindow {
                // The hover preview can briefly hold key focus; Space should
                // still open Quick Look for the entry it describes.
                guard self.router.route == .main, event.keyCode == 49 else { return event }
                let modifiers = event.modifierFlags.intersection([.command, .control, .option, .function])
                guard modifiers.isEmpty,
                      !(event.window?.firstResponder is NSTextView) else { return event }
                guard !event.isARepeat else { return nil }
                self.router.command = .init(kind: .quickLook)
                return nil
            }
            guard event.window === panel else { return event }
            // List navigation only makes sense on the main screen; let text
            // fields elsewhere (e.g. settings) keep their keys.
            guard self.router.route == .main else { return event }

            switch event.keyCode {
            case 126: // Up arrow
                self.endSearchEditingIfNeeded(in: panel)
                self.router.command = .init(kind: .moveUp)
                return nil
            case 125: // Down arrow
                self.endSearchEditingIfNeeded(in: panel)
                self.router.command = .init(kind: .moveDown)
                return nil
            case 36, 76: // Return / keypad Enter
                self.endSearchEditingIfNeeded(in: panel)
                self.router.command = .init(kind: .commit)
                return nil
            case 49: // Space
                let modifiers = event.modifierFlags.intersection([.command, .control, .option, .function])
                guard modifiers.isEmpty else { return event }
                if let editor = event.window?.firstResponder as? NSTextView {
                    // A non-empty query keeps Space for multi-word searches.
                    // With an empty field (or after navigating the list),
                    // Space opens Quick Look and leaves search editing.
                    guard editor.string.isEmpty, !editor.hasMarkedText() else { return event }
                    panel.makeFirstResponder(nil)
                }
                guard !event.isARepeat else { return nil }
                self.router.command = .init(kind: .quickLook)
                return nil
            default:
                break
            }

            if event.modifierFlags.contains(.command),
               let characters = event.charactersIgnoringModifiers,
               characters.count == 1,
               let digit = Int(characters),
               (1...9).contains(digit) {
                self.router.command = .init(kind: .quickSelect(digit))
                return nil
            }
            return event
        }

        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            self?.handleLocalMouseDown(event)
            return event
        }

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            // Global events carry screen coordinates in `locationInWindow`.
            let location = event.locationInWindow
            let mouseLocation = NSEvent.mouseLocation
            Task { @MainActor in
                guard let self else { return }
                // A click on the Quick Look panel can arrive as a global event
                // when its content is hosted out of process; keep both open.
                if self.panelWindowController?.isPointInsidePreview(location) == true
                    || self.panelWindowController?.isPointInsidePreview(mouseLocation) == true {
                    return
                }
                self.hidePanel()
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
        // Clicks inside the detail popover window should not dismiss.
        if let popoverWindow = detailPopover?.contentViewController?.view.window,
           event.window === popoverWindow {
            return
        }
        // Interacting with the Quick Look panel should not dismiss the list.
        if isEventOnQuickLookPanel(event) {
            return
        }
        // Save/open panels and modal alerts belong to the action they present,
        // not to the list behind them.
        if let window = event.window {
            if window is NSSavePanel
                || window.sheetParent === panel
                || window.level == .modalPanel {
                return
            }
        }
        // A click in an open menu (e.g. a row's context menu) must not dismiss
        // the panel — otherwise picking Paste/Favorite/Delete closes it before
        // the action runs, so the action looks like it does nothing.
        if let window = event.window,
           window.level == .popUpMenu || window.level == .mainMenu || window.level == .tornOffMenu {
            return
        }
        hidePanel()
    }

    /// Leaves the search field when keyboard navigation moves to the list, so
    /// Space and other list keys no longer go to the text editor.
    private func endSearchEditingIfNeeded(in window: NSWindow?) {
        guard window?.firstResponder is NSTextView else { return }
        window?.makeFirstResponder(nil)
    }

    private func isEventOnQuickLookPanel(_ event: NSEvent) -> Bool {
        guard let controller = panelWindowController, controller.isPreviewVisible else {
            return false
        }
        if controller.isPreviewPanelWindow(event.window) { return true }
        let screenPoint: NSPoint
        if let window = event.window {
            screenPoint = window.convertPoint(toScreen: event.locationInWindow)
        } else {
            screenPoint = event.locationInWindow
        }
        return controller.isPointInsidePreview(screenPoint)
            || controller.isPointInsidePreview(NSEvent.mouseLocation)
    }

    private func isEventOnStatusItem() -> Bool {
        guard let button = statusItem.button, let buttonWindow = button.window else { return false }
        if let event = NSApp.currentEvent, event.window === buttonWindow { return true }
        let screenPoint = NSEvent.mouseLocation
        let buttonRect = button.convert(button.bounds, to: nil)
        let screenRect = buttonWindow.convertToScreen(buttonRect)
        return screenRect.insetBy(dx: -4, dy: -4).contains(screenPoint)
    }
}
