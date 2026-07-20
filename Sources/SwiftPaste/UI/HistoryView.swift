import SwiftUI
import AppKit

struct HistoryRootView: View {
    @ObservedObject var store: ClipboardStore
    var onClose: () -> Void
    var onHoverItem: ((ClipboardItem?) -> Void)? = nil

    @State private var hoveredItemID: UUID?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if store.items.isEmpty {
                emptyState
            } else {
                list
            }
            Divider()
            footer
        }
        .frame(width: 360, height: 440)
        .background(Color(nsColor: .windowBackgroundColor))
        .onDisappear {
            hoveredItemID = nil
            onHoverItem?(nil)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "doc.on.clipboard")
                .foregroundStyle(.secondary)
            Text("剪切板历史")
                .font(.headline)
            Spacer()
            Toggle(isOn: Binding(
                get: { store.recordingEnabled },
                set: { store.setRecordingEnabled($0) }
            )) {
                Text(store.recordingEnabled ? "记录中" : "已暂停")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .help("临时停用/启用剪切板记录")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "clipboard")
                .font(.system(size: 36))
                .foregroundStyle(.tertiary)
            Text("暂无记录")
                .foregroundStyle(.secondary)
            Text("复制文字、图片或文件后会出现在这里")
                .font(.caption)
                .foregroundStyle(.tertiary)
            Text("悬停条目查看详情")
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
            Toggle("快捷键 ⌘⇧C", isOn: $store.hotkeyEnabled)
                .toggleStyle(.checkbox)
                .font(.caption)
            Spacer()
            Button("清空") {
                hoveredItemID = nil
                onHoverItem?(nil)
                store.clearAll()
            }
            .font(.caption)
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            Button("关闭") {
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
            Button(action: onDelete) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
            .help("删除")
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
            Button("粘贴", action: onPaste)
            Button("删除", role: .destructive, action: onDelete)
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
            return "文字 · \(item.textLength) 字 · \(time)"
        case .image:
            if let w = item.imagePixelWidth, let h = item.imagePixelHeight {
                return "图片 · \(w)×\(h) · \(time)"
            }
            return "图片 · \(time)"
        case .file:
            return "文件 · \(item.filePaths.count) 项 · \(time)"
        }
    }
}

struct ItemDetailPane: View {
    let item: ClipboardItem
    @ObservedObject var store: ClipboardStore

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
                placeholder("无法加载文字")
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
                placeholder(loadFailed ? "图片文件缺失或损坏" : "无预览")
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
            parts.append("\(item.textLength) 字")
        case .image:
            if let w = item.imagePixelWidth, let h = item.imagePixelHeight {
                parts.append("\(w)×\(h)")
            }
        case .file:
            parts.append("\(item.filePaths.count) 个文件")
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
        case .text: return "文字详情"
        case .image: return "图片预览"
        case .file: return "文件路径"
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
