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
            let clamped = min(max(maxItems, 10), 200)
            if clamped != maxItems {
                maxItems = clamped
                return
            }
            AppSettings.maxItems = maxItems
        }
    }

    /// Incremented when language changes so SwiftUI re-reads L10n strings.
    @Published private(set) var localizationRevision: UInt = 0

    private init() {
        language = AppSettings.language
        theme = AppSettings.theme
        maxItems = AppSettings.maxItems
    }

    func bootstrap() {
        language = AppSettings.language
        theme = AppSettings.theme
        maxItems = AppSettings.maxItems
        theme.apply()
        localizationRevision &+= 1
    }
}
