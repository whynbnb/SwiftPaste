import AppKit
import QuickLookUI

/// A Quick Look item for a stored payload, with a readable title instead of
/// the UUID-based payload filename.
private final class ClipQuickLookItem: NSObject, QLPreviewItem {
    let previewItemURL: URL?
    let previewItemTitle: String?

    init(url: URL, title: String?) {
        previewItemURL = url
        previewItemTitle = title
    }
}

/// Converts clipboard entries into the local files Quick Look can display.
/// Text and image clips already exist as payload files; file clips use their
/// original paths and skip any that have since been removed.
@MainActor
enum QuickLookContent {
    static func items(for item: ClipboardItem) -> [QLPreviewItem] {
        switch item.type {
        case .text:
            guard let url = textFileURL(for: item) else { return [] }
            let firstLine = item.preview
                .split(whereSeparator: \.isNewline)
                .first
                .map(String.init)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let title = firstLine.isEmpty
                ? L10n.t("type.text")
                : String(ZeroWidth.visible(firstLine).prefix(60))
            return [ClipQuickLookItem(url: url, title: title)]
        case .image:
            guard let url = payloadURL(for: item) else { return [] }
            let title = item.preview.isEmpty ? L10n.t("type.image") : item.preview
            return [ClipQuickLookItem(url: url, title: title)]
        case .file:
            return item.filePaths.compactMap { path in
                guard FileManager.default.fileExists(atPath: path) else { return nil }
                return ClipQuickLookItem(url: URL(fileURLWithPath: path), title: nil)
            }
        }
    }

    private static func payloadURL(for item: ClipboardItem) -> URL? {
        DiskStorage.shared.existingPayloadURL(relativePath: item.payloadRelativePath)
    }

    /// Quick Look needs a file URL. Inline text from SQLite is materialized into
    /// a small temporary file on demand; oversized text already has a payload file.
    private static func textFileURL(for item: ClipboardItem) -> URL? {
        if let url = payloadURL(for: item) { return url }
        guard let text = ClipboardStore.shared.loadFullText(for: item) else { return nil }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SwiftPasteQuickLook", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent("\(item.id.uuidString).txt")
            try text.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }
}

/// Main-panel window controller that also drives the system Quick Look panel.
/// Being the panel's window controller puts this object in the responder chain,
/// which is how QLPreviewPanel discovers and keeps its data source.
@MainActor
final class QuickLookController: NSWindowController,
    @MainActor QLPreviewPanelDataSource,
    @MainActor QLPreviewPanelDelegate {

    /// Called when the preview panel finishes closing, so focus can return to
    /// the list panel.
    var onClose: (() -> Void)?

    private var previewItems: [QLPreviewItem] = []
    private(set) var isPresenting = false

    var isPreviewVisible: Bool {
        guard QLPreviewPanel.sharedPreviewPanelExists(),
              let panel = QLPreviewPanel.shared() else { return false }
        return panel.isVisible
    }

    func isPreviewPanelWindow(_ window: NSWindow?) -> Bool {
        guard let window,
              QLPreviewPanel.sharedPreviewPanelExists(),
              let panel = QLPreviewPanel.shared() else { return false }
        return window === panel || window.windowNumber == panel.windowNumber
    }

    /// Quick Look can route clicks through a helper/remote window, so also
    /// recognize clicks by where they land on screen.
    func isPointInsidePreview(_ screenPoint: NSPoint) -> Bool {
        guard QLPreviewPanel.sharedPreviewPanelExists(),
              let panel = QLPreviewPanel.shared(),
              panel.isVisible else { return false }
        return panel.frame.contains(screenPoint)
    }

    func toggle(_ items: [QLPreviewItem]) {
        guard !items.isEmpty else { return }
        if isPreviewVisible {
            hide()
        } else {
            show(items)
        }
    }

    func show(_ items: [QLPreviewItem]) {
        guard !items.isEmpty, let panel = QLPreviewPanel.shared() else { return }
        previewItems = items
        isPresenting = true
        // Keep the preview up even if interacting with it briefly changes the
        // accessory app's active state; it closes explicitly on outside clicks.
        panel.hidesOnDeactivate = false
        // Let Quick Look bind this controller while the list panel is still
        // key; also assign explicitly so showing works even if it hasn't
        // updated its controller yet.
        panel.updateController()
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
        panel.currentPreviewItemIndex = 0
        panel.makeKeyAndOrderFront(nil)
    }

    func hide() {
        let wasPresenting = isPresenting
        // Clear the presenting flag first so re-entrant focus notifications
        // can't close twice, but keep the preview items around until the panel
        // has ordered out in case Quick Look queries its data source.
        isPresenting = false
        if QLPreviewPanel.sharedPreviewPanelExists(),
           let panel = QLPreviewPanel.shared() {
            if panel.isVisible {
                panel.orderOut(nil)
            }
            if panel.dataSource === self { panel.dataSource = nil }
            if panel.delegate === self { panel.delegate = nil }
        }
        previewItems = []
        if wasPresenting {
            onClose?()
        }
    }

    private func finishPresenting() {
        guard isPresenting else { return }
        isPresenting = false
        previewItems = []
        onClose?()
    }

    // MARK: - QLPreviewPanelDataSource

    func numberOfPreviewItems(in panel: QLPreviewPanel) -> Int {
        previewItems.count
    }

    func previewPanel(_ panel: QLPreviewPanel, previewItemAt index: Int) -> QLPreviewItem {
        guard previewItems.indices.contains(index) else {
            return ClipQuickLookItem(url: URL(fileURLWithPath: "/"), title: nil)
        }
        return previewItems[index]
    }

    // MARK: - Responder-chain control

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel) -> Bool {
        MainActor.assumeIsolated {
            isPresenting && !previewItems.isEmpty
        }
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel) {
        MainActor.assumeIsolated {
            panel.dataSource = self
            panel.delegate = self
            panel.reloadData()
        }
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel) {
        MainActor.assumeIsolated {
            if panel.dataSource === self { panel.dataSource = nil }
            if panel.delegate === self { panel.delegate = nil }
            // Quick Look can close itself (for example via its own keyboard
            // handling). Check after the event cycle whether it is still visible.
            DispatchQueue.main.async { [weak self, weak panel] in
                guard let self, self.isPresenting, let panel, !panel.isVisible else { return }
                self.finishPresenting()
            }
        }
    }

    // MARK: - QLPreviewPanelDelegate

    func windowWillClose(_ notification: Notification) {
        finishPresenting()
    }
}
