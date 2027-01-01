import Foundation
import AppKit
import CryptoKit
import ImageIO
import SQLite3
import UniformTypeIdentifiers

/// Lightweight database footprint info for the maintenance UI.
struct DatabaseMaintenanceStats: Sendable {
    /// Main database file plus its WAL file.
    let databaseBytes: Int64
    /// Free pages currently held inside the database file.
    let reclaimableBytes: Int64
}

/// Plan for trimming the oldest history to get back under a storage limit.
struct StorageLimitPlanResult: Sendable {
    let itemIDs: [UUID]
    let estimatedBytes: Int64
    let totalBytes: Int64
    let limitBytes: Int64
}

/// Plan for deleting history entries of one content type.
struct TypeCleanupPlanResult: Sendable {
    let type: ClipboardContentType
    let itemIDs: [UUID]
    let estimatedBytes: Int64
}

/// Result of a lightweight database integrity check.
struct DatabaseIntegrityResult: Sendable {
    let ok: Bool
    let message: String
}

/// Optional rich representations captured alongside plain text, stored as a
/// small JSON sidecar under `rich/<item-id>.json` so the SQLite schema stays
/// untouched and large HTML/RTF payloads never stay in memory.
struct RichClipboardFormats: Codable, Sendable, Equatable {
    var html: String?
    var rtf: Data?

    var isEmpty: Bool {
        (html?.isEmpty ?? true) && (rtf?.isEmpty ?? true)
    }
}

/// Payload storage breakdown for Settings. Text is file-backed text only;
/// inline bodies are counted as part of the database.
struct StorageBreakdown: Sendable {
    let textPayloadBytes: Int64
    let imagePayloadBytes: Int64
    let favoritePayloadBytes: Int64
    let orphanCount: Int
    let orphanBytes: Int64
}

/// All heavy content lives on disk. In-memory store only keeps lightweight metadata.
/// History, favorites, snippets metadata and short/medium text bodies live in
/// SQLite (text is searchable through FTS5); image payloads and oversized text
/// clips stay as individual files so large data never enters the database or RAM.
final class DiskStorage: @unchecked Sendable {
    static let shared = DiskStorage()

    /// Text bodies larger than this stay in `payloads/` and are not indexed in
    /// FTS5, keeping the database compact and search indexing fast.
    static let maxInlineTextBytes = 256 * 1024

    enum MetadataCollection {
        case history
        case favorites

        var tableName: String {
            switch self {
            case .history: return "items"
            case .favorites: return "favorites"
            }
        }
    }

    let rootURL: URL
    private let databaseURL: URL
    private let legacyIndexURL: URL
    private let legacyFavoritesURL: URL
    private let legacySnippetsURL: URL
    private let legacyBackupDirectory: URL
    private let fileManager = FileManager.default
    private let ioQueue = DispatchQueue(label: "me.whynbnb.SwiftPaste.disk", qos: .utility)
    /// Owned exclusively by `ioQueue`.
    private var database: OpaquePointer?
    private var databaseFailed = false

    private convenience init() {
        if let override = ProcessInfo.processInfo.environment["SWIFTPASTE_DATA_DIR"],
           !override.isEmpty {
            self.init(rootURL: URL(fileURLWithPath: override, isDirectory: true))
            return
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        self.init(rootURL: base.appendingPathComponent("SwiftPaste", isDirectory: true))
    }

    /// Designated initializer; tests pass an isolated root so they never touch
    /// the real Application Support directory.
    init(rootURL: URL) {
        self.rootURL = rootURL
        databaseURL = rootURL.appendingPathComponent("data.sqlite3")
        legacyIndexURL = rootURL.appendingPathComponent("index.json")
        legacyFavoritesURL = rootURL.appendingPathComponent("favorites.json")
        legacySnippetsURL = rootURL.appendingPathComponent("snippets.json")
        legacyBackupDirectory = rootURL.appendingPathComponent("Legacy", isDirectory: true)
        try? fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: payloadsDir, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: favoritesPayloadsDir, withIntermediateDirectories: true)
        // Drop temporary files left over from a previous run.
        try? fileManager.removeItem(at: dragExportDir)
        try? fileManager.removeItem(
            at: fileManager.temporaryDirectory
                .appendingPathComponent("SwiftPasteQuickLook", isDirectory: true)
        )
    }

    private var payloadsDir: URL {
        rootURL.appendingPathComponent("payloads", isDirectory: true)
    }

    private var favoritesPayloadsDir: URL {
        rootURL.appendingPathComponent("favorites", isDirectory: true)
    }

    private var dragExportDir: URL {
        rootURL.appendingPathComponent("DragExport", isDirectory: true)
    }

    /// Creates a uniquely named folder used to drag a multi-file clip out as a
    /// single folder. Hard-links files when possible so it stays cheap.
    func makeDragExportDirectory(named name: String) -> URL? {
        let folderName = name.isEmpty ? "Files" : name
        var candidate = dragExportDir.appendingPathComponent(folderName, isDirectory: true)
        var index = 2
        while fileManager.fileExists(atPath: candidate.path) {
            candidate = dragExportDir.appendingPathComponent("\(folderName) \(index)", isDirectory: true)
            index += 1
        }
        do {
            try fileManager.createDirectory(at: candidate, withIntermediateDirectories: true)
            return candidate
        } catch {
            return nil
        }
    }

    // MARK: - Metadata (SQLite)

    func loadIndex() -> [ClipboardItem] {
        ioQueue.sync { self.loadItems(table: MetadataCollection.history.tableName) }
    }

    func loadFavorites() -> [ClipboardItem] {
        ioQueue.sync { self.loadItems(table: MetadataCollection.favorites.tableName) }
    }

    func loadSnippets() -> [Snippet] {
        ioQueue.sync { self.readSnippets() }
    }

    /// Inserts a new entry at the top. For inline text (`textBody != nil`) the
    /// metadata row and searchable body are committed together, updating FTS5
    /// through triggers in the same transaction.
    func insertItem(_ item: ClipboardItem, textBody: String?, in collection: MetadataCollection) {
        ioQueue.async {
            guard let db = self.openDatabaseIfNeeded() else { return }
            let table = collection.tableName
            do {
                guard self.exec(db, "BEGIN IMMEDIATE;") else { return }
                do {
                    let position = try self.nextTopPosition(db, table: table)
                    try self.insertItemRow(db, item: item, position: position, table: table)
                    if item.type == .text, let textBody {
                        try self.upsertText(db, itemID: item.id, body: textBody)
                    }
                    guard self.exec(db, "COMMIT;") else { throw StorageError.sqlite }
                } catch {
                    self.exec(db, "ROLLBACK;")
                    throw error
                }
            } catch {
                AppLog.shared.log("failed to insert into \(table)")
            }
        }
    }

    /// Updates metadata after a re-copy. With `promote`, the row gets a fresh
    /// time and moves to the top without touching its text/FTS row.
    func touchItem(_ item: ClipboardItem, promote: Bool, in collection: MetadataCollection) {
        ioQueue.async {
            guard let db = self.openDatabaseIfNeeded() else { return }
            let table = collection.tableName
            let sql: String
            if promote {
                sql = """
                UPDATE \(table) SET
                    created_at = ?,
                    source_bundle_id = ?,
                    position = (SELECT COALESCE(MIN(position), 0) - 1 FROM \(table))
                WHERE id = ?;
                """
            } else {
                sql = "UPDATE \(table) SET source_bundle_id = ? WHERE id = ?;"
            }
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
                AppLog.shared.log("failed to prepare touch for \(table)")
                return
            }
            defer { sqlite3_finalize(statement) }
            if promote {
                sqlite3_bind_double(statement, 1, item.createdAt.timeIntervalSinceReferenceDate)
                if let source = item.sourceBundleID {
                    self.bindText(statement, 2, source)
                } else {
                    sqlite3_bind_null(statement, 2)
                }
                self.bindText(statement, 3, item.id.uuidString)
            } else {
                if let source = item.sourceBundleID {
                    self.bindText(statement, 1, source)
                } else {
                    sqlite3_bind_null(statement, 1)
                }
                self.bindText(statement, 2, item.id.uuidString)
            }
            if sqlite3_step(statement) != SQLITE_DONE {
                AppLog.shared.log("failed to update \(table) metadata")
            }
        }
    }

    /// Removes metadata and any inline text row (and therefore its FTS index).
    /// Callers delete payload files separately.
    func deleteItems(ids: [UUID], from collection: MetadataCollection) {
        guard !ids.isEmpty else { return }
        ioQueue.async {
            guard let db = self.openDatabaseIfNeeded() else { return }
            let table = collection.tableName
            guard self.exec(db, "BEGIN IMMEDIATE;") else { return }
            do {
                var deleteText: OpaquePointer?
                var deleteItem: OpaquePointer?
                defer {
                    sqlite3_finalize(deleteText)
                    sqlite3_finalize(deleteItem)
                }
                guard sqlite3_prepare_v2(
                    db, "DELETE FROM texts WHERE item_id = ?;", -1, &deleteText, nil
                ) == SQLITE_OK,
                sqlite3_prepare_v2(
                    db, "DELETE FROM \(table) WHERE id = ?;", -1, &deleteItem, nil
                ) == SQLITE_OK else { throw StorageError.sqlite }

                for id in ids {
                    let idText = id.uuidString
                    sqlite3_reset(deleteText)
                    sqlite3_clear_bindings(deleteText)
                    self.bindText(deleteText, 1, idText)
                    guard sqlite3_step(deleteText) == SQLITE_DONE else { throw StorageError.sqlite }

                    sqlite3_reset(deleteItem)
                    sqlite3_clear_bindings(deleteItem)
                    self.bindText(deleteItem, 1, idText)
                    guard sqlite3_step(deleteItem) == SQLITE_DONE else { throw StorageError.sqlite }
                }
                guard self.exec(db, "COMMIT;") else { throw StorageError.sqlite }
            } catch {
                self.exec(db, "ROLLBACK;")
                AppLog.shared.log("failed to delete from \(table)")
            }
        }
    }

    /// Removes every metadata row and inline text row in one collection.
    func clearItems(in collection: MetadataCollection) {
        ioQueue.async {
            guard let db = self.openDatabaseIfNeeded() else { return }
            let table = collection.tableName
            guard self.exec(db, "BEGIN IMMEDIATE;") else { return }
            do {
                guard self.exec(db, "DELETE FROM texts WHERE item_id IN (SELECT id FROM \(table));"),
                      self.exec(db, "DELETE FROM \(table);") else { throw StorageError.sqlite }
                guard self.exec(db, "COMMIT;") else { throw StorageError.sqlite }
            } catch {
                self.exec(db, "ROLLBACK;")
                AppLog.shared.log("failed to clear \(table)")
            }
        }
    }

    /// Rewrites ordering for a collection after a merge/import. Only metadata
    /// positions change; text bodies and FTS rows stay untouched.
    func reorderItems(_ items: [ClipboardItem], in collection: MetadataCollection) {
        ioQueue.async {
            guard let db = self.openDatabaseIfNeeded() else { return }
            let table = collection.tableName
            guard self.exec(db, "BEGIN IMMEDIATE;") else { return }
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(
                db, "UPDATE \(table) SET position = ? WHERE id = ?;", -1, &statement, nil
            ) == SQLITE_OK else {
                self.exec(db, "ROLLBACK;")
                return
            }
            defer { sqlite3_finalize(statement) }
            do {
                for (position, item) in items.enumerated() {
                    sqlite3_reset(statement)
                    sqlite3_clear_bindings(statement)
                    sqlite3_bind_int64(statement, 1, Int64(position))
                    self.bindText(statement, 2, item.id.uuidString)
                    guard sqlite3_step(statement) == SQLITE_DONE else { throw StorageError.sqlite }
                }
                guard self.exec(db, "COMMIT;") else { throw StorageError.sqlite }
            } catch {
                self.exec(db, "ROLLBACK;")
                AppLog.shared.log("failed to reorder \(table)")
            }
        }
    }

    func saveSnippets(_ snippets: [Snippet]) {
        ioQueue.async { self.writeSnippets(snippets) }
    }

    /// Waits for queued metadata writes so the latest history/favorites/
    /// snippets survive an orderly app termination.
    func flushWrites() {
        ioQueue.sync {}
    }

    // MARK: - Compaction and maintenance

    /// Current SQLite file footprint and free pages that `VACUUM` can reclaim.
    func databaseMaintenanceStats() -> DatabaseMaintenanceStats {
        ioQueue.sync {
            guard let db = openDatabaseIfNeeded() else {
                return DatabaseMaintenanceStats(databaseBytes: 0, reclaimableBytes: 0)
            }
            let pageSize = pragmaInt(db, "page_size")
            let freePages = pragmaInt(db, "freelist_count")
            return DatabaseMaintenanceStats(
                databaseBytes: databaseFileBytes(),
                reclaimableBytes: max(0, pageSize * freePages)
            )
        }
    }

    /// Rebuilds the SQLite database to return space left by deletes to the
    /// filesystem. First merges FTS5 segments (`optimize`) so deleted text
    /// postings are dropped as well, then `VACUUM`s the table/FTS pages, and
    /// finally truncates the WAL so the files actually shrink. Runs serially
    /// on `ioQueue`; returns reclaimed bytes, or nil on failure (for example,
    /// not enough free disk space for the rebuild copy).
    func compactDatabase() -> Int64? {
        ioQueue.sync {
            guard let db = openDatabaseIfNeeded() else { return nil }
            // Fold the WAL into the main file before measuring and rebuilding.
            _ = exec(db, "PRAGMA wal_checkpoint(TRUNCATE);")
            let before = databaseFileBytes()
            // FTS5 keeps deleted postings in segments until merged; VACUUM
            // alone would copy those segments and reclaim much less space.
            guard exec(db, "INSERT INTO texts_fts(texts_fts) VALUES('optimize');") else {
                return nil
            }
            guard exec(db, "VACUUM;") else { return nil }
            _ = exec(db, "PRAGMA wal_checkpoint(TRUNCATE);")
            let after = databaseFileBytes()
            let reclaimed = max(0, before - after)
            AppLog.shared.log("compacted database: \(before) -> \(after) bytes")
            return reclaimed
        }
    }

    /// Runs SQLite `PRAGMA integrity_check` and an FTS5 integrity check.
    /// Runs serially off the main thread; returns a short user-facing result.
    func checkIntegrity() -> DatabaseIntegrityResult {
        ioQueue.sync {
            guard let db = openDatabaseIfNeeded() else {
                return DatabaseIntegrityResult(ok: false, message: "Unable to open database")
            }
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, "PRAGMA integrity_check;", -1, &statement, nil) == SQLITE_OK else {
                return DatabaseIntegrityResult(ok: false, message: "Integrity check failed")
            }
            defer { sqlite3_finalize(statement) }
            var problems: [String] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                guard let text = columnText(statement, 0) else { continue }
                if text != "ok" {
                    problems.append(text)
                    if problems.count >= 3 { break }
                }
            }
            if sqlite3_errcode(db) != SQLITE_OK && sqlite3_errcode(db) != SQLITE_DONE && problems.isEmpty {
                problems.append("SQLite error")
            }
            let ftsResult = sqlite3_exec(
                db,
                "INSERT INTO texts_fts(texts_fts) VALUES('integrity-check');",
                nil,
                nil,
                nil
            )
            if ftsResult != SQLITE_OK {
                problems.append("FTS5 index mismatch")
            }
            if problems.isEmpty {
                return DatabaseIntegrityResult(ok: true, message: "ok")
            }
            return DatabaseIntegrityResult(ok: false, message: problems.joined(separator: "; "))
        }
    }

    /// Plans which oldest history items to remove so the total storage folder
    /// fits under `limitBytes`. Favorites are never included. Runs off-main;
    /// inline text sizes come from one SQL scan instead of per-item queries.
    func planStorageLimitCleanup(
        items: [ClipboardItem],
        limitBytes: Int64
    ) -> StorageLimitPlanResult {
        let total = storageSizeOnDisk(
            excludingTopLevelDirectories: Self.transientStorageDirectories
        )
        guard limitBytes > 0, total > limitBytes else {
            return StorageLimitPlanResult(
                itemIDs: [],
                estimatedBytes: 0,
                totalBytes: total,
                limitBytes: limitBytes
            )
        }
        let needed = total - limitBytes
        var inlineSizes: [UUID: Int64]?
        var candidates: [(id: UUID, bytes: Int64)] = []
        for item in items.reversed() {
            var bytes: Int64 = 0
            if let path = item.payloadRelativePath {
                bytes += payloadByteSize(relativePath: path) ?? 0
            } else if item.type == .text {
                if inlineSizes == nil {
                    inlineSizes = inlineTextByteSizes()
                }
                bytes += inlineSizes?[item.id] ?? 0
            }
            if item.type == .text {
                bytes += payloadByteSize(
                    relativePath: richFormatsRelativePath(for: item.id)
                ) ?? 0
            }
            guard bytes > 0 else { continue }
            candidates.append((item.id, bytes))
        }
        // If removable history cannot cover the excess (for example, when
        // favorites plus the database already exceed the limit), keep history
        // intact instead of wiping everything without ever getting under it.
        let removable = candidates.reduce(Int64(0)) { $0 + $1.bytes }
        guard removable >= needed else {
            return StorageLimitPlanResult(
                itemIDs: [],
                estimatedBytes: 0,
                totalBytes: total,
                limitBytes: limitBytes
            )
        }
        var freed: Int64 = 0
        var ids: [UUID] = []
        for candidate in candidates {
            ids.append(candidate.id)
            freed += candidate.bytes
            if freed >= needed { break }
        }
        return StorageLimitPlanResult(
            itemIDs: ids,
            estimatedBytes: freed,
            totalBytes: total,
            limitBytes: limitBytes
        )
    }

    private func inlineTextByteSizes() -> [UUID: Int64] {
        ioQueue.sync {
            guard let db = openDatabaseIfNeeded() else { return [:] }
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(
                db,
                "SELECT item_id, length(CAST(body AS BLOB)) FROM texts;",
                -1,
                &statement,
                nil
            ) == SQLITE_OK else { return [:] }
            defer { sqlite3_finalize(statement) }
            var sizes: [UUID: Int64] = [:]
            while sqlite3_step(statement) == SQLITE_ROW {
                guard let idText = columnText(statement, 0),
                      let id = UUID(uuidString: idText) else { continue }
                sizes[id] = sqlite3_column_int64(statement, 1)
            }
            return sizes
        }
    }

    private func databaseFileBytes() -> Int64 {
        var total: Int64 = 0
        let paths = [
            databaseURL.path,
            databaseURL.path + "-wal",
            databaseURL.path + "-shm"
        ]
        for path in paths {
            guard let attrs = try? fileManager.attributesOfItem(atPath: path),
                  let size = attrs[.size] as? NSNumber else { continue }
            total += size.int64Value
        }
        return total
    }

    private func pragmaInt(_ db: OpaquePointer, _ name: String) -> Int64 {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA \(name);", -1, &statement, nil) == SQLITE_OK else {
            return 0
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { return 0 }
        return sqlite3_column_int64(statement, 0)
    }

    // MARK: - Text bodies and search

    func loadTextBody(itemID: UUID) -> String? {
        ioQueue.sync {
            guard let db = self.openDatabaseIfNeeded() else { return nil }
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(
                db, "SELECT body FROM texts WHERE item_id = ?;", -1, &statement, nil
            ) == SQLITE_OK else { return nil }
            defer { sqlite3_finalize(statement) }
            self.bindText(statement, 1, itemID.uuidString)
            guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
            return self.columnText(statement, 0)
        }
    }

    func loadTextBodyPrefix(itemID: UUID, maxChars: Int) -> String? {
        ioQueue.sync {
            guard let db = self.openDatabaseIfNeeded() else { return nil }
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(
                db,
                "SELECT substr(body, 1, ?) FROM texts WHERE item_id = ?;",
                -1,
                &statement,
                nil
            ) == SQLITE_OK else { return nil }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, Int64(max(1, maxChars)))
            self.bindText(statement, 2, itemID.uuidString)
            guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
            return self.columnText(statement, 0)
        }
    }

    func textByteSize(itemID: UUID) -> Int64? {
        ioQueue.sync {
            guard let db = self.openDatabaseIfNeeded() else { return nil }
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(
                db,
                "SELECT length(CAST(body AS BLOB)) FROM texts WHERE item_id = ?;",
                -1,
                &statement,
                nil
            ) == SQLITE_OK else { return nil }
            defer { sqlite3_finalize(statement) }
            self.bindText(statement, 1, itemID.uuidString)
            guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
            return sqlite3_column_int64(statement, 0)
        }
    }

    /// Full-body search over inline text using FTS5 trigram; short queries
    /// (below the trigram minimum) fall back to a bounded LIKE scan. Returns
    /// item IDs with a short whitespace-normalized snippet around the match.
    func searchText(query: String, limit: Int = .max) -> [UUID: String] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [:] }
        return ioQueue.sync {
            guard let db = self.openDatabaseIfNeeded() else { return [:] }
            if q.count >= 3, let matches = self.ftsSearch(db, query: q, limit: limit) {
                return matches
            }
            return self.likeSearch(db, query: q, limit: limit)
        }
    }

    private func ftsSearch(_ db: OpaquePointer, query: String, limit: Int) -> [UUID: String]? {
        let sql = """
        SELECT t.item_id, snippet(texts_fts, 0, '', '', '…', 16)
        FROM texts_fts
        JOIN texts t ON t.doc_id = texts_fts.rowid
        WHERE texts_fts MATCH ?
        ORDER BY bm25(texts_fts)
        LIMIT ?;
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        let escaped = query.replacingOccurrences(of: "\"", with: "\"\"")
        bindText(statement, 1, "\"\(escaped)\"")
        sqlite3_bind_int64(statement, 2, Int64(max(1, limit)))
        var matches: [UUID: String] = [:]
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_ROW {
                guard let idText = columnText(statement, 0),
                      let id = UUID(uuidString: idText) else { continue }
                let raw = columnText(statement, 1) ?? ""
                let snippet = raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
                matches[id] = snippet
            } else if step == SQLITE_DONE {
                return matches
            } else {
                return nil
            }
        }
    }

    /// Streams a file-backed text payload in bounded UTF-8 chunks, returning a
    /// snippet around the first match when the full query matches. This keeps
    /// search correct for oversized clips without loading the whole body at once.
    func searchTextFile(
        relativePath: String,
        query: SearchQuery,
        radius: Int = 48
    ) -> String? {
        guard query.hasContentQuery, !query.invalidRegex else { return nil }
        guard let url = containedPayloadURL(for: relativePath),
              let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        let terms = query.terms
        var found = [Bool](repeating: false, count: terms.count)
        var regexMatched = query.regex == nil
        var firstSnippet: String?
        var excludedFound = false
        let overlapLimit = 16_384
        let chunkBytes = 256 * 1024

        func complete() -> Bool {
            regexMatched && found.allSatisfy { $0 }
        }

        func consider(_ window: String) -> Bool {
            if firstSnippet == nil,
               let range = query.firstMatchRange(in: window) {
                firstSnippet = Self.snippet(from: window, range: range, radius: radius)
            }
            if let regex = query.regex {
                let ns = window as NSString
                if let match = regex.firstMatch(
                    in: window,
                    options: [],
                    range: NSRange(location: 0, length: ns.length)
                ) {
                    regexMatched = true
                    if firstSnippet == nil, let range = Range(match.range, in: window) {
                        firstSnippet = Self.snippet(from: window, range: range, radius: radius)
                    }
                }
            }
            for (index, term) in terms.enumerated() where !found[index] {
                if window.localizedCaseInsensitiveContains(term) {
                    found[index] = true
                    if firstSnippet == nil,
                       let range = window.range(
                           of: term,
                           options: [.caseInsensitive, .diacriticInsensitive]
                       ) {
                        firstSnippet = Self.snippet(from: window, range: range, radius: radius)
                    }
                }
            }
            for term in query.excludedTerms where window.localizedCaseInsensitiveContains(term) {
                excludedFound = true
                return true
            }
            return false
        }

        var tail = ""
        var buffer = Data()
        while true {
            let read: Data
            do {
                read = try handle.read(upToCount: chunkBytes) ?? Data()
            } catch {
                return nil
            }
            if read.isEmpty {
                if !buffer.isEmpty {
                    let window = tail + String(decoding: buffer, as: UTF8.self)
                    if !window.isEmpty, consider(window) { return nil }
                }
                break
            }
            buffer.append(read)
            let cut = Self.utf8SafePrefixLength(buffer)
            guard cut > 0 else { continue }
            let chunk = String(decoding: buffer.prefix(cut), as: UTF8.self)
            buffer.removeSubrange(0..<cut)
            let window = tail + chunk
            if !window.isEmpty {
                if consider(window) { return nil }
                if complete(), query.excludedTerms.isEmpty {
                    if let firstSnippet { return firstSnippet }
                    return Self.snippet(
                        from: window,
                        range: window.startIndex..<window.startIndex,
                        radius: radius
                    )
                }
            }
            tail = String(window.suffix(overlapLimit))
        }
        guard complete(), !excludedFound else { return nil }
        return firstSnippet
    }

    private static func utf8SafePrefixLength(_ data: Data) -> Int {
        guard !data.isEmpty else { return 0 }
        let start = data.startIndex
        var index = data.count - 1
        var continuationCount = 0
        while index >= 0, continuationCount <= 3,
              (data[start + index] & 0xC0) == 0x80 {
            index -= 1
            continuationCount += 1
        }
        if index < 0 { return data.count }
        let lead = data[start + index]
        let expected: Int
        switch lead {
        case 0x00...0x7F: expected = 1
        case 0xC0...0xDF: expected = 2
        case 0xE0...0xEF: expected = 3
        case 0xF0...0xF7: expected = 4
        default: expected = 1
        }
        return data.count - index >= expected ? data.count : index
    }

    /// Regex search over inline text bodies. Scans rows one at a time so long
    /// bodies are never all resident together.
    func searchTextRegex(
        pattern: String,
        flags: String = "",
        limit: Int = .max
    ) -> [UUID: String] {
        var options: NSRegularExpression.Options = [.caseInsensitive]
        if flags.contains("m") { options.insert(.anchorsMatchLines) }
        if flags.contains("s") { options.insert(.dotMatchesLineSeparators) }
        if flags.contains("c") { options.remove(.caseInsensitive) }
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
            return [:]
        }
        return ioQueue.sync {
            guard let db = self.openDatabaseIfNeeded() else { return [:] }
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(
                db,
                "SELECT item_id, body FROM texts ORDER BY doc_id DESC LIMIT ?;",
                -1,
                &statement,
                nil
            ) == SQLITE_OK else { return [:] }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, Int64(max(1, limit)))
            var matches: [UUID: String] = [:]
            while sqlite3_step(statement) == SQLITE_ROW {
                guard let idText = columnText(statement, 0),
                      let id = UUID(uuidString: idText),
                      let body = columnText(statement, 1) else { continue }
                let ns = body as NSString
                guard let match = regex.firstMatch(
                    in: body,
                    options: [],
                    range: NSRange(location: 0, length: ns.length)
                ), let range = Range(match.range, in: body) else { continue }
                matches[id] = Self.snippet(from: body, range: range)
            }
            return matches
        }
    }

    private func likeSearch(_ db: OpaquePointer, query: String, limit: Int) -> [UUID: String] {
        var escaped = query
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
        escaped = "%\(escaped)%"
        let sql = """
        SELECT item_id, body FROM texts
        WHERE body LIKE ? ESCAPE '\\'
        ORDER BY doc_id DESC
        LIMIT ?;
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [:] }
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, escaped)
        sqlite3_bind_int64(statement, 2, Int64(max(1, limit)))
        var matches: [UUID: String] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let idText = columnText(statement, 0),
                  let id = UUID(uuidString: idText),
                  let body = columnText(statement, 1) else { continue }
            matches[id] = Self.snippet(from: body, query: query)
        }
        return matches
    }

    private static func snippet(
        from text: String,
        range: Range<String.Index>,
        radius: Int = 48
    ) -> String {
        let lower = text.index(range.lowerBound, offsetBy: -radius, limitedBy: text.startIndex)
            ?? text.startIndex
        let upper = text.index(range.upperBound, offsetBy: radius, limitedBy: text.endIndex)
            ?? text.endIndex
        var snippet = String(text[lower..<upper])
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        if snippet.isEmpty { snippet = String(text[range]) }
        if lower != text.startIndex { snippet = "…" + snippet }
        if upper != text.endIndex { snippet += "…" }
        return snippet
    }

    private static func snippet(from text: String, query: String, radius: Int = 48) -> String {
        guard let range = text.range(
            of: query,
            options: [.caseInsensitive, .diacriticInsensitive]
        ) else { return "" }
        let lower = text.index(range.lowerBound, offsetBy: -radius, limitedBy: text.startIndex)
            ?? text.startIndex
        let upper = text.index(range.upperBound, offsetBy: radius, limitedBy: text.endIndex)
            ?? text.endIndex
        var snippet = String(text[lower..<upper])
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        if snippet.isEmpty { snippet = String(text[range]) }
        if lower != text.startIndex { snippet = "…" + snippet }
        if upper != text.endIndex { snippet += "…" }
        return snippet
    }

    // MARK: - Database lifecycle

    private func openDatabaseIfNeeded() -> OpaquePointer? {
        if let database { return database }
        if databaseFailed { return nil }

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        guard sqlite3_open_v2(databaseURL.path, &handle, flags, nil) == SQLITE_OK,
              let handle else {
            if let handle { sqlite3_close(handle) }
            AppLog.shared.log("failed to open SQLite database")
            databaseFailed = true
            return nil
        }
        sqlite3_busy_timeout(handle, 5000)
        guard exec(handle, "PRAGMA journal_mode=WAL;"),
              exec(handle, "PRAGMA synchronous=NORMAL;") else {
            sqlite3_close(handle)
            databaseFailed = true
            return nil
        }
        let priorVersion = userVersion(of: handle)
        guard createSchema(in: handle) else {
            sqlite3_close(handle)
            AppLog.shared.log("failed to prepare SQLite schema")
            databaseFailed = true
            return nil
        }
        if priorVersion < 1 || hasLegacyJSONFiles() {
            migrateLegacyJSONIfNeeded(in: handle)
        }
        if priorVersion < 1 {
            exec(handle, "PRAGMA user_version = 1;")
        }
        database = handle
        return handle
    }

    private func userVersion(of db: OpaquePointer) -> Int {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA user_version;", -1, &statement, nil) == SQLITE_OK else {
            return 0
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int(statement, 0))
    }

    @discardableResult
    private func exec(_ db: OpaquePointer, _ sql: String) -> Bool {
        let result = sqlite3_exec(db, sql, nil, nil, nil)
        if result != SQLITE_OK {
            let message = sqlite3_errmsg(db).map { String(cString: $0) } ?? "unknown"
            AppLog.shared.log("SQLite exec failed: \(message)")
        }
        return result == SQLITE_OK
    }

    private func createSchema(in db: OpaquePointer) -> Bool {
        let itemColumns = """
            position INTEGER NOT NULL,
            id TEXT PRIMARY KEY NOT NULL,
            type TEXT NOT NULL,
            created_at REAL NOT NULL,
            preview TEXT NOT NULL,
            payload_relative_path TEXT,
            file_paths TEXT NOT NULL,
            content_hash TEXT NOT NULL,
            text_length INTEGER NOT NULL,
            line_count INTEGER,
            source_bundle_id TEXT,
            image_pixel_width INTEGER,
            image_pixel_height INTEGER
        """
        let schema = """
        CREATE TABLE IF NOT EXISTS items (\(itemColumns));
        CREATE INDEX IF NOT EXISTS idx_items_position ON items(position);
        CREATE INDEX IF NOT EXISTS idx_items_hash ON items(content_hash);
        CREATE TABLE IF NOT EXISTS favorites (\(itemColumns));
        CREATE INDEX IF NOT EXISTS idx_favorites_position ON favorites(position);
        CREATE INDEX IF NOT EXISTS idx_favorites_hash ON favorites(content_hash);
        CREATE TABLE IF NOT EXISTS snippets (
            position INTEGER NOT NULL,
            id TEXT PRIMARY KEY NOT NULL,
            title TEXT NOT NULL,
            content TEXT NOT NULL,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS meta (
            key TEXT PRIMARY KEY NOT NULL,
            value TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS texts (
            doc_id INTEGER PRIMARY KEY AUTOINCREMENT,
            item_id TEXT NOT NULL UNIQUE,
            body TEXT NOT NULL
        );
        CREATE VIRTUAL TABLE IF NOT EXISTS texts_fts USING fts5(
            body,
            content='texts',
            content_rowid='doc_id',
            tokenize='trigram case_sensitive 0 remove_diacritics 1'
        );
        CREATE TRIGGER IF NOT EXISTS texts_ai AFTER INSERT ON texts BEGIN
            INSERT INTO texts_fts(rowid, body) VALUES (new.doc_id, new.body);
        END;
        CREATE TRIGGER IF NOT EXISTS texts_ad AFTER DELETE ON texts BEGIN
            INSERT INTO texts_fts(texts_fts, rowid, body) VALUES ('delete', old.doc_id, old.body);
        END;
        CREATE TRIGGER IF NOT EXISTS texts_au AFTER UPDATE ON texts BEGIN
            INSERT INTO texts_fts(texts_fts, rowid, body) VALUES ('delete', old.doc_id, old.body);
            INSERT INTO texts_fts(rowid, body) VALUES (new.doc_id, new.body);
        END;
        """
        return exec(db, schema)
    }

    // MARK: - Legacy JSON migration

    private func hasLegacyJSONFiles() -> Bool {
        fileManager.fileExists(atPath: legacyIndexURL.path)
            || fileManager.fileExists(atPath: legacyFavoritesURL.path)
            || fileManager.fileExists(atPath: legacySnippetsURL.path)
    }

    /// Single migration from the pre-SQLite JSON files directly into the final
    /// schema, including moving small/medium text payloads into `texts` (and
    /// thus FTS5) in the same transaction. Each file is marked in `meta` so an
    /// interrupted launch can never duplicate rows; old files move to `Legacy/`.
    private func migrateLegacyJSONIfNeeded(in db: OpaquePointer) {
        migrateLegacyItems(
            in: db,
            from: legacyIndexURL,
            table: "items",
            marker: "migrated_index_json"
        )
        migrateLegacyItems(
            in: db,
            from: legacyFavoritesURL,
            table: "favorites",
            marker: "migrated_favorites_json"
        )
        migrateLegacySnippets(in: db)
    }

    private func hasMarker(_ db: OpaquePointer, key: String) -> Bool {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(
            db,
            "SELECT value FROM meta WHERE key = ?;",
            -1,
            &statement,
            nil
        ) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, key)
        guard sqlite3_step(statement) == SQLITE_ROW,
              let value = columnText(statement, 0) else { return false }
        return value == "1"
    }

    private func setMarker(_ db: OpaquePointer, key: String) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(
            db,
            "INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?);",
            -1,
            &statement,
            nil
        ) == SQLITE_OK else { throw StorageError.sqlite }
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, key)
        bindText(statement, 2, "1")
        guard sqlite3_step(statement) == SQLITE_DONE else { throw StorageError.sqlite }
    }

    private func migrateLegacyItems(
        in db: OpaquePointer,
        from url: URL,
        table: String,
        marker: String
    ) {
        guard fileManager.fileExists(atPath: url.path) else { return }
        if hasMarker(db, key: marker) {
            archiveLegacyFile(url)
            return
        }
        guard let data = try? Data(contentsOf: url) else {
            AppLog.shared.log("failed to read legacy \(url.lastPathComponent)")
            return
        }
        let items: [ClipboardItem]
        do {
            items = try JSONDecoder().decode([ClipboardItem].self, from: data)
        } catch {
            AppLog.shared.log("failed to decode legacy \(url.lastPathComponent); keeping file")
            return
        }

        var converted: [ClipboardItem] = []
        converted.reserveCapacity(items.count)
        var textBodies: [(UUID, String)] = []
        var inlinedFiles: [URL] = []
        for item in items {
            if item.type == .text,
               let relativePath = item.payloadRelativePath,
               let inlineText = readableInlineText(relativePath: relativePath) {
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
                converted.append(inline)
                textBodies.append((item.id, inlineText.body))
                inlinedFiles.append(inlineText.url)
            } else {
                converted.append(item)
            }
        }

        do {
            guard exec(db, "BEGIN IMMEDIATE;") else { return }
            do {
                try insertSnapshotItems(db, items: converted, table: table)
                for (id, body) in textBodies {
                    try upsertText(db, itemID: id, body: body)
                }
                try setMarker(db, key: marker)
                guard exec(db, "COMMIT;") else { throw StorageError.sqlite }
            } catch {
                exec(db, "ROLLBACK;")
                throw error
            }
            for fileURL in inlinedFiles {
                try? fileManager.removeItem(at: fileURL)
            }
            let inlineCount = textBodies.count
            AppLog.shared.log(
                "migrated legacy \(url.lastPathComponent) (\(items.count) items, \(inlineCount) inline text)"
            )
            archiveLegacyFile(url)
        } catch {
            AppLog.shared.log("failed to migrate legacy \(url.lastPathComponent)")
        }
    }

    /// Reads a legacy text payload file for inline storage when it fits within
    /// the inline threshold and stays inside the storage root; returns nil so
    /// oversized/unreadable/unsafe files stay on disk or become invalid entries.
    private func readableInlineText(relativePath: String) -> (body: String, url: URL)? {
        guard let url = containedPayloadURL(for: relativePath) else { return nil }
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory),
              !isDirectory.boolValue,
              let attrs = try? fileManager.attributesOfItem(atPath: url.path),
              let size = (attrs[.size] as? NSNumber)?.int64Value,
              size <= Int64(Self.maxInlineTextBytes),
              let data = try? Data(contentsOf: url),
              let body = String(data: data, encoding: .utf8) else { return nil }
        return (body, url)
    }

    private func migrateLegacySnippets(in db: OpaquePointer) {
        let url = legacySnippetsURL
        let marker = "migrated_snippets_json"
        guard fileManager.fileExists(atPath: url.path) else { return }
        if hasMarker(db, key: marker) {
            archiveLegacyFile(url)
            return
        }
        guard let data = try? Data(contentsOf: url) else {
            AppLog.shared.log("failed to read legacy snippets.json")
            return
        }
        let snippets: [Snippet]
        do {
            snippets = try JSONDecoder().decode([Snippet].self, from: data)
        } catch {
            AppLog.shared.log("failed to decode legacy snippets.json; keeping file")
            return
        }
        do {
            guard exec(db, "BEGIN IMMEDIATE;") else { return }
            do {
                try replaceSnippets(db, snippets)
                try setMarker(db, key: marker)
                guard exec(db, "COMMIT;") else { throw StorageError.sqlite }
            } catch {
                exec(db, "ROLLBACK;")
                throw error
            }
            AppLog.shared.log("migrated legacy snippets.json (\(snippets.count) snippets)")
            archiveLegacyFile(url)
        } catch {
            AppLog.shared.log("failed to migrate legacy snippets.json")
        }
    }

    private func archiveLegacyFile(_ url: URL) {
        let fm = fileManager
        do {
            try fm.createDirectory(at: legacyBackupDirectory, withIntermediateDirectories: true)
            var destination = legacyBackupDirectory.appendingPathComponent(url.lastPathComponent)
            if fm.fileExists(atPath: destination.path) {
                let stem = url.deletingPathExtension().lastPathComponent
                let ext = url.pathExtension
                let unique = "\(stem)-\(UUID().uuidString).\(ext)"
                destination = legacyBackupDirectory.appendingPathComponent(unique)
            }
            try fm.moveItem(at: url, to: destination)
        } catch {
            AppLog.shared.log("failed to archive legacy \(url.lastPathComponent)")
        }
    }

    // MARK: - Item persistence helpers

    private enum StorageError: Error {
        case sqlite
    }

    private func bindText(_ stmt: OpaquePointer?, _ index: Int32, _ value: String) {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        _ = value.withCString { pointer in
            sqlite3_bind_text(stmt, index, pointer, -1, transient)
        }
    }

    private func columnText(_ stmt: OpaquePointer?, _ index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let pointer = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: pointer)
    }

    private func nextTopPosition(_ db: OpaquePointer, table: String) throws -> Int64 {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(
            db, "SELECT COALESCE(MIN(position), 0) - 1 FROM \(table);", -1, &statement, nil
        ) == SQLITE_OK else { throw StorageError.sqlite }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { throw StorageError.sqlite }
        return sqlite3_column_int64(statement, 0)
    }

    private func insertItemRow(
        _ db: OpaquePointer,
        item: ClipboardItem,
        position: Int64,
        table: String
    ) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, Self.itemInsertSQL(table: table), -1, &statement, nil) == SQLITE_OK else {
            throw StorageError.sqlite
        }
        defer { sqlite3_finalize(statement) }
        try bindItem(statement, item: item, position: position)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw StorageError.sqlite }
    }

    private func insertSnapshotItems(
        _ db: OpaquePointer,
        items: [ClipboardItem],
        table: String
    ) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, Self.itemInsertSQL(table: table), -1, &statement, nil) == SQLITE_OK else {
            throw StorageError.sqlite
        }
        defer { sqlite3_finalize(statement) }
        for (position, item) in items.enumerated() {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
            try bindItem(statement, item: item, position: Int64(position))
            guard sqlite3_step(statement) == SQLITE_DONE else { throw StorageError.sqlite }
        }
    }

    private static func itemInsertSQL(table: String) -> String {
        """
        INSERT OR REPLACE INTO \(table) (position, id, type, created_at, preview,
            payload_relative_path, file_paths, content_hash, text_length, line_count,
            source_bundle_id, image_pixel_width, image_pixel_height)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
    }

    private func bindItem(_ statement: OpaquePointer?, item: ClipboardItem, position: Int64) throws {
        let encoder = JSONEncoder()
        sqlite3_bind_int64(statement, 1, position)
        bindText(statement, 2, item.id.uuidString)
        bindText(statement, 3, item.type.rawValue)
        sqlite3_bind_double(statement, 4, item.createdAt.timeIntervalSinceReferenceDate)
        bindText(statement, 5, item.preview)
        if let path = item.payloadRelativePath {
            bindText(statement, 6, path)
        } else {
            sqlite3_bind_null(statement, 6)
        }
        let pathsData: Data
        do {
            pathsData = try encoder.encode(item.filePaths)
        } catch {
            throw StorageError.sqlite
        }
        bindText(statement, 7, String(decoding: pathsData, as: UTF8.self))
        bindText(statement, 8, item.contentHash)
        sqlite3_bind_int64(statement, 9, Int64(item.textLength))
        if let lineCount = item.lineCount {
            sqlite3_bind_int64(statement, 10, Int64(lineCount))
        } else {
            sqlite3_bind_null(statement, 10)
        }
        if let source = item.sourceBundleID {
            bindText(statement, 11, source)
        } else {
            sqlite3_bind_null(statement, 11)
        }
        if let width = item.imagePixelWidth {
            sqlite3_bind_int64(statement, 12, Int64(width))
        } else {
            sqlite3_bind_null(statement, 12)
        }
        if let height = item.imagePixelHeight {
            sqlite3_bind_int64(statement, 13, Int64(height))
        } else {
            sqlite3_bind_null(statement, 13)
        }
    }

    private func upsertText(_ db: OpaquePointer, itemID: UUID, body: String) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(
            db,
            "INSERT INTO texts (item_id, body) VALUES (?, ?) ON CONFLICT(item_id) DO UPDATE SET body = excluded.body;",
            -1,
            &statement,
            nil
        ) == SQLITE_OK else { throw StorageError.sqlite }
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, itemID.uuidString)
        bindText(statement, 2, body)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw StorageError.sqlite }
    }

    private func loadItems(table: String) -> [ClipboardItem] {
        guard let db = openDatabaseIfNeeded() else { return [] }
        let sql = """
        SELECT id, type, created_at, preview, payload_relative_path, file_paths,
               content_hash, text_length, line_count, source_bundle_id,
               image_pixel_width, image_pixel_height
        FROM \(table) ORDER BY position ASC;
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            AppLog.shared.log("failed to load \(table) metadata")
            return []
        }
        defer { sqlite3_finalize(statement) }
        let decoder = JSONDecoder()
        var items: [ClipboardItem] = []
        // Source bundle IDs repeat across entries; sharing the decoded String
        // avoids thousands of duplicate small allocations on large histories.
        var sourceCache: [String: String] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let idText = columnText(statement, 0),
                  let id = UUID(uuidString: idText),
                  let typeText = columnText(statement, 1),
                  let type = ClipboardContentType(rawValue: typeText),
                  let preview = columnText(statement, 3),
                  let hash = columnText(statement, 6) else { continue }
            let pathsText = columnText(statement, 5) ?? "[]"
            let paths: [String]
            if pathsText == "[]" {
                paths = []
            } else {
                paths = (try? decoder.decode([String].self, from: Data(pathsText.utf8))) ?? []
            }
            let lineCount: Int? = sqlite3_column_type(statement, 8) == SQLITE_NULL
                ? nil : Int(sqlite3_column_int64(statement, 8))
            let width: Int? = sqlite3_column_type(statement, 10) == SQLITE_NULL
                ? nil : Int(sqlite3_column_int64(statement, 10))
            let height: Int? = sqlite3_column_type(statement, 11) == SQLITE_NULL
                ? nil : Int(sqlite3_column_int64(statement, 11))
            let source: String?
            if let rawSource = columnText(statement, 9) {
                if let cached = sourceCache[rawSource] {
                    source = cached
                } else {
                    sourceCache[rawSource] = rawSource
                    source = rawSource
                }
            } else {
                source = nil
            }
            items.append(ClipboardItem(
                id: id,
                type: type,
                createdAt: Date(timeIntervalSinceReferenceDate: sqlite3_column_double(statement, 2)),
                preview: preview,
                payloadRelativePath: columnText(statement, 4),
                filePaths: paths,
                contentHash: hash,
                textLength: Int(sqlite3_column_int64(statement, 7)),
                lineCount: lineCount,
                sourceBundleID: source,
                imagePixelWidth: width,
                imagePixelHeight: height
            ))
        }
        return items
    }

    // MARK: - Snippet persistence

    private struct SnippetMetadata: Codable {
        var group: String?
        var tags: [String]?
        var hotkey: Hotkey?
    }

    private static let snippetMetadataKey = "snippet_metadata_v1"

    private func readSnippets() -> [Snippet] {
        guard let db = openDatabaseIfNeeded() else { return [] }
        let sql = """
        SELECT id, title, content, created_at, updated_at
        FROM snippets ORDER BY position ASC;
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            AppLog.shared.log("failed to load snippets metadata")
            return []
        }
        defer { sqlite3_finalize(statement) }
        var snippets: [Snippet] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let idText = columnText(statement, 0),
                  let id = UUID(uuidString: idText),
                  let title = columnText(statement, 1),
                  let content = columnText(statement, 2) else { continue }
            snippets.append(Snippet(
                id: id,
                title: title,
                content: content,
                createdAt: Date(timeIntervalSinceReferenceDate: sqlite3_column_double(statement, 3)),
                updatedAt: Date(timeIntervalSinceReferenceDate: sqlite3_column_double(statement, 4))
            ))
        }
        if let metadata = readSnippetMetadata(db) {
            for index in snippets.indices {
                if let meta = metadata[snippets[index].id.uuidString] {
                    snippets[index].group = meta.group
                    snippets[index].tags = meta.tags
                    snippets[index].hotkey = meta.hotkey
                }
            }
        }
        return snippets
    }

    private func readSnippetMetadata(_ db: OpaquePointer) -> [String: SnippetMetadata]? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(
            db,
            "SELECT value FROM meta WHERE key = ?;",
            -1,
            &statement,
            nil
        ) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, Self.snippetMetadataKey)
        guard sqlite3_step(statement) == SQLITE_ROW,
              let value = columnText(statement, 0),
              let data = value.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode([String: SnippetMetadata].self, from: data)
    }

    private func writeSnippets(_ snippets: [Snippet]) {
        guard let db = openDatabaseIfNeeded() else { return }
        do {
            guard exec(db, "BEGIN IMMEDIATE;") else { return }
            do {
                try replaceSnippets(db, snippets)
                guard exec(db, "COMMIT;") else { throw StorageError.sqlite }
            } catch {
                exec(db, "ROLLBACK;")
                throw error
            }
        } catch {
            AppLog.shared.log("failed to save snippets metadata")
        }
    }

    private func replaceSnippets(_ db: OpaquePointer, _ snippets: [Snippet]) throws {
        guard exec(db, "DELETE FROM snippets;") else { throw StorageError.sqlite }
        let sql = """
        INSERT OR REPLACE INTO snippets (position, id, title, content, created_at, updated_at)
        VALUES (?, ?, ?, ?, ?, ?);
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw StorageError.sqlite
        }
        defer { sqlite3_finalize(statement) }
        for (position, snippet) in snippets.enumerated() {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
            sqlite3_bind_int64(statement, 1, Int64(position))
            bindText(statement, 2, snippet.id.uuidString)
            bindText(statement, 3, snippet.title)
            bindText(statement, 4, snippet.content)
            sqlite3_bind_double(statement, 5, snippet.createdAt.timeIntervalSinceReferenceDate)
            sqlite3_bind_double(statement, 6, snippet.updatedAt.timeIntervalSinceReferenceDate)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw StorageError.sqlite }
        }
        var metadata: [String: SnippetMetadata] = [:]
        for snippet in snippets
        where snippet.normalizedGroup != nil || !snippet.tagList.isEmpty || snippet.hotkey != nil {
            metadata[snippet.id.uuidString] = SnippetMetadata(
                group: snippet.normalizedGroup,
                tags: snippet.tagList.isEmpty ? nil : snippet.tagList,
                hotkey: snippet.hotkey
            )
        }
        if metadata.isEmpty {
            guard exec(
                db,
                "DELETE FROM meta WHERE key = '\(Self.snippetMetadataKey)';"
            ) else { throw StorageError.sqlite }
        } else {
            let data = try JSONEncoder().encode(metadata)
            let value = String(decoding: data, as: UTF8.self)
            var metaStatement: OpaquePointer?
            guard sqlite3_prepare_v2(
                db,
                "INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?);",
                -1,
                &metaStatement,
                nil
            ) == SQLITE_OK else { throw StorageError.sqlite }
            defer { sqlite3_finalize(metaStatement) }
            bindText(metaStatement, 1, Self.snippetMetadataKey)
            bindText(metaStatement, 2, value)
            guard sqlite3_step(metaStatement) == SQLITE_DONE else { throw StorageError.sqlite }
        }
    }

    // MARK: - Per-item expiry metadata

    private static let itemExpiryMetaKey = "item_expiry_v1"

    func loadItemExpiries() -> [UUID: Date] {
        ioQueue.sync {
            guard let db = self.openDatabaseIfNeeded() else { return [:] }
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(
                db,
                "SELECT value FROM meta WHERE key = ?;",
                -1,
                &statement,
                nil
            ) == SQLITE_OK else { return [:] }
            defer { sqlite3_finalize(statement) }
            self.bindText(statement, 1, Self.itemExpiryMetaKey)
            guard sqlite3_step(statement) == SQLITE_ROW,
                  let value = self.columnText(statement, 0),
                  let data = value.data(using: .utf8),
                  let raw = try? JSONDecoder().decode([String: Double].self, from: data) else {
                return [:]
            }
            var result: [UUID: Date] = [:]
            for (key, interval) in raw {
                guard let id = UUID(uuidString: key) else { continue }
                result[id] = Date(timeIntervalSinceReferenceDate: interval)
            }
            return result
        }
    }

    func saveItemExpiries(_ expiries: [UUID: Date]) {
        ioQueue.async {
            guard let db = self.openDatabaseIfNeeded() else { return }
            if expiries.isEmpty {
                _ = self.exec(
                    db,
                    "DELETE FROM meta WHERE key = '\(Self.itemExpiryMetaKey)';"
                )
                return
            }
            let raw = Dictionary(uniqueKeysWithValues: expiries.map {
                ($0.key.uuidString, $0.value.timeIntervalSinceReferenceDate)
            })
            guard let data = try? JSONEncoder().encode(raw) else { return }
            let value = String(decoding: data, as: UTF8.self)
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(
                db,
                "INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?);",
                -1,
                &statement,
                nil
            ) == SQLITE_OK else { return }
            defer { sqlite3_finalize(statement) }
            self.bindText(statement, 1, Self.itemExpiryMetaKey)
            self.bindText(statement, 2, value)
            _ = sqlite3_step(statement)
        }
    }

    // MARK: - Rich text sidecars

    private var richDir: URL {
        rootURL.appendingPathComponent("rich", isDirectory: true)
    }

    private func richURL(for itemID: UUID) -> URL {
        richDir.appendingPathComponent("\(itemID.uuidString).json")
    }

    func writeRichFormats(_ formats: RichClipboardFormats?, itemID: UUID) -> Bool {
        let url = richURL(for: itemID)
        guard let formats, !formats.isEmpty else {
            try? fileManager.removeItem(at: url)
            return true
        }
        do {
            try fileManager.createDirectory(at: richDir, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(formats)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    func readRichFormats(itemID: UUID) -> RichClipboardFormats? {
        let url = richURL(for: itemID)
        guard fileManager.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let formats = try? JSONDecoder().decode(RichClipboardFormats.self, from: data),
              !formats.isEmpty else { return nil }
        return formats
    }

    func deleteRichFormats(itemID: UUID) {
        try? fileManager.removeItem(at: richURL(for: itemID))
    }

    @discardableResult
    func copyRichFormats(fromItemID sourceID: UUID, toItemID destinationID: UUID) -> Bool {
        let source = richURL(for: sourceID)
        guard fileManager.fileExists(atPath: source.path) else { return false }
        do {
            try fileManager.createDirectory(at: richDir, withIntermediateDirectories: true)
            let destination = richURL(for: destinationID)
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.copyItem(at: source, to: destination)
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    func copyImportedRichFormats(from source: URL, toItemID destinationID: UUID) -> Bool {
        guard fileManager.fileExists(atPath: source.path) else { return false }
        do {
            try fileManager.createDirectory(at: richDir, withIntermediateDirectories: true)
            let destination = richURL(for: destinationID)
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.copyItem(at: source, to: destination)
            return true
        } catch {
            return false
        }
    }

    func richFormatsRelativePath(for itemID: UUID) -> String {
        "rich/\(itemID.uuidString).json"
    }

    // MARK: - Payload files

    /// Copy payload into favorites/ so history trim/delete cannot remove it.
    func copyPayloadToFavorites(from relativePath: String?, id: UUID) -> String? {
        guard let relativePath,
              let source = containedPayloadURL(for: relativePath) else { return nil }
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: source.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else { return nil }
        let ext = source.pathExtension.isEmpty ? "bin" : source.pathExtension
        let name = "\(id.uuidString).\(ext)"
        let dest = favoritesPayloadsDir.appendingPathComponent(name)
        do {
            if fileManager.fileExists(atPath: dest.path) {
                try fileManager.removeItem(at: dest)
            }
            try fileManager.copyItem(at: source, to: dest)
            return "favorites/\(name)"
        } catch {
            return nil
        }
    }

    /// Copies a payload from an imported backup into the live store under a
    /// fresh ID, so archive IDs can never collide with existing entries.
    func copyImportedPayload(from source: URL, intoFavorites: Bool, id: UUID) -> String? {
        let directory = intoFavorites ? favoritesPayloadsDir : payloadsDir
        let ext = source.pathExtension.isEmpty ? "bin" : source.pathExtension
        let name = "\(id.uuidString).\(ext)"
        let destination = directory.appendingPathComponent(name)
        do {
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.copyItem(at: source, to: destination)
            return (intoFavorites ? "favorites/" : "payloads/") + name
        } catch {
            return nil
        }
    }

    func writeText(_ text: String, id: UUID) -> String? {
        let name = "\(id.uuidString).txt"
        let url = payloadsDir.appendingPathComponent(name)
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            return "payloads/\(name)"
        } catch {
            return nil
        }
    }

    func writeImageData(_ data: Data, id: UUID, utType: UTType = .png) -> String? {
        let ext = utType.preferredFilenameExtension ?? "png"
        let name = "\(id.uuidString).\(ext)"
        let url = payloadsDir.appendingPathComponent(name)
        do {
            try data.write(to: url, options: .atomic)
            return "payloads/\(name)"
        } catch {
            return nil
        }
    }

    /// Resolves an existing payload file only when it stays inside the storage
    /// root (rejecting traversal and symlinked escapes).
    func existingPayloadURL(relativePath: String?) -> URL? {
        guard let url = containedPayloadURL(for: relativePath),
              fileManager.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// Returns a path only when it is a safe relative path resolving inside the
    /// storage root (used for reading/removing payload files).
    private func containedPayloadURL(for relativePath: String?) -> URL? {
        guard let relativePath else { return nil }
        guard !relativePath.isEmpty, !relativePath.hasPrefix("/") else { return nil }
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.isEmpty,
              !components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
            return nil
        }
        let url = rootURL.appendingPathComponent(relativePath)
        let rootPath = rootURL.standardizedFileURL.resolvingSymlinksInPath().path
        let targetPath = url.standardizedFileURL.resolvingSymlinksInPath().path
        guard targetPath.hasPrefix(rootPath + "/") else { return nil }
        return url
    }

    func readText(relativePath: String) -> String? {
        guard let url = containedPayloadURL(for: relativePath) else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    /// Reads only the leading part of a text payload (bounded RAM for huge clips).
    /// UTF-8 is at most 4 bytes per scalar, so cap the read accordingly.
    func readTextPrefix(relativePath: String, maxChars: Int) -> String? {
        guard let url = containedPayloadURL(for: relativePath) else { return nil }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let maxBytes = max(1, maxChars) * 4 + 8
        let data = (try? handle.read(upToCount: maxBytes)) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// Downsample via ImageIO — reliable for TIFF/PNG from pasteboard; keeps RAM low.
    func readDownsampledImage(relativePath: String, maxPixel: CGFloat) -> NSImage? {
        guard let url = containedPayloadURL(for: relativePath) else { return nil }
        guard fileManager.fileExists(atPath: url.path) else { return nil }

        let maxPx = max(maxPixel, 1)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPx
        ]

        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        }

        // Fallback: load data then decode (handles some exotic pasteboard dumps).
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        }
        return NSImage(data: data)
    }

    func readData(relativePath: String) -> Data? {
        guard let url = containedPayloadURL(for: relativePath) else { return nil }
        return try? Data(contentsOf: url)
    }

    func payloadExists(relativePath: String?) -> Bool {
        guard let url = containedPayloadURL(for: relativePath) else { return false }
        return fileManager.fileExists(atPath: url.path)
    }

    /// Pasteboard type matching the stored image payload's actual format.
    nonisolated static func imagePasteboardType(
        forRelativePath relativePath: String
    ) -> NSPasteboard.PasteboardType {
        let ext = URL(fileURLWithPath: relativePath).pathExtension.lowercased()
        if ext == "png" { return .png }
        if ext == "tiff" || ext == "tif" { return .tiff }
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext) else {
            return .tiff
        }
        if type.conforms(to: .png) { return .png }
        if type.conforms(to: .tiff) { return .tiff }
        return NSPasteboard.PasteboardType(type.identifier)
    }

    /// Existence check for arbitrary absolute paths referenced by file clips.
    func fileExists(atAbsolutePath path: String) -> Bool {
        fileManager.fileExists(atPath: path)
    }

    // MARK: - Payload breakdown and orphan cleanup

    private struct PayloadFile {
        let url: URL
        let relativePath: String
        let size: Int64
        let modified: Date?
    }

    private struct PayloadAnalysis {
        var textBytes: Int64 = 0
        var imageBytes: Int64 = 0
        var favoriteBytes: Int64 = 0
        var orphans: [PayloadFile] = []

        var orphanBytes: Int64 {
            orphans.reduce(0) { $0 + $1.size }
        }
    }

    /// Files newer than this are never treated as orphans: they may belong to
    /// a capture still being prepared or to a pending backup import.
    private static let orphanGraceInterval: TimeInterval = 600

    /// Categorizes referenced payload files and finds unreferenced files older
    /// than the grace period. Pure filesystem/metadata work; call off-main.
    func storageBreakdown(
        items: [ClipboardItem],
        favorites: [ClipboardItem],
        currentPayloadPath: String?
    ) -> StorageBreakdown {
        let analysis = analyzePayloads(
            items: items,
            favorites: favorites,
            currentPayloadPath: currentPayloadPath
        )
        return StorageBreakdown(
            textPayloadBytes: analysis.textBytes,
            imagePayloadBytes: analysis.imageBytes,
            favoritePayloadBytes: analysis.favoriteBytes,
            orphanCount: analysis.orphans.count,
            orphanBytes: analysis.orphanBytes
        )
    }

    /// Deletes unreferenced payload files older than the grace period. Returns
    /// how many files were removed and their total size. Call off-main.
    func cleanOrphanPayloads(
        items: [ClipboardItem],
        favorites: [ClipboardItem],
        currentPayloadPath: String?
    ) -> (count: Int, bytes: Int64) {
        let analysis = analyzePayloads(
            items: items,
            favorites: favorites,
            currentPayloadPath: currentPayloadPath
        )
        var removedCount = 0
        var removedBytes: Int64 = 0
        for file in analysis.orphans {
            do {
                try fileManager.removeItem(at: file.url)
                removedCount += 1
                removedBytes += file.size
            } catch {
                AppLog.shared.log("failed to remove orphan payload \(file.relativePath)")
            }
        }
        return (removedCount, removedBytes)
    }

    private func analyzePayloads(
        items: [ClipboardItem],
        favorites: [ClipboardItem],
        currentPayloadPath: String?
    ) -> PayloadAnalysis {
        let files = scanPayloadFiles()
        let sizes = Dictionary(
            files.map { ($0.relativePath, $0.size) },
            uniquingKeysWith: { first, _ in first }
        )
        var referenced = Set<String>()
        var counted = Set<String>()
        var analysis = PayloadAnalysis()

        for item in items {
            if item.type == .text {
                referenced.insert(richFormatsRelativePath(for: item.id))
            }
            guard let path = item.payloadRelativePath else { continue }
            referenced.insert(path)
            guard counted.insert(path).inserted, let size = sizes[path] else { continue }
            switch item.type {
            case .image: analysis.imageBytes += size
            case .text, .file: analysis.textBytes += size
            }
        }
        for item in favorites {
            if item.type == .text {
                referenced.insert(richFormatsRelativePath(for: item.id))
            }
            guard let path = item.payloadRelativePath else { continue }
            referenced.insert(path)
            guard counted.insert(path).inserted, let size = sizes[path] else { continue }
            analysis.favoriteBytes += size
        }
        if let currentPayloadPath {
            referenced.insert(currentPayloadPath)
        }

        let cutoff = Date().addingTimeInterval(-Self.orphanGraceInterval)
        for file in files where !referenced.contains(file.relativePath) {
            // Skip files without a trustworthy timestamp; keeping them is safer.
            guard let modified = file.modified, modified < cutoff else { continue }
            analysis.orphans.append(file)
        }
        return analysis
    }

    private func scanPayloadFiles() -> [PayloadFile] {
        let keys: [URLResourceKey] = [
            .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey
        ]
        var result: [PayloadFile] = []
        for (dir, prefix) in [
            (payloadsDir, "payloads/"),
            (favoritesPayloadsDir, "favorites/"),
            (richDir, "rich/")
        ] {
            guard let enumerator = fileManager.enumerator(
                at: dir,
                includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles]
            ) else { continue }
            let basePath = dir.standardizedFileURL.path + "/"
            for case let url as URL in enumerator {
                guard let values = try? url.resourceValues(forKeys: Set(keys)),
                      values.isRegularFile == true,
                      values.isSymbolicLink != true,
                      let size = values.fileSize else { continue }
                let fullPath = url.standardizedFileURL.path
                guard fullPath.hasPrefix(basePath) else { continue }
                let relative = prefix + fullPath.dropFirst(basePath.count)
                result.append(PayloadFile(
                    url: url,
                    relativePath: relative,
                    size: Int64(size),
                    modified: values.contentModificationDate
                ))
            }
        }
        return result
    }

    /// Total size of the SwiftPaste data directory (database, payloads and
    /// legacy archives) used for the settings storage summary. Runs off-main.
    /// Estimates deleting every history item of one type. File-backed and
    /// inline text bytes are both counted; favorites are not part of `items`.
    func planTypeCleanup(items: [ClipboardItem], type: ClipboardContentType) -> TypeCleanupPlanResult {
        let matching = items.filter { $0.type == type }
        var bytes: Int64 = 0
        for item in matching {
            if let size = payloadByteSize(relativePath: item.payloadRelativePath) {
                bytes += size
            } else if item.type == .text, item.payloadRelativePath == nil,
                      let size = textByteSize(itemID: item.id) {
                bytes += size
            }
        }
        return TypeCleanupPlanResult(
            type: type,
            itemIDs: matching.map(\.id),
            estimatedBytes: bytes
        )
    }

    /// Top-level folders that hold internal backups, logs, migration archives,
    /// or temporary drag exports. They are excluded from storage-limit math so
    /// safety backups created during cleanup cannot make the limit unreachable.
    static let transientStorageDirectories: Set<String> = [
        "Safety", "Logs", "Legacy", "DragExport"
    ]

    func storageSizeOnDisk(
        excludingTopLevelDirectories excluded: Set<String> = []
    ) -> Int64 {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        guard let enumerator = fileManager.enumerator(
            at: rootURL,
            includingPropertiesForKeys: Array(keys),
            options: []
        ) else { return 0 }
        let basePath = rootURL.standardizedFileURL.path + "/"
        var total: Int64 = 0
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true,
                  let size = values.fileSize else { continue }
            if !excluded.isEmpty {
                let fullPath = url.standardizedFileURL.path
                if fullPath.hasPrefix(basePath) {
                    let relative = fullPath.dropFirst(basePath.count)
                    let top = relative.split(separator: "/", maxSplits: 1).first.map(String.init) ?? ""
                    if excluded.contains(top) { continue }
                }
            }
            total += Int64(size)
        }
        return total
    }

    func payloadByteSize(relativePath: String?) -> Int64? {
        guard let url = containedPayloadURL(for: relativePath) else { return nil }
        guard let attrs = try? fileManager.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else { return nil }
        return size.int64Value
    }

    func deletePayload(relativePath: String?) {
        guard let url = containedPayloadURL(for: relativePath) else { return }
        try? fileManager.removeItem(at: url)
    }

    func deletePayloads(for items: [ClipboardItem]) {
        for item in items {
            deletePayload(relativePath: item.payloadRelativePath)
        }
    }

    static func hashData(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func hashString(_ string: String) -> String {
        hashData(Data(string.utf8))
    }

    static func hashPaths(_ paths: [String]) -> String {
        hashString(paths.joined(separator: "\n"))
    }
}
