import XCTest
@testable import SwiftPaste

final class CoreTests: XCTestCase {
    private func makeTempDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("SwiftPasteTests-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeTextItem(
        id: UUID = UUID(),
        date: Date = Date(),
        body: String,
        payloadPath: String? = nil
    ) -> ClipboardItem {
        ClipboardItem(
            id: id,
            type: .text,
            createdAt: date,
            preview: String(body.prefix(80)),
            payloadRelativePath: payloadPath,
            filePaths: [],
            contentHash: DiskStorage.hashString(id.uuidString + body),
            textLength: body.count,
            lineCount: 1,
            sourceBundleID: nil,
            imagePixelWidth: nil,
            imagePixelHeight: nil
        )
    }

    private func makeImageItem(
        id: UUID = UUID(),
        date: Date = Date(),
        payloadPath: String
    ) -> ClipboardItem {
        ClipboardItem(
            id: id,
            type: .image,
            createdAt: date,
            preview: "image",
            payloadRelativePath: payloadPath,
            filePaths: [],
            contentHash: DiskStorage.hashString(id.uuidString + payloadPath),
            textLength: 0,
            lineCount: nil,
            sourceBundleID: nil,
            imagePixelWidth: 20,
            imagePixelHeight: 10
        )
    }

    private func setModificationDate(_ date: Date, for url: URL) {
        try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    // MARK: - Pure logic

    func testCleanupCutoffRollsAcrossYearBoundary() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let newYear = calendar.date(from: DateComponents(
            year: 2027, month: 1, day: 1, hour: 0, minute: 5
        ))!
        let cutoff = CleanupRetention.cutoff(now: newYear, amount: 1, unit: .years, calendar: calendar)
        let expected = calendar.date(from: DateComponents(
            year: 2026, month: 1, day: 1, hour: 0, minute: 5
        ))!
        XCTAssertEqual(cutoff.timeIntervalSince(expected), 0, accuracy: 1)
        let mid2026 = calendar.date(from: DateComponents(year: 2026, month: 6, day: 1))!
        let end2025 = calendar.date(from: DateComponents(year: 2025, month: 12, day: 31))!
        XCTAssertTrue(mid2026 >= cutoff)
        XCTAssertTrue(end2025 < cutoff)
    }

    func testBackupTimeFilterCustomRangeIsInclusiveByDay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let day = calendar.date(from: DateComponents(year: 2026, month: 6, day: 15))!
        let filter = BackupTimeFilter.make(
            preset: .custom,
            customStart: day,
            customEnd: day,
            calendar: calendar
        )
        let dayEnd = calendar.date(from: DateComponents(
            year: 2026, month: 6, day: 15, hour: 23, minute: 59, second: 59
        ))!
        let nextDay = calendar.date(from: DateComponents(year: 2026, month: 6, day: 16))!
        let previousDay = calendar.date(from: DateComponents(year: 2026, month: 6, day: 14))!
        XCTAssertFalse(filter.contains(previousDay))
        XCTAssertTrue(filter.contains(day))
        XCTAssertTrue(filter.contains(dayEnd))
        XCTAssertFalse(filter.contains(nextDay))
    }

    func testHistoryDateFilterCutoffs() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 12))!
        XCTAssertNil(HistoryDateFilter.any.cutoff(now: now, calendar: calendar))
        XCTAssertEqual(
            HistoryDateFilter.today.cutoff(now: now, calendar: calendar),
            calendar.date(from: DateComponents(year: 2026, month: 6, day: 15))!
        )
        XCTAssertEqual(
            HistoryDateFilter.last7Days.cutoff(now: now, calendar: calendar),
            calendar.date(from: DateComponents(year: 2026, month: 6, day: 8, hour: 12))!
        )
        XCTAssertEqual(
            HistoryDateFilter.last30Days.cutoff(now: now, calendar: calendar),
            calendar.date(from: DateComponents(year: 2026, month: 5, day: 16, hour: 12))!
        )
    }

    func testSettingsBackupRoundTripAndValidation() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let original = SettingsBackup(
            exportedAt: now,
            language: "zhHans",
            theme: "dark",
            panelDensity: "large",
            rowStyle: "compact",
            imageThumbnailStrategy: "fill",
            menuBarIcon: "tray",
            historyListLayout: "byDay",
            favoritesEnabled: true,
            hoverPreviewEnabled: false,
            promoteOnCopy: true,
            recordSourceApp: false,
            searchEnabled: true,
            hotkeyEnabled: true,
            hotkeyKeyCode: 8,
            hotkeyModifiers: 131072,
            maxItems: 500,
            autoCleanupEnabled: true,
            autoCompactAfterCleanup: true,
            cleanupAmount: 3,
            cleanupUnit: "months",
            storageLimitMB: 250,
            storageLimitAutoCleanupDisabled: true,
            ignoreConcealed: true,
            clipboardClearMinutes: 15,
            clearClipboardOnSleep: true,
            clearClipboardOnQuit: true,
            lockPanel: true,
            loggingEnabled: false,
            searchEngine: "duckduckgo",
            searchEngineTemplate: "https://example.com/?q=%@",
            blacklistedApps: ["com.example.App"]
        )
        let data = try SettingsTransfer.encode(original)
        let decoded = try SettingsTransfer.decode(data)
        XCTAssertEqual(decoded, original)

        let wrongFormat = Data("{\"format\":\"Other\",\"version\":1}".utf8)
        XCTAssertThrowsError(try SettingsTransfer.decode(wrongFormat))
        let future = Data("{\"format\":\"SwiftPasteSettings\",\"version\":99}".utf8)
        XCTAssertThrowsError(try SettingsTransfer.decode(future))
        let minimal = SettingsBackup(maxItems: 1000)
        XCTAssertEqual(try SettingsTransfer.decode(SettingsTransfer.encode(minimal)).maxItems, 1000)
    }

    func testSettingsImportTrimsIgnoredContentPatterns() {
        let cleaned = SettingsTransfer.sanitizedIgnoredContentPatterns([
            "  ^secret  ", "^secret", "[", "   ", "token-\\d+"
        ])
        XCTAssertEqual(cleaned, ["^secret", "token-\\d+"])
    }

    func testSnippetTemplateExpansion() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let now = calendar.date(from: DateComponents(
            year: 2026, month: 6, day: 15, hour: 9, minute: 5
        ))!
        let expanded = SnippetTemplate.expand(
            "{date} {time} {datetime} [{clipboard}]",
            now: now,
            clipboard: "copied"
        )
        XCTAssertEqual(expanded, "2026-06-15 09:05 2026-06-15 09:05 [copied]")
        XCTAssertEqual(SnippetTemplate.expand("plain", now: now), "plain")
        XCTAssertEqual(SnippetTemplate.expand("{clipboard}", now: now, clipboard: nil), "")
        let extra = SnippetTemplate.expand("{year}-{month}-{day} {weekday} {timestamp}", now: now)
        XCTAssertTrue(extra.hasPrefix("2026-06-15 "))
        XCTAssertTrue(extra.hasSuffix("\(Int(now.timeIntervalSince1970))"))
        XCTAssertEqual(
            SnippetTemplate.expand(
                "{date} [{clipboard}] {year}",
                now: now,
                clipboard: "literal {year} {date} {timestamp}"
            ),
            "2026-06-15 [literal {year} {date} {timestamp}] 2026"
        )
    }

    func testImagePasteboardTypeMatchesPayloadExtension() {
        XCTAssertEqual(DiskStorage.imagePasteboardType(forRelativePath: "payloads/a.png"), .png)
        XCTAssertEqual(DiskStorage.imagePasteboardType(forRelativePath: "payloads/a.tiff"), .tiff)
        XCTAssertEqual(DiskStorage.imagePasteboardType(forRelativePath: "payloads/a.tif"), .tiff)
        XCTAssertEqual(
            DiskStorage.imagePasteboardType(forRelativePath: "payloads/a.jpg").rawValue,
            "public.jpeg"
        )
        XCTAssertEqual(DiskStorage.imagePasteboardType(forRelativePath: "payloads/a"), .tiff)
    }

    func testTextTransforms() {
        XCTAssertEqual(TextTransform.trim.apply(to: "  hello \n"), "hello")
        XCTAssertEqual(TextTransform.jsonCompact.apply(to: "{ \"a\" : 1 }"), "{\"a\":1}")
        XCTAssertEqual(TextTransform.base64Decode.apply(to: TextTransform.base64Encode.apply(to: "hi")), "hi")
        XCTAssertEqual(TextTransform.uppercase.apply(to: "abc"), "ABC")
        XCTAssertEqual(TextTransform.sortLines.apply(to: "b\na\nc"), "a\nb\nc")
        XCTAssertEqual(TextTransform.dedupeLines.apply(to: "a\na\nb"), "a\nb")
        XCTAssertEqual(TextTransform.singleLine.apply(to: "a\nb"), "a b")
    }

    // MARK: - Disk storage

    func testDiskStorageRoundTripSearchAndCompaction() {
        let root = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = DiskStorage(rootURL: root)
        let now = Date()
        let ids = (0..<100).map { _ in UUID() }
        let filler = String(repeating: "x", count: 8_000)
        for (index, id) in ids.enumerated() {
            let body = "needle\(index) " + filler
            storage.insertItem(
                makeTextItem(id: id, date: now.addingTimeInterval(Double(index)), body: body),
                textBody: body,
                in: .history
            )
        }
        storage.flushWrites()
        XCTAssertEqual(storage.loadIndex().count, 100)

        storage.deleteItems(ids: Array(ids.dropFirst(10)), from: .history)
        storage.flushWrites()
        let before = storage.databaseMaintenanceStats()
        XCTAssertGreaterThan(before.reclaimableBytes, 0)
        XCTAssertNotNil(storage.compactDatabase())
        let after = storage.databaseMaintenanceStats()
        XCTAssertLessThan(after.databaseBytes, before.databaseBytes)
        XCTAssertEqual(after.reclaimableBytes, 0)
        XCTAssertEqual(storage.loadTextBody(itemID: ids[0])?.hasPrefix("needle0 "), true)
        XCTAssertNil(storage.loadTextBody(itemID: ids[50]))
        XCTAssertTrue(storage.searchText(query: "needle0").keys.contains(ids[0]))
        XCTAssertFalse(storage.searchText(query: "needle50").keys.contains(ids[50]))
        let integrity = storage.checkIntegrity()
        XCTAssertTrue(integrity.ok, integrity.message)
    }

    func testStorageLimitPlanPicksOldestHistoryAndProtectsFavorites() throws {
        let root = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = DiskStorage(rootURL: root)
        let payloadDir = root.appendingPathComponent("payloads", isDirectory: true)
        let favoritesDir = root.appendingPathComponent("favorites", isDirectory: true)
        let newestID = UUID(), middleID = UUID(), oldestID = UUID(), favoriteID = UUID()
        let newestPath = "payloads/\(newestID.uuidString).txt"
        let middlePath = "payloads/\(middleID.uuidString).txt"
        let oldestPath = "payloads/\(oldestID.uuidString).txt"
        try Data(repeating: 1, count: 4096).write(
            to: payloadDir.appendingPathComponent("\(newestID.uuidString).txt")
        )
        try Data(repeating: 2, count: 4096).write(
            to: payloadDir.appendingPathComponent("\(middleID.uuidString).txt")
        )
        try Data(repeating: 3, count: 4096).write(
            to: payloadDir.appendingPathComponent("\(oldestID.uuidString).txt")
        )
        try Data(repeating: 4, count: 4096).write(
            to: favoritesDir.appendingPathComponent("\(favoriteID.uuidString).txt")
        )
        let now = Date()
        let newest = makeTextItem(
            id: newestID, date: now, body: "newest", payloadPath: newestPath
        )
        let middle = makeTextItem(
            id: middleID, date: now.addingTimeInterval(-60), body: "middle", payloadPath: middlePath
        )
        let oldest = makeTextItem(
            id: oldestID, date: now.addingTimeInterval(-120), body: "oldest", payloadPath: oldestPath
        )
        let total = storage.storageSizeOnDisk()
        let limit = total - 4096 - 1
        let plan = storage.planStorageLimitCleanup(items: [newest, middle, oldest], limitBytes: limit)
        XCTAssertEqual(plan.itemIDs, [oldest.id, middle.id])
        XCTAssertEqual(plan.estimatedBytes, 8192)
        XCTAssertTrue(storage.planStorageLimitCleanup(
            items: [newest, middle, oldest],
            limitBytes: total
        ).itemIDs.isEmpty)
        XCTAssertTrue(storage.planStorageLimitCleanup(
            items: [newest, middle, oldest],
            limitBytes: 0
        ).itemIDs.isEmpty)
        // Favorites are not part of the history plan and remain present.
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: favoritesDir.appendingPathComponent("\(favoriteID.uuidString).txt").path
        ))
    }

    func testStorageLimitIgnoresSafetyBackupsAndKeepsHistoryWhenUnreachable() throws {
        let root = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = DiskStorage(rootURL: root)
        let payloadDir = root.appendingPathComponent("payloads", isDirectory: true)
        let favoritesDir = root.appendingPathComponent("favorites", isDirectory: true)
        let safetyDir = root.appendingPathComponent("Safety", isDirectory: true)
        try FileManager.default.createDirectory(at: safetyDir, withIntermediateDirectories: true)
        let historyID = UUID(), favoriteID = UUID()
        let historyPath = "payloads/\(historyID.uuidString).txt"
        try Data(repeating: 1, count: 1024).write(
            to: payloadDir.appendingPathComponent("\(historyID.uuidString).txt")
        )
        try Data(repeating: 2, count: 8192).write(
            to: favoritesDir.appendingPathComponent("\(favoriteID.uuidString).txt")
        )
        try Data(repeating: 3, count: 16384).write(
            to: safetyDir.appendingPathComponent("Safety-backup.zip")
        )
        let history = makeTextItem(
            id: historyID,
            date: Date(),
            body: "history",
            payloadPath: historyPath
        )
        let liveTotal = storage.storageSizeOnDisk(
            excludingTopLevelDirectories: DiskStorage.transientStorageDirectories
        )
        let fullTotal = storage.storageSizeOnDisk()
        XCTAssertEqual(liveTotal + 16384, fullTotal)

        // The limit is below live data but the only history item cannot cover
        // the gap: keep history intact rather than delete it uselessly.
        let unreachable = storage.planStorageLimitCleanup(
            items: [history],
            limitBytes: liveTotal - 4096
        )
        XCTAssertTrue(unreachable.itemIDs.isEmpty)
        XCTAssertEqual(unreachable.estimatedBytes, 0)

        // A reachable limit removes the oldest history item as usual.
        let reachable = storage.planStorageLimitCleanup(
            items: [history],
            limitBytes: liveTotal - 1024
        )
        XCTAssertEqual(reachable.itemIDs, [history.id])
        XCTAssertEqual(reachable.estimatedBytes, 1024)
    }

    func testOrphanCleanupKeepsReferencedAndCurrentFiles() throws {
        let root = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = DiskStorage(rootURL: root)
        let payloadDir = root.appendingPathComponent("payloads", isDirectory: true)
        let keepID = UUID(), orphanID = UUID(), currentID = UUID(), recentID = UUID()
        let keepPath = "payloads/\(keepID.uuidString).txt"
        let currentPath = "payloads/\(currentID.uuidString).txt"
        let keepURL = payloadDir.appendingPathComponent("\(keepID.uuidString).txt")
        let orphanURL = payloadDir.appendingPathComponent("\(orphanID.uuidString).txt")
        let currentURL = payloadDir.appendingPathComponent("\(currentID.uuidString).txt")
        let recentURL = payloadDir.appendingPathComponent("\(recentID.uuidString).txt")

        try Data("keep".utf8).write(to: keepURL)
        try Data("orphan-data".utf8).write(to: orphanURL)
        try Data("current".utf8).write(to: currentURL)
        try Data("recent".utf8).write(to: recentURL)
        let oldDate = Date().addingTimeInterval(-3600)
        for url in [keepURL, orphanURL, currentURL] {
            setModificationDate(oldDate, for: url)
        }

        let keepItem = makeTextItem(body: "keep", payloadPath: keepPath)
        let breakdown = storage.storageBreakdown(
            items: [keepItem],
            favorites: [],
            currentPayloadPath: currentPath
        )
        XCTAssertEqual(breakdown.orphanCount, 1)
        XCTAssertEqual(breakdown.orphanBytes, Int64("orphan-data".utf8.count))
        XCTAssertEqual(breakdown.textPayloadBytes, Int64("keep".utf8.count))

        let cleaned = storage.cleanOrphanPayloads(
            items: [keepItem],
            favorites: [],
            currentPayloadPath: currentPath
        )
        XCTAssertEqual(cleaned.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: keepURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: currentURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: recentURL.path))
        XCTAssertEqual(
            storage.storageBreakdown(
                items: [keepItem],
                favorites: [],
                currentPayloadPath: currentPath
            ).orphanCount,
            0
        )
    }

    func testOrphanCleanupIncludesUnreferencedRichSidecars() throws {
        let root = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = DiskStorage(rootURL: root)
        let richDir = root.appendingPathComponent("rich", isDirectory: true)
        try FileManager.default.createDirectory(at: richDir, withIntermediateDirectories: true)
        let keepID = UUID(), orphanID = UUID()
        let keepURL = richDir.appendingPathComponent("\(keepID.uuidString).json")
        let orphanURL = richDir.appendingPathComponent("\(orphanID.uuidString).json")
        let rich = RichClipboardFormats(html: "<b>x</b>", rtf: nil)
        try JSONEncoder().encode(rich).write(to: keepURL)
        try JSONEncoder().encode(rich).write(to: orphanURL)
        let oldDate = Date().addingTimeInterval(-3600)
        setModificationDate(oldDate, for: keepURL)
        setModificationDate(oldDate, for: orphanURL)
        let keepItem = makeTextItem(id: keepID, body: "x")
        let breakdown = storage.storageBreakdown(
            items: [keepItem],
            favorites: [],
            currentPayloadPath: nil
        )
        XCTAssertEqual(breakdown.orphanCount, 1)
        let cleaned = storage.cleanOrphanPayloads(
            items: [keepItem],
            favorites: [],
            currentPayloadPath: nil
        )
        XCTAssertEqual(cleaned.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: keepURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanURL.path))
    }

    // MARK: - Backup and snippets

    func testBackupRoundTripWithSnippetsAndPayloads() throws {
        let root = makeTempDirectory()
        let output = makeTempDirectory()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: output)
        }
        let storage = DiskStorage(rootURL: root)
        let now = Date()
        let textID = UUID()
        let body = "backup text needle"
        let textItem = makeTextItem(id: textID, date: now, body: body)
        let imageID = UUID()
        let imagePath = "payloads/\(imageID.uuidString).png"
        try Data([0x89, 0x50, 0x4E, 0x47]).write(
            to: root.appendingPathComponent(imagePath)
        )
        let imageItem = makeImageItem(id: imageID, date: now, payloadPath: imagePath)
        let favoriteID = UUID()
        let favoritePath = try XCTUnwrap(
            storage.copyPayloadToFavorites(from: imagePath, id: favoriteID)
        )
        let favoriteItem = makeImageItem(id: favoriteID, date: now, payloadPath: favoritePath)
        let snippet = Snippet(
            id: UUID(),
            title: "Address",
            content: "1 Infinite Loop",
            createdAt: now,
            updatedAt: now
        )

        storage.insertItem(textItem, textBody: body, in: .history)
        storage.insertItem(imageItem, textBody: nil, in: .history)
        storage.insertItem(favoriteItem, textBody: nil, in: .favorites)
        storage.flushWrites()

        let archive = output.appendingPathComponent("backup.zip")
        let result = try BackupService.export(
            history: [textItem, imageItem],
            favorites: [favoriteItem],
            snippets: [snippet],
            storage: storage,
            to: archive
        )
        XCTAssertEqual(result.historyCount, 2)
        XCTAssertEqual(result.favoriteCount, 1)
        XCTAssertEqual(result.snippetCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: archive.path))

        let imported = try BackupService.readBackup(from: archive, storage: storage)
        XCTAssertEqual(imported.history.count, 2)
        XCTAssertEqual(imported.favorites.count, 1)
        XCTAssertEqual(imported.snippets, [snippet])
        XCTAssertEqual(imported.invalidCount, 0)
        let importedText = imported.history.first { $0.type == .text }
        XCTAssertEqual(storage.readText(relativePath: importedText?.payloadRelativePath ?? ""), body)
        for item in imported.history + imported.favorites {
            XCTAssertNotNil(storage.existingPayloadURL(relativePath: item.payloadRelativePath))
        }

        BackupService.discardImportedPayloads(imported, storage: storage)
        for item in imported.history + imported.favorites {
            XCTAssertNil(storage.existingPayloadURL(relativePath: item.payloadRelativePath))
        }
        XCTAssertNotNil(storage.existingPayloadURL(relativePath: imagePath))
    }

    func testEncryptedBackupRoundTripRequiresPassword() throws {
        let root = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let output = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: output) }
        let storage = DiskStorage(rootURL: root)
        let id = UUID()
        let body = "secret backup text"
        let item = makeTextItem(id: id, body: body)
        storage.insertItem(item, textBody: body, in: .history)
        storage.flushWrites()

        let archive = output.appendingPathComponent("encrypted.spbackup")
        _ = try BackupService.export(
            history: [item],
            favorites: [],
            storage: storage,
            password: "correct horse battery staple",
            to: archive
        )
        XCTAssertTrue(BackupService.isEncryptedBackup(at: archive))
        XCTAssertThrowsError(try BackupService.readBackup(from: archive, storage: storage)) { error in
            guard case BackupError.passwordRequired = error else {
                return XCTFail("expected passwordRequired, got \(error)")
            }
        }
        XCTAssertThrowsError(
            try BackupService.readBackup(from: archive, storage: storage, password: "wrong")
        ) { error in
            guard case BackupError.wrongPassword = error else {
                return XCTFail("expected wrongPassword, got \(error)")
            }
        }
        let imported = try BackupService.readBackup(
            from: archive,
            storage: storage,
            password: "correct horse battery staple"
        )
        XCTAssertEqual(imported.history.count, 1)
        XCTAssertEqual(imported.history[0].preview, item.preview)
    }

    func testEncryptedBackupStreamsMultipleChunks() throws {
        let root = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let output = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: output) }
        let storage = DiskStorage(rootURL: root)
        let id = UUID()
        var random = SystemRandomNumberGenerator()
        var bytes = Data(count: 2_200_000)
        bytes.withUnsafeMutableBytes { buffer in
            for index in buffer.indices {
                buffer[index] = UInt8.random(in: 0...255, using: &random)
            }
        }
        let relativePath = "payloads/\(id.uuidString).bin"
        try bytes.write(to: root.appendingPathComponent(relativePath))
        let item = makeImageItem(id: id, payloadPath: relativePath)
        let archive = output.appendingPathComponent("large.spbackup")
        _ = try BackupService.export(
            history: [item],
            favorites: [],
            storage: storage,
            password: "multi chunk password",
            to: archive
        )
        let header = try FileHandle(forReadingFrom: archive).read(upToCount: 5)
        XCTAssertEqual(header, Data("SPBK2".utf8))
        let imported = try BackupService.readBackup(
            from: archive,
            storage: storage,
            password: "multi chunk password"
        )
        XCTAssertEqual(imported.history.count, 1)
        let importedPath = try XCTUnwrap(imported.history.first?.payloadRelativePath)
        XCTAssertEqual(storage.readData(relativePath: importedPath)?.count, bytes.count)
    }

    func testAutoBackupPruneKeepsNewestAndIgnoresOtherFiles() throws {
        let dir = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let names = [
            "SwiftPaste-AutoBackup-2026-12-01-010000.zip",
            "SwiftPaste-AutoBackup-2026-12-02-010000.zip",
            "SwiftPaste-AutoBackup-2026-12-03-010000.zip",
            "SwiftPaste-AutoBackup-2026-12-04-010000.zip"
        ]
        for name in names {
            try Data().write(to: dir.appendingPathComponent(name))
        }
        try Data().write(to: dir.appendingPathComponent("manual-backup.zip"))
        BackupScheduler.pruneAutoBackups(in: dir, keeping: 2)
        let remaining = Set(
            try FileManager.default.contentsOfDirectory(atPath: dir.path)
        )
        XCTAssertEqual(remaining, [
            names[2], names[3], "manual-backup.zip"
        ])
    }

    @MainActor
    func testSnippetMergeKeepsNewerAndSkipsDuplicates() {
        let root = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = DiskStorage(rootURL: root)
        let store = SnippetStore(storage: storage)
        store.bootstrap()
        let first = store.add(title: "A", content: "one")!
        let second = store.add(title: "B", content: "two")!
        let now = Date()
        let updatedSecond = Snippet(
            id: second.id,
            title: "B2",
            content: "two updated",
            createdAt: second.createdAt,
            updatedAt: now.addingTimeInterval(10)
        )
        let newSnippet = Snippet(
            id: UUID(),
            title: "C",
            content: "three",
            createdAt: now,
            updatedAt: now
        )
        let duplicate = Snippet(
            id: UUID(),
            title: "A",
            content: "one",
            createdAt: now,
            updatedAt: now
        )
        let incoming = [updatedSecond, newSnippet, duplicate]
        let preview = store.previewMerge(imported: incoming)
        XCTAssertEqual(preview.added, 1)
        XCTAssertEqual(preview.updated, 1)
        XCTAssertEqual(preview.skipped, 1)

        let merged = store.merge(imported: incoming)
        XCTAssertEqual(merged.added, 1)
        XCTAssertEqual(merged.updated, 1)
        XCTAssertEqual(merged.skipped, 1)
        XCTAssertEqual(store.snippets.count, 3)
        XCTAssertEqual(store.snippets.first?.id, newSnippet.id)
        XCTAssertEqual(store.snippets.first { $0.id == second.id }?.title, "B2")
        XCTAssertTrue(store.snippets.contains { $0.id == first.id })
        storage.flushWrites()
        XCTAssertEqual(storage.loadSnippets().count, 3)
    }

    @MainActor
    func testAutoBackupIntervalNormalization() {
        XCTAssertEqual(AppPreferences.normalizedInterval(6), 6)
        XCTAssertEqual(AppPreferences.normalizedInterval(24), 24)
        XCTAssertEqual(AppPreferences.normalizedInterval(7), 24)
    }

    @MainActor
    func testPanelDimensionNormalizationClampsToRange() {
        XCTAssertEqual(AppPreferences.normalizedPanelWidth(100), Int(PanelMetrics.minWidth))
        XCTAssertEqual(AppPreferences.normalizedPanelWidth(5000), Int(PanelMetrics.maxWidth))
        XCTAssertEqual(AppPreferences.normalizedPanelHeight(500), 500)
        XCTAssertEqual(AppPreferences.normalizedPanelHeight(10), Int(PanelMetrics.minHeight))
    }

    func testSafetyBackupCreatesReadableArchiveAndKeepsNewestThree() throws {
        let root = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = DiskStorage(rootURL: root)
        let id = UUID()
        let body = "safety copy"
        let item = makeTextItem(id: id, body: body)
        storage.insertItem(item, textBody: body, in: .history)
        storage.flushWrites()

        var urls: [URL] = []
        for index in 0..<4 {
            let url = SafetyBackupService.create(
                reason: "test-\(index)",
                history: [item],
                favorites: [],
                snippets: [],
                storage: storage
            )
            XCTAssertNotNil(url)
            if let url { urls.append(url) }
            // Ensure distinct modification times so pruning is deterministic.
            if index < 3 {
                try FileManager.default.setAttributes(
                    [.modificationDate: Date().addingTimeInterval(Double(index))],
                    ofItemAtPath: urls.last!.path
                )
                Thread.sleep(forTimeInterval: 0.01)
            }
        }
        XCTAssertEqual(SafetyBackupService.backups(storage: storage).count, 3)
        let latest = try XCTUnwrap(SafetyBackupService.latest(storage: storage))
        let imported = try BackupService.readBackup(from: latest, storage: storage)
        XCTAssertEqual(imported.history.count, 1)
        XCTAssertEqual(storage.loadTextBody(itemID: imported.history[0].id), nil)
        XCTAssertEqual(imported.history[0].preview, item.preview)
    }

    func testTypeCleanupPlanCountsOnlyMatchingHistory() {
        let root = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = DiskStorage(rootURL: root)
        let textID = UUID()
        let otherTextID = UUID()
        let imageID = UUID()
        let textBody = "inline text for cleanup"
        storage.insertItem(makeTextItem(id: textID, body: textBody), textBody: textBody, in: .history)
        storage.insertItem(makeTextItem(id: otherTextID, body: "other"), textBody: "other", in: .history)
        let imageItem = ClipboardItem(
            id: imageID,
            type: .image,
            createdAt: Date(),
            preview: "img",
            payloadRelativePath: "payloads/\(imageID.uuidString).png",
            filePaths: [],
            contentHash: "img-hash",
            textLength: 0,
            lineCount: nil,
            sourceBundleID: nil,
            imagePixelWidth: 10,
            imagePixelHeight: 10
        )
        storage.insertItem(imageItem, textBody: nil, in: .history)
        storage.flushWrites()
        let textPlan = storage.planTypeCleanup(
            items: [makeTextItem(id: textID, body: textBody), makeTextItem(id: otherTextID, body: "other"), imageItem],
            type: .text
        )
        XCTAssertEqual(Set(textPlan.itemIDs), Set([textID, otherTextID]))
        XCTAssertEqual(textPlan.estimatedBytes, Int64(textBody.utf8.count + "other".utf8.count))
        let imagePlan = storage.planTypeCleanup(items: [imageItem], type: .image)
        XCTAssertEqual(imagePlan.itemIDs, [imageID])
    }

    func testSearchQueryParserSupportsFieldsPhrasesExclusionAndRegex() {
        let query = SearchQueryParser.parse("type:text app:Safari \"hello world\" -draft is:favorite after:2026-01-01 before:2026-02-01")
        XCTAssertEqual(query.type, .text)
        XCTAssertEqual(query.sourceApp, "Safari")
        XCTAssertEqual(query.terms, ["hello world"])
        XCTAssertEqual(query.excludedTerms, ["draft"])
        XCTAssertTrue(query.favoriteOnly)
        XCTAssertNotNil(query.after)
        XCTAssertNotNil(query.before)
        XCTAssertTrue(query.matches("hello world kept"))
        XCTAssertFalse(query.matches("hello world draft"))
        XCTAssertFalse(query.matches("hello"))

        let literalDash = SearchQueryParser.parse("\"-foo\"")
        XCTAssertEqual(literalDash.terms, ["-foo"])
        XCTAssertTrue(literalDash.excludedTerms.isEmpty)
        let quotedField = SearchQueryParser.parse("app:\"Visual Studio\"")
        XCTAssertEqual(quotedField.sourceApp, "Visual Studio")
        XCTAssertTrue(quotedField.terms.isEmpty)
        let quotedExclusion = SearchQueryParser.parse("-\"draft copy\"")
        XCTAssertEqual(quotedExclusion.excludedTerms, ["draft copy"])
        let quotedFieldName = SearchQueryParser.parse("\"type:text\"")
        XCTAssertNil(quotedFieldName.type)
        XCTAssertEqual(quotedFieldName.terms, ["type:text"])
        let regex = SearchQueryParser.parse("re:^foo\\d+$")
        XCTAssertEqual(regex.regexPattern, "^foo\\d+$")
        XCTAssertTrue(regex.matches("FOO42"))
        XCTAssertFalse(regex.matches("bar"))
        let invalid = SearchQueryParser.parse("re:[")
        XCTAssertNil(invalid.regex)
        XCTAssertTrue(invalid.invalidRegex)
        XCTAssertTrue(invalid.hasContentQuery)
        XCTAssertFalse(invalid.matches("anything"))
        XCTAssertTrue(SearchQueryParser.parse("/[/").invalidRegex)
        XCTAssertFalse(SearchQueryParser.parse("re:[ foo").matches("foo"))
    }

    func testDiskStorageRegexSearchFindsInlineBodies() {
        let root = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = DiskStorage(rootURL: root)
        let id = UUID()
        let body = "order-12345 shipped"
        storage.insertItem(makeTextItem(id: id, body: body), textBody: body, in: .history)
        storage.flushWrites()
        let matches = storage.searchTextRegex(pattern: "order-\\d+")
        XCTAssertNotNil(matches[id])
        XCTAssertTrue(matches[id]?.contains("order-12345") == true)
        XCTAssertTrue(storage.searchTextRegex(pattern: "^shipped$", flags: "c").isEmpty)
    }

    func testFileBackedSearchStreamsBeyondTwentyThousandCharacters() throws {
        let root = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = DiskStorage(rootURL: root)
        let id = UUID()
        let filler = String(repeating: "a", count: 300_000)
        let body = "alpha " + filler + " omega ENDTOKEN42"
        let path = try XCTUnwrap(storage.writeText(body, id: id))
        let item = makeTextItem(id: id, body: body, payloadPath: path)

        let both = SearchQueryParser.parse("alpha omega")
        let snippet = storage.searchTextFile(relativePath: path, query: both)
        XCTAssertNotNil(snippet)

        let missing = SearchQueryParser.parse("alpha missing")
        XCTAssertNil(storage.searchTextFile(relativePath: path, query: missing))

        let excluded = SearchQueryParser.parse("alpha -omega")
        XCTAssertNil(storage.searchTextFile(relativePath: path, query: excluded))

        let regex = SearchQueryParser.parse("re:ENDTOKEN\\d+")
        let regexSnippet = storage.searchTextFile(relativePath: path, query: regex)
        XCTAssertTrue(regexSnippet?.contains("ENDTOKEN42") == true)
        XCTAssertNotNil(item.payloadRelativePath)
    }

    func testSensitiveContentDetectorAndPatternValidation() {
        XCTAssertTrue(SensitiveContentDetector.containsSensitiveContent("password = hunter2secret"))
        XCTAssertTrue(SensitiveContentDetector.containsSensitiveContent("AKIAABCDEFGHIJKLMNOP"))
        XCTAssertTrue(SensitiveContentDetector.containsSensitiveContent("card 4111 1111 1111 1111"))
        XCTAssertFalse(SensitiveContentDetector.containsSensitiveContent("just a normal sentence"))
        XCTAssertTrue(ContentPrivacyFilter.validates(pattern: "^secret-"))
        XCTAssertFalse(ContentPrivacyFilter.validates(pattern: "["))
        XCTAssertTrue(ContentPrivacyFilter.matches(text: "Secret-123", pattern: "^secret-"))
    }

    func testItemExpiryMetadataRoundTrips() {
        let root = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = DiskStorage(rootURL: root)
        let id = UUID()
        let date = Date(timeIntervalSinceReferenceDate: 800_000_000)
        storage.saveItemExpiries([id: date])
        storage.flushWrites()
        let reloaded = DiskStorage(rootURL: root).loadItemExpiries()
        XCTAssertEqual(reloaded[id]?.timeIntervalSinceReferenceDate ?? 0, date.timeIntervalSinceReferenceDate, accuracy: 0.001)
        storage.saveItemExpiries([:])
        storage.flushWrites()
        XCTAssertTrue(DiskStorage(rootURL: root).loadItemExpiries().isEmpty)
    }

    func testRichTextSidecarRoundTripsThroughBackup() throws {
        let root = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let output = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: output) }
        let storage = DiskStorage(rootURL: root)
        let id = UUID()
        let body = "rich text"
        let item = makeTextItem(id: id, body: body)
        let rich = RichClipboardFormats(html: "<b>rich text</b>", rtf: Data("{\\rtf1 rich}".utf8))
        storage.insertItem(item, textBody: body, in: .history)
        XCTAssertTrue(storage.writeRichFormats(rich, itemID: id))
        XCTAssertEqual(storage.readRichFormats(itemID: id), rich)
        storage.flushWrites()

        let archive = output.appendingPathComponent("rich.zip")
        _ = try BackupService.export(
            history: [item],
            favorites: [],
            storage: storage,
            to: archive
        )
        let imported = try BackupService.readBackup(from: archive, storage: storage)
        let importedItem = try XCTUnwrap(imported.history.first)
        XCTAssertEqual(storage.readRichFormats(itemID: importedItem.id), rich)
        BackupService.discardImportedPayloads(imported, storage: storage)
        XCTAssertNil(storage.readRichFormats(itemID: importedItem.id))
    }

    func testRecentSearchNormalizationDeduplicatesAndTrims() {
        let raw = ["  alpha ", "ALPHA", "", "beta", " gamma ", "beta", "delta", "eps", "zeta", "eta", "theta", "iota"]
        let normalized = AppSettings.normalizedRecentSearches(raw, limit: 4)
        XCTAssertEqual(normalized, ["alpha", "beta", "gamma", "delta"])
    }

    @MainActor
    func testSnippetMetadataPersistsAndTagsParse() {
        let root = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = DiskStorage(rootURL: root)
        let store = SnippetStore(storage: storage)
        store.bootstrap()
        let shortcut = Hotkey(keyCode: 2, modifiers: 0x0100 | 0x0800)
        let added = store.add(
            title: "Reply",
            content: "Hello {year}",
            group: "Work",
            tags: Snippet.parseTags("support, vip, Support"),
            hotkey: shortcut
        )!
        XCTAssertEqual(added.normalizedGroup, "Work")
        XCTAssertEqual(added.tagList, ["support", "vip"])
        XCTAssertEqual(added.hotkey, shortcut)
        store.update(
            id: added.id,
            title: "Reply",
            content: "Hello {year}",
            group: "Personal",
            tags: ["a"],
            hotkey: nil
        )
        let reloaded = DiskStorage(rootURL: root).loadSnippets()
        XCTAssertEqual(reloaded.count, 1)
        XCTAssertEqual(reloaded[0].normalizedGroup, "Personal")
        XCTAssertEqual(reloaded[0].tagList, ["a"])
        XCTAssertNil(reloaded[0].hotkey)
    }

    @MainActor
    func testSnippetReplaceDiscardsOldAndDeduplicates() {
        let root = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = DiskStorage(rootURL: root)
        let store = SnippetStore(storage: storage)
        store.bootstrap()
        let old = store.add(title: "Old", content: "old body")!
        let imported = [
            Snippet(id: UUID(), title: "A", content: "same", createdAt: Date(), updatedAt: Date()),
            Snippet(id: UUID(), title: "A", content: "same", createdAt: Date(), updatedAt: Date()),
            Snippet(id: UUID(), title: "B", content: "other", createdAt: Date(), updatedAt: Date())
        ]
        let count = store.replace(imported: imported)
        XCTAssertEqual(count, 2)
        XCTAssertEqual(store.snippets.count, 2)
        XCTAssertFalse(store.snippets.contains { $0.id == old.id })
    }

    @MainActor
    func testSnippetMergeDoesNotCreateDuplicateContent() {
        let root = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = DiskStorage(rootURL: root)
        let store = SnippetStore(storage: storage)
        store.bootstrap()
        let first = store.add(title: "A", content: "one")!
        _ = store.add(title: "B", content: "two")!
        let duplicateContent = Snippet(
            id: first.id,
            title: "B",
            content: "two",
            createdAt: first.createdAt,
            updatedAt: first.updatedAt.addingTimeInterval(30)
        )
        let result = store.merge(imported: [duplicateContent])
        XCTAssertEqual(result.updated, 0)
        XCTAssertEqual(result.skipped, 1)
        XCTAssertEqual(store.snippets.first { $0.id == first.id }?.content, "one")
        XCTAssertEqual(store.snippets.count, 2)
    }

    @MainActor
    func testSnippetMergeDuplicateIDsKeepsNewestForExistingSnippet() {
        let root = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = DiskStorage(rootURL: root)
        let store = SnippetStore(storage: storage)
        store.bootstrap()
        let original = store.add(title: "Original", content: "body")!
        let older = Snippet(
            id: original.id,
            title: "Older",
            content: "older body",
            createdAt: original.createdAt,
            updatedAt: original.updatedAt.addingTimeInterval(10)
        )
        let newer = Snippet(
            id: original.id,
            title: "Newer",
            content: "newer body",
            createdAt: original.createdAt,
            updatedAt: original.updatedAt.addingTimeInterval(20)
        )
        let result = store.merge(imported: [newer, older])
        XCTAssertEqual(result.updated, 1)
        XCTAssertEqual(result.skipped, 1)
        XCTAssertEqual(store.snippets.first { $0.id == original.id }?.title, "Newer")
    }
}
