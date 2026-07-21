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
        }
    }

    /// Preset history limits selectable in settings.
    static let maxItemOptions: [Int] = [20, 50, 100, 150, 200]

    /// Incremented when language changes so SwiftUI re-reads L10n strings.
    @Published private(set) var localizationRevision: UInt = 0

    private init() {
        language = AppSettings.language
        theme = AppSettings.theme
        maxItems = Self.nearestOption(AppSettings.maxItems)
    }

    func bootstrap() {
        language = AppSettings.language
        theme = AppSettings.theme
        maxItems = Self.nearestOption(AppSettings.maxItems)
        theme.apply()
        localizationRevision &+= 1
    }

    static func nearestOption(_ value: Int) -> Int {
        maxItemOptions.min(by: { abs($0 - value) < abs($1 - value) }) ?? 50
    }
}
