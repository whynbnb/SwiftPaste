import SwiftUI
import AppKit

/// In-panel "About" screen: icon, version, and links to the source and license.
struct AboutView: View {
    var onBack: () -> Void

    @ObservedObject private var prefs = AppPreferences.shared

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.5)
            content
        }
        .id(prefs.localizationRevision)
    }

    private var header: some View {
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
            Text(L10n.t("about.title"))
                .font(.system(size: 14, weight: .semibold))
            Spacer()
            Color.clear.frame(width: 62, height: 1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var content: some View {
        VStack(spacing: 12) {
            appIcon
                .frame(width: 96, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .shadow(color: .black.opacity(0.18), radius: 6, y: 2)

            Text(L10n.t("app.name"))
                .font(.system(size: 17, weight: .semibold))

            Text(L10n.format("about.version", Self.version))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

            VStack(spacing: 8) {
                aboutLink(L10n.t("about.license"), "MIT License", Self.licenseURL)
                aboutLink(L10n.t("about.github"), "whynbnb/SwiftPaste", Self.repositoryURL)
            }
            .padding(.top, 6)

            Spacer(minLength: 0)

            Text(L10n.format("about.copyright", "2026 0x574859"))
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 20)
        .padding(.top, 24)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var appIcon: some View {
        if let icon = Self.bundledAppIcon {
            Image(nsImage: icon)
                .resizable()
                .aspectRatio(contentMode: .fit)
        } else {
            // SwiftPM has no app bundle icon — fall back to the app's glyph.
            IconTile(systemName: "doc.on.clipboard", color: .accentColor, size: 96)
        }
    }

    private func aboutLink(_ title: String, _ value: String, _ url: URL) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Spacer()
            Link(destination: url) {
                HStack(spacing: 4) {
                    Text(value)
                        .font(.system(size: 12))
                    Image(systemName: "arrow.up.right.square")
                        .font(.system(size: 10, weight: .semibold))
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .insetSurface(cornerRadius: 10, opacity: 0.05)
    }

    private static let repositoryURL = URL(string: "https://github.com/whynbnb/SwiftPaste")!
    private static let licenseURL = URL(string: "https://github.com/whynbnb/SwiftPaste/blob/main/LICENSE")!

    private static var version: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.4"
    }

    @MainActor
    private static var bundledAppIcon: NSImage? {
        guard let info = Bundle.main.infoDictionary,
              info["CFBundleIconName"] != nil || info["CFBundleIconFile"] != nil else {
            return nil
        }
        return NSApp.applicationIconImage
    }
}
