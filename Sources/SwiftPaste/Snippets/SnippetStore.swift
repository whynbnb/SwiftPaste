import Foundation
import Combine

/// A user-saved reusable snippet: a reply, address, or template that can be
/// copied to the clipboard with one click.
struct Snippet: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var title: String
    var content: String
    var createdAt: Date
    var updatedAt: Date
    /// Optional folder/group name for organizing snippets.
    var group: String? = nil
    /// Optional free-form tags.
    var tags: [String]? = nil
    /// Optional global shortcut that copies this snippet.
    var hotkey: Hotkey? = nil

    init(
        id: UUID,
        title: String,
        content: String,
        createdAt: Date,
        updatedAt: Date,
        group: String? = nil,
        tags: [String]? = nil,
        hotkey: Hotkey? = nil
    ) {
        self.id = id
        self.title = title
        self.content = content
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.group = group
        self.tags = tags
        self.hotkey = hotkey
    }

    var normalizedGroup: String? {
        let value = group?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? nil : value
    }

    var tagList: [String] {
        tags ?? []
    }

    /// Splits a comma/ideographic-comma separated tag field into normalized,
    /// deduplicated tags.
    static func parseTags(_ raw: String) -> [String] {
        let separators = CharacterSet(charactersIn: ",，")
        var seen = Set<String>()
        var result: [String] = []
        for part in raw.components(separatedBy: separators) {
            let value = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            guard seen.insert(value.lowercased()).inserted else { continue }
            result.append(value)
        }
        return result
    }

    /// Title shown in the list; falls back to the first non-empty content line.
    var displayTitle: String {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTitle.isEmpty { return trimmedTitle }
        // Only the head is needed; snippets can be long templates, and rows
        // re-render often.
        let firstLine = content.prefix(400)
            .split(whereSeparator: { $0.isNewline })
            .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard let firstLine else { return "" }
        return String(firstLine.prefix(60))
    }

    /// Short two-line preview of the body. When the name is empty, the first
    /// non-empty line becomes the title, so skip it here to avoid repeating it.
    var preview: String {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = content.prefix(600)
            .split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline })
        let start: Int
        if trimmedTitle.isEmpty {
            guard let index = lines.firstIndex(where: {
                !$0.trimmingCharacters(in: .whitespaces).isEmpty
            }) else { return "" }
            start = index + 1
        } else {
            start = 0
        }
        guard start < lines.count else { return "" }
        return lines[start...]
            .prefix(4)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Expands lightweight placeholders in snippet bodies at copy time. Kept
/// separate from the store so it can be unit-tested and only runs on copy.
enum SnippetTemplate {
    static func expand(_ text: String, now: Date = Date(), clipboard: String? = nil) -> String {
        guard text.contains("{") else { return text }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        var result = text
        if result.contains("{date}") {
            formatter.dateFormat = "yyyy-MM-dd"
            result = result.replacingOccurrences(of: "{date}", with: formatter.string(from: now))
        }
        if result.contains("{time}") {
            formatter.dateFormat = "HH:mm"
            result = result.replacingOccurrences(of: "{time}", with: formatter.string(from: now))
        }
        if result.contains("{datetime}") {
            formatter.dateFormat = "yyyy-MM-dd HH:mm"
            result = result.replacingOccurrences(
                of: "{datetime}",
                with: formatter.string(from: now)
            )
        }
        if result.contains("{year}") {
            formatter.dateFormat = "yyyy"
            result = result.replacingOccurrences(of: "{year}", with: formatter.string(from: now))
        }
        if result.contains("{month}") {
            formatter.dateFormat = "MM"
            result = result.replacingOccurrences(of: "{month}", with: formatter.string(from: now))
        }
        if result.contains("{day}") {
            formatter.dateFormat = "dd"
            result = result.replacingOccurrences(of: "{day}", with: formatter.string(from: now))
        }
        if result.contains("{weekday}") {
            let weekdayFormatter = DateFormatter()
            weekdayFormatter.locale = .current
            weekdayFormatter.timeZone = .current
            weekdayFormatter.setLocalizedDateFormatFromTemplate("EEE")
            result = result.replacingOccurrences(
                of: "{weekday}",
                with: weekdayFormatter.string(from: now)
            )
        }
        if result.contains("{timestamp}") {
            result = result.replacingOccurrences(
                of: "{timestamp}",
                with: String(Int(now.timeIntervalSince1970))
            )
        }
        // Expand clipboard content last so placeholders appearing inside the
        // clipboard text are treated as literal text, not expanded again.
        if result.contains("{clipboard}") {
            result = result.replacingOccurrences(of: "{clipboard}", with: clipboard ?? "")
        }
        return result
    }
}

/// Owns the small, in-memory snippet list and writes changes to disk. Snippets
/// are user-authored text, so keeping the full bodies resident is cheap.
@MainActor
final class SnippetStore: ObservableObject {
    static let shared = SnippetStore()

    @Published private(set) var snippets: [Snippet] = []

    private let storage: DiskStorage

    init(storage: DiskStorage = .shared) {
        self.storage = storage
    }

    func bootstrap() {
        snippets = storage.loadSnippets()
    }

    /// Adds a snippet at the top. Empty content is rejected.
    @discardableResult
    func add(
        title: String,
        content: String,
        group: String? = nil,
        tags: [String]? = nil,
        hotkey: Hotkey? = nil
    ) -> Snippet? {
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let now = Date()
        let cleanedGroup = group?.trimmingCharacters(in: .whitespacesAndNewlines)
        let snippet = Snippet(
            id: UUID(),
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            content: content,
            createdAt: now,
            updatedAt: now,
            group: (cleanedGroup?.isEmpty ?? true) ? nil : cleanedGroup,
            tags: (tags?.isEmpty ?? true) ? nil : tags,
            hotkey: hotkey
        )
        snippets.insert(snippet, at: 0)
        persist()
        return snippet
    }

    /// Replaces the title and body of an existing snippet. Returns false when
    /// the snippet no longer exists or the new body is empty.
    @discardableResult
    func update(
        id: UUID,
        title: String,
        content: String,
        group: String? = nil,
        tags: [String]? = nil,
        hotkey: Hotkey? = nil
    ) -> Bool {
        guard let index = snippets.firstIndex(where: { $0.id == id }),
              !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return false }
        snippets[index].title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        snippets[index].content = content
        let cleanedGroup = group?.trimmingCharacters(in: .whitespacesAndNewlines)
        snippets[index].group = (cleanedGroup?.isEmpty ?? true) ? nil : cleanedGroup
        snippets[index].tags = (tags?.isEmpty ?? true) ? nil : tags
        snippets[index].hotkey = hotkey
        snippets[index].updatedAt = Date()
        persist()
        return true
    }

    func delete(_ id: UUID) {
        guard snippets.contains(where: { $0.id == id }) else { return }
        snippets.removeAll { $0.id == id }
        persist()
    }

    func delete(_ snippet: Snippet) {
        delete(snippet.id)
    }

    /// Moves a snippet one position up or down in the displayed order.
    func move(_ id: UUID, by offset: Int) {
        guard let index = snippets.firstIndex(where: { $0.id == id }) else { return }
        let target = index + offset
        guard snippets.indices.contains(target) else { return }
        snippets.swapAt(index, target)
        persist()
    }

    struct MergeResult: Sendable {
        let added: Int
        let updated: Int
        let skipped: Int
    }

    private struct MergePlan {
        var updated: [(index: Int, snippet: Snippet)] = []
        var added: [Snippet] = []
        var skipped = 0
    }

    /// Merges snippets from a backup. Matching IDs keep the newer edit;
    /// identical title+content is skipped; new snippets go on top.
    @discardableResult
    func merge(imported: [Snippet]) -> MergeResult {
        let plan = planMerge(imported)
        for change in plan.updated {
            snippets[change.index] = change.snippet
        }
        if !plan.added.isEmpty {
            snippets.insert(contentsOf: plan.added, at: 0)
        }
        if !plan.added.isEmpty || !plan.updated.isEmpty {
            persist()
        }
        return MergeResult(
            added: plan.added.count,
            updated: plan.updated.count,
            skipped: plan.skipped
        )
    }

    /// Replaces all snippets with the archive contents, validating and
    /// deduplicating the same way as merge. Returns how many were kept.
    @discardableResult
    func replace(imported: [Snippet]) -> Int {
        snippets = []
        let plan = planMerge(imported)
        snippets = plan.added
        persist()
        return plan.added.count
    }

    /// Non-mutating version used for the pre-import confirmation.
    func previewMerge(imported: [Snippet]) -> MergeResult {
        let plan = planMerge(imported)
        return MergeResult(
            added: plan.added.count,
            updated: plan.updated.count,
            skipped: plan.skipped
        )
    }

    private func planMerge(_ imported: [Snippet]) -> MergePlan {
        guard !imported.isEmpty else { return MergePlan() }
        var plan = MergePlan()
        var indexByID: [UUID: Int] = [:]
        for (index, snippet) in snippets.enumerated() {
            indexByID[snippet.id] = index
        }
        var contentKeys = Set(snippets.map(Self.contentKey))
        var pendingIndexByID: [UUID: Int] = [:]
        var updatedByIndex: [Int: Snippet] = [:]
        for var snippet in imported {
            guard !snippet.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                plan.skipped += 1
                continue
            }
            snippet.title = snippet.title.trimmingCharacters(in: .whitespacesAndNewlines)
            func replaceContentKey(old: String, new: String) -> Bool {
                if old == new { return true }
                guard contentKeys.insert(new).inserted else { return false }
                contentKeys.remove(old)
                return true
            }
            if let index = indexByID[snippet.id] {
                let current = updatedByIndex[index] ?? snippets[index]
                if snippet.updatedAt > current.updatedAt {
                    let newKey = Self.contentKey(snippet)
                    guard replaceContentKey(old: Self.contentKey(current), new: newKey) else {
                        plan.skipped += 1
                        continue
                    }
                    updatedByIndex[index] = snippet
                } else {
                    plan.skipped += 1
                }
                continue
            }
            if let pendingIndex = pendingIndexByID[snippet.id] {
                // Duplicate IDs inside the archive: keep the newer copy.
                let previous = plan.added[pendingIndex]
                if snippet.updatedAt > previous.updatedAt {
                    let newKey = Self.contentKey(snippet)
                    guard replaceContentKey(old: Self.contentKey(previous), new: newKey) else {
                        plan.skipped += 1
                        continue
                    }
                    plan.added[pendingIndex] = snippet
                } else {
                    plan.skipped += 1
                }
                continue
            }
            let key = Self.contentKey(snippet)
            guard contentKeys.insert(key).inserted else {
                plan.skipped += 1
                continue
            }
            pendingIndexByID[snippet.id] = plan.added.count
            plan.added.append(snippet)
        }
        plan.updated = updatedByIndex
            .sorted { $0.key < $1.key }
            .map { (index: $0.key, snippet: $0.value) }
        return plan
    }

    private static func contentKey(_ snippet: Snippet) -> String {
        snippet.title + "\u{0}" + snippet.content
    }

    private func persist() {
        storage.saveSnippets(snippets)
    }
}
