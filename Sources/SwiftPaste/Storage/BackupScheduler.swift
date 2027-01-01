import Foundation
import Combine

/// Automatic backup writer. Checks on launch and hourly without keeping any
/// timer resources beyond a sleeping Task; the actual zip export runs off the
/// main actor at the configured interval.
@MainActor
final class BackupScheduler: ObservableObject {
    static let shared = BackupScheduler()

    nonisolated static let autoBackupPrefix = "SwiftPaste-AutoBackup-"

    @Published private(set) var lastError: String?
    @Published private(set) var lastBackupDate: Date?

    private var task: Task<Void, Never>?
    private var isRunning = false
    private let checkInterval: TimeInterval = 3600
    private var minBackupInterval: TimeInterval {
        TimeInterval(max(1, AppSettings.autoBackupIntervalHours)) * 3600
    }

    private init() {
        lastBackupDate = AppSettings.autoBackupLastBackup
    }

    func start() {
        guard task == nil else { return }
        let interval = checkInterval
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.runIfDue()
                guard self != nil else { return }
                do {
                    try await Task.sleep(for: .seconds(interval))
                } catch {
                    return
                }
            }
        }
    }

    /// Exports a full backup when enabled, configured, and the configured
    /// interval has passed since the last attempt. Attempts are throttled so an
    /// unavailable folder doesn't retry every hour.
    func runIfDue(now: Date = Date()) async {
        guard !isRunning else { return }
        isRunning = true
        defer { isRunning = false }
        guard AppSettings.autoBackupEnabled,
              let directoryPath = AppSettings.autoBackupDirectoryPath,
              !directoryPath.isEmpty else { return }
        if let lastAttempt = AppSettings.autoBackupLastAttempt,
           now.timeIntervalSince(lastAttempt) < minBackupInterval {
            return
        }
        AppSettings.autoBackupLastAttempt = now
        let directory = URL(fileURLWithPath: directoryPath, isDirectory: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            lastError = L10n.t("auto_backup.error.missing")
            return
        }

        let history = ClipboardStore.shared.items
        let favorites = ClipboardStore.shared.favorites
        let snippets = SnippetStore.shared.snippets
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let target = directory.appendingPathComponent(
            "\(Self.autoBackupPrefix)\(formatter.string(from: now)).zip"
        )
        do {
            _ = try await Task.detached(priority: .utility) {
                try BackupService.export(
                    history: history,
                    favorites: favorites,
                    snippets: snippets,
                    to: target
                )
            }.value
            lastError = nil
            lastBackupDate = now
            AppSettings.autoBackupLastBackup = now
            Self.pruneAutoBackups(in: directory, keeping: AppSettings.autoBackupKeepCount)
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Keeps the newest `keeping` auto-backup zip files in `directory` and
    /// removes older ones. Only files with the auto-backup prefix are touched.
    nonisolated static func pruneAutoBackups(in directory: URL, keeping: Int) {
        guard keeping > 0 else { return }
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return }
        let backups = urls
            .filter {
                $0.lastPathComponent.hasPrefix(autoBackupPrefix)
                    && $0.pathExtension.lowercased() == "zip"
            }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        for url in backups.dropFirst(keeping) {
            try? fm.removeItem(at: url)
        }
    }
}
