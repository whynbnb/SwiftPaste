import SwiftUI
import AppKit

enum MainTab: String, CaseIterable, Identifiable {
    case history
    case favorites

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .history: return "tab.history"
        case .favorites: return "tab.favorites"
        }
    }
}

struct HistoryRootView: View {
    @ObservedObject var store: ClipboardStore
    @ObservedObject var prefs: AppPreferences
    var onClose: () -> Void
    var onHoverItem: ((ClipboardItem?) -> Void)? = nil

    @State private var hoveredItemID: UUID?
    @State private var showSettings = false
    @State private var selectedTab: MainTab = .history

    var body: some View {
        Group {
            if showSettings {
                SettingsView(store: store, prefs: prefs) {
                    showSettings = false
                }
            } else {
                mainContent
            }
        }
        .frame(width: 360, height: 440)
        .background(Color(nsColor: .windowBackgroundColor))
        .id(prefs.localizationRevision)
        .onDisappear {
            hoveredItemID = nil
            onHoverItem?(nil)
        }
        .onChange(of: showSettings) { open in
            if open {
                hoveredItemID = nil
                onHoverItem?(nil)
            }
        }
        .onChange(of: selectedTab) { _ in
            hoveredItemID = nil
            onHoverItem?(nil)
        }
    }

    private var mainContent: some View {
        VStack(spacing: 0) {
            header
            Divider()
            currentSection
            Divider()
            if prefs.favoritesEnabled {
                tabBar
                Divider()
            }
            tabBody
            Divider()
            footer
        }
        .onChange(of: prefs.favoritesEnabled) { enabled in
            if !enabled {
                selectedTab = .history
                hoveredItemID = nil
                onHoverItem?(nil)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "doc.on.clipboard")
                .foregroundStyle(.secondary)
            Text(L10n.t("app.title"))
                .font(.headline)
            Spacer()
            Toggle(isOn: Binding(
                get: { store.recordingEnabled },
                set: { store.setRecordingEnabled($0) }
            )) {
                Text(store.recordingEnabled ? L10n.t("recording.on") : L10n.t("recording.off"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .help(L10n.t("recording.help"))

            Button {
                showSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help(L10n.t("action.settings"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var currentSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(L10n.t("current.title"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                currentBadge
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)

            if let item = store.currentClipboard {
                HistoryRow(
                    item: item,
                    store: store,
                    isHighlighted: hoveredItemID == item.id,
                    showsDelete: false,
                    showsFavorite: prefs.favoritesEnabled
                ) {
                    store.paste(item)
                    onClose()
                } onDelete: {
                } onFavorite: {
                    store.toggleFavorite(item)
                } onHover: {
                    hoveredItemID = item.id
                    onHoverItem?(item)
                }
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "clipboard")
                        .foregroundStyle(.tertiary)
                    Text(L10n.t("current.empty"))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
        }
        .padding(.bottom, 4)
        .background(Color.accentColor.opacity(0.06))
    }

    @ViewBuilder
    private var currentBadge: some View {
        let text: String = {
            if store.currentClipboard == nil { return "" }
            if store.currentExistsInHistory { return L10n.t("current.in_history") }
            if !store.recordingEnabled { return L10n.t("current.paused") }
            return L10n.t("current.new")
        }()
        if !text.isEmpty {
            Text(text)
                .font(.caption2.weight(.medium))
                .foregroundStyle(store.currentExistsInHistory ? Color.secondary : Color.accentColor)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    (store.currentExistsInHistory ? Color.secondary : Color.accentColor)
                        .opacity(0.12)
                )
                .clipShape(Capsule())
        }
    }

    private var tabBar: some View {
        HStack(spacing: 0) {
            ForEach(MainTab.allCases) { tab in
                tabButton(tab)
            }
        }
        .frame(height: 36)
        .background(Color.primary.opacity(0.03))
    }

    private func tabButton(_ tab: MainTab) -> some View {
        let selected = selectedTab == tab
        return Button {
            selectedTab = tab
        } label: {
            HStack(spacing: 5) {
                Image(systemName: tab == .history ? "clock" : "star.fill")
                    .font(.system(size: 11, weight: .semibold))
                Text(L10n.t(tab.titleKey))
                    .font(.system(size: 12, weight: .semibold))
                Text(tab == .history ? "\(store.items.count)" : "\(store.favorites.count)")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(selected ? Color.accentColor.opacity(0.7) : Color.secondary.opacity(0.6))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .foregroundStyle(selected ? Color.accentColor : Color.secondary)
            .background(selected ? Color.accentColor.opacity(0.12) : Color.clear)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(selected ? Color.accentColor : Color.clear)
                    .frame(height: 2)
            }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var tabBody: some View {
        let tab = prefs.favoritesEnabled ? selectedTab : .history
        switch tab {
        case .history:
            if store.items.isEmpty {
                emptyState(
                    icon: "clipboard",
                    title: L10n.t("empty.title"),
                    hint: L10n.t("empty.hint"),
                    subhint: L10n.t("empty.hover")
                )
            } else {
                itemList(store.items, allowsDelete: true)
            }
        case .favorites:
            if store.favorites.isEmpty {
                emptyState(
                    icon: "star",
                    title: L10n.t("favorites.empty"),
                    hint: L10n.t("favorites.empty.hint"),
                    subhint: nil
                )
            } else {
                itemList(store.favorites, allowsDelete: false)
            }
        }
    }

    private func emptyState(icon: String, title: String, hint: String, subhint: String?) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 36))
                .foregroundStyle(.tertiary)
            Text(title)
                .foregroundStyle(.secondary)
            Text(hint)
                .font(.caption)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
            if let subhint {
                Text(subhint)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func itemList(_ items: [ClipboardItem], allowsDelete: Bool) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(items) { item in
                    HistoryRow(
                        item: item,
                        store: store,
                        isHighlighted: hoveredItemID == item.id,
                        showsDelete: allowsDelete,
                        showsFavorite: prefs.favoritesEnabled
                    ) {
                        store.paste(item)
                        onClose()
                    } onDelete: {
                        if hoveredItemID == item.id {
                            hoveredItemID = nil
                            onHoverItem?(nil)
                        }
                        store.delete(item)
                    } onFavorite: {
                        if selectedTab == .favorites {
                            // Unfavorite removes from this list.
                            store.toggleFavorite(item)
                        } else {
                            store.toggleFavorite(item)
                        }
                    } onHover: {
                        hoveredItemID = item.id
                        onHoverItem?(item)
                    }
                    Divider().padding(.leading, 40)
                }
            }
        }
    }

    private var footer: some View {
        HStack {
            Toggle(L10n.t("hotkey.toggle"), isOn: $store.hotkeyEnabled)
                .toggleStyle(.checkbox)
                .font(.caption)
            Spacer()
            if prefs.favoritesEnabled && selectedTab == .favorites {
                Button(L10n.t("action.clear_favorites")) {
                    hoveredItemID = nil
                    onHoverItem?(nil)
                    store.clearFavorites()
                }
                .font(.caption)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .disabled(store.favorites.isEmpty)
            } else {
                Button(L10n.t("action.clear")) {
                    hoveredItemID = nil
                    onHoverItem?(nil)
                    store.clearAll()
                }
                .font(.caption)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
            Button(L10n.t("action.close")) {
                onClose()
            }
            .font(.caption)
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

struct HistoryRow: View {
    let item: ClipboardItem
    @ObservedObject var store: ClipboardStore
    var isHighlighted: Bool
    var showsDelete: Bool = true
    var showsFavorite: Bool = true
    var onPaste: () -> Void
    var onDelete: () -> Void
    var onFavorite: () -> Void
    var onHover: () -> Void

    @State private var thumb: NSImage?

    private var favorited: Bool {
        store.isFavorite(item)
    }

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            icon
                .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.preview)
                    .lineLimit(2)
                    .font(.system(size: 13))
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 4)

            if showsFavorite {
                Button(action: onFavorite) {
                    Image(systemName: favorited ? "star.fill" : "star")
                        .foregroundStyle(favorited ? Color.yellow : Color.secondary.opacity(0.7))
                        .font(.system(size: 12))
                }
                .buttonStyle(.plain)
                .help(favorited ? L10n.t("action.unfavorite") : L10n.t("action.favorite"))
            }

            if showsDelete {
                Button(action: onDelete) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help(L10n.t("action.delete"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .background(isHighlighted ? Color.accentColor.opacity(0.12) : Color.clear)
        .onTapGesture(perform: onPaste)
        .onHover { hovering in
            if hovering {
                onHover()
                NSCursor.pointingHand.push()
            } else {
                NSCursor.pop()
            }
        }
        .contextMenu {
            Button(L10n.t("action.paste"), action: onPaste)
            if showsFavorite {
                Button(favorited ? L10n.t("action.unfavorite") : L10n.t("action.favorite"), action: onFavorite)
            }
            if showsDelete {
                Button(L10n.t("action.delete"), role: .destructive, action: onDelete)
            }
        }
        .task(id: item.id) {
            guard item.type == .image else {
                thumb = nil
                return
            }
            thumb = store.loadThumbnail(for: item, maxPixel: 48)
        }
        .onDisappear {
            thumb = nil
        }
    }

    @ViewBuilder
    private var icon: some View {
        switch item.type {
        case .text:
            Image(systemName: "doc.plaintext")
                .foregroundStyle(.secondary)
        case .image:
            if let thumb {
                Image(nsImage: thumb)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 28, height: 28)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            } else {
                Image(systemName: "photo")
                    .foregroundStyle(.secondary)
            }
        case .file:
            Image(systemName: item.filePaths.count > 1 ? "doc.on.doc" : "doc")
                .foregroundStyle(.secondary)
        }
    }

    private var subtitle: String {
        let time = item.createdAt.formatted(date: .omitted, time: .shortened)
        switch item.type {
        case .text:
            return L10n.format("row.text", item.textLength, time)
        case .image:
            if let w = item.imagePixelWidth, let h = item.imagePixelHeight {
                return L10n.format("row.image", "\(w)×\(h)", time)
            }
            return L10n.format("row.image_plain", time)
        case .file:
            return L10n.format("row.file", item.filePaths.count, time)
        }
    }
}

struct ItemDetailPane: View {
    let item: ClipboardItem
    @ObservedObject var store: ClipboardStore
    @ObservedObject private var prefs = AppPreferences.shared

    @State private var textBody: String?
    @State private var previewImage: NSImage?
    @State private var byteSize: Int64?
    @State private var loadFailed = false
    @State private var isLoading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: typeIcon)
                    .foregroundStyle(.secondary)
                Text(typeTitle)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if AppPreferences.shared.favoritesEnabled, store.isFavorite(item) {
                    Image(systemName: "star.fill")
                        .foregroundStyle(.yellow)
                        .font(.caption)
                }
            }

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Text(metaText)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .lineLimit(2)
        }
        .padding(12)
        .frame(width: 300, height: 380)
        .id(prefs.localizationRevision)
        .task(id: item.id) {
            await loadDetail()
        }
    }

    @ViewBuilder
    private var content: some View {
        switch item.type {
        case .text:
            if let textBody {
                ScrollView {
                    Text(textBody)
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if isLoading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                placeholder(L10n.t("detail.missing_text"))
            }
        case .image:
            if let previewImage {
                Image(nsImage: previewImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else if isLoading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                placeholder(loadFailed ? L10n.t("detail.missing_image") : L10n.t("detail.no_preview"))
            }
        case .file:
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(item.filePaths.enumerated()), id: \.offset) { _, path in
                        Text(path)
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 2)
                    }
                }
            }
        }
    }

    private func placeholder(_ message: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var metaText: String {
        var parts: [String] = []
        switch item.type {
        case .text:
            parts.append(L10n.format("detail.chars", item.textLength))
        case .image:
            if let w = item.imagePixelWidth, let h = item.imagePixelHeight {
                parts.append("\(w)×\(h)")
            }
        case .file:
            parts.append(L10n.format("detail.files_count", item.filePaths.count))
        }
        if let byteSize {
            parts.append(Self.formatBytes(byteSize))
        }
        parts.append(item.createdAt.formatted(date: .abbreviated, time: .shortened))
        return parts.joined(separator: " · ")
    }

    private var typeIcon: String {
        switch item.type {
        case .text: return "doc.plaintext"
        case .image: return "photo"
        case .file: return "folder"
        }
    }

    private var typeTitle: String {
        switch item.type {
        case .text: return L10n.t("detail.text")
        case .image: return L10n.t("detail.image")
        case .file: return L10n.t("detail.file")
        }
    }

    @MainActor
    private func loadDetail() async {
        textBody = nil
        previewImage = nil
        byteSize = nil
        loadFailed = false
        isLoading = true

        byteSize = store.payloadByteSize(for: item)

        switch item.type {
        case .text:
            textBody = store.loadTextPreview(for: item, maxChars: 4000)
            if textBody == nil { loadFailed = true }
        case .image:
            if !store.payloadExists(for: item) {
                loadFailed = true
            } else {
                let image = store.loadHoverPreviewImage(for: item, maxPixel: 360)
                previewImage = image
                if image == nil { loadFailed = true }
            }
        case .file:
            break
        }

        isLoading = false
    }

    private static func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB, .useBytes]
        return formatter.string(fromByteCount: bytes)
    }
}
