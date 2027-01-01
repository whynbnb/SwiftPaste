import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Time range applied to the history/favorites list from the filter menu.
enum HistoryDateFilter: String, CaseIterable, Identifiable {
    case any
    case today
    case last7Days
    case last30Days

    var id: String { rawValue }
    var titleKey: String { "filter.date.\(rawValue)" }

    func cutoff(now: Date = Date(), calendar: Calendar = .current) -> Date? {
        switch self {
        case .any:
            return nil
        case .today:
            return calendar.startOfDay(for: now)
        case .last7Days:
            return calendar.date(byAdding: .day, value: -7, to: now)
                ?? now.addingTimeInterval(-7 * 86_400)
        case .last30Days:
            return calendar.date(byAdding: .day, value: -30, to: now)
                ?? now.addingTimeInterval(-30 * 86_400)
        }
    }
}

private struct SourceAppsKey: Equatable {
    let historyRevision: UInt64
    let favoritesRevision: UInt64
    let enabled: Bool
}

enum MainTab: String, CaseIterable, Identifiable {
    case history
    case favorites

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .history: return "tab.history"
        case .favorites: return "tab.favorites"
        }
    }

    var symbol: String {
        switch self {
        case .history: return "clock.arrow.circlepath"
        case .favorites: return "star.fill"
        }
    }
}

/// A file clip whose original files are partly or fully gone, surfaced before
/// pasting so the user isn't left wondering why nothing happened.
struct FilePasteIssue {
    let item: ClipboardItem
    let missing: [String]
}

/// Quick open/reveal actions available from a row's context menu.
enum RowQuickAction {
    case openURL(URL)
    case openFile(String)
    case revealFiles([String])
    case searchWeb(String)
    case saveFile(source: URL, suggestedName: String)
    case recognizeText(ClipboardItem)
    case copyToPasteboard(String)
    case openInPreview(URL)
}

/// Returns a web URL when `text` is a single http(s) link.
func detectedWebURL(in text: String) -> URL? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !trimmed.contains(where: { $0.isWhitespace }) else { return nil }
    guard let url = URL(string: trimmed),
          let scheme = url.scheme?.lowercased(),
          scheme == "http" || scheme == "https",
          url.host != nil else { return nil }
    return url
}

/// A safe default file name for exporting a text clip.
func suggestedTextFileName(for item: ClipboardItem) -> String {
    let cleaned = item.preview
        .components(separatedBy: CharacterSet(charactersIn: "/:\\\n\r\t"))
        .joined(separator: "-")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    let base = String(cleaned.prefix(40))
    return (base.isEmpty ? "Text" : base) + ".txt"
}

/// On-disk payload URL for an image clip, if it still exists.
func imageExportURL(for item: ClipboardItem) -> URL? {
    guard item.type == .image else { return nil }
    return DiskStorage.shared.existingPayloadURL(relativePath: item.payloadRelativePath)
}

/// Newline-joined full paths for a file clip.
func filePathsText(for item: ClipboardItem) -> String {
    item.filePaths.joined(separator: "\n")
}

/// Newline-joined file names for a file clip.
func fileNamesText(for item: ClipboardItem) -> String {
    item.filePaths
        .map { URL(fileURLWithPath: $0).lastPathComponent }
        .joined(separator: "\n")
}

/// Opens an image with Preview when available, falling back to the default app.
@MainActor
func openInPreview(_ url: URL) {
    if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Preview") {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.addsToRecentItems = false
        NSWorkspace.shared.open(
            [url],
            withApplicationAt: appURL,
            configuration: configuration,
            completionHandler: nil
        )
    } else {
        NSWorkspace.shared.open(url)
    }
}

/// Presents a save panel and writes the chosen file.
@MainActor
func presentSavePanel(name: String, allowedType: UTType?, write: @escaping (URL) -> Void) {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = name
    if let allowedType { panel.allowedContentTypes = [allowedType] }
    panel.canCreateDirectories = true
    if panel.runModal() == .OK, let url = panel.url {
        write(url)
    }
}

/// Copies `source` over `destination` without destroying either file when the
/// user picks the same path, and without truncating the old destination before
/// the new copy succeeds.
@MainActor
@discardableResult
func copyFileReplacingDestination(from source: URL, to destination: URL) -> Bool {
    let sourceURL = source.standardizedFileURL
    let destinationURL = destination.standardizedFileURL
    guard sourceURL != destinationURL else { return false }

    let fileManager = FileManager.default
    let directory = destinationURL.deletingLastPathComponent()
    let temporary = directory
        .appendingPathComponent(".\(destinationURL.lastPathComponent).\(UUID().uuidString).tmp")
    do {
        try fileManager.copyItem(at: sourceURL, to: temporary)
    } catch {
        return false
    }

    var isDirectory: ObjCBool = false
    let destinationExists = fileManager.fileExists(atPath: destinationURL.path, isDirectory: &isDirectory)
    guard !(destinationExists && isDirectory.boolValue) else {
        try? fileManager.removeItem(at: temporary)
        return false
    }

    guard destinationExists else {
        do {
            try fileManager.moveItem(at: temporary, to: destinationURL)
            return true
        } catch {
            try? fileManager.removeItem(at: temporary)
            return false
        }
    }

    // Move the old file aside first and restore it if installing the new copy
    // fails, instead of deleting the destination before the replacement works.
    let backup = directory
        .appendingPathComponent(".\(destinationURL.lastPathComponent).\(UUID().uuidString).bak")
    do {
        try fileManager.moveItem(at: destinationURL, to: backup)
        do {
            try fileManager.moveItem(at: temporary, to: destinationURL)
            try? fileManager.removeItem(at: backup)
            return true
        } catch {
            try? fileManager.moveItem(at: backup, to: destinationURL)
            try? fileManager.removeItem(at: temporary)
            return false
        }
    } catch {
        try? fileManager.removeItem(at: temporary)
        return false
    }
}

struct HistoryRootView: View {
    @ObservedObject var store: ClipboardStore
    @ObservedObject var prefs: AppPreferences
    @ObservedObject var router: PanelRouter
    @ObservedObject private var snippets = SnippetStore.shared
    var onClose: () -> Void
    var onHoverItem: ((ClipboardItem?) -> Void)? = nil
    var onQuickLook: ((ClipboardItem) -> Void)? = nil

    @State private var hoveredItemID: UUID?
    /// The live current-clipboard entry whose preview popover is showing (it
    /// isn't part of the list, so it needs its own hovered identity).
    @State private var hoveredCurrentItemID: UUID?
    @State private var selectedTab: MainTab = .history
    /// Live search query for filtering the list.
    @State private var query = ""
    /// Restricts the list to one content type; nil shows everything.
    @State private var typeFilter: ClipboardContentType?
    /// Restricts the list to a rolling date window.
    @State private var dateFilter: HistoryDateFilter = .any
    /// Restricts the list to one source app; nil shows every app.
    @State private var sourceAppFilter: String?
    /// Cached distinct source app bundle IDs present in the store.
    @State private var sourceAppBundleIDs: [String] = []
    /// Keyboard-highlighted row (arrow keys / quick select).
    @State private var keyboardSelectionID: UUID?
    /// Text items whose *body* matches `query`, mapped to a snippet around the
    /// match. Filled in asynchronously so search stays memory-light.
    @State private var deepSnippets: [UUID: String] = [:]
    /// Text items whose body has finished being scanned for the active query.
    @State private var deepScannedIDs: Set<UUID> = []
    /// Pending file-paste problem shown as an alert.
    @State private var filePasteIssue: FilePasteIssue?
    /// Shown when a text/image payload is missing and nothing could be pasted.
    @State private var pasteFailure = false
    @State private var confirmClearHistory = false
    @State private var confirmClearFavorites = false
    /// Image whose text is currently being recognized (nil when idle).
    @State private var recognizingTextID: UUID?
    /// Becomes true when recognition is taking long enough to be worth a hint
    /// (the first Vision request may need to compile its on-device model).
    @State private var isSlowRecognition = false
    @State private var slowRecognitionTask: Task<Void, Never>?
    /// Transient footer notice, e.g. when OCR finds no text.
    @State private var recognitionNotice: String?
    @State private var recognitionNoticeTask: Task<Void, Never>?
    /// Items that can no longer be pasted (missing payload / all files gone).
    @State private var invalidCount = 0
    /// Last measured height of the current-clipboard row, so the empty state
    /// keeps the section the same size after clearing.
    @State private var currentCardHeight: CGFloat = 0
    /// Multi-select mode for batch favorite/delete/export actions.
    @State private var isSelecting = false
    @State private var selectedIDs: Set<UUID> = []
    @State private var confirmBatchDelete = false
    @State private var isExportingSelection = false
    @State private var batchNotice: String?
    @State private var batchError: String?
    /// Text entry currently open in the editor sheet.
    @State private var editingTextItem: ClipboardItem?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            switch router.route {
            case .settings:
                SettingsView(store: store, prefs: prefs, router: router, onBack: {
                    router.route = .main
                }, onShowAbout: {
                    router.route = .about
                })
            case .about:
                AboutView {
                    router.route = .main
                }
            case .snippets:
                SnippetsView(
                    snippets: .shared,
                    onBack: { router.route = .main },
                    onUse: { snippet in
                        let clipboard = NSPasteboard.general.string(forType: .string)
                        store.copyText(SnippetTemplate.expand(snippet.content, clipboard: clipboard))
                        onClose()
                    }
                )
            case .main:
                mainContent
            }
        }
        .frame(width: prefs.resolvedPanelWidth, height: prefs.resolvedPanelHeight)
        .id(prefs.localizationRevision)
        .onDisappear {
            hoveredItemID = nil
            hoveredCurrentItemID = nil
            onHoverItem?(nil)
        }
        .onChange(of: router.route) { _, route in
            if route != .main {
                hoveredItemID = nil
                hoveredCurrentItemID = nil
                onHoverItem?(nil)
                isSelecting = false
                selectedIDs = []
            }
        }
        .onChange(of: selectedTab) { _, _ in
            hoveredItemID = nil
            hoveredCurrentItemID = nil
            onHoverItem?(nil)
        }
        .onChange(of: router.presentationCount) { _, _ in
            // Fresh session: reset transient UI even if the panel was last
            // closed from Settings/Snippets and mainContent wasn't mounted.
            prefs.recordRecentSearch(query)
            if !query.isEmpty { query = "" }
            typeFilter = nil
            dateFilter = .any
            sourceAppFilter = nil
            deepSnippets = [:]
            deepScannedIDs = []
            keyboardSelectionID = nil
            hoveredItemID = nil
            hoveredCurrentItemID = nil
            onHoverItem?(nil)
            filePasteIssue = nil
            pasteFailure = false
            confirmClearHistory = false
            confirmClearFavorites = false
            isSelecting = false
            selectedIDs = []
            confirmBatchDelete = false
            batchNotice = nil
            batchError = nil
            editingTextItem = nil
            recognitionNoticeTask?.cancel()
            recognitionNoticeTask = nil
            recognitionNotice = nil
            router.keyboardNavigationEnabled = true
        }
        .alert(
            L10n.t("file.missing_title"),
            isPresented: Binding(
                get: { filePasteIssue != nil },
                set: { if !$0 { filePasteIssue = nil } }
            ),
            presenting: filePasteIssue
        ) { issue in
            if issue.missing.count < issue.item.filePaths.count {
                Button(L10n.t("action.cancel"), role: .cancel) {}
                Button(L10n.t("file.paste_remaining")) {
                    if store.paste(issue.item) {
                        onClose()
                    } else {
                        pasteFailure = true
                    }
                }
            } else {
                Button(L10n.t("action.ok"), role: .cancel) {}
            }
        } message: { issue in
            if issue.missing.count < issue.item.filePaths.count {
                Text(L10n.format("file.missing_partial", issue.missing.count, issue.item.filePaths.count))
            } else {
                Text(L10n.t("file.missing_all"))
            }
        }
        .onChange(of: filePasteIssue != nil || pasteFailure) { _, presented in
            // Let the alert own Return/arrow keys while it's visible.
            router.keyboardNavigationEnabled = !presented
        }
        .alert(
            L10n.t("paste.missing_title"),
            isPresented: $pasteFailure
        ) {
            Button(L10n.t("action.ok"), role: .cancel) {}
        } message: {
            Text(L10n.t("paste.missing_message"))
        }
        .alert(
            L10n.t("settings.clear_history_confirm_title"),
            isPresented: $confirmClearHistory
        ) {
            Button(L10n.t("action.cancel"), role: .cancel) {}
            Button(L10n.t("action.confirm"), role: .destructive) {
                store.clearAll()
            }
        } message: {
            Text(L10n.t("settings.clear_history_confirm_message"))
        }
        .alert(
            L10n.t("settings.clear_favorites_confirm_title"),
            isPresented: $confirmClearFavorites
        ) {
            Button(L10n.t("action.cancel"), role: .cancel) {}
            Button(L10n.t("action.confirm"), role: .destructive) {
                store.clearFavorites()
            }
        } message: {
            Text(L10n.t("settings.clear_favorites_confirm_message"))
        }
        .alert(
            L10n.t("batch.delete_confirm_title"),
            isPresented: $confirmBatchDelete
        ) {
            Button(L10n.t("action.cancel"), role: .cancel) {}
            Button(L10n.t("action.confirm"), role: .destructive) {
                let targets = visibleItems.filter { selectedIDs.contains($0.id) }
                store.deleteHistoryItems(targets)
                selectedIDs.subtract(targets.map(\.id))
                if selectedIDs.isEmpty { isSelecting = false }
            }
        } message: {
            Text(L10n.format(
                "batch.delete_confirm_message",
                visibleItems.filter { selectedIDs.contains($0.id) }.count
            ))
        }
        .alert(
            L10n.t("batch.export_failed"),
            isPresented: Binding(
                get: { batchError != nil },
                set: { if !$0 { batchError = nil } }
            )
        ) {
            Button(L10n.t("action.ok"), role: .cancel) {}
        } message: {
            Text(batchError ?? "")
        }
        .sheet(item: $editingTextItem) { item in
            TextEditSheet(
                item: item,
                store: store,
                onCancel: { editingTextItem = nil },
                onCopy: { updated in
                    editingTextItem = nil
                    if prefs.favoritesEnabled { selectedTab = .history }
                    hoveredItemID = nil
                    hoveredCurrentItemID = nil
                    onHoverItem?(nil)
                    if updated != nil {
                        onClose()
                    }
                }
            )
        }
    }

    private var listSourceItems: [ClipboardItem] {
        let tab = prefs.favoritesEnabled ? selectedTab : .history
        return tab == .history ? store.items : store.favorites
    }

    private func toggleSelectionMode() {
        isSelecting.toggle()
        selectedIDs = []
        if isSelecting {
            keyboardSelectionID = nil
            hoveredItemID = nil
            hoveredCurrentItemID = nil
            onHoverItem?(nil)
            batchNotice = nil
        }
    }

    private func toggleSelection(_ id: UUID) {
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else {
            selectedIDs.insert(id)
        }
    }

    private func exportSelectedItems(_ items: [ClipboardItem], asFavorites: Bool) {
        guard !items.isEmpty, !isExportingSelection else { return }
        let panel = NSSavePanel()
        panel.title = L10n.t("batch.export")
        panel.prompt = L10n.t("action.export")
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = BackupService.suggestedFileName()
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        isExportingSelection = true
        batchError = nil
        let history = asFavorites ? [] : items
        let favorites = asFavorites ? items : []
        Task { @MainActor in
            defer { isExportingSelection = false }
            do {
                _ = try await Task.detached(priority: .userInitiated) {
                    try BackupService.export(
                        history: history,
                        favorites: favorites,
                        to: url
                    )
                }.value
                batchNotice = L10n.format("batch.export_done", items.count)
                isSelecting = false
                selectedIDs = []
            } catch {
                batchError = error.localizedDescription
            }
        }
    }

    /// Pastes an entry, but asks first when a file clip is missing originals.
    private func requestPaste(_ item: ClipboardItem) {
        if prefs.searchEnabled {
            prefs.recordRecentSearch(query)
        }
        if item.type == .file {
            let missing = store.missingFilePaths(for: item)
            if !missing.isEmpty {
                filePasteIssue = FilePasteIssue(item: item, missing: missing)
                return
            }
        }
        if store.paste(item) {
            onClose()
        } else {
            pasteFailure = true
        }
    }

    private var mainContent: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.5)
            currentSection
            if store.storageLimitExceeded {
                storageLimitBanner
            }
            if prefs.searchEnabled {
                searchBar
                if hasActiveFilter {
                    activeFilterChips
                }
            }
            if !matchingSnippets.isEmpty {
                snippetResultsStrip
            }
            if prefs.favoritesEnabled {
                tabBar
            }
            tabBody
            Divider().opacity(0.5)
            footer
        }
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .onChange(of: query) { _, _ in
            hoveredItemID = nil
            hoveredCurrentItemID = nil
            keyboardSelectionID = nil
            if isSelecting { selectedIDs.removeAll() }
            onHoverItem?(nil)
        }
        .onChange(of: typeFilter) { _, _ in
            resetHoverSelection()
        }
        .onChange(of: dateFilter) { _, _ in
            resetHoverSelection()
        }
        .onChange(of: sourceAppFilter) { _, _ in
            resetHoverSelection()
        }
        .onChange(of: selectedTab) { _, _ in
            keyboardSelectionID = nil
            isSelecting = false
            selectedIDs = []
        }
        .onChange(of: router.command) { _, command in
            guard let command else { return }
            handleKeyboardCommand(command.kind)
        }
        .onChange(of: store.currentClipboard?.id) { _, newID in
            guard let hovered = hoveredCurrentItemID else { return }
            if hovered != newID {
                hoveredCurrentItemID = nil
                onHoverItem?(nil)
            }
        }
        .onChange(of: invalidScanKey) { _, _ in
            // Drop stale hover/keyboard selection if its entry was trimmed
            // or deleted (the row disappears without a pointer-leave event).
            let items = store.items
            let favorites = store.favorites
            func exists(_ id: UUID) -> Bool {
                items.contains { $0.id == id } || favorites.contains { $0.id == id }
            }
            if let hoveredItemID, !exists(hoveredItemID) {
                self.hoveredItemID = nil
                onHoverItem?(nil)
            }
            if let keyboardSelectionID, !exists(keyboardSelectionID) {
                self.keyboardSelectionID = nil
            }
        }
        .task(id: deepSearchKey) {
            await updateDeepMatches()
        }
        .task(id: sourceAppsKey) {
            await updateSourceApps()
        }
        .task(id: invalidScanKey) {
            // Existence checks hit the disk; keep them off the main actor.
            let store = self.store
            let items = store.items
            let favorites = store.favorites
            invalidCount = await Task.detached(priority: .utility) {
                store.invalidItemCount(in: items, favorites: favorites)
            }.value
        }
        .onChange(of: prefs.favoritesEnabled) { _, enabled in
            if !enabled {
                selectedTab = .history
                hoveredItemID = nil
                hoveredCurrentItemID = nil
                keyboardSelectionID = nil
                onHoverItem?(nil)
            }
        }
        .onChange(of: prefs.searchEnabled) { _, enabled in
            if !enabled {
                // Drop any active filter so the full list shows again.
                if !query.isEmpty { query = "" }
                typeFilter = nil
                dateFilter = .any
                sourceAppFilter = nil
                if !deepSnippets.isEmpty { deepSnippets = [:] }
                deepScannedIDs = []
                hoveredItemID = nil
                hoveredCurrentItemID = nil
                keyboardSelectionID = nil
                onHoverItem?(nil)
            }
        }
    }

    // MARK: - Keyboard navigation

    /// Items currently shown in the active tab, in display order.
    private var visibleItems: [ClipboardItem] {
        let tab = prefs.favoritesEnabled ? selectedTab : .history
        let source = tab == .history ? store.items : store.favorites
        return filteredItems(source)
    }

    private func handleKeyboardCommand(_ kind: PanelRouter.KeyboardCommand.Kind) {
        if isSelecting {
            switch kind {
            case .moveUp:
                moveSelection(by: -1)
            case .moveDown:
                moveSelection(by: 1)
            case .commit:
                let items = visibleItems
                if let id = keyboardSelectionID ?? hoveredItemID {
                    toggleSelection(id)
                } else if let first = items.first {
                    toggleSelection(first.id)
                }
            case .quickLook:
                previewSelection()
            case .quickSelect:
                break
            }
            return
        }
        switch kind {
        case .moveUp:
            moveSelection(by: -1)
        case .moveDown:
            moveSelection(by: 1)
        case .commit:
            commitSelection()
        case .quickLook:
            previewSelection()
        case .quickSelect(let position):
            quickSelect(position)
        }
    }

    private func moveSelection(by delta: Int) {
        let items = visibleItems
        guard !items.isEmpty else { return }
        // Continue from whatever is highlighted now — mouse hover or keyboard.
        let currentID = keyboardSelectionID ?? hoveredItemID
        let nextIndex: Int
        if let current = items.firstIndex(where: { $0.id == currentID }) {
            nextIndex = min(max(current + delta, 0), items.count - 1)
        } else {
            // Nothing highlighted: start at the top when going down, bottom when up.
            nextIndex = delta > 0 ? 0 : items.count - 1
        }
        let item = items[nextIndex]
        keyboardSelectionID = item.id
        hoveredItemID = nil
        hoveredCurrentItemID = nil
        onHoverItem?(item)
    }

    private func commitSelection() {
        let items = visibleItems
        guard !items.isEmpty else { return }
        let item = items.first {
            $0.id == keyboardSelectionID || $0.id == hoveredItemID
        } ?? items[0]
        requestPaste(item)
    }

    /// Opens the system Quick Look preview for the highlighted entry. With no
    /// row highlighted, uses the hovered current-clipboard entry, then the
    /// first visible entry, then the live clipboard.
    private func previewSelection() {
        let items = visibleItems
        let currentID = keyboardSelectionID ?? hoveredItemID
        if let item = items.first(where: { $0.id == currentID }) {
            onQuickLook?(item)
            return
        }
        if let hoveredCurrentItemID,
           let current = store.currentClipboard,
           current.id == hoveredCurrentItemID {
            onQuickLook?(current)
            return
        }
        guard let item = items.first ?? store.currentClipboard else { return }
        onQuickLook?(item)
    }

    private func quickSelect(_ position: Int) {
        let items = visibleItems
        guard position >= 1, position <= items.count else { return }
        requestPaste(items[position - 1])
    }

    // MARK: - Invalid entries

    /// Changes whenever the contents of the lists change (not just counts)
    /// or the panel is reopened, so a replace-with-same-count isn't missed.
    private struct InvalidScanKey: Equatable {
        let historyRevision: UInt64
        let favoriteRevision: UInt64
        let presentation: UInt
    }

    private var invalidScanKey: InvalidScanKey {
        InvalidScanKey(
            historyRevision: store.historyRevision,
            favoriteRevision: store.favoritesRevision,
            presentation: router.presentationCount
        )
    }

    /// Deep body search reruns when the query or stored entries change, so a
    /// clip captured while a query is active is searchable too.
    private struct DeepSearchKey: Equatable {
        let query: String
        let historyRevision: UInt64
        let favoriteRevision: UInt64
    }

    private var deepSearchKey: DeepSearchKey {
        DeepSearchKey(
            query: query,
            historyRevision: store.historyRevision,
            favoriteRevision: store.favoritesRevision
        )
    }

    private func purgeInvalid() {
        hoveredItemID = nil
        keyboardSelectionID = nil
        onHoverItem?(nil)
        store.purgeInvalidItems()
        invalidCount = 0
    }

    private func requestClearHistory() {
        hoveredItemID = nil
        keyboardSelectionID = nil
        onHoverItem?(nil)
        confirmClearHistory = true
    }

    private func requestClearFavorites() {
        hoveredItemID = nil
        keyboardSelectionID = nil
        onHoverItem?(nil)
        confirmClearFavorites = true
    }

    /// Transforms a text entry into a new top entry and copies it, keeping the
    /// panel open so the result is visible.
    private func performTransform(_ item: ClipboardItem, _ transform: TextTransform) {
        guard let newItem = store.convertText(item, using: transform) else { return }
        if prefs.favoritesEnabled { selectedTab = .history }
        hoveredItemID = nil
        keyboardSelectionID = newItem.id
        onHoverItem?(nil)
    }

    /// Recognizes text in an image clip off the main actor, then adds the
    /// result as the newest entry (and copies it) without closing the panel.
    private func extractText(from item: ClipboardItem) {
        guard recognizingTextID == nil else { return }
        recognitionNoticeTask?.cancel()
        recognitionNotice = nil
        recognizingTextID = item.id
        slowRecognitionTask?.cancel()
        isSlowRecognition = false
        slowRecognitionTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, recognizingTextID != nil else { return }
            isSlowRecognition = true
        }
        Task { @MainActor in
            let newItem = await store.extractText(from: item)
            slowRecognitionTask?.cancel()
            slowRecognitionTask = nil
            isSlowRecognition = false
            recognizingTextID = nil
            guard let newItem else {
                showRecognitionNotice(L10n.t("action.extract_text_failed"))
                return
            }
            if prefs.favoritesEnabled { selectedTab = .history }
            hoveredItemID = nil
            keyboardSelectionID = newItem.id
            onHoverItem?(nil)
        }
    }

    /// Shows a short-lived footer note (used when OCR finds no text).
    private func showRecognitionNotice(_ message: String) {
        recognitionNoticeTask?.cancel()
        recognitionNotice = message
        recognitionNoticeTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            recognitionNotice = nil
        }
    }

    /// Opens a link/file, reveals files in Finder, or searches the web.
    private func handleQuickAction(_ action: RowQuickAction) {
        switch action {
        case .openURL(let url):
            NSWorkspace.shared.open(url)
        case .openFile(let path):
            NSWorkspace.shared.open(URL(fileURLWithPath: path))
        case .revealFiles(let paths):
            let urls = paths
                .map { URL(fileURLWithPath: $0) }
                .filter { FileManager.default.fileExists(atPath: $0.path) }
            guard !urls.isEmpty else { return }
            NSWorkspace.shared.activateFileViewerSelecting(urls)
        case .searchWeb(let query):
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let url = SearchEngine.url(
                      for: String(trimmed.prefix(100)),
                      engine: prefs.searchEngine,
                      customTemplate: prefs.searchEngineTemplate
                  ) else { return }
            NSWorkspace.shared.open(url)
        case .saveFile(let source, let name):
            presentSavePanel(name: name, allowedType: nil) { url in
                copyFileReplacingDestination(from: source, to: url)
            }
        case .recognizeText(let item):
            extractText(from: item)
        case .copyToPasteboard(let text):
            store.copyText(text)
        case .openInPreview(let url):
            openInPreview(url)
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 10) {
            Button {
                router.route = .about
            } label: {
                Image(systemName: "doc.on.clipboard")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
            .help(L10n.t("about.title"))
            .accessibilityLabel(L10n.t("about.title"))

            HStack(spacing: 6) {
                recordingStatus

                Toggle(isOn: Binding(
                    get: { store.recordingEnabled },
                    set: { store.setRecordingEnabled($0) }
                )) {
                    EmptyView()
                }
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .help(L10n.t("recording.help"))
                .accessibilityLabel(L10n.t("settings.recording"))
                .accessibilityValue(
                    store.recordingEnabled ? L10n.t("recording.on") : L10n.t("recording.off")
                )

                timedPauseMenu
            }

            Spacer(minLength: 4)

            HStack(spacing: 1) {
                headerActionButton(
                    systemName: isSelecting ? "checkmark.circle.fill" : "checkmark.circle",
                    isActive: isSelecting,
                    help: L10n.t(isSelecting ? "batch.done" : "batch.select")
                ) {
                    toggleSelectionMode()
                }
                .disabled(!isSelecting && store.items.isEmpty && store.favorites.isEmpty)

                headerActionButton(
                    systemName: "bookmark",
                    help: L10n.t("snippets.title")
                ) {
                    router.route = .snippets
                }

                headerActionButton(
                    systemName: prefs.hoverPreviewEnabled
                        ? "rectangle.on.rectangle"
                        : "rectangle.on.rectangle.slash",
                    isActive: prefs.hoverPreviewEnabled,
                    help: L10n.t("settings.hover_preview")
                ) {
                    prefs.hoverPreviewEnabled.toggle()
                }

                headerActionButton(
                    systemName: "gearshape",
                    help: L10n.t("action.settings")
                ) {
                    router.route = .settings
                }
            }
            .padding(3)
            .insetSurface(cornerRadius: 999, opacity: 0.05)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 8)
    }

    private func headerActionButton(
        systemName: String,
        isActive: Bool = false,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(isActive ? Color.accentColor : Color.primary)
                .frame(width: 26, height: 26)
                .background(
                    isActive ? Color.accentColor.opacity(0.16) : Color.clear,
                    in: Circle()
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    private var recordingStatus: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(store.recordingEnabled ? Color.green : Color.secondary.opacity(0.5))
                .frame(width: 6, height: 6)
            Text(store.recordingEnabled ? L10n.t("recording.on") : L10n.t("recording.off"))
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    /// Small clock menu for timed recording pauses.
    private var timedPauseMenu: some View {
        Menu {
            if let until = store.pauseUntil {
                Button(L10n.format(
                    "recording.paused_until",
                    until.formatted(date: .omitted, time: .shortened)
                )) {}
                .disabled(true)
            }
            Button(L10n.format("recording.pause_minutes", 5)) {
                store.pauseRecording(for: 5 * 60)
            }
            Button(L10n.format("recording.pause_minutes", 15)) {
                store.pauseRecording(for: 15 * 60)
            }
            Button(L10n.format("recording.pause_minutes", 60)) {
                store.pauseRecording(for: 60 * 60)
            }
            if !store.recordingEnabled {
                Divider()
                Button(L10n.t("recording.resume_now")) {
                    store.resumeRecording()
                }
            }
        } label: {
            Image(systemName: "clock")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(store.pauseUntil == nil ? Color.secondary : Color.accentColor)
                .frame(width: 16, height: 16)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(store.pauseUntil.map {
            L10n.format("recording.paused_until", $0.formatted(date: .omitted, time: .shortened))
        } ?? L10n.t("recording.pause_timed"))
        .accessibilityLabel(L10n.t("recording.pause_timed"))
    }

    // MARK: - Current clipboard

    private var currentSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(L10n.t("current.title"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                currentBadge
                // Always present so clearing content doesn't reflow the header.
                Button {
                    store.clearCurrentClipboard()
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(store.currentClipboard == nil)
                .opacity(store.currentClipboard == nil ? 0.3 : 1)
                .help(L10n.t("action.clear_current"))
                .accessibilityLabel(L10n.t("action.clear_current"))
            }
            .padding(.horizontal, 4)

            if let item = store.currentClipboard {
                HistoryRow(
                    item: item,
                    store: store,
                    isHighlighted: false,
                    showsDelete: false,
                    showsFavorite: prefs.favoritesEnabled,
                    style: prefs.rowStyle,
                    imageStrategy: prefs.imageThumbnailStrategy,
                    showsSourceApp: prefs.recordSourceApp,
                    fileCheckRevision: router.presentationCount,
                    expiryDate: store.expiryDate(for: item)
                ) {
                    requestPaste(item)
                } onDelete: {
                } onFavorite: {
                    store.toggleFavorite(item)
                } onHover: {
                    // The current entry is previewable too; drop any list
                    // highlight so only the hovered entry is marked.
                    keyboardSelectionID = nil
                    hoveredItemID = nil
                    hoveredCurrentItemID = item.id
                    onHoverItem?(item)
                } onTransform: { transform in
                    performTransform(item, transform)
                } onQuickAction: { action in
                    handleQuickAction(action)
                } onQuickLook: {
                    onQuickLook?(item)
                } onEdit: {
                    editingTextItem = item
                }
                .appGlass(cornerRadius: 12, tint: Color.accentColor.opacity(0.10))
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { height in
                    if height > 0 { currentCardHeight = height }
                }
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "clipboard")
                        .foregroundStyle(.tertiary)
                    Text(L10n.t("current.empty"))
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: currentCardHeight > 0 ? currentCardHeight : 38)
                .insetSurface(cornerRadius: 12, opacity: 0.04)
            }
        }
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    @ViewBuilder
    private var currentBadge: some View {
        let text: String = {
            if store.currentClipboard == nil { return "" }
            if store.currentExistsInHistory { return L10n.t("current.in_history") }
            if !store.recordingEnabled { return L10n.t("current.paused") }
            return L10n.t("current.new")
        }()
        if !text.isEmpty {
            Text(text)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(store.currentExistsInHistory ? Color.secondary : Color.accentColor)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(
                    (store.currentExistsInHistory ? Color.secondary : Color.accentColor)
                        .opacity(0.12),
                    in: Capsule()
                )
        }
    }

    private var storageLimitBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(storageLimitBannerText)
                .font(.system(size: 11))
                .foregroundStyle(.primary.opacity(0.85))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(L10n.t("action.settings")) {
                router.route = .settings
            }
            .font(.system(size: 11, weight: .medium))
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            Color.orange.opacity(0.12),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.25), lineWidth: 0.5)
        )
        .padding(.bottom, 6)
    }

    private var storageLimitBannerText: String {
        let bytes = ByteCountFormatter.string(
            fromByteCount: store.storageLimitOverBytes,
            countStyle: .file
        )
        return prefs.storageLimitAutoCleanupDisabled
            ? L10n.format("storage_limit.banner_manual", bytes)
            : L10n.format("storage_limit.banner_auto", bytes)
    }

    // MARK: - Search

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            TextField(L10n.t("search.placeholder"), text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .accessibilityLabel(L10n.t("search.placeholder"))
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.t("search.clear"))
                .accessibilityLabel(L10n.t("search.clear"))
            }
            recentSearchMenu
            typeFilterMenu
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .insetSurface(cornerRadius: 10, opacity: 0.06)
        .padding(.bottom, 6)
    }

    private var recentSearchMenu: some View {
        Menu {
            if prefs.recentSearches.isEmpty {
                Button(L10n.t("search.recent_empty")) {}
                    .disabled(true)
            } else {
                ForEach(prefs.recentSearches, id: \.self) { term in
                    Button(term) {
                        query = term
                    }
                }
                Divider()
                Button(L10n.t("search.recent_clear"), role: .destructive) {
                    prefs.clearRecentSearches()
                }
            }
        } label: {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L10n.t("search.recent"))
        .accessibilityLabel(L10n.t("search.recent"))
    }

    private var activeFilterChips: some View {
        HStack(spacing: 5) {
            if let typeFilter {
                filterChip(
                    icon: Palette.symbol(for: typeFilter),
                    title: L10n.t("type.\(typeFilter.rawValue)")
                ) {
                    self.typeFilter = nil
                }
            }
            if dateFilter != .any {
                filterChip(
                    icon: "calendar",
                    title: L10n.t(dateFilter.titleKey)
                ) {
                    dateFilter = .any
                }
            }
            if let sourceAppFilter {
                filterChip(
                    icon: "app",
                    title: AppInfo.name(forBundleID: sourceAppFilter)
                ) {
                    self.sourceAppFilter = nil
                }
            }
            Spacer(minLength: 2)
            Button(L10n.t("filter.clear")) {
                typeFilter = nil
                dateFilter = .any
                sourceAppFilter = nil
            }
            .font(.system(size: 10, weight: .medium))
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)
            .help(L10n.t("filter.clear"))
        }
        .padding(.horizontal, 4)
        .padding(.bottom, 6)
    }

    private func filterChip(
        icon: String,
        title: String,
        onRemove: @escaping () -> Void
    ) -> some View {
        Button(action: onRemove) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 8, weight: .semibold))
                Text(title)
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
                Image(systemName: "xmark")
                    .font(.system(size: 7, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color.accentColor.opacity(0.12), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel("\(title) — \(L10n.t("filter.clear"))")
    }

    private var sourceAppsKey: SourceAppsKey {
        SourceAppsKey(
            historyRevision: store.historyRevision,
            favoritesRevision: store.favoritesRevision,
            enabled: prefs.recordSourceApp && prefs.searchEnabled
        )
    }

    private var hasActiveFilter: Bool {
        typeFilter != nil || dateFilter != .any || sourceAppFilter != nil
    }

    private func resetHoverSelection() {
        hoveredItemID = nil
        hoveredCurrentItemID = nil
        keyboardSelectionID = nil
        if isSelecting { selectedIDs.removeAll() }
        onHoverItem?(nil)
    }

    private func updateSourceApps() async {
        guard prefs.recordSourceApp, prefs.searchEnabled else {
            sourceAppBundleIDs = []
            if sourceAppFilter != nil { sourceAppFilter = nil }
            return
        }
        var seen = Set<String>()
        var apps: [String] = []
        for item in store.items {
            if let id = item.sourceBundleID, seen.insert(id).inserted { apps.append(id) }
        }
        for item in store.favorites {
            if let id = item.sourceBundleID, seen.insert(id).inserted { apps.append(id) }
        }
        apps.sort {
            AppInfo.name(forBundleID: $0).localizedCaseInsensitiveCompare(
                AppInfo.name(forBundleID: $1)
            ) == .orderedAscending
        }
        sourceAppBundleIDs = apps
        if let selected = sourceAppFilter, !seen.contains(selected) {
            sourceAppFilter = nil
        }
    }

    /// Compact filter menu that lives at the right edge of the search field.
    private var typeFilterMenu: some View {
        Menu {
            // Toggles render as native checkmarked menu items; a Picker here
            // leaves an empty label row at the top of the popup.
            filterToggle(L10n.t("filter.all"), type: nil)
            filterToggle(L10n.t("type.text"), type: ClipboardContentType.text)
            filterToggle(L10n.t("type.image"), type: ClipboardContentType.image)
            filterToggle(L10n.t("type.file"), type: ClipboardContentType.file)
            Divider()
            ForEach(HistoryDateFilter.allCases) { option in
                dateFilterToggle(option)
            }
            if !sourceAppBundleIDs.isEmpty {
                Divider()
                sourceAppToggle(L10n.t("filter.any_source"), bundleID: nil)
                ForEach(sourceAppBundleIDs, id: \.self) { bundleID in
                    sourceAppToggle(AppInfo.name(forBundleID: bundleID), bundleID: bundleID)
                }
            }
            if hasActiveFilter {
                Divider()
                Button(L10n.t("filter.clear")) {
                    typeFilter = nil
                    dateFilter = .any
                    sourceAppFilter = nil
                }
            }
            Divider()
            Button(L10n.t("search.syntax_help")) {}
                .disabled(true)
        } label: {
            Image(systemName: hasActiveFilter
                  ? "line.3.horizontal.decrease.circle.fill"
                  : "line.3.horizontal.decrease")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(hasActiveFilter ? Color.accentColor : Color.secondary)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L10n.t("filter.title"))
        .accessibilityLabel(L10n.t("filter.title"))
    }

    private func filterToggle(_ title: String, type: ClipboardContentType?) -> some View {
        Toggle(title, isOn: Binding(
            get: { typeFilter == type },
            set: { isOn in
                // Clicking the selected item keeps it selected.
                if isOn { typeFilter = type }
            }
        ))
    }

    private func dateFilterToggle(_ option: HistoryDateFilter) -> some View {
        Toggle(L10n.t(option.titleKey), isOn: Binding(
            get: { dateFilter == option },
            set: { isOn in
                if isOn { dateFilter = option }
            }
        ))
    }

    private func sourceAppToggle(_ title: String, bundleID: String?) -> some View {
        Toggle(title, isOn: Binding(
            get: { sourceAppFilter == bundleID },
            set: { isOn in
                if isOn { sourceAppFilter = bundleID }
            }
        ))
    }

    private func filteredItems(_ source: [ClipboardItem]) -> [ClipboardItem] {
        guard prefs.searchEnabled else { return source }
        let parsed = SearchQueryParser.parse(query)
        if parsed.invalidRegex { return [] }
        var result = source
        if let typeFilter {
            result = result.filter { $0.type == typeFilter }
        }
        if let parsedType = parsed.type {
            result = result.filter { $0.type == parsedType }
        }
        if let cutoff = dateFilter.cutoff() {
            result = result.filter { $0.createdAt >= cutoff }
        }
        if let sourceAppFilter {
            result = result.filter { $0.sourceBundleID == sourceAppFilter }
        }
        if let source = parsed.sourceApp {
            result = result.filter { matchesSourceApp($0.sourceBundleID, query: source) }
        }
        if let after = parsed.after {
            result = result.filter { $0.createdAt >= after }
        }
        if let before = parsed.before {
            result = result.filter { $0.createdAt < before }
        }
        if parsed.favoriteOnly {
            result = result.filter { store.isFavorite($0) }
        }
        guard parsed.hasContentQuery else { return result }
        return result.filter { item in
            if item.type != .text {
                return parsed.matches(item.preview)
            }
            if deepSnippets[item.id] != nil { return true }
            if deepScannedIDs.contains(item.id) { return false }
            return parsed.matches(item.preview)
        }
    }

    private func matchesSourceApp(_ bundleID: String?, query: String) -> Bool {
        guard let bundleID else { return false }
        if bundleID.localizedCaseInsensitiveContains(query) { return true }
        return AppInfo.name(forBundleID: bundleID)
            .localizedCaseInsensitiveContains(query)
    }

    /// Content snippet matches included in the global search results strip.
    private var matchingSnippets: [Snippet] {
        guard prefs.searchEnabled else { return [] }
        let parsed = SearchQueryParser.parse(query)
        guard parsed.hasContentQuery, !parsed.invalidRegex else { return [] }
        // Snippets have no source app or type other than text, so skip them
        // when filters exclude snippets entirely.
        if let type = parsed.type, type != .text { return [] }
        if parsed.sourceApp != nil || parsed.after != nil || parsed.before != nil
            || parsed.favoriteOnly {
            return []
        }
        if let typeFilter, typeFilter != .text { return [] }
        if dateFilter != .any || sourceAppFilter != nil { return [] }
        return snippets.snippets.filter {
            parsed.matches($0.title + "\n" + $0.content)
        }
    }

    private var snippetResultsStrip: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: "bookmark.fill")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                Text(L10n.format("search.snippet_results", matchingSnippets.count))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(matchingSnippets) { snippet in
                        Button {
                            useSnippet(snippet)
                        } label: {
                            Text(snippet.displayTitle.isEmpty
                                 ? String(snippet.content.prefix(24))
                                 : snippet.displayTitle)
                                .font(.system(size: 10, weight: .medium))
                                .lineLimit(1)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color.accentColor.opacity(0.14), in: Capsule())
                                .foregroundStyle(Color.primary)
                        }
                        .buttonStyle(.plain)
                        .help(L10n.t("snippets.use_help"))
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .insetSurface(cornerRadius: 9, opacity: 0.05)
        .padding(.bottom, 6)
    }

    private func useSnippet(_ snippet: Snippet) {
        let clipboard = NSPasteboard.general.string(forType: .string)
        store.copyText(SnippetTemplate.expand(snippet.content, clipboard: clipboard))
        onClose()
    }

    /// Matches text bodies beyond the short preview. Inline text uses SQLite
    /// FTS5/LIKE/regex scans and oversized text reads a bounded prefix; both run
    /// off the main thread so long clips stay searchable without RAM growth.
    private func updateDeepMatches() async {
        let parsed = SearchQueryParser.parse(query)
        // Drop stale body matches immediately; they belong to the previous query.
        if !deepSnippets.isEmpty { deepSnippets = [:] }
        if !deepScannedIDs.isEmpty { deepScannedIDs = [] }
        guard parsed.hasContentQuery, !parsed.invalidRegex else { return }
        // Debounce while the user is still typing.
        try? await Task.sleep(for: .milliseconds(180))
        if Task.isCancelled { return }

        let candidates = (store.items + store.favorites).filter { $0.type == .text }
        let inlineCandidates = candidates.filter { $0.payloadRelativePath == nil }
        let fileBackedCandidates = candidates.filter { $0.payloadRelativePath != nil }
        let store = self.store
        let work: Task<([UUID: String], Set<UUID>), Never> = Task.detached(priority: .utility) {
            var matched: [UUID: String] = [:]
            var scanned = Set<UUID>()

            if !inlineCandidates.isEmpty {
                let inlineIDs = Set(inlineCandidates.map(\.id))
                var base: [UUID: String]?
                if let pattern = parsed.regexPattern {
                    let regexResults = DiskStorage.shared.searchTextRegex(
                        pattern: pattern,
                        flags: parsed.regexFlags
                    )
                    base = regexResults.filter { inlineIDs.contains($0.key) }
                }
                for term in parsed.terms {
                    let termResults = DiskStorage.shared.searchText(query: term)
                    if let current = base {
                        base = current.filter { termResults[$0.key] != nil }
                    } else {
                        base = termResults.filter { inlineIDs.contains($0.key) }
                    }
                    if base?.isEmpty == true { break }
                }
                if base == nil {
                    // Only excluded terms: start from every inline candidate.
                    base = Dictionary(uniqueKeysWithValues: inlineCandidates.map { ($0.id, "") })
                }
                var excludedIDs = Set<UUID>()
                for term in parsed.excludedTerms {
                    excludedIDs.formUnion(DiskStorage.shared.searchText(query: term).keys)
                }
                if let base {
                    for (id, snippet) in base
                    where inlineIDs.contains(id) && !excludedIDs.contains(id) {
                        matched[id] = snippet
                    }
                }
                for id in inlineIDs { scanned.insert(id) }
            }

            for item in fileBackedCandidates {
                scanned.insert(item.id)
                if let snippet = store.textSearchSnippet(item: item, query: parsed) {
                    matched[item.id] = snippet
                }
            }
            for item in candidates { scanned.insert(item.id) }
            return (matched, scanned)
        }
        let result = await withTaskCancellationHandler(
            operation: { await work.value },
            onCancel: { work.cancel() }
        )
        if Task.isCancelled { return }
        deepSnippets = result.0
        deepScannedIDs = result.1
    }

    // MARK: - Tabs

    @Namespace private var tabNamespace

    private var tabBar: some View {
        HStack(spacing: 3) {
            ForEach(MainTab.allCases) { tab in
                tabButton(tab)
            }
        }
        .padding(3)
        .insetSurface(cornerRadius: 11, opacity: 0.06)
        .padding(.bottom, 6)
    }

    private func tabButton(_ tab: MainTab) -> some View {
        let selected = selectedTab == tab
        let count = tab == .history ? store.items.count : store.favorites.count
        return Button {
            if reduceMotion {
                selectedTab = tab
            } else {
                withAnimation(.easeInOut(duration: 0.18)) {
                    selectedTab = tab
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: tab.symbol)
                    .font(.system(size: 11, weight: .semibold))
                Text(L10n.t(tab.titleKey))
                    .font(.system(size: 12, weight: .semibold))
                Text("\(count)")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .foregroundStyle(selected ? Color.primary : Color.secondary)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(.regularMaterial)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
                        )
                        .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
                        .matchedGeometryEffect(id: "tabSelection", in: tabNamespace)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Body

    @ViewBuilder
    private var tabBody: some View {
        let tab = prefs.favoritesEnabled ? selectedTab : .history
        switch tab {
        case .history:
            if store.items.isEmpty {
                emptyState(
                    icon: "clipboard",
                    title: L10n.t("empty.title"),
                    hint: L10n.t("empty.hint"),
                    subhint: L10n.t("empty.hover")
                )
            } else {
                let results = filteredItems(store.items)
                if results.isEmpty {
                    noResultsState
                } else {
                    itemList(results, allowsDelete: true)
                }
            }
        case .favorites:
            if store.favorites.isEmpty {
                emptyState(
                    icon: "star",
                    title: L10n.t("favorites.empty"),
                    hint: L10n.t("favorites.empty.hint"),
                    subhint: nil
                )
            } else {
                let results = filteredItems(store.favorites)
                if results.isEmpty {
                    noResultsState
                } else {
                    itemList(results, allowsDelete: false)
                }
            }
        }
    }

    private var noResultsState: some View {
        let filteringOnly = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return emptyState(
            icon: filteringOnly ? "line.3.horizontal.decrease" : "magnifyingglass",
            title: L10n.t(filteringOnly ? "filter.empty" : "search.no_results"),
            hint: L10n.t(filteringOnly ? "filter.empty.hint" : "search.no_results.hint"),
            subhint: nil
        )
    }

    private func emptyState(icon: String, title: String, hint: String, subhint: String?) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(Color.accentColor.opacity(0.85))
                .frame(width: 54, height: 54)
                .background(
                    Color.accentColor.opacity(0.10),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.14), lineWidth: 0.5)
                )
                .accessibilityHidden(true)
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
            Text(hint)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)
            if let subhint {
                Text(subhint)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, 16)
    }

    private func itemList(_ items: [ClipboardItem], allowsDelete: Bool) -> some View {
        ThinScrollView {
            ScrollViewReader { proxy in
                LazyVStack(spacing: 2) {
                    ForEach(items.indices, id: \.self) { index in
                        let item = items[index]
                        // Per-row lazy containers let SwiftUI reclaim
                        // off-screen row render state while scrolling.
                        LazyVStack(spacing: 0) {
                            HistoryListEntry(
                                headerTitle: groupHeaderTitle(for: item, at: index, in: items),
                                row: HistoryRow(
                                    item: item,
                                    store: store,
                                    isHighlighted: hoveredItemID == item.id || keyboardSelectionID == item.id,
                                    showsDelete: allowsDelete,
                                    showsFavorite: prefs.favoritesEnabled,
                                    style: prefs.rowStyle,
                                    imageStrategy: prefs.imageThumbnailStrategy,
                                    searchQuery: query,
                                    searchSnippet: deepSnippets[item.id],
                                    shortcutIndex: index < 9 ? index + 1 : nil,
                                    showsSourceApp: prefs.recordSourceApp,
                                    isCurrentClipboard: store.currentClipboard?.id == item.id,
                                    fileCheckRevision: router.presentationCount,
                                    imageReleaseRevision: store.imageReleaseRevision,
                                    isSelecting: isSelecting,
                                    isSelected: selectedIDs.contains(item.id),
                                    expiryDate: store.expiryDate(for: item)
                                ) {
                                    if isSelecting {
                                        toggleSelection(item.id)
                                    } else {
                                        requestPaste(item)
                                    }
                                } onToggleSelection: {
                                    toggleSelection(item.id)
                                } onDelete: {
                                    if hoveredItemID == item.id {
                                        hoveredItemID = nil
                                        onHoverItem?(nil)
                                    }
                                    store.delete(item)
                                } onFavorite: {
                                    store.toggleFavorite(item)
                                } onHover: {
                                    keyboardSelectionID = nil
                                    hoveredCurrentItemID = nil
                                    hoveredItemID = item.id
                                    onHoverItem?(item)
                                } onTransform: { transform in
                                    performTransform(item, transform)
                                } onQuickAction: { action in
                                    handleQuickAction(action)
                                } onQuickLook: {
                                    onQuickLook?(item)
                                } onEdit: {
                                    editingTextItem = item
                                }
                            )
                            .id(item.id)
                        }
                    }
                }
                .padding(.horizontal, 2)
                .padding(.vertical, 4)
                .onChange(of: keyboardSelectionID) { _, id in
                    guard let id else { return }
                    if reduceMotion {
                        proxy.scrollTo(id, anchor: .center)
                    } else {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            proxy.scrollTo(id, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    private func groupHeaderTitle(
        for item: ClipboardItem,
        at index: Int,
        in items: [ClipboardItem]
    ) -> String? {
        switch prefs.historyListLayout {
        case .paged:
            return nil
        case .byDay:
            if index > 0,
               Calendar.current.isDate(items[index - 1].createdAt, inSameDayAs: item.createdAt) {
                return nil
            }
            return Self.dayHeader(for: item.createdAt)
        case .byMonth:
            if index > 0 {
                let calendar = Calendar.current
                let previous = calendar.dateComponents([.year, .month], from: items[index - 1].createdAt)
                let current = calendar.dateComponents([.year, .month], from: item.createdAt)
                if previous.year == current.year, previous.month == current.month { return nil }
            }
            return Self.monthHeader(for: item.createdAt)
        }
    }

    private static var headerLocale: Locale {
        Locale(identifier: AppSettings.language.resolvedCode)
    }

    private static func dayHeader(for date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return L10n.t("history.today") }
        if calendar.isDateInYesterday(date) { return L10n.t("history.yesterday") }
        return date.formatted(
            .dateTime.year().month(.abbreviated).day().locale(headerLocale)
        )
    }

    private static func monthHeader(for date: Date) -> String {
        date.formatted(
            .dateTime.year().month(.wide).locale(headerLocale)
        )
    }

    // MARK: - Footer

    private var footer: some View {
        Group {
            if isSelecting {
                selectionFooter
            } else {
                normalFooter
            }
        }
    }

    private var selectionFooter: some View {
        let activeItems = visibleItems
        let selectedItems = activeItems.filter { selectedIDs.contains($0.id) }
        let allSelected = !activeItems.isEmpty && selectedItems.count == activeItems.count
        let allFavorites = !selectedItems.isEmpty && selectedItems.allSatisfy { store.isFavorite($0) }
        let isFavoritesTab = prefs.favoritesEnabled && selectedTab == .favorites
        return HStack(spacing: 8) {
            Button(allSelected ? L10n.t("batch.deselect_all") : L10n.t("batch.select_all")) {
                if allSelected {
                    selectedIDs = []
                } else {
                    selectedIDs = Set(visibleItems.map(\.id))
                }
            }
            .font(.system(size: 10))
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)

            Text(L10n.format("batch.selected_count", selectedItems.count))
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer(minLength: 2)

            if isFavoritesTab {
                Button(L10n.t("batch.remove_favorites")) {
                    store.removeFavorites(selectedItems)
                    selectedIDs.subtract(selectedItems.map(\.id))
                    if selectedIDs.isEmpty { isSelecting = false }
                }
                .font(.system(size: 10))
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .disabled(selectedItems.isEmpty)
            } else {
                Button(allFavorites ? L10n.t("batch.unfavorite") : L10n.t("batch.favorite")) {
                    if allFavorites {
                        store.removeFavorites(selectedItems)
                    } else {
                        store.addFavorites(selectedItems)
                    }
                }
                .font(.system(size: 10))
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .disabled(selectedItems.isEmpty)

                Button(L10n.t("batch.export")) {
                    exportSelectedItems(selectedItems, asFavorites: false)
                }
                .font(.system(size: 10))
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .disabled(selectedItems.isEmpty || isExportingSelection)

                Button(L10n.t("action.delete")) {
                    confirmBatchDelete = true
                }
                .font(.system(size: 10))
                .buttonStyle(.plain)
                .foregroundStyle(.red)
                .disabled(selectedItems.isEmpty)
            }

            if isFavoritesTab {
                Button(L10n.t("batch.export")) {
                    exportSelectedItems(selectedItems, asFavorites: true)
                }
                .font(.system(size: 10))
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .disabled(selectedItems.isEmpty || isExportingSelection)
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 8)
    }

    private var normalFooter: some View {
        HStack(spacing: 12) {
            Toggle(isOn: $store.hotkeyEnabled) {
                Text(L10n.format("hotkey.toggle", HotkeyDisplay.string(prefs.hotkey)))
                    .font(.system(size: 10))
            }
            .toggleStyle(.checkbox)

            if recognizingTextID != nil {
                let progressText = L10n.t(isSlowRecognition ? "action.extracting_text_slow" : "action.extracting_text")
                HStack(spacing: 4) {
                    ProgressView()
                        .controlSize(.mini)
                    Text(progressText)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .help(progressText)
            } else if let recognitionNotice {
                Text(recognitionNotice)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else if let batchNotice {
                Text(batchNotice)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Button {
                purgeInvalid()
            } label: {
                Text(L10n.t("action.purge_invalid"))
                    .font(.system(size: 11))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .disabled(invalidCount == 0)
            .opacity(invalidCount == 0 ? 0.4 : 1)
            .help(
                invalidCount == 0
                    ? L10n.t("action.purge_invalid_none")
                    : L10n.format("action.purge_invalid_help", invalidCount)
            )

            if prefs.favoritesEnabled && selectedTab == .favorites {
                Button(L10n.t("action.clear_favorites")) {
                    requestClearFavorites()
                }
                .font(.system(size: 11))
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .disabled(store.favorites.isEmpty)
            } else {
                Button(L10n.t("action.clear")) {
                    requestClearHistory()
                }
                .font(.system(size: 11))
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 8)
    }
}

private struct HistoryListEntry: View {
    let headerTitle: String?
    let row: HistoryRow

    var body: some View {
        VStack(spacing: 0) {
            if let headerTitle {
                HistoryGroupHeader(title: headerTitle)
            }
            row
        }
    }
}

private struct HistoryGroupHeader: View {
    let title: String

    var body: some View {
        HStack {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 4)
        .padding(.top, 8)
        .padding(.bottom, 2)
    }
}

struct HistoryRow: View {
    let item: ClipboardItem
    /// Plain reference: the enclosing `HistoryRootView` already observes the
    /// store, so a per-row subscription only causes redundant invalidations.
    let store: ClipboardStore
    var isHighlighted: Bool
    var showsDelete: Bool = true
    var showsFavorite: Bool = true
    var style: RowStyle = .detailed
    /// How image thumbnails fit their square tile (resolution unchanged).
    var imageStrategy: ImageThumbnailStrategy = .adaptive
    /// Active search query, highlighted in the displayed text.
    var searchQuery: String = ""
    /// Body snippet around a match, shown instead of the short preview.
    var searchSnippet: String? = nil
    /// Position in the visible list (1-based) when within the ⌘-number range.
    var shortcutIndex: Int? = nil
    /// Whether to show the source app icon.
    var showsSourceApp: Bool = true
    /// Marks the entry that matches the live "current clipboard" strip, so the
    /// duplicate shown in the list reads as the same item rather than a new one.
    var isCurrentClipboard: Bool = false
    /// Re-checks referenced file paths when the panel is reopened.
    var fileCheckRevision: UInt = 0
    /// Bumped when image caches are released after hiding the panel.
    var imageReleaseRevision: UInt64 = 0
    /// Multi-select mode: tapping the row toggles selection instead of pasting.
    var isSelecting: Bool = false
    var isSelected: Bool = false
    var expiryDate: Date? = nil
    var onPaste: () -> Void
    var onToggleSelection: () -> Void = {}
    var onDelete: () -> Void
    var onFavorite: () -> Void
    var onHover: () -> Void
    var onTransform: (TextTransform) -> Void = { _ in }
    var onQuickAction: (RowQuickAction) -> Void = { _ in }
    var onQuickLook: () -> Void = {}
    var onEdit: () -> Void = {}

    @State private var thumb: NSImage?
    @State private var swatch: NSColor?
    @State private var hovering = false
    /// Number of referenced files that no longer exist (file clips only).
    @State private var missingFileCount = 0
    /// Link detected in a text clip, for the "open link" action.
    @State private var linkURL: URL?

    private var favorited: Bool {
        store.isFavorite(item)
    }

    private var hasMissingFiles: Bool { missingFileCount > 0 }

    /// A matched body snippet replaces the short preview when present.
    private func displayText(_ fallback: String) -> String {
        if item.type == .text, let searchSnippet, !searchSnippet.isEmpty {
            return ZeroWidth.visible(searchSnippet)
        }
        return ZeroWidth.visible(fallback)
    }

    /// Plain Text when there is no active query; only builds an
    /// AttributedString when search highlighting is actually needed.
    private func renderedText(_ text: String) -> Text {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return Text(text) }
        let parsed = SearchQueryParser.parse(q)
        guard !parsed.invalidRegex, !parsed.terms.isEmpty else { return Text(text) }
        var attributed = AttributedString(text)
        for term in parsed.terms where !term.isEmpty {
            var searchRange = attributed.startIndex..<attributed.endIndex
            while let found = attributed[searchRange].range(
                of: term,
                options: [.caseInsensitive, .diacriticInsensitive]
            ) {
                attributed[found].backgroundColor = Color.accentColor.opacity(0.30)
                attributed[found].foregroundColor = Color.primary
                searchRange = found.upperBound..<attributed.endIndex
                if found.isEmpty { break }
            }
        }
        return Text(attributed)
    }

    var body: some View {
        HStack(spacing: horizontalSpacing) {
            if isSelecting {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.6))
                    .accessibilityHidden(true)
            }
            leading

            if isSingleLine {
                renderedText(displayText(compactTitle))
                    .lineLimit(1)
                    .font(.system(size: titleFontSize))
                sourceBadge
                if hasMissingFiles { missingFileBadge }
                if isCurrentClipboard { currentMarker }
                if let expiryDate { expiryBadge(expiryDate) }
                Spacer(minLength: 4)
                Text(shortTime)
                    .font(.system(size: metaFontSize))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .fixedSize()
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    renderedText(displayText(item.preview))
                        .lineLimit(2)
                        .font(.system(size: 12.5))
                    HStack(spacing: 4) {
                        sourceBadge
                        if hasMissingFiles { missingFileBadge }
                        if isCurrentClipboard { currentMarker }
                        if let expiryDate { expiryBadge(expiryDate) }
                        Text(subtitle)
                            .font(.system(size: 10))
                            .foregroundStyle(hasMissingFiles ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.tertiary))
                    }
                }
                Spacer(minLength: 4)
            }

            HStack(spacing: accessorySpacing) {
                if let shortcutIndex { shortcutBadge(shortcutIndex) }
                if showsFavorite { favoriteButton }
                if showsDelete { deleteButton }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, verticalPadding)
        .background(rowBackground)
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onTapGesture {
            if isSelecting {
                onToggleSelection()
            } else {
                onPaste()
            }
        }
        .onHover { isHovering in
            if isHovering {
                guard !hovering else { return }
                hovering = true
                onHover()
                // Set rather than push: the panel can hide while the pointer
                // is still over a row, and a pushed cursor would stay stuck
                // on the cursor stack.
                NSCursor.pointingHand.set()
            } else {
                resetHoverState()
            }
        }
        .onDrag { dragProvider() }
        .contextMenu {
            if canQuickLook {
                Button(L10n.t("action.quick_look"), action: onQuickLook)
            }
            if let url = linkURL {
                Button(L10n.t("action.open_link")) { onQuickAction(.openURL(url)) }
            }
            if item.type == .file {
                let files = existingFilePaths
                if let first = files.first {
                    Button(L10n.t("action.open_file")) { onQuickAction(.openFile(first)) }
                }
                if !files.isEmpty {
                    Button(L10n.t("action.reveal_in_finder")) { onQuickAction(.revealFiles(files)) }
                }
                if !item.filePaths.isEmpty {
                    Button(L10n.t("action.copy_path")) {
                        onQuickAction(.copyToPasteboard(filePathsText(for: item)))
                    }
                    Button(L10n.t("action.copy_name")) {
                        onQuickAction(.copyToPasteboard(fileNamesText(for: item)))
                    }
                }
            }
            if linkURL != nil || (item.type == .file && !item.filePaths.isEmpty) {
                Divider()
            }
            if item.type == .text {
                Button(L10n.t("action.search_web")) {
                    let query = store.loadTextPreview(for: item, maxChars: 100) ?? item.preview
                    guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                    onQuickAction(.searchWeb(query))
                }
                if store.payloadExists(for: item) {
                    Menu(L10n.t("action.transform")) {
                        ForEach(TextTransform.allCases) { transform in
                            if transform.startsGroup { Divider() }
                            Button(L10n.t(transform.titleKey)) {
                                onTransform(transform)
                            }
                        }
                    }
                    Button(L10n.t("action.edit_text")) {
                        onEdit()
                    }
                    Button(L10n.t("action.export_text")) {
                        presentSavePanel(
                            name: suggestedTextFileName(for: item),
                            allowedType: .plainText
                        ) { url in
                            guard let text = store.loadFullText(for: item) else { return }
                            try? text.write(to: url, atomically: true, encoding: .utf8)
                        }
                    }
                }
            }
            if let imageURL = imageExportURL(for: item) {
                Button(L10n.t("action.open_in_preview")) {
                    onQuickAction(.openInPreview(imageURL))
                }
                Button(L10n.t("action.extract_text")) {
                    onQuickAction(.recognizeText(item))
                }
                let ext = imageURL.pathExtension.isEmpty ? "png" : imageURL.pathExtension
                Button(L10n.t("action.export_image")) {
                    onQuickAction(.saveFile(source: imageURL, suggestedName: "Image.\(ext)"))
                }
            }
            if showsDelete {
                Menu(expiryDate == nil
                     ? L10n.t("action.expire")
                     : L10n.format("action.expires_at", expiryDate?.formatted(date: .omitted, time: .shortened) ?? "")) {
                    Button(L10n.format("action.expire_minutes", 5)) {
                        store.setItemExpiry(item, seconds: 5 * 60)
                    }
                    Button(L10n.format("action.expire_minutes", 60)) {
                        store.setItemExpiry(item, seconds: 60 * 60)
                    }
                    Button(L10n.format("action.expire_minutes", 1440)) {
                        store.setItemExpiry(item, seconds: 24 * 60 * 60)
                    }
                    if expiryDate != nil {
                        Divider()
                        Button(L10n.t("action.clear_expiry")) {
                            store.setItemExpiry(item, seconds: nil)
                        }
                    }
                }
            }
            if showsFavorite {
                Button(favorited ? L10n.t("action.unfavorite") : L10n.t("action.favorite"), action: onFavorite)
            }
            if showsDelete {
                Button(L10n.t("action.delete"), role: .destructive, action: onDelete)
            }
        }
        .task(id: "\(item.id.uuidString)-\(style.rawValue)-\(fileCheckRevision)") {
            swatch = (item.type == .text)
                ? ColorMatcher.color(from: item.preview)
                : nil
            linkURL = item.type == .text
                ? detectedWebURL(in: store.loadTextPreview(for: item, maxChars: 400) ?? item.preview)
                : nil
            if item.type == .file {
                // File existence checks hit the disk; keep them off the main actor.
                let store = self.store
                let item = self.item
                missingFileCount = await Task.detached(priority: .utility) {
                    store.missingFilePaths(for: item).count
                }.value
                guard !Task.isCancelled else { return }
            } else {
                missingFileCount = 0
            }
            guard style == .detailed, item.type == .image, !Task.isCancelled else {
                thumb = nil
                return
            }
            let box = await Task.detached(priority: .utility) {
                ClipboardStore.loadThumbnailImage(for: item, maxPixel: 64)
            }.value
            guard !Task.isCancelled else { return }
            thumb = box.image
        }
        .onChange(of: imageReleaseRevision) { _, _ in
            thumb = nil
            resetHoverState()
        }
        .onChange(of: fileCheckRevision) { _, _ in
            resetHoverState()
        }
        .onDisappear {
            thumb = nil
            // Rows can be removed (filtering, deletion) while still hovered.
            resetHoverState()
        }
    }

    /// Clears hover state and restores the cursor without touching the cursor
    /// stack (the panel can close while the pointer is still over a row).
    private func resetHoverState() {
        guard hovering else { return }
        hovering = false
        NSCursor.arrow.set()
    }

    @ViewBuilder
    private var leading: some View {
        if let swatch {
            ColorSwatch(color: swatch, size: iconSize)
        } else if isSingleLine {
            Image(systemName: Palette.symbol(for: item))
                .font(.system(size: iconSize * 0.6, weight: .semibold))
                .foregroundStyle(Palette.accent(for: item.type))
                .frame(width: iconSize, height: iconSize)
        } else {
            iconTile
        }
    }

    private var isSingleLine: Bool { style != .detailed }

    private var iconSize: CGFloat {
        switch style {
        case .detailed: return 32
        case .compact: return 20
        case .dense: return 16
        }
    }

    private var horizontalSpacing: CGFloat {
        switch style {
        case .detailed: return 10
        case .compact: return 8
        case .dense: return 6
        }
    }

    private var verticalPadding: CGFloat {
        switch style {
        case .detailed: return 7
        case .compact: return 5
        case .dense: return 3
        }
    }

    private var titleFontSize: CGFloat { style == .dense ? 12 : 12.5 }
    private var metaFontSize: CGFloat { style == .dense ? 9 : 10 }
    private var actionSize: CGFloat {
        switch style {
        case .detailed: return 20
        case .compact: return 18
        case .dense: return 16
        }
    }
    private var accessorySpacing: CGFloat { style == .dense ? 3 : 5 }

    private func expiryBadge(_ date: Date) -> some View {
        Image(systemName: "hourglass")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(.orange)
            .help(L10n.format("action.expires_at", date.formatted(date: .omitted, time: .shortened)))
            .accessibilityLabel(L10n.format("action.expires_at", date.formatted(date: .omitted, time: .shortened)))
    }

    private var missingFileBadge: some View {
        Image(systemName: "exclamationmark.triangle.fill")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(.orange)
            .help(L10n.t("file.missing_badge"))
    }

    /// Ties the history entry to the live "current clipboard" strip above, so
    /// the same content isn't mistaken for two separate items.
    private var currentMarker: some View {
        Text(L10n.t("row.current"))
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(Color.accentColor)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Color.accentColor.opacity(0.16), in: Capsule())
            .help(L10n.t("row.current.help"))
    }

    /// Small icon of the app this clip was copied from.
    @ViewBuilder
    private var sourceBadge: some View {
        if let sourceIcon {
            Image(nsImage: sourceIcon)
                .resizable()
                .frame(width: 13, height: 13)
                .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
                .help(sourceAppName ?? "")
        }
    }

    private var sourceIcon: NSImage? {
        guard showsSourceApp, let bundleID = item.sourceBundleID else { return nil }
        return AppInfo.icon(forBundleID: bundleID)
    }

    private var sourceAppName: String? {
        guard showsSourceApp, let bundleID = item.sourceBundleID else { return nil }
        return AppInfo.name(forBundleID: bundleID)
    }

    /// File paths for a file clip that still exist on disk.
    private var existingFilePaths: [String] {
        guard item.type == .file else { return [] }
        return item.filePaths.filter { FileManager.default.fileExists(atPath: $0) }
    }

    /// Whether the clip has a local file Quick Look can display.
    private var canQuickLook: Bool {
        switch item.type {
        case .text:
            return store.payloadExists(for: item)
        case .image:
            return imageExportURL(for: item) != nil
        case .file:
            return !existingFilePaths.isEmpty
        }
    }

    /// Keycap hint (`⌘1`…`⌘9`) marking the quick-paste shortcuts.
    private func shortcutBadge(_ index: Int) -> some View {
        Text("⌘\(index)")
            .font(.system(size: 9, weight: .semibold, design: .rounded))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color.primary.opacity(hovering ? 0.14 : 0.07))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
            )
            .help(L10n.format("shortcut.quick_paste", index))
    }

    /// Drag payload: text as a string, images and files as their stored file URL.
    private func dragProvider() -> NSItemProvider {
        switch item.type {
        case .text:
            guard let text = store.loadFullText(for: item), !text.isEmpty else {
                return NSItemProvider()
            }
            return NSItemProvider(object: text as NSString)
        case .image:
            if let url = DiskStorage.shared.existingPayloadURL(relativePath: item.payloadRelativePath),
               let provider = NSItemProvider(contentsOf: url) {
                // Finder derives the dropped name from `suggestedName`; without
                // it, disk images and other types get a generic UTI name.
                let ext = url.pathExtension.isEmpty ? "png" : url.pathExtension
                provider.suggestedName = "Image.\(ext)"
                return provider
            }
            return NSItemProvider()
        case .file:
            let existing = item.filePaths.filter { FileManager.default.fileExists(atPath: $0) }
            if existing.count == 1 {
                let url = URL(fileURLWithPath: existing[0])
                guard let provider = NSItemProvider(contentsOf: url) else { return NSItemProvider() }
                provider.suggestedName = url.lastPathComponent
                return provider
            }
            if existing.count > 1,
               let directory = makeDragExportFolder(for: existing),
               let provider = NSItemProvider(contentsOf: directory) {
                provider.suggestedName = directory.lastPathComponent
                return provider
            }
            return NSItemProvider()
        }
    }

    /// Builds a temporary folder holding a multi-file clip (hard links where
    /// possible, copies otherwise) so it can be dragged out as one folder.
    private func makeDragExportFolder(for paths: [String]) -> URL? {
        let firstName = URL(fileURLWithPath: paths[0]).deletingPathExtension().lastPathComponent
        guard let directory = DiskStorage.shared.makeDragExportDirectory(named: firstName) else {
            return nil
        }
        var used = Set<String>()
        for path in paths {
            let source = URL(fileURLWithPath: path)
            var name = source.lastPathComponent
            if name.isEmpty { name = "File" }
            if used.contains(name) {
                let base = source.deletingPathExtension().lastPathComponent
                let ext = source.pathExtension
                var index = 2
                repeat {
                    name = ext.isEmpty ? "\(base) \(index)" : "\(base) \(index).\(ext)"
                    index += 1
                } while used.contains(name)
            }
            used.insert(name)
            let destination = directory.appendingPathComponent(name)
            if (try? FileManager.default.linkItem(at: source, to: destination)) == nil {
                try? FileManager.default.copyItem(at: source, to: destination)
            }
        }
        return directory
    }

    private var favoriteButton: some View {
        let label = favorited ? L10n.t("action.unfavorite") : L10n.t("action.favorite")
        return Image(systemName: favorited ? "star.fill" : "star")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(favorited ? Color.yellow : Color.secondary.opacity(0.55))
            .frame(width: actionSize, height: actionSize)
            .contentShape(Rectangle())
            .highPriorityGesture(TapGesture().onEnded { onFavorite() })
            .help(label)
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isButton)
    }

    private var deleteButton: some View {
        Image(systemName: "xmark")
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.secondary.opacity(hovering ? 0.9 : 0.45))
            .frame(width: actionSize, height: actionSize)
            .contentShape(Rectangle())
            .highPriorityGesture(TapGesture().onEnded { onDelete() })
            .help(L10n.t("action.delete"))
            .accessibilityLabel(L10n.t("action.delete"))
            .accessibilityAddTraits(.isButton)
    }

    private var compactTitle: String {
        switch item.type {
        case .text:
            return item.preview
        case .image:
            if let w = item.imagePixelWidth, let h = item.imagePixelHeight {
                return "\(w)×\(h)"
            }
            return item.preview
        case .file:
            return item.preview
        }
    }

    private var shortTime: String {
        item.createdAt.formatted(date: .omitted, time: .shortened)
    }

    @ViewBuilder
    private var rowBackground: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        if isSelected && isSelecting {
            shape.fill(Color.accentColor.opacity(0.18))
        } else if isHighlighted {
            shape.fill(Color.accentColor.opacity(0.14))
        } else if hovering {
            shape.fill(Color.primary.opacity(0.05))
        } else {
            Color.clear
        }
    }

    private var iconTile: some View {
        IconTile(
            systemName: Palette.symbol(for: item),
            color: Palette.accent(for: item.type),
            size: 32,
            image: item.type == .image ? thumb : nil,
            imageStrategy: imageStrategy
        )
    }

    private var subtitle: String {
        let time = item.createdAt.formatted(date: .omitted, time: .shortened)
        switch item.type {
        case .text:
            return L10n.format("row.text", item.textLength, time)
        case .image:
            if let w = item.imagePixelWidth, let h = item.imagePixelHeight {
                return L10n.format("row.image", "\(w)×\(h)", time)
            }
            return L10n.format("row.image_plain", time)
        case .file:
            return L10n.format("row.file", item.filePaths.count, time)
        }
    }
}

/// Sheet for editing a text clip before copying it. The edited result is added
/// as the newest entry and copied, so the original stays available.
private struct TextEditSheet: View {
    let item: ClipboardItem
    @ObservedObject var store: ClipboardStore
    var onCancel: () -> Void
    var onCopy: (ClipboardItem?) -> Void

    @State private var text = ""
    @State private var didLoad = false
    @FocusState private var editorFocused: Bool

    private var canCopy: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L10n.t("edit.title"))
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Text("\(text.count)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
            TextEditor(text: $text)
                .font(.system(size: 12, design: .monospaced))
                .focused($editorFocused)
                .frame(minWidth: 440, minHeight: 280)
                .padding(4)
                .insetSurface(cornerRadius: 10, opacity: 0.06)
                .accessibilityLabel(L10n.t("edit.title"))
            HStack(spacing: 8) {
                Text(L10n.t("edit.hint"))
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                Spacer()
                Button(L10n.t("action.cancel"), action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(L10n.t("edit.copy")) {
                    onCopy(store.editAndCopyText(item, text: text))
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canCopy)
            }
        }
        .padding(14)
        .frame(width: 480, height: 380)
        .onAppear {
            guard !didLoad else { return }
            didLoad = true
            text = store.loadFullText(for: item) ?? ""
            editorFocused = true
        }
    }
}

struct ItemDetailPane: View {
    let item: ClipboardItem
    @ObservedObject var store: ClipboardStore
    /// Called with this preview's item id after an action makes it stale
    /// (transform, OCR, delete), so the host can close the popover only if it
    /// still shows the same item.
    var onClose: ((UUID) -> Void)? = nil
    @ObservedObject private var prefs = AppPreferences.shared

    @Environment(\.displayScale) private var displayScale
    @State private var textBody: String?
    @State private var previewImage: NSImage?
    @State private var byteSize: Int64?
    @State private var loadFailed = false
    @State private var isLoading = false
    /// For file clips: paths that are gone, and those still present.
    @State private var missingPaths: Set<String> = []
    @State private var existingPaths: [String] = []
    /// Image OCR progress and inline failure notice.
    @State private var isExtractingText = false
    @State private var extractionNotice: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if let swatch {
                    ColorSwatch(color: swatch, size: 26)
                } else {
                    IconTile(
                        systemName: typeIcon,
                        color: Palette.accent(for: item.type),
                        size: 26
                    )
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(typeTitle)
                        .font(.system(size: 13, weight: .semibold))
                    Text(item.createdAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                HStack(spacing: 6) {
                    primaryActions
                    if hasOverflowActions {
                        overflowMenu
                    }
                }
            }

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .insetSurface(cornerRadius: 12, opacity: 0.05)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            HStack(alignment: .center, spacing: 6) {
                Text(extractionNotice ?? metaText)
                    .font(.system(size: 10))
                    .foregroundStyle(
                        extractionNotice == nil
                            ? AnyShapeStyle(.tertiary)
                            : AnyShapeStyle(Color.orange)
                    )
                    .lineLimit(2)
                Spacer(minLength: 4)
                if prefs.favoritesEnabled {
                    favoriteButton
                }
                if isInHistory {
                    deleteButton
                }
            }
        }
        .padding(14)
        .frame(width: PanelMetrics.detailWidth, height: PanelMetrics.detailHeight)
        .id(prefs.localizationRevision)
        .task(id: item.id) {
            await loadDetail()
        }
        .onDisappear {
            previewImage = nil
            textBody = nil
        }
    }

    @ViewBuilder
    private var content: some View {
        switch item.type {
        case .text:
            if let swatch {
                VStack(spacing: 12) {
                    ColorSwatch(color: swatch, size: 132)
                    if let textBody {
                        Text(ZeroWidth.visible(textBody))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let textBody {
                ThinScrollView {
                    Text(ZeroWidth.visible(textBody))
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
            } else if isLoading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                placeholder(L10n.t("detail.missing_text"))
            }
        case .image:
            if let previewImage {
                Image(nsImage: previewImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(8)
            } else if isLoading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                placeholder(loadFailed ? L10n.t("detail.missing_image") : L10n.t("detail.no_preview"))
            }
        case .file:
            ThinScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(item.filePaths.enumerated()), id: \.offset) { _, path in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            if missingPaths.contains(path) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(.orange)
                            }
                            Text(path)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(missingPaths.contains(path) ? Color.orange : Color.primary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 2)
                        }
                    }
                }
                .padding(10)
            }
        }
    }

    private func placeholder(_ message: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Primary actions stay visible; the rest live in the overflow menu.
    @ViewBuilder
    private var primaryActions: some View {
        switch item.type {
        case .text:
            actionButton("magnifyingglass", help: L10n.t("action.search_web"), action: searchInBrowser)
            transformMenu
        case .file:
            let files = existingPaths
            if let first = files.first {
                actionButton("arrow.up.forward.app", help: L10n.t("action.open_file")) {
                    NSWorkspace.shared.open(URL(fileURLWithPath: first))
                }
            }
            if !files.isEmpty {
                actionButton("folder", help: L10n.t("action.reveal_in_finder")) {
                    NSWorkspace.shared.activateFileViewerSelecting(files.map { URL(fileURLWithPath: $0) })
                }
            }
        case .image:
            if let imageURL = imageExportURL(for: item) {
                actionButton("eye", help: L10n.t("action.open_in_preview")) {
                    openInPreview(imageURL)
                }
                if isExtractingText {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 24, height: 24)
                        .help(L10n.t("action.extracting_text"))
                } else {
                    actionButton("text.viewfinder", help: L10n.t("action.extract_text")) {
                        extractText()
                    }
                }
            }
        }
    }

    /// Whether the current item has actions that don't fit in the header.
    private var hasOverflowActions: Bool {
        switch item.type {
        case .text: return linkURL != nil || store.payloadExists(for: item)
        case .file: return !item.filePaths.isEmpty
        case .image: return imageExportURL(for: item) != nil
        }
    }

    /// Grey ellipsis button that collapses less-used actions into a menu.
    private var overflowMenu: some View {
        Menu {
            overflowActions
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .frame(width: 24, height: 24)
        .background(Color.primary.opacity(0.06), in: Circle())
        .contentShape(Circle())
        .help(L10n.t("action.more"))
        .accessibilityLabel(L10n.t("action.more"))
    }

    @ViewBuilder
    private var overflowActions: some View {
        switch item.type {
        case .text:
            if let linkURL {
                Button(L10n.t("action.open_link")) {
                    NSWorkspace.shared.open(linkURL)
                }
            }
            if store.payloadExists(for: item) {
                Button(L10n.t("action.export_text")) {
                    exportText()
                }
            }
        case .file:
            Button(L10n.t("action.copy_path")) {
                store.copyText(filePathsText(for: item))
            }
            Button(L10n.t("action.copy_name")) {
                store.copyText(fileNamesText(for: item))
            }
        case .image:
            Button(L10n.t("action.export_image")) {
                exportImage()
            }
        }
    }

    /// True only for items actually stored in history. Favorites have their own
    /// copy and are removed by unfavoriting, not by deleting history.
    private var isInHistory: Bool {
        store.items.contains { $0.id == item.id }
    }

    /// Extracts text from the image and closes the popover on success.
    private func extractText() {
        guard !isExtractingText else { return }
        isExtractingText = true
        extractionNotice = nil
        Task { @MainActor in
            let newItem = await store.extractText(from: item)
            isExtractingText = false
            if newItem != nil {
                onClose?(item.id)
            } else {
                extractionNotice = L10n.t("action.extract_text_failed")
            }
        }
    }

    private var favoriteButton: some View {
        let favorited = store.isFavorite(item)
        let label = favorited ? L10n.t("action.unfavorite") : L10n.t("action.favorite")
        return Button {
            toggleFavorite()
        } label: {
            Image(systemName: favorited ? "star.fill" : "star")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(favorited ? Color.yellow : Color.secondary.opacity(0.6))
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }

    /// Toggling a favorite-only copy removes it from the list, so close the
    /// popover; history items remain visible and keep the preview open.
    private func toggleFavorite() {
        let wasFavoriteOnly = !isInHistory && store.favorites.contains { $0.id == item.id }
        store.toggleFavorite(item)
        if wasFavoriteOnly { onClose?(item.id) }
    }

    private var deleteButton: some View {
        Button {
            store.delete(item)
            onClose?(item.id)
        } label: {
            Image(systemName: "trash")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L10n.t("action.delete"))
        .accessibilityLabel(L10n.t("action.delete"))
    }

    private func actionButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .background(Color.primary.opacity(0.06), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    private var transformMenu: some View {
        Menu {
            ForEach(TextTransform.allCases) { transform in
                if transform.startsGroup { Divider() }
                Button(L10n.t(transform.titleKey)) {
                    if store.convertText(item, using: transform) != nil {
                        onClose?(item.id)
                    }
                }
            }
        } label: {
            Image(systemName: "wand.and.stars")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .frame(width: 24, height: 24)
        .background(Color.primary.opacity(0.06), in: Circle())
        .contentShape(Circle())
        .help(L10n.t("action.transform"))
        .accessibilityLabel(L10n.t("action.transform"))
    }

    private var linkURL: URL? {
        guard item.type == .text, let textBody else { return nil }
        return detectedWebURL(in: textBody)
    }

    /// Opens the default browser searching the item's text.
    private func searchInBrowser() {
        let raw = textBody ?? store.loadTextPreview(for: item, maxChars: 100) ?? ""
        let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        let engine = prefs.searchEngine
        guard let url = SearchEngine.url(
            for: String(query.prefix(100)),
            engine: engine,
            customTemplate: prefs.searchEngineTemplate
        ) else { return }
        NSWorkspace.shared.open(url)
    }

    private func exportText() {
        guard store.payloadExists(for: item) else { return }
        presentSavePanel(name: suggestedTextFileName(for: item), allowedType: .plainText) { url in
            // `textBody` is only a bounded preview, so always reload the full
            // body. Load it after the user picks a destination so cancelling
            // the panel doesn't read a large clip.
            guard let text = store.loadFullText(for: item) else { return }
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private func exportImage() {
        guard let source = imageExportURL(for: item) else { return }
        let ext = source.pathExtension.isEmpty ? "png" : source.pathExtension
        presentSavePanel(name: "Image.\(ext)", allowedType: nil) { url in
            copyFileReplacingDestination(from: source, to: url)
        }
    }

    private var metaText: String {
        var parts: [String] = []
        switch item.type {
        case .text:
            parts.append(L10n.format("detail.chars", item.textLength))
        case .image:
            if let w = item.imagePixelWidth, let h = item.imagePixelHeight {
                parts.append("\(w)×\(h)")
            }
        case .file:
            parts.append(L10n.format("detail.files_count", item.filePaths.count))
        }
        if let byteSize {
            parts.append(Self.formatBytes(byteSize))
        }
        if prefs.recordSourceApp, let bundleID = item.sourceBundleID {
            parts.append(AppInfo.name(forBundleID: bundleID))
        }
        return parts.joined(separator: " · ")
    }

    private var typeIcon: String {
        Palette.symbol(for: item)
    }

    private var swatch: NSColor? {
        guard item.type == .text else { return nil }
        return ColorMatcher.color(from: item.preview)
    }

    private var typeTitle: String {
        switch item.type {
        case .text: return L10n.t("detail.text")
        case .image: return L10n.t("detail.image")
        case .file: return L10n.t("detail.file")
        }
    }

    @MainActor
    private func loadDetail() async {
        textBody = nil
        previewImage = nil
        byteSize = nil
        loadFailed = false
        isLoading = true
        missingPaths = []
        existingPaths = []

        byteSize = store.payloadByteSize(for: item)

        switch item.type {
        case .text:
            textBody = store.loadTextPreview(for: item, maxChars: 4000)
            if textBody == nil { loadFailed = true }
        case .image:
            if !store.payloadExists(for: item) {
                loadFailed = true
            } else {
                // Decode enough pixels for the current screen instead of a
                // fixed 360 px cap, which looked visibly soft on Retina.
                let scale = max(displayScale, NSScreen.main?.backingScaleFactor ?? 1)
                let maxPixel = PanelMetrics.detailPreviewMaxPixel(displayScale: scale)
                let box = await Task.detached(priority: .userInitiated) {
                    ClipboardStore.decodeHoverPreviewImage(for: item, maxPixel: maxPixel)
                }.value
                guard !Task.isCancelled else { return }
                if box.image == nil {
                    loadFailed = true
                } else {
                    previewImage = box.image
                }
            }
        case .file:
            // File existence checks hit the disk; keep them off the main actor.
            let store = self.store
            let item = self.item
            let missing = await Task.detached(priority: .utility) {
                Set(store.missingFilePaths(for: item))
            }.value
            guard !Task.isCancelled else { return }
            missingPaths = missing
            existingPaths = item.filePaths.filter { !missing.contains($0) }
        }

        guard !Task.isCancelled else { return }
        isLoading = false
    }

    private static func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB, .useBytes]
        return formatter.string(fromByteCount: bytes)
    }
}
