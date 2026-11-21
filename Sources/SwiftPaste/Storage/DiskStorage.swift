import Foundation
import AppKit
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

/// All heavy content lives on disk. In-memory store only keeps lightweight metadata.
final class DiskStorage: @unchecked Sendable {
    static let shared = DiskStorage()

    let rootURL: URL
    private let indexURL: URL
    private let favoritesURL: URL
    private let snippetsURL: URL
    private let fileManager = FileManager.default
    private let ioQueue = DispatchQueue(label: "me.whynbnb.SwiftPaste.disk", qos: .utility)

    private init() {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        rootURL = base.appendingPathComponent("SwiftPaste", isDirectory: true)
        indexURL = rootURL.appendingPathComponent("index.json")
        favoritesURL = rootURL.appendingPathComponent("favorites.json")
        snippetsURL = rootURL.appendingPathComponent("snippets.json")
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

    func loadIndex() -> [ClipboardItem] {
        loadItems(from: indexURL)
    }

    func saveIndex(_ items: [ClipboardItem]) {
        saveItems(items, to: indexURL)
    }

    func loadFavorites() -> [ClipboardItem] {
        loadItems(from: favoritesURL)
    }

    func saveFavorites(_ items: [ClipboardItem]) {
        saveItems(items, to: favoritesURL)
    }

    func loadSnippets() -> [Snippet] {
        guard fileManager.fileExists(atPath: snippetsURL.path),
              let data = try? Data(contentsOf: snippetsURL),
              let snippets = try? JSONDecoder().decode([Snippet].self, from: data)
        else { return [] }
        return snippets
    }

    /// Snippets are small user-authored strings, so the whole list is encoded
    /// together and written off the main thread like the history index.
    func saveSnippets(_ snippets: [Snippet]) {
        ioQueue.async {
            guard let data = try? JSONEncoder().encode(snippets) else { return }
            try? data.write(to: self.snippetsURL, options: .atomic)
        }
    }

    private func loadItems(from url: URL) -> [ClipboardItem] {
        guard fileManager.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let items = try? JSONDecoder().decode([ClipboardItem].self, from: data)
        else { return [] }
        return items
    }

    private func saveItems(_ items: [ClipboardItem], to url: URL) {
        ioQueue.async {
            guard let data = try? JSONEncoder().encode(items) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Waits for queued metadata writes so the latest history/favorites/
    /// snippets survive an orderly app termination.
    func flushWrites() {
        ioQueue.sync {}
    }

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

    /// Loads image only when needed for paste/preview; caller should release promptly.
    func readImage(relativePath: String) -> NSImage? {
        let url = absoluteURL(for: relativePath)
        return NSImage(contentsOf: url)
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
