import Foundation
import AppKit
import Carbon

enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case zhHans
    case zhHant
    case ja
    case en

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return L10n.t("lang.system")
        case .zhHans: return "简体中文"
        case .zhHant: return "繁體中文"
        case .ja: return "日本語"
        case .en: return "English"
        }
    }

    /// Resolved language code used for string lookup.
    var resolvedCode: String {
        switch self {
        case .zhHans: return "zh-Hans"
        case .zhHant: return "zh-Hant"
        case .ja: return "ja"
        case .en: return "en"
        case .system:
            let preferred = Locale.preferredLanguages.first ?? "en"
            let lower = preferred.lowercased()
            if lower.hasPrefix("ja") { return "ja" }
            if lower.hasPrefix("zh-hant") || lower.hasPrefix("zh-tw")
                || lower.hasPrefix("zh-hk") || lower.hasPrefix("zh-mo") {
                return "zh-Hant"
            }
            if lower.hasPrefix("zh") { return "zh-Hans" }
            return "en"
        }
    }
}

enum AppTheme: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return L10n.t("theme.system")
        case .light: return L10n.t("theme.light")
        case .dark: return L10n.t("theme.dark")
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    @MainActor
    func apply() {
        NSApp.appearance = nsAppearance
    }
}

enum AppSettings {
    // UserDefaults is thread-safe; mark as such for strict concurrency.
    nonisolated(unsafe) private static let defaults = UserDefaults.standard

    private enum Key {
        static let recordingEnabled = "recordingEnabled"
        static let recordingPauseUntil = "recordingPauseUntil"
        static let clipboardClearMinutes = "clipboardClearMinutes"
        static let hotkeyEnabled = "hotkeyEnabled"
        static let favoritesEnabled = "favoritesEnabled"
        static let hoverPreviewEnabled = "hoverPreviewEnabled"
        static let promoteOnCopy = "promoteOnCopy"
        static let maxItems = "maxItems"
        static let maxItemsMigration = "maxItemsDefault1000"
        static let autoCleanupEnabled = "autoCleanupEnabled"
        static let autoCompactAfterCleanup = "autoCompactAfterCleanup"
        static let autoBackupEnabled = "autoBackupEnabled"
        static let autoBackupDirectoryPath = "autoBackupDirectoryPath"
        static let autoBackupKeepCount = "autoBackupKeepCount"
        static let autoBackupIntervalHours = "autoBackupIntervalHours"
        static let autoBackupLastAttempt = "autoBackupLastAttempt"
        static let autoBackupLastBackup = "autoBackupLastBackup"
        static let cleanupAmount = "cleanupAmount"
        static let cleanupUnit = "cleanupUnit"
        static let storageLimitMB = "storageLimitMB"
        static let storageLimitAutoCleanupDisabled = "storageLimitAutoCleanupDisabled"
        static let historyListLayout = "historyListLayout"
        static let language = "appLanguage"
        static let theme = "appTheme"
        static let panelDensity = "panelDensity"
        static let useCustomPanelSize = "useCustomPanelSize"
        static let panelWidth = "panelWidth"
        static let panelHeight = "panelHeight"
        static let rowStyle = "rowStyle"
        static let imageThumbnailStrategy = "imageThumbnailStrategy"
        static let menuBarIcon = "menuBarIcon"
        static let searchEngine = "searchEngine"
        static let searchEngineTemplate = "searchEngineTemplate"
        static let loggingEnabled = "loggingEnabled"
        static let ignoreConcealed = "ignoreConcealed"
        static let clearClipboardOnSleep = "clearClipboardOnSleep"
        static let clearClipboardOnQuit = "clearClipboardOnQuit"
        static let lockPanel = "lockPanel"
        static let blacklistedApps = "blacklistedApps"
        static let ignoredContentPatterns = "ignoredContentPatterns"
        static let ignoreSensitiveContent = "ignoreSensitiveContent"
        static let recordSourceApp = "recordSourceApp"
        static let searchEnabled = "searchEnabled"
        static let recentSearches = "recentSearches"
        static let hotkeyKeyCode = "hotkeyKeyCode"
        static let hotkeyModifiers = "hotkeyModifiers"
    }

    static var recordingEnabled: Bool {
        get {
            if defaults.object(forKey: Key.recordingEnabled) == nil { return true }
            return defaults.bool(forKey: Key.recordingEnabled)
        }
        set { defaults.set(newValue, forKey: Key.recordingEnabled) }
    }

    /// Wall-clock deadline for a timed recording pause, when one is active.
    static var recordingPauseUntil: Date? {
        get { defaults.object(forKey: Key.recordingPauseUntil) as? Date }
        set { defaults.set(newValue, forKey: Key.recordingPauseUntil) }
    }

    /// Minutes after a copy before the system clipboard is cleared; 0 = off.
    static let clipboardClearOptions = [1, 5, 15, 30]
    static var clipboardClearMinutes: Int {
        get {
            let value = defaults.integer(forKey: Key.clipboardClearMinutes)
            return clipboardClearOptions.contains(value) ? value : 0
        }
        set { defaults.set(newValue, forKey: Key.clipboardClearMinutes) }
    }

    static var hotkeyEnabled: Bool {
        get {
            if defaults.object(forKey: Key.hotkeyEnabled) == nil { return true }
            return defaults.bool(forKey: Key.hotkeyEnabled)
        }
        set { defaults.set(newValue, forKey: Key.hotkeyEnabled) }
    }

    static var favoritesEnabled: Bool {
        get {
            if defaults.object(forKey: Key.favoritesEnabled) == nil { return true }
            return defaults.bool(forKey: Key.favoritesEnabled)
        }
        set { defaults.set(newValue, forKey: Key.favoritesEnabled) }
    }

    static var hoverPreviewEnabled: Bool {
        get {
            if defaults.object(forKey: Key.hoverPreviewEnabled) == nil { return true }
            return defaults.bool(forKey: Key.hoverPreviewEnabled)
        }
        set { defaults.set(newValue, forKey: Key.hoverPreviewEnabled) }
    }

    /// Move an existing history entry to the top when its content is copied again.
    static var promoteOnCopy: Bool {
        get {
            if defaults.object(forKey: Key.promoteOnCopy) == nil { return true }
            return defaults.bool(forKey: Key.promoteOnCopy)
        }
        set { defaults.set(newValue, forKey: Key.promoteOnCopy) }
    }

    /// Maximum history entries; 0 means unlimited.
    static var maxItems: Int {
        get {
            // Existing builds persisted the old default (50) on launch. Bump
            // that implicit default to 1000 once, while leaving custom limits
            // and Unlimited untouched.
            if !defaults.bool(forKey: Key.maxItemsMigration) {
                defaults.set(true, forKey: Key.maxItemsMigration)
                let stored = defaults.object(forKey: Key.maxItems) as? NSNumber
                if stored == nil || stored?.intValue == 50 {
                    defaults.set(1000, forKey: Key.maxItems)
                    return 1000
                }
            }
            guard defaults.object(forKey: Key.maxItems) != nil else { return 1000 }
            let v = defaults.integer(forKey: Key.maxItems)
            return v >= 0 ? v : 1000
        }
        set { defaults.set(newValue, forKey: Key.maxItems) }
    }

    /// Marks the one-time default migration as done so an explicitly imported
    /// value of 50 is preserved.
    static func markMaxItemsMigrationComplete() {
        defaults.set(true, forKey: Key.maxItemsMigration)
    }

    /// Whether history older than the configured age is removed automatically.
    static var autoCleanupEnabled: Bool {
        get { defaults.bool(forKey: Key.autoCleanupEnabled) }
        set { defaults.set(newValue, forKey: Key.autoCleanupEnabled) }
    }

    /// Run database compaction after a cleanup that actually removed items.
    static var autoCompactAfterCleanup: Bool {
        get { defaults.bool(forKey: Key.autoCompactAfterCleanup) }
        set { defaults.set(newValue, forKey: Key.autoCompactAfterCleanup) }
    }

    /// Daily automatic full backup settings (off by default).
    static var autoBackupEnabled: Bool {
        get { defaults.bool(forKey: Key.autoBackupEnabled) }
        set { defaults.set(newValue, forKey: Key.autoBackupEnabled) }
    }

    static var autoBackupDirectoryPath: String? {
        get { defaults.string(forKey: Key.autoBackupDirectoryPath) }
        set { defaults.set(newValue, forKey: Key.autoBackupDirectoryPath) }
    }

    static let autoBackupKeepOptions = [3, 5, 10, 20, 30]
    static let autoBackupIntervalOptions = [6, 12, 24, 72, 168]

    static var autoBackupKeepCount: Int {
        get {
            let value = defaults.integer(forKey: Key.autoBackupKeepCount)
            return autoBackupKeepOptions.contains(value) ? value : 5
        }
        set { defaults.set(newValue, forKey: Key.autoBackupKeepCount) }
    }

    static var autoBackupIntervalHours: Int {
        get {
            let value = defaults.integer(forKey: Key.autoBackupIntervalHours)
            return autoBackupIntervalOptions.contains(value) ? value : 24
        }
        set { defaults.set(newValue, forKey: Key.autoBackupIntervalHours) }
    }

    static var autoBackupLastAttempt: Date? {
        get { defaults.object(forKey: Key.autoBackupLastAttempt) as? Date }
        set { defaults.set(newValue, forKey: Key.autoBackupLastAttempt) }
    }

    static var autoBackupLastBackup: Date? {
        get { defaults.object(forKey: Key.autoBackupLastBackup) as? Date }
        set { defaults.set(newValue, forKey: Key.autoBackupLastBackup) }
    }

    /// Rolling retention amount paired with `cleanupUnit`; defaults to 1 year.
    static var cleanupAmount: Int {
        get {
            let value = defaults.integer(forKey: Key.cleanupAmount)
            return value > 0 ? value : 1
        }
        set { defaults.set(newValue, forKey: Key.cleanupAmount) }
    }

    static var cleanupUnit: CleanupUnit {
        get {
            guard let raw = defaults.string(forKey: Key.cleanupUnit),
                  let value = CleanupUnit(rawValue: raw) else { return .years }
            return value
        }
        set { defaults.set(newValue.rawValue, forKey: Key.cleanupUnit) }
    }

    /// Maximum total storage in MB; 0 means no limit.
    static let storageLimitOptionsMB = [100, 250, 500, 1024, 2048, 5120]
    static let storageLimitMaxMB = 102_400
    static var storageLimitMB: Int {
        get {
            let value = defaults.integer(forKey: Key.storageLimitMB)
            guard value > 0 else { return 0 }
            return min(value, storageLimitMaxMB)
        }
        set { defaults.set(newValue, forKey: Key.storageLimitMB) }
    }

    /// When true, exceeding the storage limit only warns in the panel instead
    /// of removing oldest history automatically. Off by default.
    static var storageLimitAutoCleanupDisabled: Bool {
        get { defaults.bool(forKey: Key.storageLimitAutoCleanupDisabled) }
        set { defaults.set(newValue, forKey: Key.storageLimitAutoCleanupDisabled) }
    }

    static var historyListLayout: HistoryListLayout {
        get {
            guard let raw = defaults.string(forKey: Key.historyListLayout),
                  let value = HistoryListLayout(rawValue: raw) else { return .paged }
            return value
        }
        set { defaults.set(newValue.rawValue, forKey: Key.historyListLayout) }
    }

    static var language: AppLanguage {
        get {
            guard let raw = defaults.string(forKey: Key.language),
                  let value = AppLanguage(rawValue: raw) else { return .system }
            return value
        }
        set { defaults.set(newValue.rawValue, forKey: Key.language) }
    }

    static var theme: AppTheme {
        get {
            guard let raw = defaults.string(forKey: Key.theme),
                  let value = AppTheme(rawValue: raw) else { return .system }
            return value
        }
        set { defaults.set(newValue.rawValue, forKey: Key.theme) }
    }

    static var panelDensity: PanelDensity {
        get {
            guard let raw = defaults.string(forKey: Key.panelDensity),
                  let value = PanelDensity(rawValue: raw) else { return .compact }
            return value
        }
        set { defaults.set(newValue.rawValue, forKey: Key.panelDensity) }
    }

    static var useCustomPanelSize: Bool {
        get { defaults.bool(forKey: Key.useCustomPanelSize) }
        set { defaults.set(newValue, forKey: Key.useCustomPanelSize) }
    }

    /// Custom panel dimensions in points; normalized by AppPreferences.
    static var panelWidth: Int {
        get {
            let value = defaults.integer(forKey: Key.panelWidth)
            return value > 0 ? value : Int(PanelMetrics.width)
        }
        set { defaults.set(newValue, forKey: Key.panelWidth) }
    }

    static var panelHeight: Int {
        get {
            let value = defaults.integer(forKey: Key.panelHeight)
            return value > 0 ? value : Int(PanelMetrics.defaultHeight)
        }
        set { defaults.set(newValue, forKey: Key.panelHeight) }
    }

    static var rowStyle: RowStyle {
        get {
            guard let raw = defaults.string(forKey: Key.rowStyle),
                  let value = RowStyle(rawValue: raw) else { return .detailed }
            return value
        }
        set { defaults.set(newValue.rawValue, forKey: Key.rowStyle) }
    }

    /// How image thumbnails fit the square row tile (resolution unchanged).
    static var imageThumbnailStrategy: ImageThumbnailStrategy {
        get {
            guard let raw = defaults.string(forKey: Key.imageThumbnailStrategy),
                  let value = ImageThumbnailStrategy(rawValue: raw) else { return .adaptive }
            return value
        }
        set { defaults.set(newValue.rawValue, forKey: Key.imageThumbnailStrategy) }
    }

    static var menuBarIcon: MenuBarIcon {
        get {
            guard let raw = defaults.string(forKey: Key.menuBarIcon),
                  let value = MenuBarIcon(rawValue: raw) else { return .clipboard }
            return value
        }
        set { defaults.set(newValue.rawValue, forKey: Key.menuBarIcon) }
    }

    static var searchEngine: SearchEngine {
        get {
            guard let raw = defaults.string(forKey: Key.searchEngine),
                  let value = SearchEngine(rawValue: raw) else { return .google }
            return value
        }
        set { defaults.set(newValue.rawValue, forKey: Key.searchEngine) }
    }

    static var searchEngineTemplate: String {
        get { defaults.string(forKey: Key.searchEngineTemplate) ?? "" }
        set { defaults.set(newValue, forKey: Key.searchEngineTemplate) }
    }

    static var loggingEnabled: Bool {
        get {
            if defaults.object(forKey: Key.loggingEnabled) == nil { return false }
            return defaults.bool(forKey: Key.loggingEnabled)
        }
        set { defaults.set(newValue, forKey: Key.loggingEnabled) }
    }

    /// Skip pasteboard items marked transient/concealed (e.g. passwords).
    /// Off by default: some apps mark ordinary content this way, so enabling it
    /// can make recording feel inconsistent with normal copy/paste.
    static var ignoreConcealed: Bool {
        get {
            if defaults.object(forKey: Key.ignoreConcealed) == nil { return false }
            return defaults.bool(forKey: Key.ignoreConcealed)
        }
        set { defaults.set(newValue, forKey: Key.ignoreConcealed) }
    }

    /// Clear the system clipboard when the Mac sleeps or the screen locks.
    static var clearClipboardOnSleep: Bool {
        get { defaults.bool(forKey: Key.clearClipboardOnSleep) }
        set { defaults.set(newValue, forKey: Key.clearClipboardOnSleep) }
    }

    /// Clear the system clipboard when SwiftPaste quits.
    static var clearClipboardOnQuit: Bool {
        get { defaults.bool(forKey: Key.clearClipboardOnQuit) }
        set { defaults.set(newValue, forKey: Key.clearClipboardOnQuit) }
    }

    /// Ask for Touch ID or the Mac password before showing the panel.
    static var lockPanel: Bool {
        get { defaults.bool(forKey: Key.lockPanel) }
        set { defaults.set(newValue, forKey: Key.lockPanel) }
    }

    /// Bundle identifiers whose copies are never recorded.
    static var blacklistedApps: [String] {
        get { defaults.stringArray(forKey: Key.blacklistedApps) ?? [] }
        set { defaults.set(newValue, forKey: Key.blacklistedApps) }
    }

    /// Regular expressions for text content that should never be recorded.
    static var ignoredContentPatterns: [String] {
        get { defaults.stringArray(forKey: Key.ignoredContentPatterns) ?? [] }
        set { defaults.set(newValue, forKey: Key.ignoredContentPatterns) }
    }

    /// Skip likely secrets/passwords/API keys when capturing text. Off by default.
    static var ignoreSensitiveContent: Bool {
        get { defaults.bool(forKey: Key.ignoreSensitiveContent) }
        set { defaults.set(newValue, forKey: Key.ignoreSensitiveContent) }
    }

    /// Record and show the app each clip came from.
    static var recordSourceApp: Bool {
        get {
            if defaults.object(forKey: Key.recordSourceApp) == nil { return true }
            return defaults.bool(forKey: Key.recordSourceApp)
        }
        set { defaults.set(newValue, forKey: Key.recordSourceApp) }
    }

    /// Show the in-panel search box that filters history by content.
    static var searchEnabled: Bool {
        get {
            if defaults.object(forKey: Key.searchEnabled) == nil { return true }
            return defaults.bool(forKey: Key.searchEnabled)
        }
        set { defaults.set(newValue, forKey: Key.searchEnabled) }
    }

    /// Most recent history searches, newest first.
    static let recentSearchLimit = 8
    static var recentSearches: [String] {
        get { defaults.stringArray(forKey: Key.recentSearches) ?? [] }
        set { defaults.set(newValue, forKey: Key.recentSearches) }
    }

    static func normalizedRecentSearches(_ values: [String], limit: Int = recentSearchLimit) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in values {
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            let key = value.lowercased()
            guard seen.insert(key).inserted else { continue }
            result.append(value)
            if result.count >= limit { break }
        }
        return result
    }

    /// Adds a search query to the front of the recents list (deduplicated,
    /// case-insensitively) and trims it to the maximum length.
    static func recordRecentSearch(_ query: String) {
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        var values = recentSearches
        values.removeAll { $0.caseInsensitiveCompare(value) == .orderedSame }
        values.insert(value, at: 0)
        recentSearches = normalizedRecentSearches(values)
    }

    static func clearRecentSearches() {
        defaults.removeObject(forKey: Key.recentSearches)
    }

    /// Default global shortcut: ⌘⇧C.
    static let defaultHotkeyKeyCode = 8
    static let defaultHotkeyModifiers = UInt32(cmdKey | shiftKey)

    static var hotkeyKeyCode: Int {
        get {
            if defaults.object(forKey: Key.hotkeyKeyCode) == nil { return defaultHotkeyKeyCode }
            return defaults.integer(forKey: Key.hotkeyKeyCode)
        }
        set { defaults.set(newValue, forKey: Key.hotkeyKeyCode) }
    }

    static var hotkeyModifiers: UInt32 {
        get {
            if defaults.object(forKey: Key.hotkeyModifiers) == nil { return defaultHotkeyModifiers }
            return UInt32(truncatingIfNeeded: defaults.integer(forKey: Key.hotkeyModifiers))
        }
        set { defaults.set(Int(newValue), forKey: Key.hotkeyModifiers) }
    }
}

/// Browser search engines offered when searching clipboard text, plus a
/// user-defined URL template.
enum SearchEngine: String, CaseIterable, Identifiable {
    case google
    case bing
    case duckduckgo
    case baidu
    case yandex
    case custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .google: return "Google"
        case .bing: return "Bing"
        case .duckduckgo: return "DuckDuckGo"
        case .baidu: return L10n.t("search_engine.baidu")
        case .yandex: return "Yandex"
        case .custom: return L10n.t("search_engine.custom")
        }
    }

    /// URL template with `%@` standing in for the encoded query.
    /// `custom` has no built-in template and uses the stored one instead.
    var template: String? {
        switch self {
        case .google: return "https://www.google.com/search?q=%@"
        case .bing: return "https://www.bing.com/search?q=%@"
        case .duckduckgo: return "https://duckduckgo.com/?q=%@"
        case .baidu: return "https://www.baidu.com/s?wd=%@"
        case .yandex: return "https://yandex.com/search/?text=%@"
        case .custom: return nil
        }
    }

    /// Builds the search URL for `query`, or nil when the template is unusable.
    static func url(for query: String, engine: SearchEngine, customTemplate: String) -> URL? {
        let template = (engine == .custom ? customTemplate : engine.template) ?? ""
        guard template.contains("%@") else { return nil }
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        return URL(string: template.replacingOccurrences(of: "%@", with: encoded))
    }
}

/// Preset icons users can choose for the menu bar status item.
enum MenuBarIcon: String, CaseIterable, Identifiable {
    case clipboard
    case clipboardList
    case clipboardBullets
    case stacked
    case copy
    case scissors
    case paperclip
    case tray

    var id: String { rawValue }

    /// SF Symbol drawn in the menu bar (rendered as a template image).
    var symbolName: String {
        switch self {
        case .clipboard: return "doc.on.clipboard"
        case .clipboardList: return "list.clipboard"
        case .clipboardBullets: return "list.bullet.clipboard"
        case .stacked: return "square.on.square"
        case .copy: return "doc.on.doc"
        case .scissors: return "scissors"
        case .paperclip: return "paperclip"
        case .tray: return "tray.full"
        }
    }

    var displayName: String {
        switch self {
        case .clipboard: return L10n.t("menubar_icon.clipboard")
        case .clipboardList: return L10n.t("menubar_icon.clipboard_list")
        case .clipboardBullets: return L10n.t("menubar_icon.clipboard_bullets")
        case .stacked: return L10n.t("menubar_icon.stacked")
        case .copy: return L10n.t("menubar_icon.copy")
        case .scissors: return L10n.t("menubar_icon.scissors")
        case .paperclip: return L10n.t("menubar_icon.paperclip")
        case .tray: return L10n.t("menubar_icon.tray")
        }
    }
}

/// How much detail each clipboard row shows.
enum RowStyle: String, CaseIterable, Identifiable {
    case detailed
    case compact
    case dense

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .detailed: return L10n.t("row_style.detailed")
        case .compact: return L10n.t("row_style.compact")
        case .dense: return L10n.t("row_style.dense")
        }
    }
}

/// How much of the list the panel shows at once.
enum PanelDensity: String, CaseIterable, Identifiable {
    case compact
    case regular
    case large

    var id: String { rawValue }

    /// Height of the panel for this density.
    var panelHeight: CGFloat {
        switch self {
        case .compact: return 500
        case .regular: return 620
        case .large: return 740
        }
    }

    var displayName: String {
        switch self {
        case .compact: return L10n.t("panel_size.compact")
        case .regular: return L10n.t("panel_size.regular")
        case .large: return L10n.t("panel_size.large")
        }
    }
}

/// How the history list is presented when it contains many entries.
/// How an image thumbnail sits inside the square row tile. The decoded
/// thumbnail resolution stays the same for every strategy.
enum ImageThumbnailStrategy: String, CaseIterable, Identifiable {
    case adaptive
    case fit
    case fill

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .adaptive: return L10n.t("image_thumbnail.adaptive")
        case .fit: return L10n.t("image_thumbnail.fit")
        case .fill: return L10n.t("image_thumbnail.fill")
        }
    }

    /// Resolves adaptive mode from the image aspect ratio: near-square images
    /// fill the tile, while wide or tall images (screenshots, phone captures)
    /// are shown whole so the layout stays recognizable.
    func resolved(aspectRatio: CGFloat) -> ImageThumbnailStrategy {
        guard self == .adaptive else { return self }
        guard aspectRatio > 0 else { return .fill }
        return (0.8...1.25).contains(aspectRatio) ? .fill : .fit
    }
}

/// Age-based cleanup granularity. Rules always use a rolling cutoff from the
/// current date, so crossing a calendar year never wipes the previous year.
enum CleanupUnit: String, CaseIterable, Identifiable {
    case months
    case years

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .months: return L10n.t("cleanup.unit.months")
        case .years: return L10n.t("cleanup.unit.years")
        }
    }

    var calendarComponent: Calendar.Component {
        switch self {
        case .months: return .month
        case .years: return .year
        }
    }

    var maxAmount: Int {
        switch self {
        case .months: return 600
        case .years: return 50
        }
    }
}

/// Computes the age cutoff for cleanup. The window is relative to `now`
/// (for example, "1 year" on 2027-01-01 keeps all of 2026 and only removes
/// items older than 2026-01-01), avoiding calendar-boundary data loss.
enum CleanupRetention {
    static func cutoff(
        now: Date,
        amount: Int,
        unit: CleanupUnit,
        calendar: Calendar = .current
    ) -> Date {
        let safeAmount = max(1, amount)
        if let date = calendar.date(
            byAdding: unit.calendarComponent,
            value: -safeAmount,
            to: now
        ) {
            return date
        }
        let fallbackDays = unit == .months ? 30 : 365
        return now.addingTimeInterval(-Double(safeAmount * fallbackDays) * 86_400)
    }
}

enum HistoryListLayout: String, CaseIterable, Identifiable {
    case paged
    case byDay
    case byMonth

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .paged: return L10n.t("history_layout.paged")
        case .byDay: return L10n.t("history_layout.byDay")
        case .byMonth: return L10n.t("history_layout.byMonth")
        }
    }
}
