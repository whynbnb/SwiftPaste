import AppKit
import Foundation

/// Terminal entry points for automation. Returns nil when the app should
/// launch normally (no recognized arguments).
@MainActor
enum SwiftPasteCLI {
    static func run(arguments: [String]) -> Int32? {
        guard let command = arguments.first else { return nil }
        switch command {
        case "--help", "-h":
            print(usage)
            return 0
        case "--version", "-v":
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
                ?? "dev"
            let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "dev"
            print("SwiftPaste \(version) (\(build))")
            return 0
        case "--list":
            let count = arguments.dropFirst().first.flatMap(Int.init) ?? 20
            return list(count: max(1, count))
        case "--search":
            guard arguments.count >= 2 else {
                fputs("Missing search query.\n\(usage)\n", stderr)
                return 2
            }
            let rawQuery = arguments.dropFirst().joined(separator: " ")
            guard !rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                fputs("Missing search query.\n\(usage)\n", stderr)
                return 2
            }
            return search(rawQuery)
        case "--copy-latest":
            return copyLatest()
        default:
            // LaunchServices / XCTest pass system flags (for example
            // -NSTreatUnknownArgumentsAsOpen) when launching the app bundle;
            // ignore those and let the normal menu bar app start.
            if command.hasPrefix("-NS") || command.hasPrefix("-Apple")
                || command.hasPrefix("-psn") {
                return nil
            }
            if command.hasPrefix("-") {
                fputs("Unknown option: \(command)\n\(usage)\n", stderr)
                return 2
            }
            return nil
        }
    }

    private static let usage = """
    Usage: SwiftPaste [options]
      --help, -h             Show this help
      --version, -v          Show the app version
      --list [count]         List recent history previews (default 20)
      --search <query>       Search history (supports the panel search syntax)
      --copy-latest          Copy the newest history item to the clipboard
    With no options, launches the menu bar app.
    """

    private static func list(count: Int) -> Int32 {
        let storage = DiskStorage.shared
        let items = storage.loadIndex().prefix(count)
        guard !items.isEmpty else {
            print("No history.")
            return 0
        }
        for (index, item) in items.enumerated() {
            let preview = item.preview
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let date = item.createdAt.formatted(date: .numeric, time: .shortened)
            print("\(index + 1)\t\(item.type.rawValue)\t\(date)\t\(preview)")
        }
        return 0
    }

    private static func search(_ query: String) -> Int32 {
        let storage = DiskStorage.shared
        let parsed = SearchQueryParser.parse(query)
        let favoriteHashes = Set(storage.loadFavorites().map(\.contentHash))
        var matches: [String] = []
        for item in storage.loadIndex() {
            guard matchesItem(
                item,
                parsed,
                favoriteHashes: favoriteHashes,
                storage: storage
            ) else { continue }
            let preview = item.preview
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            matches.append(preview)
        }
        if matches.isEmpty {
            print("No matches.")
        } else {
            print(matches.joined(separator: "\n"))
        }
        return 0
    }

    private static func matchesItem(
        _ item: ClipboardItem,
        _ query: SearchQuery,
        favoriteHashes: Set<String>,
        storage: DiskStorage
    ) -> Bool {
        if query.invalidRegex { return false }
        if query.favoriteOnly, !favoriteHashes.contains(item.contentHash) { return false }
        if let type = query.type, item.type != type { return false }
        if let source = query.sourceApp {
            guard let bundleID = item.sourceBundleID,
                  bundleID.localizedCaseInsensitiveContains(source)
                    || AppInfo.name(forBundleID: bundleID).localizedCaseInsensitiveContains(source)
            else { return false }
        }
        if let after = query.after, item.createdAt < after { return false }
        if let before = query.before, item.createdAt >= before { return false }
        guard query.hasContentQuery else { return true }
        if query.matches(item.preview) { return true }
        guard item.type == .text else { return false }
        let body: String?
        if let relativePath = item.payloadRelativePath {
            body = storage.readTextPrefix(relativePath: relativePath, maxChars: 100_000)
        } else {
            body = storage.loadTextBodyPrefix(itemID: item.id, maxChars: 100_000)
        }
        guard let body else { return false }
        return query.matches(body)
    }

    private static func copyLatest() -> Int32 {
        let storage = DiskStorage.shared
        guard let item = storage.loadIndex().first else {
            fputs("No history to copy.\n", stderr)
            return 1
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        var wrote = false
        switch item.type {
        case .text:
            let text: String?
            if let relativePath = item.payloadRelativePath {
                text = storage.readText(relativePath: relativePath)
            } else {
                text = storage.loadTextBody(itemID: item.id)
            }
            guard let text else {
                fputs("Text payload is missing.\n", stderr)
                return 1
            }
            wrote = pasteboard.setString(text, forType: .string)
            if let rich = storage.readRichFormats(itemID: item.id) {
                if let html = rich.html, !html.isEmpty {
                    wrote = pasteboard.setString(html, forType: .html) || wrote
                }
                if let rtf = rich.rtf, !rtf.isEmpty {
                    wrote = pasteboard.setData(rtf, forType: .rtf) || wrote
                }
            }
        case .image:
            guard let relativePath = item.payloadRelativePath,
                  let data = storage.readData(relativePath: relativePath),
                  !data.isEmpty else {
                fputs("Image payload is missing.\n", stderr)
                return 1
            }
            wrote = pasteboard.setData(
                data,
                forType: DiskStorage.imagePasteboardType(forRelativePath: relativePath)
            )
        case .file:
            let urls = item.filePaths
                .filter { FileManager.default.fileExists(atPath: $0) }
                .map { URL(fileURLWithPath: $0) as NSURL }
            guard !urls.isEmpty else {
                fputs("Referenced files are missing.\n", stderr)
                return 1
            }
            wrote = pasteboard.writeObjects(urls)
        }
        guard wrote else {
            fputs("Could not write to the clipboard.\n", stderr)
            return 1
        }
        print(item.preview.replacingOccurrences(of: "\n", with: " "))
        return 0
    }
}
