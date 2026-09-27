import Foundation

#if !SWIFT_PACKAGE
import ServiceManagement
#endif

/// Launch at login backed by `SMAppService`.
///
/// This requires a bundled app, so it is compiled in only for the Xcode build.
/// The SwiftPM executable has no app bundle, and the feature reports `.unavailable`.
enum LaunchAtLogin {
    enum Status: Equatable {
        case enabled
        case requiresApproval
        case disabled
        case unavailable

        /// Whether the UI switch should read as "on".
        var isOn: Bool { self == .enabled || self == .requiresApproval }
    }

    /// Whether the running build can manage a login item at all.
    static var isSupported: Bool {
        #if SWIFT_PACKAGE
        return false
        #else
        return true
        #endif
    }

    static var status: Status {
        #if SWIFT_PACKAGE
        return .unavailable
        #else
        switch SMAppService.mainApp.status {
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        case .notRegistered, .notFound: return .disabled
        @unknown default: return .disabled
        }
        #endif
    }

    /// Registers or unregisters the main app as a login item and returns the
    /// resulting system status.
    @discardableResult
    static func setEnabled(_ enabled: Bool) -> Status {
        #if SWIFT_PACKAGE
        return .unavailable
        #else
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            NSLog("SwiftPaste: launch at login update failed: \(error.localizedDescription)")
        }
        return status
        #endif
    }
}
