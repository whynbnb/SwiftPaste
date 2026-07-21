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

    func apply() {
        NSApp.appearance = nsAppearance
    }
}

enum AppSettings {
    private static let defaults = UserDefaults.standard

    private enum Key {
        static let recordingEnabled = "recordingEnabled"
        static let hotkeyEnabled = "hotkeyEnabled"
        static let favoritesEnabled = "favoritesEnabled"
        static let maxItems = "maxItems"
        static let largeTextThreshold = "largeTextThreshold"
        static let language = "appLanguage"
        static let theme = "appTheme"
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
}
