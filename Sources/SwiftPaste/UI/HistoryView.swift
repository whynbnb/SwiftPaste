import SwiftUI
import AppKit

struct HistoryRootView: View {
    @ObservedObject var store: ClipboardStore
    @ObservedObject var prefs: AppPreferences
    var onClose: () -> Void
    var onHoverItem: ((ClipboardItem?) -> Void)? = nil

    @State private var hoveredItemID: UUID?
    @State private var showSettings = false

    var body: some View {
        Group {
            if showSettings {
                SettingsView(store: store, prefs: prefs) {
                    showSettings = false
                }
            } else {
                historyContent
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
    }

    private var historyContent: some View {
        VStack(spacing: 0) {
            header
            Divider()
            currentSection
            Divider()
            historyHeader
            if store.items.isEmpty {
                emptyState
            } else {
                list
            }
            Divider()
            footer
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
                    showsDelete: false
                ) {
                    // Already on pasteboard — still allow re-paste / close.
                    store.paste(item)
                    onClose()
                } onDelete: {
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

    private var historyHeader: some View {
        HStack {
            Text(L10n.t("history.title"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer()
            Text("\(store.items.count)")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "clipboard")
                .font(.system(size: 36))
                .foregroundStyle(.tertiary)
            Text(L10n.t("empty.title"))
                .foregroundStyle(.secondary)
            Text(L10n.t("empty.hint"))
                .font(.caption)
                .foregroundStyle(.tertiary)
            Text(L10n.t("empty.hover"))
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(store.items) { item in
                    HistoryRow(
                        item: item,
                        store: store,
                        isHighlighted: hoveredItemID == item.id
                    ) {
                        store.paste(item)
                        onClose()
                    } onDelete: {
                        if hoveredItemID == item.id {
                            hoveredItemID = nil
                            onHoverItem?(nil)
                        }
                        store.delete(item)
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
            Button(L10n.t("action.clear")) {
                hoveredItemID = nil
                onHoverItem?(nil)
                store.clearAll()
            }
            .font(.caption)
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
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
    var onPaste: () -> Void
    var onDelete: () -> Void
    var onHover: () -> Void

    @State private var thumb: NSImage?

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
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
