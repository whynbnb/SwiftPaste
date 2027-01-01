import Foundation
import CommonCrypto
import CryptoKit

/// Tracks active backup exports/imports on the main actor so destructive
/// clipboard-store operations can wait instead of racing with payload reads.
@MainActor
enum BackupActivity {
    private static var activeCount = 0

    static var isActive: Bool { activeCount > 0 }

    static func begin() { activeCount += 1 }

    static func end() { activeCount = max(0, activeCount - 1) }
}

/// Time-range presets offered before exporting a backup. All presets use a
/// rolling window from today so a year boundary never drops the previous year.
enum BackupRangePreset: String, CaseIterable, Identifiable, Sendable {
    case all
    case last30Days
    case last90Days
    case lastYear
    case custom

    var id: String { rawValue }

    var displayName: String {
        L10n.t("backup.range.\(rawValue)")
    }
}

/// How an imported backup is applied to current data.
enum BackupImportMode: String, CaseIterable, Identifiable, Sendable {
    case merge
    case replace

    var id: String { rawValue }

    var displayName: String {
        L10n.t("backup.import_mode.\(rawValue)")
    }
}

/// Inclusive date filter for backup exports. `start` is inclusive and
/// `endExclusive` is exclusive; either can be nil for an open-ended range.
struct BackupTimeFilter: Sendable {
    let start: Date?
    let endExclusive: Date?

    func contains(_ date: Date) -> Bool {
        if let start, date < start { return false }
        if let endExclusive, date >= endExclusive { return false }
        return true
    }

    func filter(_ items: [ClipboardItem]) -> [ClipboardItem] {
        guard start != nil || endExclusive != nil else { return items }
        return items.filter { contains($0.createdAt) }
    }

    static func make(
        preset: BackupRangePreset,
        customStart: Date,
        customEnd: Date,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> BackupTimeFilter {
        switch preset {
        case .all:
            return BackupTimeFilter(start: nil, endExclusive: nil)
        case .last30Days:
            let start = calendar.date(byAdding: .day, value: -30, to: now)
                ?? now.addingTimeInterval(-30 * 86_400)
            return BackupTimeFilter(start: start, endExclusive: nil)
        case .last90Days:
            let start = calendar.date(byAdding: .day, value: -90, to: now)
                ?? now.addingTimeInterval(-90 * 86_400)
            return BackupTimeFilter(start: start, endExclusive: nil)
        case .lastYear:
            let start = calendar.date(byAdding: .year, value: -1, to: now)
                ?? now.addingTimeInterval(-365 * 86_400)
            return BackupTimeFilter(start: start, endExclusive: nil)
        case .custom:
            let firstDay = calendar.startOfDay(for: min(customStart, customEnd))
            let lastDay = calendar.startOfDay(for: max(customStart, customEnd))
            let end = calendar.date(byAdding: .day, value: 1, to: lastDay)
                ?? lastDay.addingTimeInterval(86_400)
            return BackupTimeFilter(start: firstDay, endExclusive: end)
        }
    }
}

/// A zip-based backup of the clipboard history and favorites. Archives contain
/// a manifest plus the existing metadata JSON files and their payload files.
enum BackupService {
    static let formatVersion = 1
    static let rootFolderName = "SwiftPasteBackup"

    private static let archiveTool = URL(fileURLWithPath: "/usr/bin/ditto")

    struct ExportResult: Sendable {
        let historyCount: Int
        let favoriteCount: Int
        let snippetCount: Int
    }

    /// Items decoded from an archive, with payloads already copied into the
    /// live store under fresh IDs. The caller merges them and deletes anything
    /// that turns out to be a duplicate.
    struct ImportedBackup: Sendable {
        let history: [ClipboardItem]
        let favorites: [ClipboardItem]
        let snippets: [Snippet]
        let invalidCount: Int
    }

    struct ApplyResult: Sendable {
        let historyCount: Int
        let favoriteCount: Int
        let skippedCount: Int
    }

    /// Removes payload files copied while reading an import that the user
    /// cancelled before merging.
    static func discardImportedPayloads(
        _ imported: ImportedBackup,
        storage: DiskStorage = .shared
    ) {
        for item in imported.history {
            storage.deletePayload(relativePath: item.payloadRelativePath)
            if item.type == .text { storage.deleteRichFormats(itemID: item.id) }
        }
        for item in imported.favorites {
            storage.deletePayload(relativePath: item.payloadRelativePath)
            if item.type == .text { storage.deleteRichFormats(itemID: item.id) }
        }
    }

    /// A default file name such as `SwiftPaste-Backup-2026-11-21.zip` or
    /// `SwiftPaste-Backup-2026-11-21.spbackup` when encrypted.
    static func suggestedFileName(encrypted: Bool = false) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let ext = encrypted ? encryptedExtension : "zip"
        return "SwiftPaste-Backup-\(formatter.string(from: Date())).\(ext)"
    }

    static let encryptedExtension = "spbackup"
    /// Legacy one-shot encrypted format (whole archive sealed in memory).
    private static let encryptedMagic = Data("SPBK1".utf8)
    /// Chunked streaming format used for new encrypted exports.
    private static let encryptedMagicV2 = Data("SPBK2".utf8)
    private static let encryptedSaltLength = 16
    private static let encryptedNoncePrefixLength = 8
    private static let encryptedChunkSize = 1024 * 1024
    private static let pbkdf2Iterations = 120_000

    // MARK: - Export

    static func export(
        history: [ClipboardItem],
        favorites: [ClipboardItem],
        snippets: [Snippet] = [],
        storage: DiskStorage = .shared,
        password: String? = nil,
        to destination: URL
    ) throws -> ExportResult {
        let password = password?.isEmpty == true ? nil : password
        let encrypted = password != nil
        let fm = FileManager.default
        let work = fm.temporaryDirectory
            .appendingPathComponent("SwiftPasteBackup-\(UUID().uuidString)", isDirectory: true)
        let root = work.appendingPathComponent(rootFolderName, isDirectory: true)
        defer { try? fm.removeItem(at: work) }

        try fm.createDirectory(at: root, withIntermediateDirectories: true)

        var copiedPaths = Set<String>()
        let exportedHistory = try copyPayloads(
            for: history,
            into: root,
            copiedPaths: &copiedPaths,
            storage: storage
        )
        let exportedFavorites = try copyPayloads(
            for: favorites,
            into: root,
            copiedPaths: &copiedPaths,
            storage: storage
        )

        try copyRichSidecars(
            for: history + favorites,
            into: root,
            copiedPaths: &copiedPaths,
            storage: storage
        )

        let encoder = JSONEncoder()
        try encoder.encode(exportedHistory).write(
            to: root.appendingPathComponent("index.json"),
            options: .atomic
        )
        try encoder.encode(exportedFavorites).write(
            to: root.appendingPathComponent("favorites.json"),
            options: .atomic
        )
        // Optional file: older builds ignore it; older backups simply lack it.
        if !snippets.isEmpty {
            try encoder.encode(snippets).write(
                to: root.appendingPathComponent("snippets.json"),
                options: .atomic
            )
        }

        let manifest = Manifest(
            formatVersion: formatVersion,
            appVersion: (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "dev",
            exportedAt: Date(),
            historyCount: exportedHistory.count,
            favoriteCount: exportedFavorites.count,
            snippetCount: snippets.count,
            itemCount: exportedHistory.count + exportedFavorites.count
        )
        try encoder.encode(manifest).write(
            to: root.appendingPathComponent("manifest.json"),
            options: .atomic
        )

        let targetExtension = encrypted ? encryptedExtension : "zip"
        let target = destination.pathExtension.lowercased() == targetExtension
            ? destination
            : destination.appendingPathExtension(targetExtension)
        let temporaryTarget = target.deletingLastPathComponent()
            .appendingPathComponent(".\(target.lastPathComponent).\(UUID().uuidString).tmp")
        do {
            if let password {
                let stagingZip = temporaryTarget.deletingLastPathComponent()
                    .appendingPathComponent(".swiftpaste-\(UUID().uuidString).zip")
                defer { try? fm.removeItem(at: stagingZip) }
                try runArchiveTool(["-c", "-k", "--keepParent", root.path, stagingZip.path])
                try encryptArchiveFile(from: stagingZip, to: temporaryTarget, password: password)
            } else {
                try runArchiveTool(["-c", "-k", "--keepParent", root.path, temporaryTarget.path])
            }
            if fm.fileExists(atPath: target.path) {
                var isDirectory: ObjCBool = false
                _ = fm.fileExists(atPath: target.path, isDirectory: &isDirectory)
                guard !isDirectory.boolValue else {
                    throw CocoaError(.fileWriteFileExists)
                }
                // Keep the old backup until the new archive is safely in place.
                let backup = target.deletingLastPathComponent()
                    .appendingPathComponent(".\(target.lastPathComponent).\(UUID().uuidString).bak")
                try fm.moveItem(at: target, to: backup)
                do {
                    try fm.moveItem(at: temporaryTarget, to: target)
                    try? fm.removeItem(at: backup)
                } catch {
                    try? fm.moveItem(at: backup, to: target)
                    throw error
                }
            } else {
                try fm.moveItem(at: temporaryTarget, to: target)
            }
        } catch {
            try? fm.removeItem(at: temporaryTarget)
            throw error
        }

        return ExportResult(
            historyCount: exportedHistory.count,
            favoriteCount: exportedFavorites.count,
            snippetCount: snippets.count
        )
    }

    /// Copies optional rich-format sidecars into the archive under their
    /// deterministic `rich/<id>.json` path.
    private static func copyRichSidecars(
        for items: [ClipboardItem],
        into root: URL,
        copiedPaths: inout Set<String>,
        storage: DiskStorage
    ) throws {
        let fm = FileManager.default
        for item in items where item.type == .text {
            guard storage.readRichFormats(itemID: item.id) != nil else { continue }
            let relativePath = storage.richFormatsRelativePath(for: item.id)
            guard copiedPaths.insert(relativePath).inserted else { continue }
            let source = storage.rootURL.appendingPathComponent(relativePath)
            guard fm.fileExists(atPath: source.path) else { continue }
            let destination = root.appendingPathComponent(relativePath)
            try fm.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try fm.copyItem(at: source, to: destination)
        }
    }

    /// Copies each item's payload into the staging folder, preserving its
    /// relative path. Items whose payload is missing are left out so the
    /// archive doesn't restore entries that can never be pasted.
    private static func copyPayloads(
        for items: [ClipboardItem],
        into root: URL,
        copiedPaths: inout Set<String>,
        storage: DiskStorage
    ) throws -> [ClipboardItem] {
        let fm = FileManager.default
        var exported: [ClipboardItem] = []
        exported.reserveCapacity(items.count)

        for item in items {
            if item.type == .file {
                if !item.filePaths.isEmpty { exported.append(item) }
                continue
            }
            // Inline text lives in SQLite; materialize a .txt payload in the
            // archive so backups stay compatible with older builds and keep
            // the existing zip layout.
            if item.type == .text, item.payloadRelativePath == nil {
                guard let body = storage.loadTextBody(itemID: item.id) else {
                    continue
                }
                let relativePath = "payloads/\(item.id.uuidString).txt"
                let destination = root.appendingPathComponent(relativePath)
                try fm.createDirectory(
                    at: destination.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try Data(body.utf8).write(to: destination, options: .atomic)
                exported.append(ClipboardItem(
                    id: item.id,
                    type: .text,
                    createdAt: item.createdAt,
                    preview: item.preview,
                    payloadRelativePath: relativePath,
                    filePaths: item.filePaths,
                    contentHash: item.contentHash,
                    textLength: item.textLength,
                    lineCount: item.lineCount,
                    sourceBundleID: item.sourceBundleID,
                    imagePixelWidth: item.imagePixelWidth,
                    imagePixelHeight: item.imagePixelHeight
                ))
                continue
            }
            guard let relativePath = item.payloadRelativePath,
                  isSafeRelativePath(relativePath),
                  let source = payloadURL(root: storage.rootURL, relativePath: relativePath),
                  fm.fileExists(atPath: source.path),
                  isRegularFile(source),
                  isContained(source, in: storage.rootURL)
            else { continue }

            if copiedPaths.insert(relativePath).inserted {
                let destination = root.appendingPathComponent(relativePath)
                try fm.createDirectory(
                    at: destination.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                // Hard-link when possible so exporting a large history doesn't
                // write a second copy of every image; fall back to a real copy.
                do {
                    try fm.linkItem(at: source, to: destination)
                } catch {
                    try fm.copyItem(at: source, to: destination)
                }
            }
            exported.append(item)
        }
        return exported
    }

    // MARK: - Import

    static func isEncryptedBackup(at archive: URL) -> Bool {
        encryptionMagic(at: archive) != nil
    }

    private static func encryptionMagic(at archive: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: archive) else { return nil }
        defer { try? handle.close() }
        let header = try? handle.read(upToCount: encryptedMagic.count)
        if header == encryptedMagic { return encryptedMagic }
        if header == encryptedMagicV2 { return encryptedMagicV2 }
        return nil
    }

    static func readBackup(
        from archive: URL,
        storage: DiskStorage = .shared,
        password: String? = nil
    ) throws -> ImportedBackup {
        let fm = FileManager.default
        let work = fm.temporaryDirectory
            .appendingPathComponent("SwiftPasteImport-\(UUID().uuidString)", isDirectory: true)
        let extraction = work.appendingPathComponent("Contents", isDirectory: true)
        defer { try? fm.removeItem(at: work) }

        try fm.createDirectory(at: extraction, withIntermediateDirectories: true)
        let archiveToExtract: URL
        if let magic = encryptionMagic(at: archive) {
            guard let password, !password.isEmpty else {
                throw BackupError.passwordRequired
            }
            let decryptedURL = work.appendingPathComponent("Decrypted.zip")
            if magic == encryptedMagicV2 {
                try decryptArchiveFile(from: archive, to: decryptedURL, password: password)
            } else {
                let sealed = try Data(contentsOf: archive)
                let decrypted = try decryptArchive(sealed, password: password)
                try decrypted.write(to: decryptedURL, options: .atomic)
            }
            archiveToExtract = decryptedURL
        } else {
            archiveToExtract = archive
        }
        try runArchiveTool(["-x", "-k", archiveToExtract.path, extraction.path])

        let root = try backupRoot(in: extraction)
        let manifestURL = root.appendingPathComponent("manifest.json")
        guard isRegularFile(manifestURL),
              isContained(manifestURL, in: root),
              let manifestData = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: manifestData)
        else { throw BackupError.invalidArchive }
        guard manifest.formatVersion >= 1 else { throw BackupError.invalidArchive }
        guard manifest.formatVersion <= formatVersion else { throw BackupError.unsupportedVersion }

        let history = try decodeItems(
            at: root.appendingPathComponent("index.json"),
            in: root
        )
        let favorites = try decodeItems(
            at: root.appendingPathComponent("favorites.json"),
            in: root
        )
        let snippets = try decodeSnippets(
            at: root.appendingPathComponent("snippets.json"),
            in: root
        )

        var importedHistory: [ClipboardItem] = []
        var importedFavorites: [ClipboardItem] = []
        var createdPaths: [String] = []
        var invalidCount = 0

        do {
            for item in history {
                if let imported = try importItem(
                    item,
                    from: root,
                    intoFavorites: false,
                    createdPaths: &createdPaths,
                    storage: storage
                ) {
                    importedHistory.append(imported)
                } else {
                    invalidCount += 1
                }
            }
            for item in favorites {
                if let imported = try importItem(
                    item,
                    from: root,
                    intoFavorites: true,
                    createdPaths: &createdPaths,
                    storage: storage
                ) {
                    importedFavorites.append(imported)
                } else {
                    invalidCount += 1
                }
            }
        } catch {
            for path in createdPaths {
                storage.deletePayload(relativePath: path)
            }
            throw error
        }

        guard !importedHistory.isEmpty || !importedFavorites.isEmpty || !snippets.isEmpty else {
            throw BackupError.empty
        }
        return ImportedBackup(
            history: importedHistory,
            favorites: importedFavorites,
            snippets: snippets,
            invalidCount: invalidCount
        )
    }

    private static func importItem(
        _ item: ClipboardItem,
        from root: URL,
        intoFavorites: Bool,
        createdPaths: inout [String],
        storage: DiskStorage
    ) throws -> ClipboardItem? {
        let newID = UUID()
        let newPayloadPath: String?

        switch item.type {
        case .file:
            guard !item.filePaths.isEmpty else { return nil }
            newPayloadPath = nil
        case .text, .image:
            guard let relativePath = item.payloadRelativePath,
                  isSafeRelativePath(relativePath),
                  let source = payloadURL(root: root, relativePath: relativePath),
                  FileManager.default.fileExists(atPath: source.path),
                  isRegularFile(source),
                  isContained(source, in: root)
            else { return nil }
            guard let copied = storage.copyImportedPayload(
                from: source,
                intoFavorites: intoFavorites,
                id: newID
            ) else { return nil }
            newPayloadPath = copied
            createdPaths.append(copied)
        }

        if item.type == .text {
            let richSource = root.appendingPathComponent(
                storage.richFormatsRelativePath(for: item.id)
            )
            if isContained(richSource, in: root), isRegularFile(richSource) {
                _ = storage.copyImportedRichFormats(from: richSource, toItemID: newID)
                createdPaths.append(storage.richFormatsRelativePath(for: newID))
            }
        }

        return ClipboardItem(
            id: newID,
            type: item.type,
            createdAt: item.createdAt,
            preview: item.preview,
            payloadRelativePath: newPayloadPath,
            filePaths: item.filePaths,
            contentHash: item.contentHash,
            textLength: item.textLength,
            lineCount: item.lineCount,
            sourceBundleID: item.sourceBundleID,
            imagePixelWidth: item.imagePixelWidth,
            imagePixelHeight: item.imagePixelHeight
        )
    }

    private static func decodeItems(at url: URL, in root: URL) throws -> [ClipboardItem] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        // Reject symlinked metadata files that escape the extracted archive.
        guard isRegularFile(url), isContained(url, in: root) else {
            throw BackupError.invalidArchive
        }
        guard let data = try? Data(contentsOf: url) else { return [] }
        do {
            return try JSONDecoder().decode([ClipboardItem].self, from: data)
        } catch {
            throw BackupError.invalidArchive
        }
    }

    private static func decodeSnippets(at url: URL, in root: URL) throws -> [Snippet] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        guard isRegularFile(url), isContained(url, in: root) else {
            throw BackupError.invalidArchive
        }
        guard let data = try? Data(contentsOf: url) else { return [] }
        do {
            return try JSONDecoder().decode([Snippet].self, from: data)
        } catch {
            throw BackupError.invalidArchive
        }
    }

    private static func backupRoot(in extraction: URL) throws -> URL {
        let fm = FileManager.default
        let nested = extraction.appendingPathComponent(rootFolderName, isDirectory: true)
        if isRealDirectory(nested),
           fm.fileExists(atPath: nested.appendingPathComponent("manifest.json").path) {
            return nested
        }
        if isRealDirectory(extraction),
           fm.fileExists(atPath: extraction.appendingPathComponent("manifest.json").path) {
            return extraction
        }
        throw BackupError.invalidArchive
    }

    private static func payloadURL(root: URL, relativePath: String) -> URL? {
        var url = root
        for component in relativePath.split(separator: "/") {
            url.appendPathComponent(String(component))
        }
        return url
    }

    private static func isSafeRelativePath(_ path: String) -> Bool {
        guard !path.hasPrefix("/"), !path.isEmpty else { return false }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.isEmpty else { return false }
        return !components.contains { $0.isEmpty || $0 == ".." || $0 == "." }
    }

    private static func isRegularFile(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else {
            return false
        }
        return values.isRegularFile == true && values.isSymbolicLink != true
    }

    private static func isRealDirectory(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else {
            return false
        }
        return values.isDirectory == true && values.isSymbolicLink != true
    }

    /// Ensures a resolved file path stays inside the expected root, rejecting
    /// archive entries that escape through symlinked parent directories.
    private static func isContained(_ url: URL, in root: URL) -> Bool {
        let rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
        let targetPath = url.standardizedFileURL.resolvingSymlinksInPath().path
        guard rootPath != "/" else { return targetPath.hasPrefix("/") }
        return targetPath == rootPath || targetPath.hasPrefix(rootPath + "/")
    }

    // MARK: - Encryption

    private static func chunkAAD(index: UInt32, final: Bool) -> Data {
        var data = encryptedMagicV2
        var bigEndian = index.bigEndian
        withUnsafeBytes(of: &bigEndian) { data.append(contentsOf: $0) }
        data.append(final ? 1 : 0)
        return data
    }

    private static func chunkNonce(prefix: Data, index: UInt32) -> AES.GCM.Nonce? {
        var bytes = prefix
        var bigEndian = index.bigEndian
        withUnsafeBytes(of: &bigEndian) { bytes.append(contentsOf: $0) }
        return try? AES.GCM.Nonce(data: bytes)
    }

    private static func writeChunkLength(_ length: UInt32, to handle: FileHandle) throws {
        var bigEndian = length.bigEndian
        let data = withUnsafeBytes(of: &bigEndian) { Data($0) }
        try handle.write(contentsOf: data)
    }

    private static func encryptArchiveFile(
        from zipURL: URL,
        to destination: URL,
        password: String
    ) throws {
        let salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        let noncePrefix = SymmetricKey(size: .bits128).withUnsafeBytes {
            Data($0.prefix(encryptedNoncePrefixLength))
        }
        guard let key = deriveKey(password: password, salt: salt) else {
            throw BackupError.encryptionFailed
        }
        let fm = FileManager.default
        let header = encryptedMagicV2 + salt + noncePrefix
        guard let input = try? FileHandle(forReadingFrom: zipURL) else {
            throw BackupError.archiveToolFailed
        }
        defer { try? input.close() }
        if fm.fileExists(atPath: destination.path) {
            try? fm.removeItem(at: destination)
        }
        guard fm.createFile(atPath: destination.path, contents: Data()),
              let output = try? FileHandle(forWritingTo: destination) else {
            throw BackupError.encryptionFailed
        }
        do {
            try output.write(contentsOf: header)
            var index: UInt32 = 0
            while true {
                let chunk = try input.read(upToCount: encryptedChunkSize) ?? Data()
                if chunk.isEmpty { break }
                guard let nonce = chunkNonce(prefix: noncePrefix, index: index) else {
                    throw BackupError.encryptionFailed
                }
                let box = try AES.GCM.seal(
                    chunk,
                    using: key,
                    nonce: nonce,
                    authenticating: chunkAAD(index: index, final: false)
                )
                guard let combined = box.combined else { throw BackupError.encryptionFailed }
                try writeChunkLength(UInt32(combined.count), to: output)
                try output.write(contentsOf: combined)
                index &+= 1
            }
            guard let finalNonce = chunkNonce(prefix: noncePrefix, index: index) else {
                throw BackupError.encryptionFailed
            }
            let finalBox = try AES.GCM.seal(
                Data(),
                using: key,
                nonce: finalNonce,
                authenticating: chunkAAD(index: index, final: true)
            )
            guard let finalCombined = finalBox.combined else {
                throw BackupError.encryptionFailed
            }
            try writeChunkLength(UInt32(finalCombined.count), to: output)
            try output.write(contentsOf: finalCombined)
            try output.synchronize()
            try? output.close()
        } catch {
            try? output.close()
            try? fm.removeItem(at: destination)
            if let error = error as? BackupError { throw error }
            throw BackupError.encryptionFailed
        }
    }

    private static func decryptArchiveFile(
        from archive: URL,
        to destination: URL,
        password: String
    ) throws {
        let fm = FileManager.default
        guard let input = try? FileHandle(forReadingFrom: archive) else {
            throw BackupError.invalidArchive
        }
        defer { try? input.close() }
        let headerLength = encryptedMagicV2.count
            + encryptedSaltLength
            + encryptedNoncePrefixLength
        guard let header = try? input.read(upToCount: headerLength),
              header.count == headerLength,
              header.prefix(encryptedMagicV2.count) == encryptedMagicV2 else {
            throw BackupError.invalidArchive
        }
        let saltStart = encryptedMagicV2.count
        let salt = header.subdata(in: saltStart..<(saltStart + encryptedSaltLength))
        guard let key = deriveKey(password: password, salt: salt) else {
            throw BackupError.wrongPassword
        }
        if fm.fileExists(atPath: destination.path) {
            try? fm.removeItem(at: destination)
        }
        guard fm.createFile(atPath: destination.path, contents: Data()),
              let output = try? FileHandle(forWritingTo: destination) else {
            throw BackupError.invalidArchive
        }
        do {
            var index: UInt32 = 0
            while true {
                guard let lengthData = try input.read(upToCount: 4),
                      lengthData.count == 4 else {
                    throw BackupError.wrongPassword
                }
                var length = 0
                for byte in lengthData { length = (length << 8) | Int(byte) }
                let maxCombined = encryptedChunkSize + 64
                guard length >= 28, length <= maxCombined,
                      let combined = try input.read(upToCount: length),
                      combined.count == length,
                      let box = try? AES.GCM.SealedBox(combined: combined) else {
                    throw BackupError.wrongPassword
                }
                if let plaintext = try? AES.GCM.open(
                    box,
                    using: key,
                    authenticating: chunkAAD(index: index, final: false)
                ) {
                    try output.write(contentsOf: plaintext)
                    index &+= 1
                    continue
                }
                if let plaintext = try? AES.GCM.open(
                    box,
                    using: key,
                    authenticating: chunkAAD(index: index, final: true)
                ) {
                    guard plaintext.isEmpty else { throw BackupError.wrongPassword }
                    if let extra = try? input.read(upToCount: 1), !extra.isEmpty {
                        throw BackupError.wrongPassword
                    }
                    try output.synchronize()
                    try? output.close()
                    return
                }
                throw BackupError.wrongPassword
            }
        } catch {
            try? output.close()
            try? fm.removeItem(at: destination)
            if let error = error as? BackupError { throw error }
            throw BackupError.wrongPassword
        }
    }

    private static func decryptArchive(_ data: Data, password: String) throws -> Data {
        let headerLength = encryptedMagic.count + encryptedSaltLength
        guard data.count > headerLength,
              data.prefix(encryptedMagic.count) == encryptedMagic else {
            throw BackupError.invalidArchive
        }
        let salt = data.subdata(in: encryptedMagic.count..<headerLength)
        let combined = data.subdata(in: headerLength..<data.count)
        guard let key = deriveKey(password: password, salt: salt),
              let box = try? AES.GCM.SealedBox(combined: combined) else {
            throw BackupError.wrongPassword
        }
        do {
            return try AES.GCM.open(box, using: key)
        } catch {
            throw BackupError.wrongPassword
        }
    }

    private static func deriveKey(password: String, salt: Data) -> SymmetricKey? {
        let passwordData = Data(password.utf8)
        var derived = [UInt8](repeating: 0, count: 32)
        let status = passwordData.withUnsafeBytes { passwordPtr in
            salt.withUnsafeBytes { saltPtr in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    passwordPtr.baseAddress?.assumingMemoryBound(to: Int8.self),
                    passwordData.count,
                    saltPtr.baseAddress?.assumingMemoryBound(to: UInt8.self),
                    salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    UInt32(pbkdf2Iterations),
                    &derived,
                    derived.count
                )
            }
        }
        guard status == kCCSuccess else { return nil }
        return SymmetricKey(data: Data(derived))
    }

    private static func runArchiveTool(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = archiveTool
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw BackupError.archiveToolFailed
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw BackupError.archiveToolFailed
        }
    }
}

private struct Manifest: Codable {
    let formatVersion: Int
    let appVersion: String
    let exportedAt: Date
    let historyCount: Int
    let favoriteCount: Int
    let snippetCount: Int?
    let itemCount: Int
}

/// Automatic point-in-time backups written before destructive operations.
/// They reuse the normal backup zip format, so they can be restored through
/// the regular import flow. Only the newest few archives are kept.
enum SafetyBackupService {
    static let folderName = "Safety"
    static let keepLimit = 3

    static func directory(storage: DiskStorage = .shared) -> URL {
        storage.rootURL.appendingPathComponent(folderName, isDirectory: true)
    }

    /// Writes a safety backup of the current data. Returns nil when there is
    /// nothing to back up or the archive could not be created.
    static func create(
        reason: String,
        history: [ClipboardItem],
        favorites: [ClipboardItem],
        snippets: [Snippet],
        storage: DiskStorage = .shared
    ) -> URL? {
        guard !history.isEmpty || !favorites.isEmpty || !snippets.isEmpty else { return nil }
        let fm = FileManager.default
        let folder = directory(storage: storage)
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            AppLog.shared.log("safety backup folder failed: \(error.localizedDescription)")
            return nil
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let safeReason = reason.map { $0.isLetter || $0.isNumber ? $0 : "-" }
        let name = "Safety-\(formatter.string(from: Date()))-\(String(safeReason)).zip"
        let url = folder.appendingPathComponent(name)
        do {
            _ = try BackupService.export(
                history: history,
                favorites: favorites,
                snippets: snippets,
                storage: storage,
                to: url
            )
            prune(storage: storage)
            AppLog.shared.log("safety backup created: \(name)")
            return url
        } catch {
            AppLog.shared.log("safety backup failed: \(error.localizedDescription)")
            return nil
        }
    }

    static func backups(storage: DiskStorage = .shared) -> [URL] {
        let folder = directory(storage: storage)
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        return files
            .filter { $0.pathExtension.lowercased() == "zip" }
            .sorted { lhs, rhs in
                let l = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey])
                    .contentModificationDate) ?? .distantPast
                let r = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey])
                    .contentModificationDate) ?? .distantPast
                return l > r
            }
    }

    static func latest(storage: DiskStorage = .shared) -> URL? {
        backups(storage: storage).first
    }

    private static func prune(storage: DiskStorage) {
        let files = backups(storage: storage)
        guard files.count > keepLimit else { return }
        for url in files.dropFirst(keepLimit) {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

enum BackupError: LocalizedError {
    case invalidArchive
    case unsupportedVersion
    case empty
    case archiveToolFailed
    case passwordRequired
    case wrongPassword
    case encryptionFailed

    var errorDescription: String? {
        switch self {
        case .invalidArchive:
            return L10n.t("backup.error.invalid")
        case .unsupportedVersion:
            return L10n.t("backup.error.unsupported")
        case .empty:
            return L10n.t("backup.error.empty")
        case .archiveToolFailed:
            return L10n.t("backup.error.archive")
        case .passwordRequired:
            return L10n.t("backup.error.password_required")
        case .wrongPassword:
            return L10n.t("backup.error.wrong_password")
        case .encryptionFailed:
            return L10n.t("backup.error.encryption")
        }
    }
}
