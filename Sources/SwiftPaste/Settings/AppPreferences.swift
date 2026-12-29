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

    @Published var maxItems: Int {
        didSet {
            let value = Self.nearestOption(maxItems)
            if value != maxItems {
                maxItems = value
                return
            }
            AppSettings.maxItems = maxItems
            // Trim existing history right away when the limit is lowered.
            ClipboardStore.shared.enforceItemLimit()
        }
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

    @Published var rowStyle: RowStyle {
        didSet { AppSettings.rowStyle = rowStyle }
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

    @Published var recordSourceApp: Bool {
        didSet { AppSettings.recordSourceApp = recordSourceApp }
    }

    @Published var searchEnabled: Bool {
        didSet { AppSettings.searchEnabled = searchEnabled }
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
    static let maxItemOptions: [Int] = [20, 50, 100, 150, 200, 500, 1000]

    /// Incremented when language changes so SwiftUI re-reads L10n strings.
    @Published private(set) var localizationRevision: UInt = 0

    private init() {
        language = AppSettings.language
        theme = AppSettings.theme
        maxItems = Self.nearestOption(AppSettings.maxItems)
        favoritesEnabled = AppSettings.favoritesEnabled
        hoverPreviewEnabled = AppSettings.hoverPreviewEnabled
        promoteOnCopy = AppSettings.promoteOnCopy
        panelDensity = AppSettings.panelDensity
        rowStyle = AppSettings.rowStyle
        menuBarIcon = AppSettings.menuBarIcon
        searchEngine = AppSettings.searchEngine
        searchEngineTemplate = AppSettings.searchEngineTemplate
        launchAtLogin = LaunchAtLogin.status
        loggingEnabled = AppSettings.loggingEnabled
        ignoreConcealed = AppSettings.ignoreConcealed
        clipboardClearMinutes = AppSettings.clipboardClearMinutes
        blacklistedApps = AppSettings.blacklistedApps
        recordSourceApp = AppSettings.recordSourceApp
        searchEnabled = AppSettings.searchEnabled
        hotkey = Hotkey(keyCode: UInt32(AppSettings.hotkeyKeyCode), modifiers: AppSettings.hotkeyModifiers)
    }

    func bootstrap() {
        language = AppSettings.language
        theme = AppSettings.theme
        maxItems = Self.nearestOption(AppSettings.maxItems)
        favoritesEnabled = AppSettings.favoritesEnabled
        hoverPreviewEnabled = AppSettings.hoverPreviewEnabled
        promoteOnCopy = AppSettings.promoteOnCopy
        panelDensity = AppSettings.panelDensity
        rowStyle = AppSettings.rowStyle
        menuBarIcon = AppSettings.menuBarIcon
        searchEngine = AppSettings.searchEngine
        searchEngineTemplate = AppSettings.searchEngineTemplate
        launchAtLogin = LaunchAtLogin.status
        loggingEnabled = AppSettings.loggingEnabled
        ignoreConcealed = AppSettings.ignoreConcealed
        clipboardClearMinutes = AppSettings.clipboardClearMinutes
        blacklistedApps = AppSettings.blacklistedApps
        recordSourceApp = AppSettings.recordSourceApp
        searchEnabled = AppSettings.searchEnabled
        hotkey = Hotkey(keyCode: UInt32(AppSettings.hotkeyKeyCode), modifiers: AppSettings.hotkeyModifiers)
        AppLog.shared.setEnabled(loggingEnabled)
        theme.apply()
        localizationRevision &+= 1
    }

    /// Toggles launch-at-login and re-reads the resulting system status.
    func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLogin = LaunchAtLogin.setEnabled(enabled)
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

    static func nearestOption(_ value: Int) -> Int {
        maxItemOptions.min(by: { abs($0 - value) < abs($1 - value) }) ?? 50
    }
}
