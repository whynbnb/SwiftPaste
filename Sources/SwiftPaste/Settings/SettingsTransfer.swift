import Foundation

/// Portable user preferences stored as versioned JSON. Machine-specific state
/// (login item, automatic-backup folder/timestamps, recording pause) is
/// intentionally excluded so importing on another Mac is safe.
struct SettingsBackup: Codable, Equatable, Sendable {
    static let formatName = "SwiftPasteSettings"
    static let currentVersion = 1

    var format: String = SettingsBackup.formatName
    var version: Int = SettingsBackup.currentVersion
    var exportedAt: Date = Date()

    var language: String?
    var theme: String?
    var panelDensity: String?
    var useCustomPanelSize: Bool?
    var panelWidth: Int?
    var panelHeight: Int?
    var rowStyle: String?
    var imageThumbnailStrategy: String?
    var menuBarIcon: String?
    var historyListLayout: String?
    var favoritesEnabled: Bool?
    var hoverPreviewEnabled: Bool?
    var promoteOnCopy: Bool?
    var recordSourceApp: Bool?
    var searchEnabled: Bool?
    var hotkeyEnabled: Bool?
    var hotkeyKeyCode: Int?
    var hotkeyModifiers: UInt32?
    var maxItems: Int?
    var autoCleanupEnabled: Bool?
    var autoCompactAfterCleanup: Bool?
    var cleanupAmount: Int?
    var cleanupUnit: String?
    var storageLimitMB: Int?
    var storageLimitAutoCleanupDisabled: Bool?
    var ignoreConcealed: Bool?
    var clipboardClearMinutes: Int?
    var clearClipboardOnSleep: Bool?
    var clearClipboardOnQuit: Bool?
    var lockPanel: Bool?
    var loggingEnabled: Bool?
    var searchEngine: String?
    var searchEngineTemplate: String?
    var blacklistedApps: [String]?
    var ignoredContentPatterns: [String]?
    var ignoreSensitiveContent: Bool?
}

enum SettingsTransferError: LocalizedError {
    case invalidFile
    case unsupportedVersion
    case fileTooLarge

    var errorDescription: String? {
        switch self {
        case .invalidFile:
            return L10n.t("settings.transfer.error.invalid")
        case .unsupportedVersion:
            return L10n.t("settings.transfer.error.unsupported")
        case .fileTooLarge:
            return L10n.t("settings.transfer.error.too_large")
        }
    }
}

enum SettingsTransfer {
    private static let maxFileBytes = 2 * 1024 * 1024

    static func suggestedFileName() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return "SwiftPaste-Settings-\(formatter.string(from: Date())).json"
    }

    static func snapshot() -> SettingsBackup {
        SettingsBackup(
            language: AppSettings.language.rawValue,
            theme: AppSettings.theme.rawValue,
            panelDensity: AppSettings.panelDensity.rawValue,
            useCustomPanelSize: AppSettings.useCustomPanelSize,
            panelWidth: AppSettings.panelWidth,
            panelHeight: AppSettings.panelHeight,
            rowStyle: AppSettings.rowStyle.rawValue,
            imageThumbnailStrategy: AppSettings.imageThumbnailStrategy.rawValue,
            menuBarIcon: AppSettings.menuBarIcon.rawValue,
            historyListLayout: AppSettings.historyListLayout.rawValue,
            favoritesEnabled: AppSettings.favoritesEnabled,
            hoverPreviewEnabled: AppSettings.hoverPreviewEnabled,
            promoteOnCopy: AppSettings.promoteOnCopy,
            recordSourceApp: AppSettings.recordSourceApp,
            searchEnabled: AppSettings.searchEnabled,
            hotkeyEnabled: AppSettings.hotkeyEnabled,
            hotkeyKeyCode: AppSettings.hotkeyKeyCode,
            hotkeyModifiers: AppSettings.hotkeyModifiers,
            maxItems: AppSettings.maxItems,
            autoCleanupEnabled: AppSettings.autoCleanupEnabled,
            autoCompactAfterCleanup: AppSettings.autoCompactAfterCleanup,
            cleanupAmount: AppSettings.cleanupAmount,
            cleanupUnit: AppSettings.cleanupUnit.rawValue,
            storageLimitMB: AppSettings.storageLimitMB,
            storageLimitAutoCleanupDisabled: AppSettings.storageLimitAutoCleanupDisabled,
            ignoreConcealed: AppSettings.ignoreConcealed,
            clipboardClearMinutes: AppSettings.clipboardClearMinutes,
            clearClipboardOnSleep: AppSettings.clearClipboardOnSleep,
            clearClipboardOnQuit: AppSettings.clearClipboardOnQuit,
            lockPanel: AppSettings.lockPanel,
            loggingEnabled: AppSettings.loggingEnabled,
            searchEngine: AppSettings.searchEngine.rawValue,
            searchEngineTemplate: AppSettings.searchEngineTemplate,
            blacklistedApps: AppSettings.blacklistedApps,
            ignoredContentPatterns: AppSettings.ignoredContentPatterns,
            ignoreSensitiveContent: AppSettings.ignoreSensitiveContent
        )
    }

    static func encode(_ settings: SettingsBackup) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(settings)
    }

    static func decode(_ data: Data) throws -> SettingsBackup {
        guard data.count <= maxFileBytes else { throw SettingsTransferError.fileTooLarge }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded: SettingsBackup
        do {
            decoded = try decoder.decode(SettingsBackup.self, from: data)
        } catch {
            throw SettingsTransferError.invalidFile
        }
        guard decoded.format == SettingsBackup.formatName else {
            throw SettingsTransferError.invalidFile
        }
        guard decoded.version >= 1, decoded.version <= SettingsBackup.currentVersion else {
            throw SettingsTransferError.unsupportedVersion
        }
        return decoded
    }

    static func export(to destination: URL) throws {
        let target = destination.pathExtension.lowercased() == "json"
            ? destination
            : destination.appendingPathExtension("json")
        let data = try encode(snapshot())
        try data.write(to: target, options: .atomic)
    }

    static func read(from url: URL) throws -> SettingsBackup {
        let data: Data
        do {
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw SettingsTransferError.invalidFile
        }
        return try decode(data)
    }

    /// Trims, validates, and deduplicates ignored-content regex patterns.
    static func sanitizedIgnoredContentPatterns(_ patterns: [String]) -> [String] {
        var seen = Set<String>()
        var cleaned: [String] = []
        for pattern in patterns {
            let value = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
            guard ContentPrivacyFilter.validates(pattern: value),
                  seen.insert(value).inserted else { continue }
            cleaned.append(value)
        }
        return cleaned
    }

    /// Applies validated fields through AppPreferences so normal side effects
    /// (theme, localization, hotkey registration, cleanup) run immediately.
    @MainActor
    static func apply(_ settings: SettingsBackup, to prefs: AppPreferences) {
        if let raw = settings.language, let value = AppLanguage(rawValue: raw) {
            prefs.language = value
        }
        if let raw = settings.theme, let value = AppTheme(rawValue: raw) {
            prefs.theme = value
        }
        if let raw = settings.panelDensity, let value = PanelDensity(rawValue: raw) {
            prefs.panelDensity = value
        }
        if let value = settings.panelWidth {
            prefs.panelWidth = value
        }
        if let value = settings.panelHeight {
            prefs.panelHeight = value
        }
        if let value = settings.useCustomPanelSize {
            prefs.useCustomPanelSize = value
        }
        if let raw = settings.rowStyle, let value = RowStyle(rawValue: raw) {
            prefs.rowStyle = value
        }
        if let raw = settings.imageThumbnailStrategy,
           let value = ImageThumbnailStrategy(rawValue: raw) {
            prefs.imageThumbnailStrategy = value
        }
        if let raw = settings.menuBarIcon, let value = MenuBarIcon(rawValue: raw) {
            prefs.menuBarIcon = value
        }
        if let raw = settings.historyListLayout, let value = HistoryListLayout(rawValue: raw) {
            prefs.historyListLayout = value
        }
        if let value = settings.favoritesEnabled { prefs.favoritesEnabled = value }
        if let value = settings.hoverPreviewEnabled { prefs.hoverPreviewEnabled = value }
        if let value = settings.promoteOnCopy { prefs.promoteOnCopy = value }
        if let value = settings.recordSourceApp { prefs.recordSourceApp = value }
        if let value = settings.searchEnabled { prefs.searchEnabled = value }
        if let value = settings.hotkeyEnabled { ClipboardStore.shared.hotkeyEnabled = value }
        if let keyCode = settings.hotkeyKeyCode,
           let modifiers = settings.hotkeyModifiers {
            prefs.hotkey = Hotkey(keyCode: UInt32(clamping: keyCode), modifiers: modifiers)
        }
        if let raw = settings.cleanupUnit, let value = CleanupUnit(rawValue: raw) {
            prefs.cleanupUnit = value
        }
        if let value = settings.cleanupAmount { prefs.cleanupAmount = value }
        if let value = settings.autoCleanupEnabled { prefs.autoCleanupEnabled = value }
        if let value = settings.autoCompactAfterCleanup { prefs.autoCompactAfterCleanup = value }
        if let value = settings.storageLimitMB { prefs.storageLimitMB = value }
        if let value = settings.storageLimitAutoCleanupDisabled {
            prefs.storageLimitAutoCleanupDisabled = value
        }
        if let value = settings.maxItems {
            AppSettings.markMaxItemsMigrationComplete()
            prefs.maxItems = value
        }
        if let value = settings.ignoreConcealed { prefs.ignoreConcealed = value }
        if let value = settings.clipboardClearMinutes {
            prefs.clipboardClearMinutes = AppSettings.clipboardClearOptions.contains(value)
                ? value
                : 0
        }
        if let value = settings.clearClipboardOnSleep { prefs.clearClipboardOnSleep = value }
        if let value = settings.clearClipboardOnQuit { prefs.clearClipboardOnQuit = value }
        if let value = settings.lockPanel { prefs.lockPanel = value }
        if let value = settings.loggingEnabled { prefs.loggingEnabled = value }
        if let raw = settings.searchEngine, let value = SearchEngine(rawValue: raw) {
            prefs.searchEngine = value
        }
        if let value = settings.searchEngineTemplate { prefs.searchEngineTemplate = value }
        if let value = settings.ignoreSensitiveContent {
            prefs.ignoreSensitiveContent = value
        }
        if let patterns = settings.ignoredContentPatterns {
            prefs.ignoredContentPatterns = Self.sanitizedIgnoredContentPatterns(patterns)
        }
        if let apps = settings.blacklistedApps {
            let current = Bundle.main.bundleIdentifier
            var seen = Set<String>()
            let cleaned = apps.filter {
                !$0.isEmpty && $0 != current && seen.insert($0).inserted
            }
            prefs.blacklistedApps = cleaned
        }
    }
}
