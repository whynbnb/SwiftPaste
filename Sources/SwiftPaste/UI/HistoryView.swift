import SwiftUI
import AppKit

struct HistoryRootView: View {
    @ObservedObject var store: ClipboardStore
    var onClose: () -> Void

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
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(store.items) { item in
                    HistoryRow(item: item, store: store) {
                        store.paste(item)
                        onClose()
                    } onDelete: {
                        store.delete(item)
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
    var onPaste: () -> Void
    var onDelete: () -> Void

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
        .onTapGesture(perform: onPaste)
        .contextMenu {
            Button("粘贴", action: onPaste)
            Button("删除", role: .destructive, action: onDelete)
        }
        .onAppear {
            if item.type == .image, thumb == nil {
                // Tiny thumbnail only; full image stays on disk.
                thumb = store.loadThumbnail(for: item, maxPixel: 48)
            }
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
