import AppIntents
import Foundation

/// Shortcuts / Siri integration: copy the newest clip back to the clipboard and
/// return its preview. Clipboard writing happens on the main actor.
struct CopyLatestClipIntent: AppIntent {
    static let title: LocalizedStringResource = "Copy Latest Clip"
    static let description = IntentDescription(
        "Copies the newest SwiftPaste history item back to the clipboard."
    )
    static let openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let value: String = await MainActor.run {
            guard let item = ClipboardStore.shared.items.first else { return "" }
            _ = ClipboardStore.shared.paste(item)
            return item.preview
        }
        return .result(value: value)
    }
}

/// Search recent history previews and return matching previews joined by
/// newlines. Useful in Shortcuts automations without opening the panel.
struct SearchClipsIntent: AppIntent {
    static let title: LocalizedStringResource = "Search Clip History"
    static let description = IntentDescription(
        "Searches recent SwiftPaste history previews and returns matching lines."
    )
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Query")
    var query: String

    init() {}

    init(query: String) {
        self.query = query
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let value: String = await MainActor.run {
            guard !q.isEmpty else { return "" }
            return ClipboardStore.shared.items
                .filter { $0.preview.localizedCaseInsensitiveContains(q) }
                .prefix(20)
                .map(\.preview)
                .joined(separator: "\n")
        }
        return .result(value: value)
    }
}
