import Foundation

enum AppSettings {
    private static let defaults = UserDefaults.standard

    private enum Key {
        static let recordingEnabled = "recordingEnabled"
        static let hotkeyEnabled = "hotkeyEnabled"
        static let maxItems = "maxItems"
        static let largeTextThreshold = "largeTextThreshold"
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

    /// Keep history short to cap memory + disk.
    static var maxItems: Int {
        get {
            let v = defaults.integer(forKey: Key.maxItems)
            return v > 0 ? v : 50
        }
        set { defaults.set(newValue, forKey: Key.maxItems) }
    }

    /// Text longer than this is never kept in RAM (only on disk).
    static var largeTextThreshold: Int {
        get {
            let v = defaults.integer(forKey: Key.largeTextThreshold)
            return v > 0 ? v : 256
        }
        set { defaults.set(newValue, forKey: Key.largeTextThreshold) }
    }
}
