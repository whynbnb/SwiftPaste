import Foundation
import AppKit
import Combine

@MainActor
final class AppPreferences: ObservableObject {
    static let shared = AppPreferences()

    @Published var language: AppLanguage {
        didSet {
            AppSettings.language = language
            // Bump revision so views depending on L10n refresh.
            localizationRevision &+= 1
        }
    }

    @Published var theme: AppTheme {
        didSet {
            AppSettings.theme = theme
            theme.apply()
        }
    }

    /// Maximum history entries; 0 means unlimited.
    @Published var maxItems: Int {
        didSet {
            let value = Self.normalizedLimit(maxItems)
            if value != maxItems {
                maxItems = value
                return
            }
            AppSettings.maxItems = maxItems
            // Trim existing history right away when the limit is lowered.
            ClipboardStore.shared.enforceItemLimit()
        }
    }

    @Published var autoCleanupEnabled: Bool {
        didSet {
            guard autoCleanupEnabled != oldValue else { return }
            AppSettings.autoCleanupEnabled = autoCleanupEnabled
            if autoCleanupEnabled {
                ClipboardStore.shared.runAutomaticCleanup()
            }
        }
    }

    @Published var autoCompactAfterCleanup: Bool {
        didSet { AppSettings.autoCompactAfterCleanup = autoCompactAfterCleanup }
    }

    @Published var autoBackupEnabled: Bool {
        didSet {
            guard autoBackupEnabled != oldValue else { return }
            AppSettings.autoBackupEnabled = autoBackupEnabled
            if autoBackupEnabled {
                AppSettings.autoBackupLastAttempt = nil
                Task { @MainActor in await BackupScheduler.shared.runIfDue() }
            }
        }
    }

    @Published var autoBackupDirectoryPath: String {
        didSet {
            guard autoBackupDirectoryPath != oldValue else { return }
            AppSettings.autoBackupDirectoryPath = autoBackupDirectoryPath
            if autoBackupEnabled {
                AppSettings.autoBackupLastAttempt = nil
                Task { @MainActor in await BackupScheduler.shared.runIfDue() }
            }
        }
    }

    @Published var autoBackupKeepCount: Int {
        didSet {
            let value = Self.normalizedKeepCount(autoBackupKeepCount)
            if value != autoBackupKeepCount {
                autoBackupKeepCount = value
                return
            }
            AppSettings.autoBackupKeepCount = value
        }
    }

    @Published var autoBackupIntervalHours: Int {
        didSet {
            let value = Self.normalizedInterval(autoBackupIntervalHours)
            if value != autoBackupIntervalHours {
                autoBackupIntervalHours = value
                return
            }
            AppSettings.autoBackupIntervalHours = value
            if autoBackupEnabled, value != oldValue {
                AppSettings.autoBackupLastAttempt = nil
                Task { @MainActor in await BackupScheduler.shared.runIfDue() }
            }
        }
    }

    /// Rolling age window for history cleanup. Always persisted; manual
    /// cleanup uses it even when automatic cleanup is off.
    @Published var cleanupAmount: Int {
        didSet {
            let value = Self.normalizedCleanupAmount(cleanupAmount, unit: cleanupUnit)
            if value != cleanupAmount {
                cleanupAmount = value
                return
            }
            guard cleanupAmount != oldValue else { return }
            AppSettings.cleanupAmount = cleanupAmount
            if autoCleanupEnabled {
                ClipboardStore.shared.runAutomaticCleanup()
            }
        }
    }

    @Published var cleanupUnit: CleanupUnit {
        didSet {
            AppSettings.cleanupUnit = cleanupUnit
            let value = Self.normalizedCleanupAmount(cleanupAmount, unit: cleanupUnit)
            if value != cleanupAmount {
                cleanupAmount = value
            }
            if autoCleanupEnabled, oldValue != cleanupUnit {
                ClipboardStore.shared.runAutomaticCleanup()
            }
        }
    }

    /// Maximum total storage in MB; 0 means no limit.
    @Published var storageLimitMB: Int {
        didSet {
            let value = Self.normalizedStorageLimitMB(storageLimitMB)
            if value != storageLimitMB {
                storageLimitMB = value
                return
            }
            AppSettings.storageLimitMB = storageLimitMB
        }
    }

    /// When true, exceeding the storage limit warns in the panel but doesn't
    /// remove history automatically. Off by default.
    @Published var storageLimitAutoCleanupDisabled: Bool {
        didSet {
            guard storageLimitAutoCleanupDisabled != oldValue else { return }
            AppSettings.storageLimitAutoCleanupDisabled = storageLimitAutoCleanupDisabled
            if !storageLimitAutoCleanupDisabled, AppSettings.storageLimitMB > 0 {
                Task { @MainActor in
                    _ = await ClipboardStore.shared.enforceStorageLimitIfNeeded()
                }
            }
        }
    }

    @Published var historyListLayout: HistoryListLayout {
        didSet { AppSettings.historyListLayout = historyListLayout }
    }

    @Published var favoritesEnabled: Bool {
        didSet { AppSettings.favoritesEnabled = favoritesEnabled }
    }

    @Published var hoverPreviewEnabled: Bool {
        didSet { AppSettings.hoverPreviewEnabled = hoverPreviewEnabled }
    }

    @Published var promoteOnCopy: Bool {
        didSet { AppSettings.promoteOnCopy = promoteOnCopy }
    }

    @Published var panelDensity: PanelDensity {
        didSet { AppSettings.panelDensity = panelDensity }
    }

    @Published var useCustomPanelSize: Bool {
        didSet { AppSettings.useCustomPanelSize = useCustomPanelSize }
    }

    @Published var panelWidth: Int {
        didSet {
            let value = Self.normalizedPanelWidth(panelWidth)
            if value != panelWidth {
                panelWidth = value
                return
            }
            AppSettings.panelWidth = value
        }
    }

    @Published var panelHeight: Int {
        didSet {
            let value = Self.normalizedPanelHeight(panelHeight)
            if value != panelHeight {
                panelHeight = value
                return
            }
            AppSettings.panelHeight = value
        }
    }

    /// Effective panel size in points, honoring the custom size when enabled.
    var resolvedPanelWidth: CGFloat {
        useCustomPanelSize ? CGFloat(panelWidth) : PanelMetrics.width
    }

    var resolvedPanelHeight: CGFloat {
        useCustomPanelSize ? CGFloat(panelHeight) : panelDensity.panelHeight
    }

    @Published var rowStyle: RowStyle {
        didSet { AppSettings.rowStyle = rowStyle }
    }

    @Published var imageThumbnailStrategy: ImageThumbnailStrategy {
        didSet { AppSettings.imageThumbnailStrategy = imageThumbnailStrategy }
    }

    @Published var menuBarIcon: MenuBarIcon {
        didSet { AppSettings.menuBarIcon = menuBarIcon }
    }

    @Published var searchEngine: SearchEngine {
        didSet { AppSettings.searchEngine = searchEngine }
    }

    @Published var searchEngineTemplate: String {
        didSet { AppSettings.searchEngineTemplate = searchEngineTemplate }
    }

    @Published var loggingEnabled: Bool {
        didSet {
            AppSettings.loggingEnabled = loggingEnabled
            AppLog.shared.setEnabled(loggingEnabled)
        }
    }

    @Published var ignoreConcealed: Bool {
        didSet { AppSettings.ignoreConcealed = ignoreConcealed }
    }

    @Published var clearClipboardOnSleep: Bool {
        didSet { AppSettings.clearClipboardOnSleep = clearClipboardOnSleep }
    }

    @Published var clearClipboardOnQuit: Bool {
        didSet { AppSettings.clearClipboardOnQuit = clearClipboardOnQuit }
    }

    @Published var lockPanel: Bool {
        didSet { AppSettings.lockPanel = lockPanel }
    }

    /// Minutes after a copy before the system clipboard is cleared (0 = off).
    @Published var clipboardClearMinutes: Int {
        didSet {
            AppSettings.clipboardClearMinutes = clipboardClearMinutes
            if clipboardClearMinutes != oldValue {
                ClipboardStore.shared.updateClipboardClearSchedule()
            }
        }
    }

    @Published var blacklistedApps: [String] {
        didSet { AppSettings.blacklistedApps = blacklistedApps }
    }

    @Published var ignoredContentPatterns: [String] {
        didSet { AppSettings.ignoredContentPatterns = ignoredContentPatterns }
    }

    @Published var ignoreSensitiveContent: Bool {
        didSet { AppSettings.ignoreSensitiveContent = ignoreSensitiveContent }
    }

    @Published var recordSourceApp: Bool {
        didSet { AppSettings.recordSourceApp = recordSourceApp }
    }

    @Published var searchEnabled: Bool {
        didSet { AppSettings.searchEnabled = searchEnabled }
    }

    /// Recent history search queries, newest first. Not part of settings export.
    @Published var recentSearches: [String] {
        didSet { AppSettings.recentSearches = recentSearches }
    }

    /// Global shortcut; persisted and re-registered on change.
    @Published var hotkey: Hotkey {
        didSet {
            AppSettings.hotkeyKeyCode = Int(hotkey.keyCode)
            AppSettings.hotkeyModifiers = hotkey.modifiers
            HotkeyManager.shared.applyFromSettings()
        }
    }

    /// System login-item status; only meaningful in the bundled Xcode build.
    @Published private(set) var launchAtLogin: LaunchAtLogin.Status = .unavailable

    /// Preset history limits selectable in settings.
    static let maxItemOptions: [Int] = [20, 50, 100, 150, 200, 500, 1000, 2000, 5000, 10000]
    /// Sentinel tag for the custom-limit picker item.
    static let customLimitTag = -1
    /// Value stored for a truly unlimited history.
    static let unlimitedLimit = 0
    /// Bounds for a user-entered custom limit.
    static let customLimitRange = 1...1_000_000
    /// Ask for confirmation before trimming more than this many items.
    static let trimConfirmationThreshold = 50
    /// Presets for auto-backup retention.
    static let autoBackupKeepOptions = AppSettings.autoBackupKeepOptions
    static let autoBackupIntervalOptions = AppSettings.autoBackupIntervalOptions

    static func normalizedKeepCount(_ value: Int) -> Int {
        autoBackupKeepOptions.contains(value) ? value : 5
    }

    static func normalizedInterval(_ value: Int) -> Int {
        autoBackupIntervalOptions.contains(value) ? value : 24
    }

    static func autoBackupIntervalLabel(_ hours: Int) -> String {
        switch hours {
        case 24: return L10n.t("auto_backup.interval.daily")
        case 168: return L10n.t("auto_backup.interval.weekly")
        default: return L10n.format("auto_backup.interval.hours", hours)
        }
    }

    /// Incremented when language changes so SwiftUI re-reads L10n strings.
    @Published private(set) var localizationRevision: UInt = 0

    private init() {
        language = AppSettings.language
        theme = AppSettings.theme
        maxItems = Self.normalizedLimit(AppSettings.maxItems)
        autoCleanupEnabled = AppSettings.autoCleanupEnabled
        autoCompactAfterCleanup = AppSettings.autoCompactAfterCleanup
        autoBackupEnabled = AppSettings.autoBackupEnabled
        autoBackupDirectoryPath = AppSettings.autoBackupDirectoryPath ?? ""
        autoBackupKeepCount = Self.normalizedKeepCount(AppSettings.autoBackupKeepCount)
        autoBackupIntervalHours = Self.normalizedInterval(AppSettings.autoBackupIntervalHours)
        let loadedUnit = AppSettings.cleanupUnit
        cleanupUnit = loadedUnit
        cleanupAmount = Self.normalizedCleanupAmount(
            AppSettings.cleanupAmount,
            unit: loadedUnit
        )
        storageLimitMB = Self.normalizedStorageLimitMB(AppSettings.storageLimitMB)
        storageLimitAutoCleanupDisabled = AppSettings.storageLimitAutoCleanupDisabled
        historyListLayout = AppSettings.historyListLayout
        favoritesEnabled = AppSettings.favoritesEnabled
        hoverPreviewEnabled = AppSettings.hoverPreviewEnabled
        promoteOnCopy = AppSettings.promoteOnCopy
        panelDensity = AppSettings.panelDensity
        useCustomPanelSize = AppSettings.useCustomPanelSize
        panelWidth = Self.normalizedPanelWidth(AppSettings.panelWidth)
        panelHeight = Self.normalizedPanelHeight(AppSettings.panelHeight)
        rowStyle = AppSettings.rowStyle
        imageThumbnailStrategy = AppSettings.imageThumbnailStrategy
        menuBarIcon = AppSettings.menuBarIcon
        searchEngine = AppSettings.searchEngine
        searchEngineTemplate = AppSettings.searchEngineTemplate
        launchAtLogin = LaunchAtLogin.status
        loggingEnabled = AppSettings.loggingEnabled
        ignoreConcealed = AppSettings.ignoreConcealed
        clearClipboardOnSleep = AppSettings.clearClipboardOnSleep
        clearClipboardOnQuit = AppSettings.clearClipboardOnQuit
        lockPanel = AppSettings.lockPanel
        clipboardClearMinutes = AppSettings.clipboardClearMinutes
        blacklistedApps = AppSettings.blacklistedApps
        ignoredContentPatterns = AppSettings.ignoredContentPatterns
        ignoreSensitiveContent = AppSettings.ignoreSensitiveContent
        recordSourceApp = AppSettings.recordSourceApp
        searchEnabled = AppSettings.searchEnabled
        recentSearches = AppSettings.normalizedRecentSearches(AppSettings.recentSearches)
        hotkey = Hotkey(keyCode: UInt32(AppSettings.hotkeyKeyCode), modifiers: AppSettings.hotkeyModifiers)
    }

    func bootstrap() {
        language = AppSettings.language
        theme = AppSettings.theme
        maxItems = Self.normalizedLimit(AppSettings.maxItems)
        autoCleanupEnabled = AppSettings.autoCleanupEnabled
        autoCompactAfterCleanup = AppSettings.autoCompactAfterCleanup
        autoBackupEnabled = AppSettings.autoBackupEnabled
        autoBackupDirectoryPath = AppSettings.autoBackupDirectoryPath ?? ""
        autoBackupKeepCount = Self.normalizedKeepCount(AppSettings.autoBackupKeepCount)
        autoBackupIntervalHours = Self.normalizedInterval(AppSettings.autoBackupIntervalHours)
        let loadedUnit = AppSettings.cleanupUnit
        cleanupUnit = loadedUnit
        cleanupAmount = Self.normalizedCleanupAmount(
            AppSettings.cleanupAmount,
            unit: loadedUnit
        )
        storageLimitMB = Self.normalizedStorageLimitMB(AppSettings.storageLimitMB)
        storageLimitAutoCleanupDisabled = AppSettings.storageLimitAutoCleanupDisabled
        historyListLayout = AppSettings.historyListLayout
        favoritesEnabled = AppSettings.favoritesEnabled
        hoverPreviewEnabled = AppSettings.hoverPreviewEnabled
        promoteOnCopy = AppSettings.promoteOnCopy
        panelDensity = AppSettings.panelDensity
        useCustomPanelSize = AppSettings.useCustomPanelSize
        panelWidth = Self.normalizedPanelWidth(AppSettings.panelWidth)
        panelHeight = Self.normalizedPanelHeight(AppSettings.panelHeight)
        rowStyle = AppSettings.rowStyle
        imageThumbnailStrategy = AppSettings.imageThumbnailStrategy
        menuBarIcon = AppSettings.menuBarIcon
        searchEngine = AppSettings.searchEngine
        searchEngineTemplate = AppSettings.searchEngineTemplate
        launchAtLogin = LaunchAtLogin.status
        loggingEnabled = AppSettings.loggingEnabled
        ignoreConcealed = AppSettings.ignoreConcealed
        clearClipboardOnSleep = AppSettings.clearClipboardOnSleep
        clearClipboardOnQuit = AppSettings.clearClipboardOnQuit
        lockPanel = AppSettings.lockPanel
        clipboardClearMinutes = AppSettings.clipboardClearMinutes
        blacklistedApps = AppSettings.blacklistedApps
        ignoredContentPatterns = AppSettings.ignoredContentPatterns
        ignoreSensitiveContent = AppSettings.ignoreSensitiveContent
        recordSourceApp = AppSettings.recordSourceApp
        searchEnabled = AppSettings.searchEnabled
        recentSearches = AppSettings.normalizedRecentSearches(AppSettings.recentSearches)
        hotkey = Hotkey(keyCode: UInt32(AppSettings.hotkeyKeyCode), modifiers: AppSettings.hotkeyModifiers)
        AppLog.shared.setEnabled(loggingEnabled)
        theme.apply()
        localizationRevision &+= 1
    }

    /// Toggles launch-at-login and re-reads the resulting system status.
    func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLogin = LaunchAtLogin.setEnabled(enabled)
    }

    func addIgnoredContentPattern(_ pattern: String) {
        let value = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ContentPrivacyFilter.validates(pattern: value),
              !ignoredContentPatterns.contains(value) else { return }
        ignoredContentPatterns.append(value)
    }

    func removeIgnoredContentPattern(_ pattern: String) {
        ignoredContentPatterns.removeAll { $0 == pattern }
    }

    func addBlacklistedApp(_ bundleID: String) {
        guard !bundleID.isEmpty,
              bundleID != Bundle.main.bundleIdentifier,
              !blacklistedApps.contains(bundleID) else { return }
        blacklistedApps.append(bundleID)
    }

    func removeBlacklistedApp(_ bundleID: String) {
        blacklistedApps.removeAll { $0 == bundleID }
    }

    func recordRecentSearch(_ query: String) {
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        var values = recentSearches
        values.removeAll { $0.caseInsensitiveCompare(value) == .orderedSame }
        values.insert(value, at: 0)
        recentSearches = AppSettings.normalizedRecentSearches(values)
    }

    func clearRecentSearches() {
        recentSearches = []
    }

    static func normalizedPanelWidth(_ value: Int) -> Int {
        Int(PanelMetrics.clampedWidth(CGFloat(value)))
    }

    static func normalizedPanelHeight(_ value: Int) -> Int {
        Int(PanelMetrics.clampedHeight(CGFloat(value)))
    }

    static func normalizedLimit(_ value: Int) -> Int {
        if value == unlimitedLimit { return unlimitedLimit }
        guard value > 0 else { return 1000 }
        return min(value, customLimitRange.upperBound)
    }

    static func normalizedCleanupAmount(_ value: Int, unit: CleanupUnit) -> Int {
        min(max(value, 1), unit.maxAmount)
    }

    static let storageLimitOptionsMB = AppSettings.storageLimitOptionsMB
    static let customStorageLimitTag = -2
    static func normalizedStorageLimitMB(_ value: Int) -> Int {
        guard value > 0 else { return 0 }
        return min(value, AppSettings.storageLimitMaxMB)
    }

    static func limitLabel(_ value: Int) -> String {
        value == unlimitedLimit
            ? L10n.t("settings.max_items_unlimited")
            : L10n.format("settings.max_items_value", value)
    }
}
