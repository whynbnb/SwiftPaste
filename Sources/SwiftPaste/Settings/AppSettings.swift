import Foundation
import AppKit

enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case zhHans
    case en

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return L10n.t("lang.system")
        case .zhHans: return "简体中文"
        case .en: return "English"
        }
    }

    /// Resolved language code used for string lookup.
    var resolvedCode: String {
        switch self {
        case .zhHans: return "zh-Hans"
        case .en: return "en"
        case .system:
            let preferred = Locale.preferredLanguages.first ?? "en"
            if preferred.hasPrefix("zh") { return "zh-Hans" }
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
        static let hotkeyEnabled = "hotkeyEnabled"
        static let favoritesEnabled = "favoritesEnabled"
        static let maxItems = "maxItems"
        static let largeTextThreshold = "largeTextThreshold"
        static let language = "appLanguage"
        static let theme = "appTheme"
        static let panelDensity = "panelDensity"
        static let rowStyle = "rowStyle"
    }

    static var recordingEnabled: Bool {
        get {
            if defaults.object(forKey: Key.recordingEnabled) == nil { return true }
            return defaults.bool(forKey: Key.recordingEnabled)
        }
        set { defaults.set(newValue, forKey: Key.recordingEnabled) }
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

    static var maxItems: Int {
        get {
            let v = defaults.integer(forKey: Key.maxItems)
            return v > 0 ? v : 50
        }
        set { defaults.set(newValue, forKey: Key.maxItems) }
    }

    static var largeTextThreshold: Int {
        get {
            let v = defaults.integer(forKey: Key.largeTextThreshold)
            return v > 0 ? v : 256
        }
        set { defaults.set(newValue, forKey: Key.largeTextThreshold) }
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

    static var rowStyle: RowStyle {
        get {
            guard let raw = defaults.string(forKey: Key.rowStyle),
                  let value = RowStyle(rawValue: raw) else { return .detailed }
            return value
        }
        set { defaults.set(newValue.rawValue, forKey: Key.rowStyle) }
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
