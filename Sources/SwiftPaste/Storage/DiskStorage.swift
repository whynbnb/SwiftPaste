import Foundation
import AppKit
import CryptoKit
import UniformTypeIdentifiers

/// All heavy content lives on disk. In-memory store only keeps lightweight metadata.
final class DiskStorage: @unchecked Sendable {
    static let shared = DiskStorage()

    let rootURL: URL
    private let indexURL: URL
    private let fileManager = FileManager.default
    private let ioQueue = DispatchQueue(label: "com.swiftpaste.disk", qos: .utility)

    private init() {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        rootURL = base.appendingPathComponent("SwiftPaste", isDirectory: true)
        indexURL = rootURL.appendingPathComponent("index.json")
        try? fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: payloadsDir, withIntermediateDirectories: true)
    }

    private var payloadsDir: URL {
        rootURL.appendingPathComponent("payloads", isDirectory: true)
    }

    func loadIndex() -> [ClipboardItem] {
        guard fileManager.fileExists(atPath: indexURL.path),
              let data = try? Data(contentsOf: indexURL),
              let items = try? JSONDecoder().decode([ClipboardItem].self, from: data)
        else { return [] }
        return items
    }

    func saveIndex(_ items: [ClipboardItem]) {
        ioQueue.async { [indexURL] in
            guard let data = try? JSONEncoder().encode(items) else { return }
            try? data.write(to: indexURL, options: .atomic)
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

    /// Loads image only when needed for paste/preview; caller should release promptly.
    func readImage(relativePath: String) -> NSImage? {
        let url = absoluteURL(for: relativePath)
        return NSImage(contentsOf: url)
    }

    func readData(relativePath: String) -> Data? {
        try? Data(contentsOf: absoluteURL(for: relativePath))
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
