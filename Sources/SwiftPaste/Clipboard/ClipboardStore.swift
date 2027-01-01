import Foundation
import AppKit
import Combine
import ImageIO
import UniformTypeIdentifiers

/// Lets a decoded image cross a background-to-main actor hop safely;
/// NSImage is immutable once loaded and only read on the main actor.
struct SendableImage: @unchecked Sendable {
    let image: NSImage?
}

@MainActor
final class ClipboardStore: ObservableObject {
    static let shared = ClipboardStore()

    /// Metadata list only — never full text/images.
    @Published private(set) var items: [ClipboardItem] = []
    /// Favorites metadata only — payloads stay on disk under favorites/.
    @Published private(set) var favorites: [ClipboardItem] = []
    /// Bumped when list contents/identities change so views can key tasks
    /// without rebuilding UUID arrays on every render.
    @Published private(set) var historyRevision: UInt64 = 0
    @Published private(set) var favoritesRevision: UInt64 = 0
    /// Bumped when cached image previews are dropped (e.g. panel hides).
    @Published private(set) var imageReleaseRevision: UInt64 = 0
    /// Bumped when per-item expiration deadlines change.
    @Published private(set) var expiryRevision: UInt64 = 0
    /// Live system pasteboard snapshot (metadata only).
    @Published private(set) var currentClipboard: ClipboardItem?
    /// True when current content already exists in history (not re-recorded).
    @Published private(set) var currentExistsInHistory = false
    /// True when the configured storage limit is exceeded; drives the panel
    /// reminder. Updated by background checks, never by scanning on the main actor.
    @Published private(set) var storageLimitExceeded = false
    /// How many bytes the storage folder exceeds the current limit by.
    @Published private(set) var storageLimitOverBytes: Int64 = 0

    @Published private(set) var recordingEnabled: Bool = AppSettings.recordingEnabled {
        didSet { AppSettings.recordingEnabled = recordingEnabled }
    }
    /// Wall-clock deadline for a timed pause, when one is active.
    @Published private(set) var pauseUntil: Date?
    @Published var hotkeyEnabled: Bool = AppSettings.hotkeyEnabled {
        didSet {
            AppSettings.hotkeyEnabled = hotkeyEnabled
            HotkeyManager.shared.applyFromSettings()
        }
    }

    private let storage = DiskStorage.shared
    /// Change count of the last pasteboard write made by SwiftPaste itself, so
    /// the monitor doesn't record our own click-to-paste as a new copy.
    private var selfWrittenChangeCount: Int?
    /// Distinguishes delayed paste syncs when several items are pasted quickly.
    private var pasteSequence: UInt = 0
    private var knownHashes: Set<String> = []
    private var favoriteHashes: Set<String> = []
    /// Ephemeral payload used only for the live "current" strip when not in history.
    private var ephemeralCurrentPath: String?
    /// Timestamp of the last storage-limit measurement for panel-open throttling.
    private var lastStorageLimitCheck: Date?

    /// Small thumbnails reused across row appearances. Rows come and go while
    /// scrolling; re-reading and downsampling the same image every time is pure
    /// CPU/disk waste. Bounded so a long session with many images stays cheap.
    private nonisolated(unsafe) static let thumbnailCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 64
        cache.totalCostLimit = 1024 * 1024
        return cache
    }()

    /// Pending auto-resume and clipboard-clear timers.
    private var pauseResumeTask: Task<Void, Never>?
    private var clipboardClearTask: Task<Void, Never>?
    /// Periodic age-based cleanup check; kept alive for the app lifetime.
    private var maintenanceTask: Task<Void, Never>?
    /// Workspace notifications for optional sleep/lock clipboard clearing.
    private var systemObservers: [NSObjectProtocol] = []
    /// Monotonic token so an older storage scan can't overwrite a newer one.
    private var storageLimitCheckGeneration: UInt = 0
    /// Monotonic token used to discard captures that finish after a newer
    /// change or a forced refresh.
    private var captureGeneration: UInt = 0
    /// Optional per-item expiration deadlines, persisted in metadata.
    private var itemExpiries: [UUID: Date] = [:]
    private var expiryTask: Task<Void, Never>?

    private init() {}

    func bootstrap() {
        items = storage.loadIndex()
        favorites = storage.loadFavorites()
        historyRevision &+= 1
        favoritesRevision &+= 1
        knownHashes = Set(items.map(\.contentHash))
        favoriteHashes = Set(favorites.map(\.contentHash))
        recordingEnabled = AppSettings.recordingEnabled
        hotkeyEnabled = AppSettings.hotkeyEnabled
        restoreRecordingPause()
        itemExpiries = storage.loadItemExpiries()
        refreshFromPasteboard(NSPasteboard.general, force: true)
        // A clipboard that survived a relaunch should still respect auto-clear.
        updateClipboardClearSchedule()
        runAutomaticCleanup()
        purgeExpiredItems()
        scheduleExpiryTimer()
        startMaintenanceTimer()
        observeSystemEvents()
        Task { @MainActor [weak self] in
            await self?.enforceStorageLimitIfNeeded()
        }
    }

    private func observeSystemEvents() {
        guard systemObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.willSleepNotification,
            NSWorkspace.screensDidSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification
        ]
        for name in names {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.clearClipboardForSystemEventIfNeeded()
                }
            }
            systemObservers.append(token)
        }
    }

    private func clearClipboardForSystemEventIfNeeded() {
        guard AppSettings.clearClipboardOnSleep else { return }
        cancelScheduledClipboardClear()
        NSPasteboard.general.clearContents()
        discardCurrentClipboard()
        AppLog.shared.log("cleared clipboard on sleep/lock")
    }

    private func startMaintenanceTimer() {
        maintenanceTask?.cancel()
        maintenanceTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(3600))
                } catch {
                    return
                }
                guard let self, !Task.isCancelled else { return }
                self.runAutomaticCleanup()
                await self.enforceStorageLimitIfNeeded()
            }
        }
    }

    func isFavorite(_ item: ClipboardItem) -> Bool {
        favoriteHashes.contains(item.contentHash)
    }

    /// Toggle favorite. Stores a disk-backed metadata copy; heavy body never stays in RAM.
    @discardableResult
    func toggleFavorite(_ item: ClipboardItem) -> Bool {
        if BackupActivity.isActive {
            return favoriteHashes.contains(item.contentHash)
        }
        if favoriteHashes.contains(item.contentHash) {
            removeFavorite(hash: item.contentHash)
            return false
        } else {
            addFavorite(from: item)
            return true
        }
    }

    private func addFavorite(from item: ClipboardItem) {
        guard !item.isEmpty else { return }
        guard !favoriteHashes.contains(item.contentHash) else { return }

        let id = UUID()
        var path: String?
        var inlineBody: String?
        switch item.type {
        case .text:
            // Keep small/medium text searchable in SQLite; only oversized text
            // needs a separate payload copy under favorites/.
            if let rel = item.payloadRelativePath,
               let size = storage.payloadByteSize(relativePath: rel),
               size > Int64(DiskStorage.maxInlineTextBytes) {
                guard let copied = storage.copyPayloadToFavorites(from: rel, id: id) else { return }
                path = copied
            } else {
                guard let text = loadFullText(for: item) else { return }
                if text.utf8.count <= DiskStorage.maxInlineTextBytes {
                    inlineBody = text
                } else {
                    guard let copied = storage.copyPayloadToFavorites(from: item.payloadRelativePath, id: id) else { return }
                    path = copied
                }
            }
        case .image:
            guard let copied = storage.copyPayloadToFavorites(from: item.payloadRelativePath, id: id) else { return }
            path = copied
        case .file:
            path = nil
        }

        if item.type == .text {
            storage.copyRichFormats(fromItemID: item.id, toItemID: id)
        }

        let fav = ClipboardItem(
            id: id,
            type: item.type,
            createdAt: Date(),
            preview: item.preview,
            payloadRelativePath: path,
            filePaths: item.filePaths,
            contentHash: item.contentHash,
            textLength: item.textLength,
            lineCount: item.lineCount,
            sourceBundleID: item.sourceBundleID,
            imagePixelWidth: item.imagePixelWidth,
            imagePixelHeight: item.imagePixelHeight
        )
        favorites.insert(fav, at: 0)
        favoritesRevision &+= 1
        favoriteHashes.insert(fav.contentHash)
        storage.insertItem(fav, textBody: inlineBody, in: .favorites)
    }

    private func removeFavorite(hash: String) {
        guard !BackupActivity.isActive else { return }
        let removed = favorites.filter { $0.contentHash == hash }
        let removedIDs = Set(removed.map(\.id))
        favorites.removeAll { $0.contentHash == hash }
        if !removed.isEmpty { favoritesRevision &+= 1 }
        favoriteHashes.remove(hash)
        removed.forEach(invalidateThumbnail)
        storage.deleteItems(ids: Array(removedIDs), from: .favorites)
        deletePayloadsOffMain(for: removed)
        if let current = currentClipboard, removedIDs.contains(current.id) {
            discardCurrentClipboard()
            refreshCurrentClipboardWithoutRecording()
        }
    }

    func removeFavorite(_ item: ClipboardItem) {
        removeFavorite(hash: item.contentHash)
    }

    /// Adds several history entries to favorites, skipping ones already saved.
    func addFavorites(_ items: [ClipboardItem]) {
        for item in items where !isFavorite(item) {
            addFavorite(from: item)
        }
    }

    /// Removes several favorites by content hash.
    func removeFavorites(_ items: [ClipboardItem]) {
        let hashes = Set(items.map(\.contentHash))
        for hash in hashes {
            removeFavorite(hash: hash)
        }
    }

    func clearFavorites() {
        guard !BackupActivity.isActive else { return }
        let removed = favorites
        guard !removed.isEmpty else { return }
        createSafetyBackup(reason: "clear-favorites")
        let removedIDs = Set(removed.map(\.id))
        removed.forEach(invalidateThumbnail)
        favorites.removeAll()
        favoritesRevision &+= 1
        favoriteHashes.removeAll()
        storage.clearItems(in: .favorites)
        deletePayloadsOffMain(for: removed)
        if let current = currentClipboard, removedIDs.contains(current.id) {
            discardCurrentClipboard()
            refreshCurrentClipboardWithoutRecording()
        }
    }

    private struct PreparedImportedItems: Sendable {
        let items: [ClipboardItem]
        let bodies: [UUID: String]
        let skipped: Int
    }

    /// Converts imported text payload files into inline SQLite bodies off the
    /// main actor where possible, returning the prepared items and bodies.
    private nonisolated static func prepareImportedItems(
        _ rawItems: [ClipboardItem],
        storage: DiskStorage
    ) -> PreparedImportedItems {
        var items: [ClipboardItem] = []
        var bodies: [UUID: String] = [:]
        var skipped = 0
        items.reserveCapacity(rawItems.count)
        for raw in rawItems {
            guard let prepared = prepareImportedItem(raw, storage: storage) else {
                skipped += 1
                continue
            }
            items.append(prepared.item)
            if let body = prepared.textBody {
                bodies[prepared.item.id] = body
            }
        }
        return PreparedImportedItems(items: items, bodies: bodies, skipped: skipped)
    }

    /// Converts an imported text payload file into inline SQLite text when it
    /// fits the inline threshold. Returns the item plus its body for insertion.
    private nonisolated static func prepareImportedItem(
        _ item: ClipboardItem,
        storage: DiskStorage
    ) -> (item: ClipboardItem, textBody: String?)? {
        guard item.type == .text else { return (item, nil) }
        guard let relativePath = item.payloadRelativePath,
              let body = storage.readText(relativePath: relativePath) else {
            storage.deletePayload(relativePath: item.payloadRelativePath)
            storage.deleteRichFormats(itemID: item.id)
            return nil
        }
        guard body.utf8.count <= DiskStorage.maxInlineTextBytes else {
            return (item, nil)
        }
        storage.deletePayload(relativePath: relativePath)
        let inline = ClipboardItem(
            id: item.id,
            type: .text,
            createdAt: item.createdAt,
            preview: item.preview,
            payloadRelativePath: nil,
            filePaths: item.filePaths,
            contentHash: item.contentHash,
            textLength: item.textLength,
            lineCount: item.lineCount,
            sourceBundleID: item.sourceBundleID,
            imagePixelWidth: item.imagePixelWidth,
            imagePixelHeight: item.imagePixelHeight
        )
        return (inline, body)
    }

    struct BackupImportPreview: Sendable {
        let historyCount: Int
        let favoriteCount: Int
        let skippedCount: Int
    }

    /// Counts what an import would add before the user confirms it. Payload
    /// existence and the item limit are validated later during apply.
    func previewImportedBackup(_ backup: BackupService.ImportedBackup) -> BackupImportPreview {
        var seenHistory = knownHashes
        var historyCount = 0
        var seenFavorites = favoriteHashes
        var favoriteCount = 0
        var skipped = backup.invalidCount
        for item in backup.history {
            if seenHistory.insert(item.contentHash).inserted {
                historyCount += 1
            } else {
                skipped += 1
            }
        }
        for item in backup.favorites {
            if seenFavorites.insert(item.contentHash).inserted {
                favoriteCount += 1
            } else {
                skipped += 1
            }
        }
        return BackupImportPreview(
            historyCount: historyCount,
            favoriteCount: favoriteCount,
            skippedCount: skipped
        )
    }

    /// Merges an imported backup into the current data without deleting
    /// anything. Duplicate content is skipped and its freshly copied payload
    /// is removed. History stays capped by the current item limit unless it is
    /// unlimited (0).
    @discardableResult
    func applyImportedBackup(_ backup: BackupService.ImportedBackup) async -> BackupService.ApplyResult {
        let storage = self.storage
        let preparedHistory = await Task.detached(priority: .utility) {
            Self.prepareImportedItems(backup.history, storage: storage)
        }.value
        let preparedFavorites = await Task.detached(priority: .utility) {
            Self.prepareImportedItems(backup.favorites, storage: storage)
        }.value
        var skipped = backup.invalidCount + preparedHistory.skipped + preparedFavorites.skipped
        var importedHistoryCount = 0
        var importedFavoriteCount = 0
        var trimmedCurrent = false

        var seenHistory = knownHashes
        var newHistory: [ClipboardItem] = []
        let historyBodies: [UUID: String] = preparedHistory.bodies
        for raw in preparedHistory.items {
            guard seenHistory.insert(raw.contentHash).inserted else {
                storage.deletePayload(relativePath: raw.payloadRelativePath)
                if raw.type == .text { storage.deleteRichFormats(itemID: raw.id) }
                skipped += 1
                continue
            }
            newHistory.append(raw)
        }

        var seenFavorites = favoriteHashes
        var newFavorites: [ClipboardItem] = []
        let favoriteBodies: [UUID: String] = preparedFavorites.bodies
        for raw in preparedFavorites.items {
            guard seenFavorites.insert(raw.contentHash).inserted else {
                storage.deletePayload(relativePath: raw.payloadRelativePath)
                if raw.type == .text { storage.deleteRichFormats(itemID: raw.id) }
                skipped += 1
                continue
            }
            newFavorites.append(raw)
        }

        if !newHistory.isEmpty || !newFavorites.isEmpty {
            await createSafetyBackupAsync(reason: "import-backup")
        }

        if !newHistory.isEmpty {
            let importedIDs = Set(newHistory.map(\.id))
            // Keep the list chronological so old archive entries don't jump
            // ahead of newer current entries, then trim the oldest if needed.
            let limit = AppSettings.maxItems
            let merged = (newHistory + items).sorted { $0.createdAt > $1.createdAt }
            let kept: [ClipboardItem]
            let dropped: [ClipboardItem]
            if limit > 0, merged.count > limit {
                kept = Array(merged.prefix(limit))
                dropped = Array(merged.dropFirst(limit))
            } else {
                kept = merged
                dropped = []
            }
            let keptIDs = Set(kept.map(\.id))
            let droppedOld = items.filter { !keptIDs.contains($0.id) }
            let droppedNew = dropped.filter { importedIDs.contains($0.id) }

            for item in droppedNew {
                storage.deletePayload(relativePath: item.payloadRelativePath)
                if item.type == .text { storage.deleteRichFormats(itemID: item.id) }
            }
            if let currentID = currentClipboard?.id,
               droppedOld.contains(where: { $0.id == currentID }) {
                trimmedCurrent = true
            }
            for item in droppedOld {
                knownHashes.remove(item.contentHash)
                invalidateThumbnail(for: item)
                storage.deletePayload(relativePath: item.payloadRelativePath)
                if item.type == .text { storage.deleteRichFormats(itemID: item.id) }
            }
            if !droppedOld.isEmpty {
                storage.deleteItems(ids: droppedOld.map(\.id), from: .history)
            }

            items = kept
            historyRevision &+= 1
            let keptNew = newHistory.filter { keptIDs.contains($0.id) }
            for item in keptNew {
                storage.insertItem(item, textBody: historyBodies[item.id], in: .history)
                knownHashes.insert(item.contentHash)
            }
            importedHistoryCount = keptNew.count
            skipped += newHistory.count - keptNew.count
            storage.reorderItems(items, in: .history)
            pruneExpiries()
        }

        if !newFavorites.isEmpty {
            favorites = (newFavorites + favorites).sorted { $0.createdAt > $1.createdAt }
            favoritesRevision &+= 1
            for item in newFavorites {
                storage.insertItem(item, textBody: favoriteBodies[item.id], in: .favorites)
                favoriteHashes.insert(item.contentHash)
            }
            importedFavoriteCount = newFavorites.count
            storage.reorderItems(favorites, in: .favorites)
        }

        if trimmedCurrent {
            discardCurrentClipboard()
            refreshCurrentClipboardWithoutRecording()
        } else if let current = currentClipboard {
            if let existing = items.first(where: { $0.contentHash == current.contentHash }) {
                if existing.id != current.id {
                    clearEphemeralCurrent()
                    currentClipboard = existing
                }
                currentExistsInHistory = true
            } else {
                currentExistsInHistory = false
            }
        }

        return BackupService.ApplyResult(
            historyCount: importedHistoryCount,
            favoriteCount: importedFavoriteCount,
            skippedCount: skipped
        )
    }

    /// Writes a safety backup before an operation that removes multiple items.
    /// Kept best-effort: backup failures must never block the requested action.
    private func createSafetyBackup(reason: String) {
        let history = items
        let favorites = favorites
        let snippets = SnippetStore.shared.snippets
        let storage = self.storage
        _ = SafetyBackupService.create(
            reason: reason,
            history: history,
            favorites: favorites,
            snippets: snippets,
            storage: storage
        )
    }

    /// Asynchronous safety backup used by restore/import so large archives do
    /// not block the main actor. Retries if the store changed while the backup
    /// was being written, keeping the archive a faithful pre-mutation snapshot.
    private func createSafetyBackupAsync(reason: String) async {
        let storage = self.storage
        while true {
            let history = items
            let favorites = favorites
            let snippets = SnippetStore.shared.snippets
            await Task.detached(priority: .utility) {
                _ = SafetyBackupService.create(
                    reason: reason,
                    history: history,
                    favorites: favorites,
                    snippets: snippets,
                    storage: storage
                )
            }.value
            if history == items,
               favorites == self.favorites,
               snippets == SnippetStore.shared.snippets {
                return
            }
        }
    }

    /// Replaces all current history and favorites with an imported backup.
    /// Creates a safety backup first and refreshes the live clipboard strip;
    /// snippets are replaced separately by SnippetStore.
    @discardableResult
    func replaceWithImportedBackup(_ backup: BackupService.ImportedBackup) async -> BackupService.ApplyResult {
        // Prepare imported items before clearing so a malformed entry can't
        // leave the store empty. Preparation only touches fresh imported files.
        let storage = self.storage
        let sortedHistory = backup.history.sorted(by: { $0.createdAt > $1.createdAt })
        let sortedFavorites = backup.favorites.sorted(by: { $0.createdAt > $1.createdAt })
        let preparedHistory = await Task.detached(priority: .utility) {
            Self.prepareImportedItems(sortedHistory, storage: storage)
        }.value
        let preparedFavorites = await Task.detached(priority: .utility) {
            Self.prepareImportedItems(sortedFavorites, storage: storage)
        }.value
        let newHistory = preparedHistory.items
        let historyBodies = preparedHistory.bodies
        let newFavorites = preparedFavorites.items
        let favoriteBodies = preparedFavorites.bodies
        let skipped = backup.invalidCount + preparedHistory.skipped + preparedFavorites.skipped

        if !items.isEmpty || !favorites.isEmpty || !SnippetStore.shared.snippets.isEmpty {
            await createSafetyBackupAsync(reason: "restore-backup")
        }

        let oldHistory = items
        let oldFavorites = favorites
        items = newHistory
        favorites = newFavorites
        knownHashes = Set(newHistory.map(\.contentHash))
        favoriteHashes = Set(newFavorites.map(\.contentHash))
        historyRevision &+= 1
        favoritesRevision &+= 1
        Self.thumbnailCache.removeAllObjects()
        storage.clearItems(in: .history)
        storage.clearItems(in: .favorites)
        itemExpiries.removeAll()
        storage.saveItemExpiries(itemExpiries)
        expiryRevision &+= 1
        expiryTask?.cancel()
        expiryTask = nil
        deletePayloadsOffMain(for: oldHistory + oldFavorites)
        for item in newHistory {
            storage.insertItem(item, textBody: historyBodies[item.id], in: .history)
        }
        for item in newFavorites {
            storage.insertItem(item, textBody: favoriteBodies[item.id], in: .favorites)
        }
        storage.reorderItems(items, in: .history)
        storage.reorderItems(favorites, in: .favorites)
        discardCurrentClipboard()
        refreshFromPasteboard(NSPasteboard.general, force: true, record: false)
        AppLog.shared.log("restored backup: \(newHistory.count) history, \(newFavorites.count) favorites")
        return BackupService.ApplyResult(
            historyCount: newHistory.count,
            favoriteCount: newFavorites.count,
            skippedCount: skipped
        )
    }

    func setRecordingEnabled(_ enabled: Bool) {
        if enabled {
            resumeRecording()
        } else {
            pauseRecording(for: nil)
        }
    }

    /// Pauses recording. Pass a duration for a timed pause, or nil to stay
    /// paused until the user resumes.
    func pauseRecording(for interval: TimeInterval?) {
        pauseResumeTask?.cancel()
        pauseResumeTask = nil

        if let interval {
            let until = Date().addingTimeInterval(max(0, interval))
            pauseUntil = until
            AppSettings.recordingPauseUntil = until
            scheduleResume(at: until)
            AppLog.shared.log("recording paused for \(Int(interval / 60))m")
        } else {
            pauseUntil = nil
            AppSettings.recordingPauseUntil = nil
            AppLog.shared.log("recording paused")
        }

        if recordingEnabled { recordingEnabled = false }
        AppSettings.recordingEnabled = false
    }

    func resumeRecording() {
        pauseResumeTask?.cancel()
        pauseResumeTask = nil
        pauseUntil = nil
        AppSettings.recordingPauseUntil = nil
        if !recordingEnabled { recordingEnabled = true }
        AppSettings.recordingEnabled = true
        AppLog.shared.log("recording resumed")
    }

    private func resumeFromTimedPause() {
        pauseResumeTask = nil
        pauseUntil = nil
        AppSettings.recordingPauseUntil = nil
        if !recordingEnabled { recordingEnabled = true }
        AppSettings.recordingEnabled = true
        AppLog.shared.log("recording auto-resumed")
    }

    private func scheduleResume(at date: Date) {
        pauseResumeTask?.cancel()
        let interval = max(0, date.timeIntervalSinceNow)
        pauseResumeTask = Task { @MainActor [weak self] in
            if interval > 0 {
                try? await Task.sleep(for: .seconds(interval))
            }
            guard !Task.isCancelled, let self else { return }
            // A manual resume or a new pause replaced this deadline.
            guard self.pauseUntil == date else { return }
            self.resumeFromTimedPause()
        }
    }

    /// Restores a timed pause that survived a relaunch, or resumes if its
    /// deadline has already passed.
    private func restoreRecordingPause() {
        guard let until = AppSettings.recordingPauseUntil else { return }
        guard !recordingEnabled else {
            AppSettings.recordingPauseUntil = nil
            return
        }
        if until > Date() {
            pauseUntil = until
            scheduleResume(at: until)
            AppLog.shared.log("restored recording pause")
        } else {
            AppSettings.recordingPauseUntil = nil
            resumeFromTimedPause()
        }
    }

    // MARK: - Capture

    private struct CaptureContext {
        let sourceBundleID: String?
    }

    func captureFromPasteboard(_ pasteboard: NSPasteboard) {
        if let own = selfWrittenChangeCount, pasteboard.changeCount == own {
            return
        }
        beginCapture(pasteboard, force: false, record: true)
    }

    /// Shared capture pipeline for monitor events and internal refreshes.
    /// Heavy parsing runs off the main actor, with guards so a stale result can
    /// never overwrite a newer pasteboard state.
    private func beginCapture(_ pasteboard: NSPasteboard, force: Bool, record: Bool) {
        captureGeneration &+= 1
        let generation = captureGeneration
        guard let context = prepareCapture(pasteboard, force: force) else { return }

        let changeCount = pasteboard.changeCount
        let snapshot = Self.makeSnapshot(from: pasteboard)
        guard pasteboard.changeCount == changeCount else { return }
        guard snapshot.kind != nil else {
            handleNoDraft(pasteboardIsEmpty: snapshot.pasteboardIsEmpty)
            return
        }

        Task { @MainActor [weak self] in
            let draft = await Task.detached(priority: .userInitiated) {
                Self.process(snapshot)
            }.value
            guard let self,
                  generation == self.captureGeneration,
                  NSPasteboard.general.changeCount == changeCount else { return }
            guard let draft else {
                self.handleNoDraft(pasteboardIsEmpty: snapshot.pasteboardIsEmpty)
                return
            }
            self.applyDraft(
                draft,
                force: force,
                record: record,
                sourceBundleID: context.sourceBundleID
            )
        }
    }

    /// Runs the pasteboard privacy checks and schedules auto-clear. Returns nil
    /// when this change should be ignored.
    private func prepareCapture(_ pasteboard: NSPasteboard, force: Bool) -> CaptureContext? {
        // Schedule before any privacy/format filtering: the auto-clear setting
        // applies to every clipboard change, including content we don't record.
        if !force { scheduleClipboardClear() }

        // Privacy: ignore pasteboard items a source marked transient/concealed
        // (password managers, secure fields) and content from excluded apps.
        if AppSettings.ignoreConcealed, Self.containsPrivateTypes(pasteboard) {
            AppLog.shared.log("skipped transient/concealed pasteboard content")
            discardCurrentClipboard()
            return nil
        }
        // The app that made this copy, when this is a real capture event.
        let frontmostBundleID: String? = {
            guard !force,
                  let app = NSWorkspace.shared.frontmostApplication,
                  let id = app.bundleIdentifier,
                  id != Bundle.main.bundleIdentifier else { return nil }
            return id
        }()

        if let frontmostBundleID, AppSettings.blacklistedApps.contains(frontmostBundleID) {
            AppLog.shared.log("skipped blacklisted app \(frontmostBundleID)")
            discardCurrentClipboard()
            return nil
        }

        return CaptureContext(
            sourceBundleID: AppSettings.recordSourceApp ? frontmostBundleID : nil
        )
    }

    private func refreshFromPasteboard(_ pasteboard: NSPasteboard, force: Bool, record: Bool = true) {
        beginCapture(pasteboard, force: force, record: record)
    }

    private func handleNoDraft(pasteboardIsEmpty: Bool) {
        discardCurrentClipboard()
        // Keep a pending clear for unreadable content; cancel only when the
        // pasteboard is genuinely empty.
        if pasteboardIsEmpty {
            cancelScheduledClipboardClear()
        }
    }

    /// Clears the live strip and removes any temporary paused-mode payload.
    private func discardCurrentClipboard() {
        clearEphemeralCurrent()
        currentClipboard = nil
        currentExistsInHistory = false
    }

    private func applyDraft(
        _ draft: Draft,
        force: Bool,
        record: Bool = true,
        sourceBundleID: String?
    ) {
        if let existing = items.first(where: { $0.contentHash == draft.contentHash }) {
            // A real recorded copy can bump the known entry to the top with a
            // fresh time; forced refreshes (launch, our own paste) and paused
            // recording leave history order and timestamps untouched.
            if !force, record, recordingEnabled {
                currentClipboard = touchExisting(existing, sourceBundleID: sourceBundleID)
            } else {
                currentClipboard = existing
            }
            currentExistsInHistory = true
            // The live strip now shows the history entry; any paused-mode
            // temp payload is no longer referenced.
            clearEphemeralCurrent()
            return
        }

        currentExistsInHistory = false
        clearEphemeralCurrent()

        if recordingEnabled && record {
            guard let persisted = persistDraft(draft, sourceBundleID: sourceBundleID) else {
                AppLog.shared.log("failed to store clipboard payload")
                discardCurrentClipboard()
                return
            }
            guard insertNew(persisted.item, textBody: persisted.textBody) else {
                // Another state already owns this hash; don't leave an orphan
                // payload or point the live strip at an unlisted item.
                storage.deletePayload(relativePath: persisted.item.payloadRelativePath)
                discardCurrentClipboard()
                return
            }
            currentClipboard = persisted.item
        } else if !record, let current = currentClipboard,
                  current.contentHash == draft.contentHash {
            // A non-recording refresh after a paste (for example a favorite-only
            // clip) should keep showing the item that was pasted instead of
            // creating an ephemeral duplicate or re-recording it.
        } else {
            // Show live content without adding to history (ephemeral disk payload).
            currentClipboard = persistDraft(draft, ephemeral: true, sourceBundleID: sourceBundleID)?.item
            if currentClipboard == nil {
                AppLog.shared.log("failed to store clipboard payload")
                currentExistsInHistory = false
            }
        }
    }

    /// Re-reads the live pasteboard without recording it. Used after deleting
    /// the current entry so the strip can't point at a payload that is gone.
    private func refreshCurrentClipboardWithoutRecording() {
        refreshFromPasteboard(NSPasteboard.general, force: true, record: false)
    }

    private func clearEphemeralCurrent() {
        if let path = ephemeralCurrentPath {
            storage.deletePayload(relativePath: path)
            ephemeralCurrentPath = nil
        }
    }

    /// Refreshes an existing history entry after its content is copied again.
    /// Moves it to the top with a fresh time when the preference is enabled;
    /// otherwise keeps its position and original time.
    private func touchExisting(_ item: ClipboardItem, sourceBundleID: String? = nil) -> ClipboardItem {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return item }
        var updated = items[index]
        var sourceChanged = false
        if let sourceBundleID, updated.sourceBundleID != sourceBundleID {
            updated.sourceBundleID = sourceBundleID
            sourceChanged = true
        }
        let promote = AppSettings.promoteOnCopy
        if promote {
            updated.createdAt = Date()
            if index != 0 {
                items.remove(at: index)
                items.insert(updated, at: 0)
            } else {
                items[index] = updated
            }
        } else if sourceChanged {
            items[index] = updated
        }
        if promote || sourceChanged {
            if sourceChanged { historyRevision &+= 1 }
            storage.touchItem(updated, promote: promote, in: .history)
        }
        return updated
    }

    @discardableResult
    private func insertNew(_ item: ClipboardItem, textBody: String? = nil) -> Bool {
        guard !item.isEmpty else { return false }
        guard !knownHashes.contains(item.contentHash) else { return false }
        storage.insertItem(item, textBody: textBody, in: .history)
        items.insert(item, at: 0)
        historyRevision &+= 1
        knownHashes.insert(item.contentHash)
        trimIfNeeded()
        return true
    }

    @discardableResult
    private func trimIfNeeded() -> Int {
        guard !BackupActivity.isActive else { return 0 }
        let max = AppSettings.maxItems
        guard max > 0, items.count > max else { return 0 }
        let removed = Array(items.suffix(from: max))
        if removed.count > 1 {
            createSafetyBackup(reason: "trim-history")
        }
        items = Array(items.prefix(max))
        historyRevision &+= 1
        for item in removed {
            knownHashes.remove(item.contentHash)
            invalidateThumbnail(for: item)
        }
        storage.deleteItems(ids: removed.map(\.id), from: .history)
        deletePayloadsOffMain(for: removed)
        pruneExpiries()
        return removed.count
    }

    /// Deletes payload files off the main actor so bulk cleanup never stalls
    /// the panel or capture pipeline.
    private func deletePayloadsOffMain(for items: [ClipboardItem]) {
        guard !items.isEmpty else { return }
        let entries = items.map { (path: $0.payloadRelativePath, id: $0.id, isText: $0.type == .text) }
        Task.detached(priority: .utility) {
            for entry in entries {
                if let path = entry.path {
                    DiskStorage.shared.deletePayload(relativePath: path)
                }
                if entry.isText {
                    DiskStorage.shared.deleteRichFormats(itemID: entry.id)
                }
            }
        }
    }

    /// Deletes several history entries at once, with one safety backup.
    @discardableResult
    func deleteHistoryItems(_ targets: [ClipboardItem]) -> Int {
        removeHistoryItems(targets)
    }

    /// Removes the given history entries from memory and SQLite, keeping the
    /// live current-clipboard strip consistent. Favorites are untouched.
    @discardableResult
    private func removeHistoryItems(_ removed: [ClipboardItem]) -> Int {
        guard !BackupActivity.isActive, !removed.isEmpty else { return 0 }
        if removed.count > 1 {
            createSafetyBackup(reason: "cleanup-history")
        }
        let removedIDs = Set(removed.map(\.id))
        let wasCurrent = currentClipboard.map { removedIDs.contains($0.id) } ?? false
        items.removeAll { removedIDs.contains($0.id) }
        historyRevision &+= 1
        for item in removed {
            knownHashes.remove(item.contentHash)
            invalidateThumbnail(for: item)
        }
        storage.deleteItems(ids: Array(removedIDs), from: .history)
        deletePayloadsOffMain(for: removed)
        if wasCurrent {
            discardCurrentClipboard()
            refreshCurrentClipboardWithoutRecording()
        } else if let current = currentClipboard {
            currentExistsInHistory = knownHashes.contains(current.contentHash)
        }
        pruneExpiries()
        return removed.count
    }

    /// Removes history entries older than `cutoff` and returns how many went.
    @discardableResult
    func cleanupHistory(olderThan cutoff: Date) -> Int {
        let removed = items.filter { $0.createdAt < cutoff }
        return removeHistoryItems(removed)
    }

    /// Applies both automatic maintenance rules: the item-count limit and,
    /// when enabled, the rolling age window. Runs at launch and hourly.
    @discardableResult
    func runAutomaticCleanup(now: Date = Date()) -> Int {
        let currentID = currentClipboard?.id
        let currentWasInHistory = currentID.map { id in
            items.contains { $0.id == id }
        } ?? false
        var removed = 0
        if AppSettings.autoCleanupEnabled {
            let cutoff = CleanupRetention.cutoff(
                now: now,
                amount: AppSettings.cleanupAmount,
                unit: AppSettings.cleanupUnit
            )
            removed += cleanupHistory(olderThan: cutoff)
        }
        removed += trimIfNeeded()
        removed += purgeExpiredItems(now: now)
        if currentWasInHistory,
           let currentID,
           currentClipboard?.id == currentID,
           !items.contains(where: { $0.id == currentID }) {
            discardCurrentClipboard()
            refreshCurrentClipboardWithoutRecording()
        }
        if removed > 0 {
            AppLog.shared.log("automatic cleanup removed \(removed) history items")
            if AppSettings.autoCompactAfterCleanup {
                Task.detached(priority: .utility) {
                    _ = DiskStorage.shared.compactDatabase()
                }
            }
        }
        return removed
    }

    struct StorageLimitCleanupResult: Sendable {
        let removedCount: Int
        let estimatedBytes: Int64
    }

    private func applyStorageLimitState(exceeded: Bool, overBytes: Int64) {
        let normalizedOver = exceeded ? max(0, overBytes) : 0
        let nowExceeded = normalizedOver > 0
        if storageLimitExceeded != nowExceeded {
            storageLimitExceeded = nowExceeded
        }
        if storageLimitOverBytes != normalizedOver {
            storageLimitOverBytes = normalizedOver
        }
    }

    private func applyStorageLimitState(_ plan: StorageLimitPlanResult) {
        let over = max(0, plan.totalBytes - plan.limitBytes)
        applyStorageLimitState(exceeded: over > 0, overBytes: over)
    }

    /// Reads storage usage on a background thread and updates the panel warning
    /// state, returning the plan even when no history item can be removed.
    private func storageLimitSnapshot() async -> StorageLimitPlanResult? {
        storageLimitCheckGeneration &+= 1
        let generation = storageLimitCheckGeneration
        let limitMB = AppSettings.storageLimitMB
        guard limitMB > 0 else {
            applyStorageLimitState(exceeded: false, overBytes: 0)
            return nil
        }
        let limitBytes = Int64(limitMB) * 1024 * 1024
        let itemsSnapshot = items
        let storage = self.storage
        let plan = await Task.detached(priority: .utility) {
            storage.planStorageLimitCleanup(items: itemsSnapshot, limitBytes: limitBytes)
        }.value
        guard AppSettings.storageLimitMB == limitMB else { return nil }
        lastStorageLimitCheck = Date()
        if generation == storageLimitCheckGeneration {
            applyStorageLimitState(plan)
        }
        return plan
    }

    /// Re-measures storage and updates the panel over-limit warning. Called on
    /// panel open (throttled) and after storage-limit cleanup + compaction.
    func refreshStorageLimitStatusIfNeeded(force: Bool = false) {
        guard AppSettings.storageLimitMB > 0 else {
            storageLimitCheckGeneration &+= 1
            applyStorageLimitState(exceeded: false, overBytes: 0)
            return
        }
        if !force, let last = lastStorageLimitCheck,
           Date().timeIntervalSince(last) < 30 {
            return
        }
        lastStorageLimitCheck = Date()
        Task { @MainActor [weak self] in
            _ = await self?.storageLimitSnapshot()
        }
    }

    /// Re-measures storage and updates the panel over-limit warning.
    func refreshStorageLimitStatus() async {
        _ = await storageLimitSnapshot()
    }

    /// Reads storage usage and computes which oldest history entries would be
    /// removed to satisfy the configured size limit. Favorites are untouched.
    func planStorageLimitCleanup() async -> StorageLimitPlanResult? {
        guard let plan = await storageLimitSnapshot(), !plan.itemIDs.isEmpty else {
            return nil
        }
        return plan
    }

    /// Removes the items from `plan` still present in history and compacts the
    /// database in the background so inline text space is actually reclaimed.
    @discardableResult
    func applyStorageLimitPlan(_ plan: StorageLimitPlanResult) -> StorageLimitCleanupResult {
        guard !BackupActivity.isActive else {
            return StorageLimitCleanupResult(removedCount: 0, estimatedBytes: 0)
        }
        let idSet = Set(plan.itemIDs)
        let targets = items.filter { idSet.contains($0.id) }
        guard !targets.isEmpty else {
            return StorageLimitCleanupResult(removedCount: 0, estimatedBytes: 0)
        }
        let removed = removeHistoryItems(targets)
        let storage = self.storage
        if removed > 0 {
            AppLog.shared.log("storage limit cleanup removed \(removed) history items")
            Task { @MainActor [weak self] in
                await Task.detached(priority: .utility) {
                    _ = storage.compactDatabase()
                }.value
                guard let self else { return }
                await self.refreshStorageLimitStatus()
            }
        }
        return StorageLimitCleanupResult(
            removedCount: removed,
            estimatedBytes: plan.estimatedBytes
        )
    }

    /// Estimates removing all history items of one type (favorites stay intact).
    func planTypeCleanup(type: ClipboardContentType) async -> TypeCleanupPlanResult? {
        let snapshot = items
        guard snapshot.contains(where: { $0.type == type }) else { return nil }
        let storage = self.storage
        let plan = await Task.detached(priority: .utility) {
            storage.planTypeCleanup(items: snapshot, type: type)
        }.value
        return plan.itemIDs.isEmpty ? nil : plan
    }

    /// Deletes the planned history items that are still present. Creates a
    /// safety backup first when more than one item is removed.
    @discardableResult
    func applyTypeCleanup(_ plan: TypeCleanupPlanResult) -> Int {
        let idSet = Set(plan.itemIDs)
        let targets = items.filter { idSet.contains($0.id) && $0.type == plan.type }
        guard !targets.isEmpty else { return 0 }
        let removed = removeHistoryItems(targets)
        if removed > 0 {
            AppLog.shared.log("type cleanup removed \(removed) \(plan.type.rawValue) history items")
        }
        return removed
    }

    /// Automatic storage-limit enforcement used at launch, hourly, and when the
    /// setting changes. When "don't auto-clean over limit" is on, this only
    /// refreshes the panel warning and leaves history intact.
    @discardableResult
    func enforceStorageLimitIfNeeded() async -> StorageLimitCleanupResult? {
        guard let plan = await storageLimitSnapshot() else { return nil }
        guard !plan.itemIDs.isEmpty, !AppSettings.storageLimitAutoCleanupDisabled else {
            return nil
        }
        return applyStorageLimitPlan(plan)
    }

    /// Applies the current history limit immediately, e.g. after the setting is
    /// lowered, deleting any trimmed payloads and persisting the index.
    func enforceItemLimit() {
        let current = currentClipboard
        let currentWasInHistory = current.map { current in
            items.contains { $0.id == current.id }
        } ?? false
        let before = items.count
        trimIfNeeded()
        if items.count != before {
            if currentWasInHistory,
               let current,
               !items.contains(where: { $0.id == current.id }) {
                // The current entry was just trimmed; rebuild the live strip
                // from the pasteboard instead of leaving a dead payload.
                discardCurrentClipboard()
                refreshCurrentClipboardWithoutRecording()
            } else if let current = currentClipboard {
                currentExistsInHistory = knownHashes.contains(current.contentHash)
            }
        }
    }

    // MARK: - Privacy

    /// Pasteboard types a source can publish to flag content as short-lived,
    /// concealed, or machine-generated (password managers, secure fields).
    private static let privatePasteboardTypes: [NSPasteboard.PasteboardType] = [
        NSPasteboard.PasteboardType("org.nspasteboard.TransientType"),
        NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"),
        NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType")
    ]

    private static func containsPrivateTypes(_ pasteboard: NSPasteboard) -> Bool {
        guard let types = pasteboard.types else { return false }
        return types.contains { privatePasteboardTypes.contains($0) }
    }

    // MARK: - Draft (parse pasteboard; expensive work runs off the main actor)

    private struct Draft: Sendable {
        let type: ClipboardContentType
        let preview: String
        let contentHash: String
        let textLength: Int
        let imagePixelWidth: Int?
        let imagePixelHeight: Int?
        let filePaths: [String]
        /// Pending payload bytes to write only when we decide to keep the item.
        let pendingText: String?
        let pendingRich: RichClipboardFormats?
        let pendingImageData: Data?
        let pendingImageType: UTType?
    }

    /// A thread-safe copy of the pasteboard's payload. Building this only does
    /// cheap representation lookups; hashing, transcode, and line counting run
    /// on a background task.
    private struct PasteboardSnapshot: Sendable {
        enum Kind: Sendable {
            case file([String])
            case image(Data, UTType)
            case text(String, RichClipboardFormats?)
        }

        let kind: Kind?
        let pasteboardIsEmpty: Bool
    }

    private nonisolated static func makeSnapshot(from pasteboard: NSPasteboard) -> PasteboardSnapshot {
        let isEmpty = pasteboard.types?.isEmpty ?? true

        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [
            .urlReadingFileURLsOnly: true
        ]) as? [URL], !urls.isEmpty {
            return PasteboardSnapshot(
                kind: .file(urls.map(\.path)),
                pasteboardIsEmpty: false
            )
        }

        var imageData: Data?
        var imageType: UTType?
        // Prefer an already-encoded PNG when the source offers both: a TIFF
        // representation of a full-screen shot can be hundreds of MB, while the
        // PNG is a fraction of that, and it needs no transcode.
        if let png = pasteboard.data(forType: .png), !png.isEmpty {
            imageData = png
            imageType = .png
        } else if let tiff = pasteboard.data(forType: .tiff), !tiff.isEmpty {
            imageData = tiff
            imageType = .tiff
        } else if let img = NSImage(pasteboard: pasteboard),
                  let tiff = img.tiffRepresentation {
            imageData = tiff
            imageType = .tiff
        }
        if let imageData, let imageType {
            return PasteboardSnapshot(
                kind: .image(imageData, imageType),
                pasteboardIsEmpty: false
            )
        }

        if let text = pasteboard.string(forType: .string), !text.isEmpty {
            var rich: RichClipboardFormats?
            let html = pasteboard.string(forType: .html)
            let rtf = pasteboard.data(forType: .rtf)
            if html != nil || rtf != nil {
                let formats = RichClipboardFormats(html: html, rtf: rtf)
                if !formats.isEmpty { rich = formats }
            }
            return PasteboardSnapshot(
                kind: .text(text, rich),
                pasteboardIsEmpty: false
            )
        }

        return PasteboardSnapshot(kind: nil, pasteboardIsEmpty: isEmpty)
    }

    private nonisolated static func process(_ snapshot: PasteboardSnapshot) -> Draft? {
        switch snapshot.kind {
        case .file(let paths):
            return makeFileDraft(paths)
        case .image(let data, let type):
            return makeImageDraft(data, inputType: type)
        case .text(let text, let rich):
            guard !ContentPrivacyFilter.shouldIgnore(text) else {
                return nil
            }
            return makeTextDraft(text, rich: rich)
        case nil:
            return nil
        }
    }

    private nonisolated static func makeTextDraft(
        _ raw: String,
        rich: RichClipboardFormats? = nil
    ) -> Draft? {
        guard !raw.isEmpty else { return nil }
        return Draft(
            type: .text,
            preview: Self.makePreview(raw, limit: 80),
            contentHash: DiskStorage.hashString(raw),
            textLength: raw.count,
            imagePixelWidth: nil,
            imagePixelHeight: nil,
            filePaths: [],
            pendingText: raw,
            pendingRich: rich,
            pendingImageData: nil,
            pendingImageType: nil
        )
    }

    private nonisolated static func makeImageDraft(_ raw: Data, inputType: UTType) -> Draft? {
        guard !raw.isEmpty else { return nil }

        // Transcode straight to PNG with ImageIO: no NSImage/TIFF round-trip, so
        // large screenshots don't briefly hold several full-size copies.
        guard let encoded = Self.encodeImage(raw, inputType: inputType) else { return nil }
        // Hash stored bytes so re-paste from history matches.
        let hash = DiskStorage.hashData(encoded.data)

        let sizeLabel: String
        if let w = encoded.width, let h = encoded.height {
            sizeLabel = L10n.format("image.label_size", w, h)
        } else {
            sizeLabel = L10n.t("image.label")
        }

        return Draft(
            type: .image,
            preview: sizeLabel,
            contentHash: hash,
            textLength: 0,
            imagePixelWidth: encoded.width,
            imagePixelHeight: encoded.height,
            filePaths: [],
            pendingText: nil,
            pendingRich: nil,
            pendingImageData: encoded.data,
            pendingImageType: encoded.utType
        )
    }

    private nonisolated static func makeFileDraft(_ paths: [String]) -> Draft? {
        guard !paths.isEmpty else { return nil }

        let names = paths.map { URL(fileURLWithPath: $0).lastPathComponent }
        let preview: String
        if names.count == 1 {
            preview = names[0]
        } else {
            preview = L10n.format("file.multiple", names[0], names.count)
        }

        return Draft(
            type: .file,
            preview: preview,
            contentHash: DiskStorage.hashPaths(paths),
            textLength: 0,
            imagePixelWidth: nil,
            imagePixelHeight: nil,
            filePaths: paths,
            pendingText: nil,
            pendingRich: nil,
            pendingImageData: nil,
            pendingImageType: nil
        )
    }

    private struct PersistedDraft {
        let item: ClipboardItem
        let textBody: String?
    }

    private func persistDraft(
        _ draft: Draft,
        ephemeral: Bool = false,
        sourceBundleID: String? = nil
    ) -> PersistedDraft? {
        let id = UUID()
        var path: String?
        var inlineBody: String?

        switch draft.type {
        case .text:
            guard let text = draft.pendingText else { return nil }
            if !ephemeral && text.utf8.count <= DiskStorage.maxInlineTextBytes {
                inlineBody = text
            } else {
                guard let written = storage.writeText(text, id: id) else { return nil }
                path = written
            }
        case .image:
            guard let data = draft.pendingImageData,
                  let written = storage.writeImageData(
                      data,
                      id: id,
                      utType: draft.pendingImageType ?? .png
                  ) else { return nil }
            path = written
        case .file:
            guard !draft.filePaths.isEmpty else { return nil }
        }

        if ephemeral {
            ephemeralCurrentPath = path
        }

        if !ephemeral, draft.type == .text, let rich = draft.pendingRich, !rich.isEmpty {
            _ = storage.writeRichFormats(rich, itemID: id)
        }

        let item = ClipboardItem(
            id: id,
            type: draft.type,
            createdAt: Date(),
            preview: draft.preview,
            payloadRelativePath: path,
            filePaths: draft.filePaths,
            contentHash: draft.contentHash,
            textLength: draft.textLength,
            lineCount: draft.type == .text
                ? draft.pendingText.map(Self.lineCount(of:))
                : nil,
            sourceBundleID: sourceBundleID,
            imagePixelWidth: draft.imagePixelWidth,
            imagePixelHeight: draft.imagePixelHeight
        )
        return PersistedDraft(item: item, textBody: inlineBody)
    }

    /// Converts pasteboard image bytes to PNG via ImageIO, returning the bytes
    /// to store plus the pixel size. An incoming PNG is kept as-is.
    private nonisolated static func encodeImage(
        _ data: Data,
        inputType: UTType
    ) -> (data: Data, utType: UTType, width: Int?, height: Int?)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            // Unreadable image data shouldn't become a broken history entry.
            return nil
        }
        let size = pixelSize(of: source)
        let sourceType = CGImageSourceGetType(source) as String?
        if sourceType == UTType.png.identifier
            || (sourceType == nil && inputType == .png) {
            return (data, .png, size.width, size.height)
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output as CFMutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return (data, inputType, size.width, size.height)
        }
        CGImageDestinationAddImageFromSource(destination, source, 0, nil)
        guard CGImageDestinationFinalize(destination), output.length > 0 else {
            return (data, inputType, size.width, size.height)
        }
        return (output as Data, .png, size.width, size.height)
    }

    /// Reads only the pixel dimensions from an image source, without decoding it.
    private nonisolated static func pixelSize(of source: CGImageSource) -> (width: Int?, height: Int?) {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue
        let height = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
        return (width, height)
    }

    // MARK: - Paste / delete

    /// File paths referenced by a file-type clip that no longer exist on disk.
    /// Nonisolated so list rows can probe it cheaply.
    nonisolated func missingFilePaths(for item: ClipboardItem) -> [String] {
        guard item.type == .file, !item.filePaths.isEmpty else { return [] }
        return item.filePaths.filter { !storage.fileExists(atAbsolutePath: $0) }
    }

    /// Puts plain text on the system pasteboard. The monitor records it like a
    /// normal copy, so it follows the recording and auto-clear settings.
    func copyText(_ text: String) {
        guard !text.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    /// Writes an item back to the system pasteboard. File clips whose original
    /// files are gone are skipped; returns whether anything was written.
    /// Pasting an existing history item promotes it to the top when enabled.
    @discardableResult
    func paste(_ item: ClipboardItem, promote: Bool = true) -> Bool {
        // Resolve the payload before touching the pasteboard so a missing or
        // unreadable payload can never wipe the user's current clipboard.
        enum Payload {
            case text(String, RichClipboardFormats?)
            case image(Data, NSPasteboard.PasteboardType)
            case files([NSURL])
        }

        let payload: Payload
        switch item.type {
        case .text:
            guard let text = loadFullText(for: item) else { return false }
            payload = .text(text, storage.readRichFormats(itemID: item.id))
        case .image:
            guard let rel = item.payloadRelativePath,
                  let data = storage.readData(relativePath: rel),
                  !data.isEmpty else { return false }
            payload = .image(
                data,
                DiskStorage.imagePasteboardType(forRelativePath: rel)
            )
        case .file:
            let urls = item.filePaths
                .filter { storage.fileExists(atAbsolutePath: $0) }
                .map { URL(fileURLWithPath: $0) as NSURL }
            guard !urls.isEmpty else { return false }
            payload = .files(urls)
        }

        let pb = NSPasteboard.general
        pb.clearContents()
        var wrote = false
        switch payload {
        case .text(let text, let rich):
            wrote = pb.setString(text, forType: .string)
            if let html = rich?.html, !html.isEmpty {
                wrote = pb.setString(html, forType: .html) || wrote
            }
            if let rtf = rich?.rtf, !rtf.isEmpty {
                wrote = pb.setData(rtf, forType: .rtf) || wrote
            }
        case .image(let data, let type):
            wrote = pb.setData(data, forType: type)
        case .files(let urls):
            wrote = pb.writeObjects(urls)
        }

        guard wrote else {
            selfWrittenChangeCount = pb.changeCount
            discardCurrentClipboard()
            cancelScheduledClipboardClear()
            return false
        }

        let promoted: ClipboardItem
        if promote, AppSettings.promoteOnCopy,
           let existing = items.first(where: { $0.id == item.id })
               ?? items.first(where: { $0.contentHash == item.contentHash }) {
            promoted = touchExisting(existing)
        } else {
            promoted = item
        }
        currentClipboard = promoted
        currentExistsInHistory = knownHashes.contains(promoted.contentHash)
        scheduleClipboardClear()
        // Remember our own write so the monitor doesn't record it as a new copy
        // (including when the user copies something else right afterwards).
        selfWrittenChangeCount = pb.changeCount
        pasteSequence &+= 1
        let sequence = pasteSequence
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, self.pasteSequence == sequence else { return }
            let pasteboard = NSPasteboard.general
            guard let own = self.selfWrittenChangeCount,
                  pasteboard.changeCount == own else { return }
            // Sync current strip without re-recording (hash already known or
            // favorite-only content that should not be added to history).
            self.refreshFromPasteboard(pasteboard, force: true, record: false)
        }
        return true
    }

    func delete(_ item: ClipboardItem) {
        guard !BackupActivity.isActive else { return }
        let wasCurrent = currentClipboard?.id == item.id
        items.removeAll { $0.id == item.id }
        historyRevision &+= 1
        knownHashes.remove(item.contentHash)
        invalidateThumbnail(for: item)
        // History payload can go; favorites keep their own copy under favorites/.
        storage.deletePayload(relativePath: item.payloadRelativePath)
        if item.type == .text { storage.deleteRichFormats(itemID: item.id) }
        storage.deleteItems(ids: [item.id], from: .history)

        if wasCurrent {
            discardCurrentClipboard()
            refreshCurrentClipboardWithoutRecording()
        } else if let current = currentClipboard {
            currentExistsInHistory = knownHashes.contains(current.contentHash)
        }
        pruneExpiries()
    }

    func clearAll() {
        guard !BackupActivity.isActive else { return }
        let removed = items
        guard !removed.isEmpty else { return }
        createSafetyBackup(reason: "clear-history")
        items.removeAll()
        historyRevision &+= 1
        knownHashes.removeAll()
        Self.thumbnailCache.removeAllObjects()
        discardCurrentClipboard()
        storage.clearItems(in: .history)
        deletePayloadsOffMain(for: removed)
        itemExpiries.removeAll()
        storage.saveItemExpiries(itemExpiries)
        expiryRevision &+= 1
        expiryTask?.cancel()
        expiryTask = nil
        // Favorites untouched. Re-sync the live strip without re-recording the
        // clipboard; otherwise clearing history immediately adds the current
        // clipboard right back as a new entry.
        refreshFromPasteboard(NSPasteboard.general, force: true, record: false)
    }

    /// Flushes queued metadata writes and drops the paused-mode payload before
    /// the process exits. Without the flush the last capture can be lost.
    func prepareForTermination() {
        if AppSettings.clearClipboardOnQuit {
            cancelScheduledClipboardClear()
            NSPasteboard.general.clearContents()
        }
        maintenanceTask?.cancel()
        maintenanceTask = nil
        pauseResumeTask?.cancel()
        pauseResumeTask = nil
        clipboardClearTask?.cancel()
        clipboardClearTask = nil
        expiryTask?.cancel()
        expiryTask = nil
        for token in systemObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
        systemObservers.removeAll()
        storageLimitCheckGeneration &+= 1
        clearEphemeralCurrent()
        storage.flushWrites()
    }

    // MARK: - Per-item expiry

    func expiryDate(for item: ClipboardItem) -> Date? {
        itemExpiries[item.id]
    }

    /// Sets (or clears, with nil) an expiration deadline for one history item.
    func setItemExpiry(_ item: ClipboardItem, seconds: TimeInterval?) {
        if let seconds, seconds > 0 {
            itemExpiries[item.id] = Date().addingTimeInterval(seconds)
        } else {
            itemExpiries.removeValue(forKey: item.id)
        }
        storage.saveItemExpiries(itemExpiries)
        expiryRevision &+= 1
        scheduleExpiryTimer()
    }

    /// Deletes expired history entries (favorites are left untouched).
    @discardableResult
    func purgeExpiredItems(now: Date = Date()) -> Int {
        guard !BackupActivity.isActive else { return 0 }
        let expiredIDs = Set(itemExpiries.filter { $0.value <= now }.map(\.key))
        guard !expiredIDs.isEmpty else { return 0 }
        let targets = items.filter { expiredIDs.contains($0.id) }
        for id in expiredIDs { itemExpiries.removeValue(forKey: id) }
        storage.saveItemExpiries(itemExpiries)
        expiryRevision &+= 1
        scheduleExpiryTimer()
        guard !targets.isEmpty else { return 0 }
        AppLog.shared.log("expired \(targets.count) history items")
        return removeHistoryItems(targets)
    }

    private func scheduleExpiryTimer() {
        expiryTask?.cancel()
        expiryTask = nil
        guard let next = itemExpiries.values.min() else { return }
        let delay = max(0, next.timeIntervalSinceNow)
        expiryTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(delay))
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.purgeExpiredItems()
        }
    }

    private func pruneExpiries() {
        guard !itemExpiries.isEmpty else { return }
        let valid = Set(items.map(\.id))
        let filtered = itemExpiries.filter { valid.contains($0.key) }
        if filtered.count != itemExpiries.count {
            itemExpiries = filtered
            storage.saveItemExpiries(itemExpiries)
            expiryRevision &+= 1
            scheduleExpiryTimer()
        }
    }

    // MARK: - Invalid entries

    /// True when an entry can no longer be used: a text/image payload is gone,
    /// or every file a file clip references has been moved or deleted.
    nonisolated private func isInvalid(_ item: ClipboardItem) -> Bool {
        switch item.type {
        case .text:
            // Inline text (no payload path) lives in SQLite and is always present
            // as long as its metadata row exists.
            if item.payloadRelativePath == nil { return false }
            return !storage.payloadExists(relativePath: item.payloadRelativePath)
        case .image:
            return !storage.payloadExists(relativePath: item.payloadRelativePath)
        case .file:
            return item.filePaths.isEmpty
                || item.filePaths.allSatisfy { !storage.fileExists(atAbsolutePath: $0) }
        }
    }

    /// Count of invalid entries across history and favorites.
    func invalidItemCount() -> Int {
        invalidItemCount(in: items, favorites: favorites)
    }

    /// Nonisolated variant so callers can scan off the main actor.
    nonisolated func invalidItemCount(in items: [ClipboardItem], favorites: [ClipboardItem]) -> Int {
        items.filter { isInvalid($0) }.count + favorites.filter { isInvalid($0) }.count
    }

    /// Removes invalid entries from history and favorites, deleting any payloads
    /// still on disk. Returns how many were removed.
    @discardableResult
    func purgeInvalidItems() -> Int {
        guard !BackupActivity.isActive else { return 0 }
        let invalidHistory = items.filter { isInvalid($0) }
        let invalidFavorites = favorites.filter { isInvalid($0) }
        guard !invalidHistory.isEmpty || !invalidFavorites.isEmpty else { return 0 }
        createSafetyBackup(reason: "purge-invalid")

        let historyIDs = Set(invalidHistory.map(\.id))
        let favoriteIDs = Set(invalidFavorites.map(\.id))

        items.removeAll { historyIDs.contains($0.id) }
        favorites.removeAll { favoriteIDs.contains($0.id) }
        if !historyIDs.isEmpty { historyRevision &+= 1 }
        if !favoriteIDs.isEmpty { favoritesRevision &+= 1 }
        for item in invalidHistory {
            knownHashes.remove(item.contentHash)
            invalidateThumbnail(for: item)
            storage.deletePayload(relativePath: item.payloadRelativePath)
            if item.type == .text { storage.deleteRichFormats(itemID: item.id) }
        }
        for item in invalidFavorites {
            favoriteHashes.remove(item.contentHash)
            invalidateThumbnail(for: item)
            storage.deletePayload(relativePath: item.payloadRelativePath)
            if item.type == .text { storage.deleteRichFormats(itemID: item.id) }
        }
        if !historyIDs.isEmpty {
            storage.deleteItems(ids: Array(historyIDs), from: .history)
        }
        if !favoriteIDs.isEmpty {
            storage.deleteItems(ids: Array(favoriteIDs), from: .favorites)
        }

        let currentAffected = currentClipboard.map { current in
            historyIDs.contains(current.id) || favoriteIDs.contains(current.id)
        } ?? false
        if currentAffected {
            discardCurrentClipboard()
            refreshCurrentClipboardWithoutRecording()
        } else if let current = currentClipboard {
            currentExistsInHistory = knownHashes.contains(current.contentHash)
        }

        let count = invalidHistory.count + invalidFavorites.count
        pruneExpiries()
        AppLog.shared.log("purged \(count) invalid items")
        return count
    }

    // MARK: - Text transforms

    /// Applies a text transform to an entry, adding the result as the newest
    /// entry and copying it to the pasteboard. Returns the resulting entry.
    @discardableResult
    func convertText(_ item: ClipboardItem, using transform: TextTransform) -> ClipboardItem? {
        guard item.type == .text,
              let text = loadFullText(for: item) else { return nil }
        let result = transform.apply(to: text)
        guard !result.isEmpty, result != text else { return nil }
        return addAsNewEntry(result)
    }

    /// Saves edited text as the newest entry (or bumps the existing identical
    /// entry) and copies it to the system pasteboard.
    @discardableResult
    func editAndCopyText(_ item: ClipboardItem, text: String) -> ClipboardItem? {
        guard item.type == .text,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return addAsNewEntry(text)
    }

    /// Runs on-demand OCR for an image clip. The recognition itself happens off
    /// the main actor; nothing is retained afterwards.
    func recognizeText(in item: ClipboardItem) async -> String? {
        guard item.type == .image,
              let url = storage.existingPayloadURL(relativePath: item.payloadRelativePath) else {
            return nil
        }
        return await ImageTextRecognizer.text(fromImageAt: url)
    }

    /// Runs on-demand OCR and, when it finds text, adds it as the newest entry
    /// and copies it to the pasteboard.
    @discardableResult
    func extractText(from item: ClipboardItem) async -> ClipboardItem? {
        guard let text = await recognizeText(in: item) else { return nil }
        return addExtractedText(text)
    }

    /// Adds text extracted from an image as the newest entry and copies it to
    /// the pasteboard, matching the behavior of text transforms.
    @discardableResult
    func addExtractedText(_ text: String) -> ClipboardItem? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return addAsNewEntry(trimmed)
    }

    /// Inserts `text` at the top (reusing an existing entry when the same text
    /// is already known) and copies it to the pasteboard.
    @discardableResult
    private func addAsNewEntry(_ text: String) -> ClipboardItem? {
        let hash = DiskStorage.hashString(text)

        if let existing = items.first(where: { $0.contentHash == hash }) {
            let updated = touchExisting(existing)
            paste(updated, promote: false)
            return updated
        }

        let draft = Draft(
            type: .text,
            preview: Self.makePreview(text, limit: 80),
            contentHash: hash,
            textLength: text.count,
            imagePixelWidth: nil,
            imagePixelHeight: nil,
            filePaths: [],
            pendingText: text,
            pendingRich: nil,
            pendingImageData: nil,
            pendingImageType: nil
        )
        guard let persisted = persistDraft(draft) else { return nil }
        guard insertNew(persisted.item, textBody: persisted.textBody) else {
            storage.deletePayload(relativePath: persisted.item.payloadRelativePath)
            return nil
        }
        paste(persisted.item, promote: false)
        return persisted.item
    }

    /// Empties the system pasteboard and the live "current clipboard" strip.
    /// History and favorites are left untouched.
    func clearCurrentClipboard() {
        cancelScheduledClipboardClear()
        NSPasteboard.general.clearContents()
        discardCurrentClipboard()
        AppLog.shared.log("cleared current clipboard")
    }

    // MARK: - Auto-clear clipboard

    func cancelScheduledClipboardClear() {
        clipboardClearTask?.cancel()
        clipboardClearTask = nil
    }

    /// Re-evaluates the clear timer after the preference changes (0 cancels;
    /// a new delay restarts the countdown for the current clipboard).
    func updateClipboardClearSchedule() {
        if NSPasteboard.general.types?.isEmpty ?? true {
            cancelScheduledClipboardClear()
        } else {
            scheduleClipboardClear()
        }
    }

    /// Schedules a one-shot clear N minutes after the latest copy. The change
    /// count guard keeps a newer copy safe if it lands just before the timer.
    private func scheduleClipboardClear() {
        cancelScheduledClipboardClear()
        let minutes = AppSettings.clipboardClearMinutes
        guard minutes > 0 else { return }

        let count = NSPasteboard.general.changeCount
        clipboardClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(TimeInterval(minutes * 60)))
            guard !Task.isCancelled, let self else { return }
            guard NSPasteboard.general.changeCount == count else { return }
            AppLog.shared.log("auto-clearing clipboard")
            self.clearCurrentClipboard()
        }
    }

    func loadFullText(for item: ClipboardItem) -> String? {
        guard item.type == .text else { return nil }
        if let rel = item.payloadRelativePath {
            return storage.readText(relativePath: rel)
        }
        return storage.loadTextBody(itemID: item.id)
    }

    func loadTextPreview(for item: ClipboardItem, maxChars: Int = 4000) -> String? {
        guard item.type == .text else { return nil }
        // Read a bounded prefix only; the full body never has to be in RAM.
        let prefix: String?
        if let rel = item.payloadRelativePath {
            prefix = storage.readTextPrefix(relativePath: rel, maxChars: maxChars + 1)
        } else {
            prefix = storage.loadTextBodyPrefix(itemID: item.id, maxChars: maxChars + 1)
        }
        guard var text = prefix else { return nil }
        if text.count > maxChars {
            let idx = text.index(text.startIndex, offsetBy: maxChars)
            text = String(text[..<idx]) + L10n.format("detail.truncated", item.textLength)
        }
        return text
    }

    /// Case-insensitive body search used by history search. Nonisolated and
    /// bounded so callers can scan off the main thread without pulling whole
    /// clips into memory. Returns a short snippet around the first match (for
    /// highlighting), or nil when the body doesn't contain the query.
    nonisolated func textSearchSnippet(
        _ item: ClipboardItem,
        query: String,
        maxChars: Int = 20_000,
        radius: Int = 48
    ) -> String? {
        guard item.type == .text, let rel = item.payloadRelativePath else { return nil }
        guard let text = storage.readTextPrefix(relativePath: rel, maxChars: maxChars + 1) else { return nil }
        guard let range = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) else { return nil }

        let lower = text.index(range.lowerBound, offsetBy: -radius, limitedBy: text.startIndex) ?? text.startIndex
        let upper = text.index(range.upperBound, offsetBy: radius, limitedBy: text.endIndex) ?? text.endIndex
        var snippet = String(text[lower..<upper])
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        if snippet.isEmpty { snippet = String(text[range]) }
        if lower != text.startIndex { snippet = "…" + snippet }
        if upper != text.endIndex { snippet += "…" }
        return snippet
    }

    /// Checks a file-backed oversized text clip against a parsed query and
    /// returns a snippet around the first match. Inline text is searched in
    /// SQLite by `DiskStorage`; oversized files are streamed in chunks.
    nonisolated func textSearchSnippet(
        item: ClipboardItem,
        query: SearchQuery,
        radius: Int = 48
    ) -> String? {
        guard item.type == .text, let rel = item.payloadRelativePath else { return nil }
        return storage.searchTextFile(relativePath: rel, query: query, radius: radius)
    }

    func loadThumbnail(for item: ClipboardItem, maxPixel: CGFloat = 64) -> NSImage? {
        Self.loadThumbnailImage(for: item, maxPixel: maxPixel).image
    }

    /// Decodes a thumbnail off the main actor; returns a boxed image so the
    /// caller can discard it if the row disappeared while decoding.
    nonisolated static func loadThumbnailImage(
        for item: ClipboardItem,
        maxPixel: CGFloat = 64
    ) -> SendableImage {
        guard item.type == .image, let rel = item.payloadRelativePath else {
            return SendableImage(image: nil)
        }
        let key = thumbnailKey(relativePath: rel, maxPixel: maxPixel)
        if let cached = thumbnailCache.object(forKey: key) {
            return SendableImage(image: cached)
        }
        guard let image = DiskStorage.shared.readDownsampledImage(
            relativePath: rel,
            maxPixel: maxPixel
        ) else {
            return SendableImage(image: nil)
        }
        thumbnailCache.setObject(image, forKey: key, cost: Int(maxPixel * maxPixel * 4))
        return SendableImage(image: image)
    }

    private nonisolated static func thumbnailKey(relativePath: String, maxPixel: CGFloat) -> NSString {
        "\(relativePath)#\(Int(maxPixel))" as NSString
    }

    /// Drops a cached thumbnail when its payload is deleted, so a stale image
    /// can't be shown if a path is ever reused.
    private func invalidateThumbnail(for item: ClipboardItem) {
        guard let rel = item.payloadRelativePath else { return }
        Self.thumbnailCache.removeObject(forKey: Self.thumbnailKey(relativePath: rel, maxPixel: 64))
    }

    /// Larger preview for the hover detail card. Still downsampled rather than
    /// full resolution; callers pass a size matched to the display scale.
    func loadHoverPreviewImage(for item: ClipboardItem, maxPixel: CGFloat = 640) -> NSImage? {
        Self.decodeHoverPreviewImage(for: item, maxPixel: maxPixel).image
    }

    /// Off-main decode for the hover preview image, cancellable by the caller.
    nonisolated static func decodeHoverPreviewImage(
        for item: ClipboardItem,
        maxPixel: CGFloat
    ) -> SendableImage {
        guard item.type == .image, let rel = item.payloadRelativePath else {
            return SendableImage(image: nil)
        }
        return SendableImage(
            image: DiskStorage.shared.readDownsampledImage(relativePath: rel, maxPixel: maxPixel)
        )
    }

    /// Drops cached thumbnails and asks visible rows to release their images
    /// when the panel closes, without tearing the panel down.
    func releaseImageCaches() {
        Self.thumbnailCache.removeAllObjects()
        imageReleaseRevision &+= 1
    }

    func payloadByteSize(for item: ClipboardItem) -> Int64? {
        if item.type == .text, item.payloadRelativePath == nil {
            return storage.textByteSize(itemID: item.id)
        }
        return storage.payloadByteSize(relativePath: item.payloadRelativePath)
    }

    func payloadExists(for item: ClipboardItem) -> Bool {
        if item.type == .text, item.payloadRelativePath == nil {
            return true
        }
        return storage.payloadExists(relativePath: item.payloadRelativePath)
    }

    private nonisolated static func makePreview(_ text: String, limit: Int) -> String {
        // Only a bounded head is ever needed. Normalizing the whole clip would
        // copy it several times, which is costly for large text pastes.
        var start = text.startIndex
        while start < text.endIndex, text[start].isWhitespace {
            start = text.index(after: start)
        }
        guard start < text.endIndex else { return "" }
        let cap = limit * 8 + 256
        let sample = String(text[start...].prefix(cap))
        let single = sample
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .replacingOccurrences(of: "\u{0085}", with: " ")
            .replacingOccurrences(of: "\u{2028}", with: " ")
            .replacingOccurrences(of: "\u{2029}", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if single.count <= limit { return single }
        let idx = single.index(single.startIndex, offsetBy: limit)
        return String(single[..<idx]) + "…"
    }

    /// Counts lines without splitting the string into an array of substrings
    /// (which would duplicate a large clip's storage just for an icon hint).
    private nonisolated static func lineCount(of text: String) -> Int {
        var count = 1
        var previousValue: UInt32?
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x0A: // LF; skip when it is the second half of CRLF
                if previousValue != 0x0D { count += 1 }
            case 0x0B, 0x0C, 0x0D, 0x85, 0x2028, 0x2029:
                count += 1
            default:
                break
            }
            previousValue = scalar.value
        }
        return count
    }
}

/// Simple text clean-ups offered from a text entry's context menu. Each result
/// is added as a new entry and copied to the pasteboard.
enum TextTransform: String, CaseIterable, Identifiable {
    case stripHTML
    case stripMarkdown
    case trim
    case singleLine
    case collapseWhitespace
    case removeBlankLines
    case uppercase
    case lowercase
    case jsonPretty
    case jsonCompact
    case base64Encode
    case base64Decode
    case urlEncode
    case urlDecode
    case sortLines
    case dedupeLines

    var id: String { rawValue }

    var titleKey: String { "transform.\(rawValue)" }

    /// Starts a new visual group in the transform menu.
    var startsGroup: Bool {
        switch self {
        case .jsonPretty, .sortLines: return true
        default: return false
        }
    }

    func apply(to text: String) -> String {
        switch self {
        case .stripHTML:
            return Self.stripHTML(from: text)
        case .stripMarkdown:
            return Self.stripMarkdown(from: text)
        case .trim:
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        case .singleLine:
            return text
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
                .trimmingCharacters(in: .whitespaces)
        case .collapseWhitespace:
            return text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        case .removeBlankLines:
            return text
                .components(separatedBy: .newlines)
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                .joined(separator: "\n")
        case .uppercase:
            return text.uppercased()
        case .lowercase:
            return text.lowercased()
        case .jsonPretty:
            return Self.formattedJSON(text, pretty: true)
        case .jsonCompact:
            return Self.formattedJSON(text, pretty: false)
        case .base64Encode:
            return Data(text.utf8).base64EncodedString()
        case .base64Decode:
            guard let data = Data(base64Encoded: text, options: .ignoreUnknownCharacters),
                  let decoded = String(data: data, encoding: .utf8) else { return text }
            return decoded
        case .urlEncode:
            return text.addingPercentEncoding(withAllowedCharacters: Self.urlUnreserved) ?? text
        case .urlDecode:
            return text.removingPercentEncoding ?? text
        case .sortLines:
            return Self.sortedLines(text)
        case .dedupeLines:
            return Self.deduplicatedLines(text)
        }
    }

    private static let urlUnreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    private static func formattedJSON(_ text: String, pretty: Bool) -> String {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        else { return text }

        let options: JSONSerialization.WritingOptions = pretty
            ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            : [.sortedKeys, .withoutEscapingSlashes]
        guard let output = try? JSONSerialization.data(withJSONObject: object, options: options),
              let result = String(data: output, encoding: .utf8) else { return text }
        return result
    }

    /// Splits on any line ending and reports whether the input ended with a
    /// newline, so sorting/deduping doesn't invent a trailing blank line.
    private static func splitLines(_ text: String) -> (lines: [String], trailingNewline: Bool) {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let trailing = normalized.hasSuffix("\n")
        var lines = normalized.components(separatedBy: "\n")
        if trailing, lines.last == "" { lines.removeLast() }
        return (lines, trailing)
    }

    private static func sortedLines(_ text: String) -> String {
        let (lines, trailing) = splitLines(text)
        let sorted = lines.sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
        return sorted.joined(separator: "\n") + (trailing ? "\n" : "")
    }

    private static func deduplicatedLines(_ text: String) -> String {
        let (lines, trailing) = splitLines(text)
        var seen = Set<String>()
        let unique = lines.filter { seen.insert($0).inserted }
        return unique.joined(separator: "\n") + (trailing ? "\n" : "")
    }

    /// Drops tags (turning block breaks into newlines) and decodes common HTML
    /// entities, approximating "rich text to raw".
    private static func stripHTML(from text: String) -> String {
        var result = text
        result = result.replacingOccurrences(
            of: "(?i)<br\\s*/?>", with: "\n", options: .regularExpression
        )
        result = result.replacingOccurrences(
            of: "(?i)</(p|div|li|h[1-6]|tr|section|article)>", with: "\n", options: .regularExpression
        )
        result = result.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        result = decodeEntities(result)
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Removes common Markdown markup while keeping the text content.
    private static func stripMarkdown(from text: String) -> String {
        var result = text

        // Fenced code delimiters (``` / ~~~) — keep the code, drop the fences.
        result = result.replacingOccurrences(
            of: "(?m)^[ \\t]*(?:```|~~~).*$", with: "", options: .regularExpression
        )
        // Images ![alt](url) -> alt, then links [text](url) -> text.
        result = result.replacingOccurrences(
            of: "!\\[([^\\]]*)\\]\\([^)]*\\)", with: "$1", options: .regularExpression
        )
        result = result.replacingOccurrences(
            of: "\\[([^\\]]*)\\]\\([^)]*\\)", with: "$1", options: .regularExpression
        )
        // Inline code `code` -> code.
        result = result.replacingOccurrences(
            of: "`([^`]*)`", with: "$1", options: .regularExpression
        )
        // Horizontal rules (before list markers, so `* * *` isn't half-eaten).
        result = result.replacingOccurrences(
            of: "(?m)^[ \\t]*([-*_])(?:[ \\t]*\\1){2,}[ \\t]*$", with: "", options: .regularExpression
        )
        // Headings, blockquotes. Line-leading whitespace is limited to spaces and
        // tabs so surrounding blank lines are never consumed.
        result = result.replacingOccurrences(
            of: "(?m)^[ \\t]{0,3}#{1,6}[ \\t]*", with: "", options: .regularExpression
        )
        result = result.replacingOccurrences(
            of: "(?m)^[ \\t]{0,3}>[ \\t]?", with: "", options: .regularExpression
        )
        // Task list checkboxes, then unordered and ordered list markers.
        result = result.replacingOccurrences(
            of: "(?m)^[ \\t]*[-*+][ \\t]+\\[[ xX]\\][ \\t]*", with: "", options: .regularExpression
        )
        result = result.replacingOccurrences(
            of: "(?m)^[ \\t]*[-*+][ \\t]+", with: "", options: .regularExpression
        )
        result = result.replacingOccurrences(
            of: "(?m)^[ \\t]*\\d+\\.[ \\t]+", with: "", options: .regularExpression
        )
        // Emphasis / strikethrough markers.
        result = result.replacingOccurrences(
            of: "\\*\\*\\*(.+?)\\*\\*\\*", with: "$1", options: .regularExpression
        )
        result = result.replacingOccurrences(
            of: "\\*\\*(.+?)\\*\\*", with: "$1", options: .regularExpression
        )
        result = result.replacingOccurrences(
            of: "\\*(.+?)\\*", with: "$1", options: .regularExpression
        )
        result = result.replacingOccurrences(
            of: "__([^_]+)__", with: "$1", options: .regularExpression
        )
        result = result.replacingOccurrences(
            of: "(?<![\\w])_([^_]+)_(?![\\w])", with: "$1", options: .regularExpression
        )
        result = result.replacingOccurrences(
            of: "~~(.+?)~~", with: "$1", options: .regularExpression
        )
        // Tidy: collapse runs of blank lines left behind.
        result = result.replacingOccurrences(
            of: "(?m)\\n{3,}", with: "\n\n", options: .regularExpression
        )
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Decodes named and numeric HTML entities in a single pass, so an encoded
    /// entity such as `&amp;lt;` becomes literal `&lt;` instead of being
    /// decoded a second time.
    private static func decodeEntities(_ text: String) -> String {
        let named = [
            "&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">",
            "&quot;": "\"", "&#39;": "'", "&apos;": "'", "&mdash;": "—", "&ndash;": "–"
        ]
        var result = ""
        var index = text.startIndex
        while index < text.endIndex {
            guard text[index] == "&" else {
                result.append(text[index])
                index = text.index(after: index)
                continue
            }
            // Entity names and numeric references are short; bound the lookahead.
            let tail = text[index...].prefix(16)
            guard let semicolon = tail.firstIndex(of: ";") else {
                result.append(text[index])
                index = text.index(after: index)
                continue
            }
            let entity = String(text[index...semicolon])
            if let replacement = named[entity] {
                result += replacement
                index = text.index(after: semicolon)
                continue
            }
            if entity.hasPrefix("&#"),
               let scalar = numericEntityScalar(String(entity.dropFirst(2).dropLast())) {
                result.append(Character(scalar))
                index = text.index(after: semicolon)
                continue
            }
            // Unknown entity: keep the ampersand and continue scanning after it.
            result.append(text[index])
            index = text.index(after: index)
        }
        return result
    }

    private static func numericEntityScalar(_ body: String) -> UnicodeScalar? {
        let value: UInt32?
        if body.hasPrefix("x") || body.hasPrefix("X") {
            let digits = body.dropFirst()
            guard !digits.isEmpty,
                  digits.allSatisfy({ $0.isHexDigit }) else { return nil }
            value = UInt32(digits, radix: 16)
        } else {
            guard !body.isEmpty,
                  body.allSatisfy({ $0.isNumber && $0.isASCII }) else { return nil }
            value = UInt32(body)
        }
        guard let value else { return nil }
        return UnicodeScalar(value)
    }
}
