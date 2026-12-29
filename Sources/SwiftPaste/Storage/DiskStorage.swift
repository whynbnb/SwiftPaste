import Foundation
import AppKit
import CryptoKit
import ImageIO
import SQLite3
import UniformTypeIdentifiers

/// All heavy content lives on disk. In-memory store only keeps lightweight metadata.
/// History, favorites, and snippets metadata live in SQLite; text/image payloads
/// stay as individual files so large clips never enter the database or RAM.
final class DiskStorage: @unchecked Sendable {
    static let shared = DiskStorage()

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

    private init() {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        rootURL = base.appendingPathComponent("SwiftPaste", isDirectory: true)
        databaseURL = rootURL.appendingPathComponent("data.sqlite3")
        legacyIndexURL = rootURL.appendingPathComponent("index.json")
        legacyFavoritesURL = rootURL.appendingPathComponent("favorites.json")
        legacySnippetsURL = rootURL.appendingPathComponent("snippets.json")
        legacyBackupDirectory = rootURL.appendingPathComponent("Legacy", isDirectory: true)
        try? fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: payloadsDir, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: favoritesPayloadsDir, withIntermediateDirectories: true)
        // Drop any drag-export folders left over from a previous run.
        try? fileManager.removeItem(at: dragExportDir)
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
        ioQueue.sync { self.loadItems(table: "items") }
    }

    func saveIndex(_ items: [ClipboardItem]) {
        ioQueue.async { self.saveItems(items, table: "items") }
    }

    func loadFavorites() -> [ClipboardItem] {
        ioQueue.sync { self.loadItems(table: "favorites") }
    }

    func saveFavorites(_ items: [ClipboardItem]) {
        ioQueue.async { self.saveItems(items, table: "favorites") }
    }

    func loadSnippets() -> [Snippet] {
        ioQueue.sync { self.readSnippets() }
    }

    func saveSnippets(_ snippets: [Snippet]) {
        ioQueue.async { self.writeSnippets(snippets) }
    }

    /// Waits for queued metadata writes so the latest history/favorites/
    /// snippets survive an orderly app termination.
    func flushWrites() {
        ioQueue.sync {}
    }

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
              exec(handle, "PRAGMA synchronous=NORMAL;"),
              createSchema(in: handle) else {
            sqlite3_close(handle)
            AppLog.shared.log("failed to prepare SQLite schema")
            databaseFailed = true
            return nil
        }
        migrateLegacyJSONIfNeeded(in: handle)
        database = handle
        return handle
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
        PRAGMA user_version = 1;
        """
        return exec(db, schema)
    }

    // MARK: - Legacy JSON migration

    /// One-time import of the pre-SQLite JSON metadata files. Each file is
    /// imported in its own transaction and marked in `meta` so an interrupted
    /// launch can never duplicate rows; the old file is moved to `Legacy/`.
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
        do {
            guard exec(db, "BEGIN IMMEDIATE;") else { return }
            do {
                // Migration only runs on an empty/fresh table, but replacing by
                // id keeps a retried import idempotent.
                try insertItems(db, items: items, table: table)
                try setMarker(db, key: marker)
                guard exec(db, "COMMIT;") else { throw StorageError.sqlite }
            } catch {
                exec(db, "ROLLBACK;")
                throw error
            }
            AppLog.shared.log("migrated legacy \(url.lastPathComponent) (\(items.count) items)")
            archiveLegacyFile(url)
        } catch {
            AppLog.shared.log("failed to migrate legacy \(url.lastPathComponent)")
        }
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

    // MARK: - Item persistence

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

    private func saveItems(_ items: [ClipboardItem], table: String) {
        guard let db = openDatabaseIfNeeded() else { return }
        do {
            guard exec(db, "BEGIN IMMEDIATE;") else { return }
            do {
                guard exec(db, "DELETE FROM \(table);") else { throw StorageError.sqlite }
                try insertItems(db, items: items, table: table)
                guard exec(db, "COMMIT;") else { throw StorageError.sqlite }
            } catch {
                exec(db, "ROLLBACK;")
                throw error
            }
        } catch {
            AppLog.shared.log("failed to save \(table) metadata")
        }
    }

    private func insertItems(
        _ db: OpaquePointer,
        items: [ClipboardItem],
        table: String
    ) throws {
        let sql = """
        INSERT OR REPLACE INTO \(table) (position, id, type, created_at, preview,
            payload_relative_path, file_paths, content_hash, text_length, line_count,
            source_bundle_id, image_pixel_width, image_pixel_height)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw StorageError.sqlite
        }
        defer { sqlite3_finalize(statement) }
        let encoder = JSONEncoder()
        for (position, item) in items.enumerated() {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
            sqlite3_bind_int64(statement, 1, Int64(position))
            bindText(statement, 2, item.id.uuidString)
            bindText(statement, 3, item.type.rawValue)
            sqlite3_bind_double(statement, 4, item.createdAt.timeIntervalSinceReferenceDate)
            bindText(statement, 5, item.preview)
            if let path = item.payloadRelativePath {
                bindText(statement, 6, path)
            } else {
                sqlite3_bind_null(statement, 6)
            }
            let pathsData = (try? encoder.encode(item.filePaths)) ?? Data("[]".utf8)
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
            guard sqlite3_step(statement) == SQLITE_DONE else { throw StorageError.sqlite }
        }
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
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let idText = columnText(statement, 0),
                  let id = UUID(uuidString: idText),
                  let typeText = columnText(statement, 1),
                  let type = ClipboardContentType(rawValue: typeText),
                  let preview = columnText(statement, 3),
                  let hash = columnText(statement, 6) else { continue }
            let pathsText = columnText(statement, 5) ?? "[]"
            let paths = (try? decoder.decode([String].self, from: Data(pathsText.utf8))) ?? []
            let lineCount: Int? = sqlite3_column_type(statement, 8) == SQLITE_NULL
                ? nil : Int(sqlite3_column_int64(statement, 8))
            let width: Int? = sqlite3_column_type(statement, 10) == SQLITE_NULL
                ? nil : Int(sqlite3_column_int64(statement, 10))
            let height: Int? = sqlite3_column_type(statement, 11) == SQLITE_NULL
                ? nil : Int(sqlite3_column_int64(statement, 11))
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
                sourceBundleID: columnText(statement, 9),
                imagePixelWidth: width,
                imagePixelHeight: height
            ))
        }
        return items
    }

    // MARK: - Snippet persistence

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
        return snippets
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
    }

    // MARK: - Payload files

    /// Copy payload into favorites/ so history trim/delete cannot remove it.
    func copyPayloadToFavorites(from relativePath: String?, id: UUID) -> String? {
        guard let relativePath else { return nil }
        let source = absoluteURL(for: relativePath)
        guard fileManager.fileExists(atPath: source.path) else { return nil }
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

    func absoluteURL(for relativePath: String) -> URL {
        rootURL.appendingPathComponent(relativePath)
    }

    func readText(relativePath: String) -> String? {
        let url = absoluteURL(for: relativePath)
        return try? String(contentsOf: url, encoding: .utf8)
    }

    /// Reads only the leading part of a text payload (bounded RAM for huge clips).
    /// UTF-8 is at most 4 bytes per scalar, so cap the read accordingly.
    func readTextPrefix(relativePath: String, maxChars: Int) -> String? {
        let url = absoluteURL(for: relativePath)
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let maxBytes = max(1, maxChars) * 4 + 8
        let data = (try? handle.read(upToCount: maxBytes)) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// Downsample via ImageIO — reliable for TIFF/PNG from pasteboard; keeps RAM low.
    func readDownsampledImage(relativePath: String, maxPixel: CGFloat) -> NSImage? {
        let url = absoluteURL(for: relativePath)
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
        try? Data(contentsOf: absoluteURL(for: relativePath))
    }

    func payloadExists(relativePath: String?) -> Bool {
        guard let relativePath else { return false }
        return fileManager.fileExists(atPath: absoluteURL(for: relativePath).path)
    }

    /// Existence check for arbitrary absolute paths referenced by file clips.
    func fileExists(atAbsolutePath path: String) -> Bool {
        fileManager.fileExists(atPath: path)
    }

    func payloadByteSize(relativePath: String?) -> Int64? {
        guard let relativePath else { return nil }
        let url = absoluteURL(for: relativePath)
        guard let attrs = try? fileManager.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else { return nil }
        return size.int64Value
    }

    func deletePayload(relativePath: String?) {
        guard let relativePath else { return }
        let url = absoluteURL(for: relativePath)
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
