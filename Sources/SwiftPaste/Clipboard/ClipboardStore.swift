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
        // Prefer TIFF/PNG raw data over NSImage to avoid decoding into huge bitmaps longer than needed.
        let data: Data?
        let utType: UTType
        if let tiff = pasteboard.data(forType: .tiff) {
            data = tiff
            utType = .tiff
        } else if let png = pasteboard.data(forType: .png) {
            data = png
            utType = .png
        } else {
            return nil
        }
        guard let data, !data.isEmpty else { return nil }

        let id = UUID()
        let hash = DiskStorage.hashData(data)
        var w: Int?
        var h: Int?
        if let img = NSImage(data: data) {
            w = Int(img.size.width)
            h = Int(img.size.height)
        }
        let path = storage.writeImageData(data, id: id, utType: utType)
        let sizeLabel: String
        if let w, let h {
            sizeLabel = "Image \(w)×\(h)"
        } else {
            sizeLabel = "Image"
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
            preview = "\(names[0]) 等 \(names.count) 个文件"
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

    func loadThumbnail(for item: ClipboardItem, maxPixel: CGFloat = 64) -> NSImage? {
        guard item.type == .image, let rel = item.payloadRelativePath else { return nil }
        guard let image = storage.readImage(relativePath: rel) else { return nil }
        let size = image.size
        guard size.width > 0, size.height > 0 else { return image }
        let scale = min(maxPixel / size.width, maxPixel / size.height, 1)
        let target = NSSize(width: size.width * scale, height: size.height * scale)
        let thumb = NSImage(size: target)
        thumb.lockFocus()
        image.draw(in: NSRect(origin: .zero, size: target),
                   from: NSRect(origin: .zero, size: size),
                   operation: .copy,
                   fraction: 1)
        thumb.unlockFocus()
        return thumb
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
