import Foundation
import AppKit

/// Lightweight diagnostic file logger. Disabled by default; enable it in
/// Settings when troubleshooting. Writes go to the background so callers are
/// never blocked, and the file is trimmed once it grows past a size cap.
final class AppLog: @unchecked Sendable {
    static let shared = AppLog()

    /// Rotate once the file grows past this size, keeping the newest half.
    private let maxBytes = 512 * 1024

    let fileURL: URL

    private let queue = DispatchQueue(label: "me.whynbnb.SwiftPaste.log", qos: .utility)
    private let lock = NSLock()
    private var enabled: Bool

    /// Reused formatter. Only ever touched on `queue`, which is serial.
    private let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()

    private init() {
        let root: URL
        if let override = ProcessInfo.processInfo.environment["SWIFTPASTE_DATA_DIR"],
           !override.isEmpty {
            root = URL(fileURLWithPath: override, isDirectory: true)
        } else {
            let base = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first!
            root = base.appendingPathComponent("SwiftPaste", isDirectory: true)
        }
        let dir = root.appendingPathComponent("Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("SwiftPaste.log")
        enabled = AppSettings.loggingEnabled
    }

    var isEnabled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return enabled
    }

    func setEnabled(_ value: Bool) {
        lock.lock()
        let changed = enabled != value
        enabled = value
        lock.unlock()
        guard changed else { return }
        if value {
            log("--- logging enabled ---")
        } else {
            // Record the boundary while bypassing the now-disabled `log`.
            let url = fileURL
            let limit = maxBytes
            queue.async { [self] in
                let line = "[\(formatter.string(from: Date()))] --- logging disabled ---\n"
                Self.append(line, to: url, maxBytes: limit)
            }
        }
    }

    /// Records a line when logging is enabled. Safe to call from any thread.
    func log(_ message: String) {
        lock.lock()
        let isOn = enabled
        lock.unlock()
        guard isOn else { return }

        let url = fileURL
        let limit = maxBytes
        queue.async { [self] in
            let line = "[\(formatter.string(from: Date()))] \(message)\n"
            Self.append(line, to: url, maxBytes: limit)
        }
    }

    /// Creates the file if needed so it can be opened before anything is logged.
    func ensureFileExists() {
        queue.sync {
            guard !FileManager.default.fileExists(atPath: fileURL.path) else { return }
            FileManager.default.createFile(atPath: fileURL.path, contents: Data())
        }
    }

    func readAll() -> String {
        queue.sync {
            (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
        }
    }

    func clear() {
        queue.sync {
            try? FileManager.default.removeItem(at: fileURL)
        }
        log("--- log cleared ---")
    }

    // MARK: - Private

    private static func append(_ line: String, to url: URL, maxBytes: Int) {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try? Data(line.utf8).write(to: url)
            return
        }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
        }
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber, size.intValue > maxBytes,
              let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) else { return }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.count > 1 {
            lines = Array(lines.suffix(max(1, lines.count / 2)))
        }
        try? Data(lines.joined(separator: "\n").utf8).write(to: url, options: .atomic)
    }
}
