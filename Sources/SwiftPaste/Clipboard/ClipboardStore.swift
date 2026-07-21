import Foundation
import AppKit
import Combine
import UniformTypeIdentifiers

@MainActor
final class ClipboardStore: ObservableObject {
    static let shared = ClipboardStore()

    /// Metadata list only — never full text/images.
    @Published private(set) var items: [ClipboardItem] = []
    @Published var recordingEnabled: Bool = AppSettings.recordingEnabled {
        didSet { AppSettings.recordingEnabled = recordingEnabled }
    }
    @Published var hotkeyEnabled: Bool = AppSettings.hotkeyEnabled {
        didSet {
            AppSettings.hotkeyEnabled = hotkeyEnabled
            HotkeyManager.shared.applyFromSettings()
        }
    }

    private let storage = DiskStorage.shared
    /// Suppress capture when we write to pasteboard ourselves.
    private(set) var isWritingPasteboard = false

    private init() {}

    func bootstrap() {
        items = storage.loadIndex()
        recordingEnabled = AppSettings.recordingEnabled
        hotkeyEnabled = AppSettings.hotkeyEnabled
    }

    func setRecordingEnabled(_ enabled: Bool) {
        recordingEnabled = enabled
    }

    // MARK: - Capture (called off main from monitor, hops to main)

    func captureFromPasteboard(_ pasteboard: NSPasteboard) {
        guard recordingEnabled, !isWritingPasteboard else { return }

        if let item = makeFileItem(from: pasteboard) {
            insert(item)
            return
        }
        if let item = makeImageItem(from: pasteboard) {
            insert(item)
            return
        }
        if let item = makeTextItem(from: pasteboard) {
            insert(item)
        }
    }

    private func insert(_ item: ClipboardItem) {
        guard !item.isEmpty else { return }
        if items.first?.contentHash == item.contentHash { return }

        items.insert(item, at: 0)
        trimIfNeeded()
        storage.saveIndex(items)
    }

    private func trimIfNeeded() {
        let max = AppSettings.maxItems
        guard items.count > max else { return }
        let removed = Array(items.suffix(from: max))
        items = Array(items.prefix(max))
        storage.deletePayloads(for: removed)
    }

    // MARK: - Builders (write heavy data to disk immediately)

    private func makeTextItem(from pasteboard: NSPasteboard) -> ClipboardItem? {
        guard let raw = pasteboard.string(forType: .string), !raw.isEmpty else { return nil }
        let id = UUID()
        let hash = DiskStorage.hashString(raw)
        let preview = Self.makePreview(raw, limit: 80)

        // Always persist full text to disk; never keep full body in the model.
        let path = storage.writeText(raw, id: id)

        // Explicitly drop large string from local scope ASAP (ARC).
        return ClipboardItem(
            id: id,
            type: .text,
            createdAt: Date(),
            preview: preview,
            payloadRelativePath: path,
            filePaths: [],
            contentHash: hash,
            textLength: raw.count,
            imagePixelWidth: nil,
            imagePixelHeight: nil
        )
    }

    private func makeImageItem(from pasteboard: NSPasteboard) -> ClipboardItem? {
        // Prefer raw TIFF/PNG; normalize to PNG on disk for reliable later decoding.
        let raw: Data?
        if let tiff = pasteboard.data(forType: .tiff), !tiff.isEmpty {
            raw = tiff
        } else if let png = pasteboard.data(forType: .png), !png.isEmpty {
            raw = png
        } else if let img = NSImage(pasteboard: pasteboard),
                  let tiff = img.tiffRepresentation {
            raw = tiff
        } else {
            return nil
        }
        guard let raw, !raw.isEmpty else { return nil }

        let id = UUID()
        let hash = DiskStorage.hashData(raw)
        var w: Int?
        var h: Int?
        if let img = NSImage(data: raw) {
            // pixel size if available
            if let rep = img.representations.compactMap({ $0 as? NSBitmapImageRep }).first {
                w = rep.pixelsWide
                h = rep.pixelsHigh
            } else {
                w = Int(img.size.width)
                h = Int(img.size.height)
            }
        }

        let png = Self.pngData(from: raw)
        let storeData = png ?? raw
        let utType: UTType = png != nil ? .png : .tiff
        let path = storage.writeImageData(storeData, id: id, utType: utType)
        guard path != nil else { return nil }

        let sizeLabel: String
        if let w, let h {
            sizeLabel = L10n.format("image.label_size", w, h)
        } else {
            sizeLabel = L10n.t("image.label")
        }

        return ClipboardItem(
            id: id,
            type: .image,
            createdAt: Date(),
            preview: sizeLabel,
            payloadRelativePath: path,
            filePaths: [],
            contentHash: hash,
            textLength: 0,
            imagePixelWidth: w,
            imagePixelHeight: h
        )
    }

    /// Normalize pasteboard image bytes to PNG when possible.
    private static func pngData(from data: Data) -> Data? {
        guard let image = NSImage(data: data) else { return nil }
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    private func makeFileItem(from pasteboard: NSPasteboard) -> ClipboardItem? {
        guard let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [
            .urlReadingFileURLsOnly: true
        ]) as? [URL], !urls.isEmpty else { return nil }

        let paths = urls.map(\.path)
        let id = UUID()
        let hash = DiskStorage.hashPaths(paths)
        let names = urls.map(\.lastPathComponent)
        let preview: String
        if names.count == 1 {
            preview = names[0]
        } else {
            preview = L10n.format("file.multiple", names[0], names.count)
        }

        return ClipboardItem(
            id: id,
            type: .file,
            createdAt: Date(),
            preview: preview,
            payloadRelativePath: nil,
            filePaths: paths,
            contentHash: hash,
            textLength: 0,
            imagePixelWidth: nil,
            imagePixelHeight: nil
        )
    }

    // MARK: - Paste / delete

    func paste(_ item: ClipboardItem) {
        isWritingPasteboard = true
        defer {
            // Delay re-enable so changeCount observer ignores our write.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                self?.isWritingPasteboard = false
            }
        }

        let pb = NSPasteboard.general
        pb.clearContents()

        switch item.type {
        case .text:
            if let rel = item.payloadRelativePath,
               let text = storage.readText(relativePath: rel) {
                pb.setString(text, forType: .string)
            }
        case .image:
            if let rel = item.payloadRelativePath,
               let data = storage.readData(relativePath: rel) {
                if rel.hasSuffix(".png") {
                    pb.setData(data, forType: .png)
                } else {
                    pb.setData(data, forType: .tiff)
                }
            }
        case .file:
            let urls = item.filePaths.map { URL(fileURLWithPath: $0) as NSURL }
            pb.writeObjects(urls)
        }
    }

    func delete(_ item: ClipboardItem) {
        items.removeAll { $0.id == item.id }
        storage.deletePayload(relativePath: item.payloadRelativePath)
        storage.saveIndex(items)
    }

    func clearAll() {
        storage.deletePayloads(for: items)
        items.removeAll()
        storage.saveIndex(items)
    }

    /// On-demand load for detail panel — do not cache result in store.
    func loadFullText(for item: ClipboardItem) -> String? {
        guard item.type == .text, let rel = item.payloadRelativePath else { return nil }
        return storage.readText(relativePath: rel)
    }

    /// Loads text for hover preview; long text is truncated so RAM stays small.
    func loadTextPreview(for item: ClipboardItem, maxChars: Int = 4000) -> String? {
        guard let full = loadFullText(for: item) else { return nil }
        if full.count <= maxChars { return full }
        let idx = full.index(full.startIndex, offsetBy: maxChars)
        return String(full[..<idx]) + L10n.format("detail.truncated", item.textLength)
    }

    func loadThumbnail(for item: ClipboardItem, maxPixel: CGFloat = 64) -> NSImage? {
        guard item.type == .image, let rel = item.payloadRelativePath else { return nil }
        return storage.readDownsampledImage(relativePath: rel, maxPixel: maxPixel)
    }

    /// Larger preview for hover detail; still downsampled — not full-res bitmap.
    func loadHoverPreviewImage(for item: ClipboardItem, maxPixel: CGFloat = 420) -> NSImage? {
        guard item.type == .image, let rel = item.payloadRelativePath else { return nil }
        return storage.readDownsampledImage(relativePath: rel, maxPixel: maxPixel)
    }

    func payloadByteSize(for item: ClipboardItem) -> Int64? {
        storage.payloadByteSize(relativePath: item.payloadRelativePath)
    }

    func payloadExists(for item: ClipboardItem) -> Bool {
        storage.payloadExists(relativePath: item.payloadRelativePath)
    }

    private static func makePreview(_ text: String, limit: Int) -> String {
        let single = text
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if single.count <= limit { return single }
        let idx = single.index(single.startIndex, offsetBy: limit)
        return String(single[..<idx]) + "…"
    }
}
