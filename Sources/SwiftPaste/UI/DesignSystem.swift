import SwiftUI
import AppKit

/// Shared visual constants for the panel and detail popover.
enum PanelMetrics {
    static let width: CGFloat = 380
    static let minWidth: CGFloat = 320
    static let maxWidth: CGFloat = 900
    static let minHeight: CGFloat = 360
    static let maxHeight: CGFloat = 1200
    static let defaultHeight: CGFloat = 620

    static func clampedWidth(_ value: CGFloat) -> CGFloat {
        min(max(value, minWidth), maxWidth)
    }

    static func clampedHeight(_ value: CGFloat) -> CGFloat {
        min(max(value, minHeight), maxHeight)
    }

    /// Fallback system window corner radius (titled windows report their own).
    static let cornerRadius: CGFloat = 16
    static let detailWidth: CGFloat = 320
    static let detailHeight: CGFloat = 420

    /// Longest edge of the hover-preview image. The card's image area is about
    /// 276 × 307 pt, so matching it at the display's pixel scale keeps the
    /// preview crisp on Retina without decoding full-resolution screenshots.
    static func detailPreviewMaxPixel(displayScale: CGFloat) -> CGFloat {
        max(360, ceil(detailWidth * max(displayScale, 1)))
    }
}

/// Per-content-type accent colors and SF Symbols.
enum Palette {
    static func accent(for type: ClipboardContentType) -> Color {
        switch type {
        case .text: return .blue
        case .image: return .purple
        case .file: return .orange
        }
    }

    static func symbol(for type: ClipboardContentType) -> String {
        switch type {
        case .text: return "text.alignleft"
        case .image: return "photo"
        case .file: return "doc"
        }
    }

    /// Text clips get a distinct icon when they span multiple lines: a short
    /// snippet reads as text lines, a longer one as a text page.
    static func symbol(for item: ClipboardItem) -> String {
        if item.type == .text {
            return (item.lineCount ?? 1) > 1 ? "doc.plaintext" : "text.alignleft"
        }
        return symbol(for: item.type)
    }
}

/// Resolves an app's icon and display name from a bundle identifier.
///
/// Results are cached: rows call these on every render, and a LaunchServices
/// lookup plus icon decode per row is wasteful. `NSCache` is thread-safe and
/// evicts under memory pressure.
@MainActor
enum AppInfo {
    // Icons are only ever drawn at ≤32 pt, but `NSWorkspace` hands back full
    // multi-representation app icons (hundreds of px). Store a small raster and
    // cap the cache so a long session with many source apps stays bounded.
    private static let iconCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 64
        cache.totalCostLimit = 2 * 1024 * 1024
        return cache
    }()
    private static let nameCache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 128
        return cache
    }()

    static func icon(forBundleID bundleID: String) -> NSImage? {
        let key = bundleID as NSString
        if let cached = iconCache.object(forKey: key) { return cached }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return nil
        }
        let full = NSWorkspace.shared.icon(forFile: url.path)
        let icon = Self.rasterized(full, pixels: 64) ?? full
        iconCache.setObject(icon, forKey: key, cost: 64 * 64 * 4)
        return icon
    }

    /// Redraws an image into a small bitmap so the original's large
    /// representations can be released.
    private static func rasterized(_ image: NSImage, pixels: Int) -> NSImage? {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixels,
            pixelsHigh: pixels,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }
        let size = NSSize(width: pixels, height: pixels)
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        image.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .copy, fraction: 1)
        let out = NSImage(size: size)
        out.addRepresentation(rep)
        return out
    }

    static func name(forBundleID bundleID: String) -> String {
        let key = bundleID as NSString
        if let cached = nameCache.object(forKey: key) { return cached as String }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return bundleID
        }
        let name = FileManager.default.displayName(atPath: url.path)
        nameCache.setObject(name as NSString, forKey: key)
        return name
    }
}

extension View {
    /// Liquid Glass on macOS 26+, layered material on older systems.
    @ViewBuilder
    func appGlass(
        cornerRadius: CGFloat = 14,
        tint: Color? = nil,
        interactive: Bool = false,
        fallbackMaterial: Material = .regularMaterial
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular.tint(tint).interactive(interactive), in: shape)
        } else {
            self
                .background(fallbackMaterial, in: shape)
                .overlay(shape.strokeBorder(Color.white.opacity(0.06), lineWidth: 0.5))
        }
    }

    /// Subtle translucent surface used for grouped sections and controls.
    func insetSurface(cornerRadius: CGFloat = 12, opacity: Double = 0.06) -> some View {
        background(Color.primary.opacity(opacity), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    /// Native glass button style when available, bordered otherwise.
    @ViewBuilder
    func modernButton() -> some View {
        if #available(macOS 26.0, *) {
            self.buttonStyle(.glass)
        } else {
            self.buttonStyle(.bordered)
        }
    }
}

/// A small rounded square holding a tinted SF Symbol (or an image thumbnail).
struct IconTile: View {
    let systemName: String
    let color: Color
    var size: CGFloat = 32
    var image: NSImage? = nil
    var imageStrategy: ImageThumbnailStrategy = .adaptive

    var body: some View {
        ZStack {
            if let image {
                let corner = RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                let mode = imageStrategy.resolved(aspectRatio: aspectRatio(of: image))
                ZStack {
                    if mode == .fit {
                        corner.fill(Color.primary.opacity(0.06))
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: size, height: size)
                    } else {
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: size, height: size)
                    }
                }
                .clipShape(corner)
                .overlay(corner.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            } else {
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                    .fill(color.opacity(0.16))
                Image(systemName: systemName)
                    .font(.system(size: size * 0.44, weight: .semibold))
                    .foregroundStyle(color)
            }
        }
        .frame(width: size, height: size)
    }

    private func aspectRatio(of image: NSImage) -> CGFloat {
        guard image.size.height > 0 else { return 1 }
        return image.size.width / image.size.height
    }
}

/// Grouped settings section with an optional icon for faster visual scanning.
struct SettingsCard<Content: View>: View {
    let title: String
    let systemImage: String?
    let tint: Color
    let subtitle: String?
    let content: Content

    init(
        title: String,
        systemImage: String? = nil,
        tint: Color = .accentColor,
        subtitle: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.systemImage = systemImage
        self.tint = tint
        self.subtitle = subtitle
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 7) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tint)
                        .frame(width: 18, height: 18)
                        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            content
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .insetSurface(cornerRadius: 14, opacity: 0.05)
    }
}

struct ScrollInfo: Equatable {
    var progress: CGFloat = 0
    var contentHeight: CGFloat = 0
    var viewportHeight: CGFloat = 0
    var isScrolling: Bool = false
}

private final class ScrollAnchorView: NSView {
    var onReady: (@MainActor () -> Void)?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        // AppKit calls this while SwiftUI is committing the view tree; defer so we
        // don't mutate state during the update pass.
        Task { @MainActor [weak self] in self?.onReady?() }
    }
}

/// Reads the enclosing SwiftUI scroll view's offset and reports it back so the
/// thin indicator can be drawn on top without reserving layout space.
struct ScrollInfoReader: NSViewRepresentable {
    @Binding var info: ScrollInfo

    func makeCoordinator() -> Coordinator { Coordinator(info: $info) }

    func makeNSView(context: Context) -> NSView {
        let view = ScrollAnchorView(frame: .zero)
        context.coordinator.anchor = view
        let coordinator = context.coordinator
        view.onReady = { coordinator.connect() }
        coordinator.connect()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        let coordinator = context.coordinator
        coordinator.info = $info
        // Defer: publishing during the SwiftUI update pass causes layout thrash.
        Task { @MainActor in coordinator.connect() }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.stop()
    }

    @MainActor
    final class Coordinator {
        var info: Binding<ScrollInfo>
        weak var anchor: NSView?

        private weak var scrollView: NSScrollView?
        private var clipObserver: NSObjectProtocol?
        private var docObserver: NSObjectProtocol?
        private var hideTask: Task<Void, Never>?
        private var retries = 0
        private var isStopped = false
        private var publishScheduled = false

        init(info: Binding<ScrollInfo>) { self.info = info }

        func connect() {
            guard !isStopped, let anchor else { return }
            guard let scrollView = anchor.enclosingScrollView else {
                guard retries < 12 else { return }
                retries += 1
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(50))
                    self?.connect()
                }
                return
            }
            retries = 0

            if self.scrollView !== scrollView {
                self.scrollView = scrollView
                let clip = scrollView.contentView
                clip.postsBoundsChangedNotifications = true
                clipObserver.map(NotificationCenter.default.removeObserver)
                clipObserver = NotificationCenter.default.addObserver(
                    forName: NSView.boundsDidChangeNotification,
                    object: clip,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.handleScroll() }
                }
                observeDocument(of: scrollView)
            }
            publishSoon()
        }

        func stop() {
            isStopped = true
            hideTask?.cancel()
            publishScheduled = false
            if let clipObserver { NotificationCenter.default.removeObserver(clipObserver) }
            if let docObserver { NotificationCenter.default.removeObserver(docObserver) }
            clipObserver = nil
            docObserver = nil
        }

        private func observeDocument(of scrollView: NSScrollView) {
            guard let doc = scrollView.documentView else { return }
            doc.postsFrameChangedNotifications = true
            docObserver.map(NotificationCenter.default.removeObserver)
            docObserver = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: doc,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.publishSoon() }
            }
        }

        /// Coalesces and defers the state write to the next runloop turn so we
        /// never mutate SwiftUI state during a view update.
        private func publishSoon() {
            guard !isStopped, !publishScheduled else { return }
            publishScheduled = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.publishScheduled = false
                self.publish()
            }
        }

        private func publish() {
            guard !isStopped, let scrollView else { return }
            let clip = scrollView.contentView
            let contentHeight = scrollView.documentView?.frame.height ?? 0
            let viewportHeight = clip.bounds.height
            let visible = clip.documentVisibleRect
            let doc = clip.documentView?.bounds ?? .zero
            let maxScroll = doc.height - visible.height

            let progress: CGFloat
            if maxScroll <= 0 {
                progress = 0
            } else if clip.documentView?.isFlipped ?? true {
                progress = max(0, min(1, (visible.minY - doc.minY) / maxScroll))
            } else {
                progress = max(0, min(1, (doc.maxY - visible.maxY) / maxScroll))
            }

            var next = info.wrappedValue
            next.progress = progress
            next.contentHeight = contentHeight
            next.viewportHeight = viewportHeight
            if next != info.wrappedValue {
                info.wrappedValue = next
            }
        }

        private func handleScroll() {
            guard !isStopped else { return }
            // Bounds notifications fire during AppKit layout, which is inside
            // SwiftUI's view update. Never touch the binding synchronously here —
            // defer every write to the next runloop turn.
            publishSoon()
            if !info.wrappedValue.isScrolling {
                Task { @MainActor [weak self] in
                    guard let self, !self.info.wrappedValue.isScrolling else { return }
                    var value = self.info.wrappedValue
                    value.isScrolling = true
                    self.info.wrappedValue = value
                }
            }
            hideTask?.cancel()
            hideTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(700))
                guard let self, !Task.isCancelled else { return }
                var value = self.info.wrappedValue
                value.isScrolling = false
                self.info.wrappedValue = value
            }
        }
    }
}

/// A `ScrollView` that hides the system scroller and shows a very thin floating
/// indicator only while scrolling. It never takes layout space.
struct ThinScrollView<Content: View>: View {
    @ViewBuilder var content: Content

    @State private var info = ScrollInfo()

    var body: some View {
        ScrollView {
            content.background(ScrollInfoReader(info: $info).frame(width: 0, height: 0))
        }
        .scrollIndicators(.never)
        .overlay(alignment: .topTrailing) { indicator }
    }

    @ViewBuilder
    private var indicator: some View {
        let overflow = info.contentHeight - info.viewportHeight
        if overflow > 1, info.viewportHeight > 0 {
            let inset: CGFloat = 2
            let width: CGFloat = 4
            let track = max(1, info.viewportHeight - inset * 2)
            let knob = max(24, min(track, track * (info.viewportHeight / info.contentHeight)))

            Capsule(style: .continuous)
                .fill(Color.secondary.opacity(0.45))
                .frame(width: width, height: knob)
                .offset(y: inset + (track - knob) * info.progress)
                .padding(.trailing, inset)
                .opacity(info.isScrolling ? 1 : 0)
                .animation(.easeOut(duration: 0.18), value: info.isScrolling)
                .allowsHitTesting(false)
        }
    }
}
