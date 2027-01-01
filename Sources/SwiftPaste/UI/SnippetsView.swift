import SwiftUI
import AppKit

/// Dedicated page for reusable snippets. Clicking a row copies its body and
/// closes the panel so the user can paste immediately.
struct SnippetsView: View {
    @ObservedObject var snippets: SnippetStore
    var onBack: () -> Void
    var onUse: (Snippet) -> Void

    @State private var editing: EditorTarget?
    @State private var pendingDelete: Snippet?
    @State private var query = ""
    @State private var selectedGroup: String?

    private struct EditorTarget {
        let snippet: Snippet?
    }

    var body: some View {
        Group {
            if let target = editing {
                SnippetEditorView(
                    snippet: target.snippet,
                    onCancel: { editing = nil },
                    onSave: { title, content, group, tags, hotkey in
                        if let existing = target.snippet {
                            snippets.update(
                                id: existing.id,
                                title: title,
                                content: content,
                                group: group,
                                tags: tags,
                                hotkey: hotkey
                            )
                        } else {
                            snippets.add(
                                title: title,
                                content: content,
                                group: group,
                                tags: tags,
                                hotkey: hotkey
                            )
                        }
                        HotkeyManager.shared.applyFromSettings()
                        editing = nil
                    },
                    onDelete: {
                        guard let snippet = target.snippet else { return }
                        pendingDelete = snippet
                    }
                )
            } else {
                listContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .alert(
            L10n.t("snippets.delete_title"),
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ),
            presenting: pendingDelete
        ) { snippet in
            Button(L10n.t("action.cancel"), role: .cancel) {}
            Button(L10n.t("action.delete"), role: .destructive) {
                snippets.delete(snippet)
                HotkeyManager.shared.applyFromSettings()
                if editing?.snippet?.id == snippet.id {
                    editing = nil
                }
                pendingDelete = nil
            }
        } message: { _ in
            Text(L10n.t("snippets.delete_message"))
        }
    }

    // MARK: - List

    private var listContent: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.5)
            if !snippets.snippets.isEmpty {
                searchBar
            }
            if snippets.snippets.isEmpty {
                emptyState
            } else if filteredSnippets.isEmpty {
                searchEmptyState
            } else {
                ThinScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(filteredSnippets) { snippet in
                            SnippetRow(
                                snippet: snippet,
                                canMoveUp: snippets.snippets.first?.id != snippet.id,
                                canMoveDown: snippets.snippets.last?.id != snippet.id,
                                onUse: { onUse(snippet) },
                                onEdit: { editing = EditorTarget(snippet: snippet) },
                                onMoveUp: { snippets.move(snippet.id, by: -1) },
                                onMoveDown: { snippets.move(snippet.id, by: 1) },
                                onDelete: { pendingDelete = snippet }
                            )
                        }
                    }
                    .padding(12)
                }
            }
        }
    }

    private var availableGroups: [String] {
        var seen = Set<String>()
        var groups: [String] = []
        for snippet in snippets.snippets {
            guard let group = snippet.normalizedGroup else { continue }
            if seen.insert(group.lowercased()).inserted { groups.append(group) }
        }
        return groups.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private var filteredSnippets: [Snippet] {
        var result = snippets.snippets
        if let selectedGroup {
            result = result.filter {
                $0.normalizedGroup?.caseInsensitiveCompare(selectedGroup) == .orderedSame
            }
        }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return result }
        return result.filter { snippet in
            snippet.title.localizedCaseInsensitiveContains(q)
                || snippet.content.localizedCaseInsensitiveContains(q)
                || (snippet.normalizedGroup?.localizedCaseInsensitiveContains(q) ?? false)
                || snippet.tagList.contains { $0.localizedCaseInsensitiveContains(q) }
        }
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            TextField(L10n.t("snippets.search_placeholder"), text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .accessibilityLabel(L10n.t("snippets.search_placeholder"))
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.t("snippets.search_clear"))
                .accessibilityLabel(L10n.t("snippets.search_clear"))
            }
            if !availableGroups.isEmpty {
                Menu {
                    Button(L10n.t("snippets.all_groups")) {
                        selectedGroup = nil
                    }
                    Divider()
                    ForEach(availableGroups, id: \.self) { group in
                        Toggle(group, isOn: Binding(
                            get: { selectedGroup?.caseInsensitiveCompare(group) == .orderedSame },
                            set: { isOn in
                                if isOn { selectedGroup = group }
                            }
                        ))
                    }
                } label: {
                    Image(systemName: selectedGroup == nil
                          ? "folder"
                          : "folder.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(selectedGroup == nil ? Color.secondary : Color.accentColor)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(L10n.t("snippets.group_filter"))
                .accessibilityLabel(L10n.t("snippets.group_filter"))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .insetSurface(cornerRadius: 10, opacity: 0.06)
        .padding(.horizontal, 12)
        .padding(.top, 10)
    }

    private var searchEmptyState: some View {
        VStack(spacing: 10) {
            emptyStateIcon("magnifyingglass")
            Text(L10n.t("snippets.no_results"))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
            Text(L10n.t("snippets.no_results.hint"))
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func emptyStateIcon(_ icon: String) -> some View {
        Image(systemName: icon)
            .font(.system(size: 22, weight: .medium))
            .foregroundStyle(Color.accentColor.opacity(0.85))
            .frame(width: 54, height: 54)
            .background(
                Color.accentColor.opacity(0.10),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.14), lineWidth: 0.5)
            )
            .accessibilityHidden(true)
    }

    private var header: some View {
        ZStack {
            Text(L10n.t("snippets.title"))
                .font(.system(size: 14, weight: .semibold))

            HStack(spacing: 8) {
                Button(action: onBack) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                        Text(L10n.t("action.back"))
                            .font(.system(size: 12, weight: .medium))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .insetSurface(cornerRadius: 999, opacity: 0.06)

                Spacer()

                Button {
                    editing = EditorTarget(snippet: nil)
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 26, height: 26)
                        .background(Color.primary.opacity(0.06), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(L10n.t("snippets.new"))
                .accessibilityLabel(L10n.t("snippets.new"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            emptyStateIcon("bookmark")
            Text(L10n.t("snippets.empty.title"))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
            Text(L10n.t("snippets.empty.hint"))
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)

            Button {
                editing = EditorTarget(snippet: nil)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .semibold))
                    Text(L10n.t("snippets.new"))
                        .font(.system(size: 12, weight: .medium))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)
            .background(Color.accentColor.opacity(0.12), in: Capsule())
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Row

private struct SnippetRow: View {
    let snippet: Snippet
    var canMoveUp: Bool
    var canMoveDown: Bool
    var onUse: () -> Void
    var onEdit: () -> Void
    var onMoveUp: () -> Void
    var onMoveDown: () -> Void
    var onDelete: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 10) {
                IconTile(systemName: "text.quote", color: .accentColor, size: 30)

                VStack(alignment: .leading, spacing: 3) {
                    Text(ZeroWidth.visible(snippet.displayTitle))
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    Text(ZeroWidth.visible(snippet.preview))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    if snippet.normalizedGroup != nil || !snippet.tagList.isEmpty || snippet.hotkey != nil {
                        HStack(spacing: 4) {
                            if let group = snippet.normalizedGroup {
                                Label(group, systemImage: "folder")
                                    .font(.system(size: 9, weight: .medium))
                                    .foregroundStyle(Color.accentColor)
                                    .lineLimit(1)
                            }
                            ForEach(snippet.tagList, id: \.self) { tag in
                                Text("#\(tag)")
                                    .font(.system(size: 9, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            if let hotkey = snippet.hotkey {
                                Text(HotkeyDisplay.string(hotkey))
                                    .font(.system(size: 9, weight: .semibold, design: .rounded))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(Color.primary.opacity(0.07), in: Capsule())
                                    .lineLimit(1)
                            }
                        }
                    }
                }

                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onUse)

            Menu {
                snippetMenuItems
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Circle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(L10n.t("snippets.more"))
            .accessibilityLabel(L10n.t("snippets.more"))
            .opacity(isHovered ? 1 : 0)
            .allowsHitTesting(isHovered)
        }
        .padding(8)
        .background(
            Color.primary.opacity(isHovered ? 0.08 : 0.04),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(isHovered ? 0.10 : 0.04), lineWidth: 0.5)
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onHover { isHovered = $0 }
        .contextMenu {
            snippetMenuItems
        }
        .help(L10n.t("snippets.use_help"))
    }

    @ViewBuilder
    private var snippetMenuItems: some View {
        Button(L10n.t("snippets.copy"), action: onUse)
        Button(L10n.t("snippets.edit"), action: onEdit)
        Divider()
        Button(L10n.t("snippets.move_up"), action: onMoveUp)
            .disabled(!canMoveUp)
        Button(L10n.t("snippets.move_down"), action: onMoveDown)
            .disabled(!canMoveDown)
        Divider()
        Button(L10n.t("action.delete"), role: .destructive, action: onDelete)
    }
}

// MARK: - Editor

private struct SnippetEditorView: View {
    let snippet: Snippet?
    var onCancel: () -> Void
    var onSave: (String, String, String?, [String]?, Hotkey?) -> Void
    var onDelete: () -> Void

    @State private var title: String
    @State private var content: String
    @State private var group: String
    @State private var tagsText: String
    @State private var hotkey: Hotkey?
    @State private var recordingHotkey = false
    @State private var hotkeyError: String?
    @State private var hotkeyMonitor: Any?
    @FocusState private var contentFocused: Bool

    init(
        snippet: Snippet?,
        onCancel: @escaping () -> Void,
        onSave: @escaping (String, String, String?, [String]?, Hotkey?) -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.snippet = snippet
        self.onCancel = onCancel
        self.onSave = onSave
        self.onDelete = onDelete
        _title = State(initialValue: snippet?.title ?? "")
        _content = State(initialValue: snippet?.content ?? "")
        _group = State(initialValue: snippet?.normalizedGroup ?? "")
        _tagsText = State(initialValue: (snippet?.tagList ?? []).joined(separator: ", "))
        _hotkey = State(initialValue: snippet?.hotkey)
    }

    private func toggleHotkeyRecording() {
        if recordingHotkey {
            stopHotkeyRecording()
            return
        }
        recordingHotkey = true
        hotkeyError = nil
        hotkeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [self] event in
            if event.keyCode == 53 {
                stopHotkeyRecording()
                return nil
            }
            guard !event.isARepeat else { return nil }
            let candidate = Hotkey(
                keyCode: UInt32(event.keyCode),
                modifiers: Hotkey.carbonModifiers(from: event.modifierFlags)
            )
            switch candidate.validate() {
            case .ok:
                if AppSettings.hotkeyEnabled,
                   candidate == Hotkey(
                       keyCode: UInt32(AppSettings.hotkeyKeyCode),
                       modifiers: AppSettings.hotkeyModifiers
                   ) {
                    hotkeyError = L10n.t("snippets.hotkey_conflict")
                } else if SnippetStore.shared.snippets.contains(where: {
                    $0.id != snippet?.id && $0.hotkey == candidate
                }) {
                    hotkeyError = L10n.t("snippets.hotkey_conflict")
                } else {
                    hotkey = candidate
                    hotkeyError = nil
                    stopHotkeyRecording()
                }
            case .needsModifier:
                hotkeyError = L10n.t("settings.hotkey_need_modifier")
            case .reserved(let name):
                hotkeyError = L10n.format("settings.hotkey_reserved", name)
            }
            return nil
        }
    }

    private func stopHotkeyRecording() {
        recordingHotkey = false
        if let hotkeyMonitor {
            NSEvent.removeMonitor(hotkeyMonitor)
            self.hotkeyMonitor = nil
        }
    }

    private var canSave: Bool {
        !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.5)

            VStack(alignment: .leading, spacing: 10) {
                TextField(L10n.t("snippets.name_placeholder"), text: $title)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .insetSurface(cornerRadius: 10, opacity: 0.06)

                HStack(spacing: 6) {
                    TextField(L10n.t("snippets.group_placeholder"), text: $group)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .insetSurface(cornerRadius: 8, opacity: 0.05)
                    TextField(L10n.t("snippets.tags_placeholder"), text: $tagsText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .insetSurface(cornerRadius: 8, opacity: 0.05)
                }

                HStack(spacing: 6) {
                    Text(L10n.t("snippets.hotkey"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if recordingHotkey {
                        Text(L10n.t("snippets.hotkey_recording"))
                            .font(.system(size: 10))
                            .foregroundStyle(Color.accentColor)
                    } else if let hotkey {
                        Text(HotkeyDisplay.string(hotkey))
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                    }
                    Button {
                        toggleHotkeyRecording()
                    } label: {
                        Text(L10n.t(recordingHotkey
                                    ? "action.cancel"
                                    : (hotkey == nil ? "snippets.hotkey_set" : "snippets.hotkey_change")))
                            .font(.system(size: 10))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .insetSurface(cornerRadius: 999, opacity: 0.06)
                    if hotkey != nil {
                        Button {
                            hotkey = nil
                            hotkeyError = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(L10n.t("snippets.hotkey_clear"))
                        .accessibilityLabel(L10n.t("snippets.hotkey_clear"))
                    }
                }
                if let hotkeyError {
                    Text(hotkeyError)
                        .font(.system(size: 10))
                        .foregroundStyle(.red)
                }

                ZStack(alignment: .topLeading) {
                    TextEditor(text: $content)
                        .font(.system(size: 12))
                        .scrollContentBackground(.hidden)
                        .focused($contentFocused)
                        .padding(6)

                    if content.isEmpty {
                        Text(L10n.t("snippets.content_placeholder"))
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .allowsHitTesting(false)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
                )

                HStack(spacing: 8) {
                    if snippet != nil {
                        Button(action: onDelete) {
                            HStack(spacing: 4) {
                                Image(systemName: "trash")
                                    .font(.system(size: 10, weight: .semibold))
                                Text(L10n.t("snippets.delete"))
                                    .font(.system(size: 11))
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.red)
                    }

                    Spacer()

                    Text(L10n.format("detail.chars", content.count))
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }

                Text(L10n.t("snippets.placeholders_help"))
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
        }
        .onAppear {
            guard snippet == nil else { return }
            Task { @MainActor in
                await Task.yield()
                contentFocused = true
            }
        }
        .onDisappear {
            stopHotkeyRecording()
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button(action: onCancel) {
                HStack(spacing: 4) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                    Text(L10n.t("action.cancel"))
                        .font(.system(size: 12, weight: .medium))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .insetSurface(cornerRadius: 999, opacity: 0.06)

            Spacer()

            Text(L10n.t(snippet == nil ? "snippets.new_title" : "snippets.edit_title"))
                .font(.system(size: 14, weight: .semibold))

            Spacer()

            Button {
                let tags = Snippet.parseTags(tagsText)
                onSave(title, content, group, tags.isEmpty ? nil : tags, hotkey)
            } label: {
                Text(L10n.t("snippets.save"))
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .foregroundStyle(canSave ? Color.white : Color.secondary)
            .background(
                (canSave ? Color.accentColor : Color.primary.opacity(0.08)),
                in: Capsule()
            )
            .disabled(!canSave)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}
