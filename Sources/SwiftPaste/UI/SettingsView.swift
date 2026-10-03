import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var store: ClipboardStore
    @ObservedObject var prefs: AppPreferences
    var onBack: () -> Void
    var onShowAbout: () -> Void

    @State private var confirmClearHistory = false
    @State private var confirmClearFavorites = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.5)
            ThinScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    appearanceSection
                    generalSection
                    privacySection
                    searchSection
                    dataSection
                    diagnosticsSection
                    aboutRow
                }
                .padding(14)
            }
        }
        .id(prefs.localizationRevision)
        .alert(
            L10n.t("settings.clear_history_confirm_title"),
            isPresented: $confirmClearHistory
        ) {
            Button(L10n.t("action.cancel"), role: .cancel) {}
            Button(L10n.t("action.confirm"), role: .destructive) {
                store.clearAll()
            }
        } message: {
            Text(L10n.t("settings.clear_history_confirm_message"))
        }
        .alert(
            L10n.t("settings.clear_favorites_confirm_title"),
            isPresented: $confirmClearFavorites
        ) {
            Button(L10n.t("action.cancel"), role: .cancel) {}
            Button(L10n.t("action.confirm"), role: .destructive) {
                store.clearFavorites()
            }
        } message: {
            Text(L10n.t("settings.clear_favorites_confirm_message"))
        }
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
            Text(L10n.t("settings.title"))
                .font(.system(size: 14, weight: .semibold))
            Spacer()
            Color.clear.frame(width: 62, height: 1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var appearanceSection: some View {
        SettingsCard(title: L10n.t("settings.appearance")) {
            labeledRow(L10n.t("settings.language")) {
                Picker("", selection: $prefs.language) {
                    ForEach(AppLanguage.allCases) { lang in
                        Text(lang.displayName).tag(lang)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: 170, alignment: .trailing)
            }

            Divider().opacity(0.4)

            labeledRow(L10n.t("settings.theme")) {
                Picker("", selection: $prefs.theme) {
                    ForEach(AppTheme.allCases) { theme in
                        Text(theme.displayName).tag(theme)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: 170, alignment: .trailing)
            }

            Divider().opacity(0.4)

            labeledRow(L10n.t("settings.panel_size")) {
                Picker("", selection: $prefs.panelDensity) {
                    ForEach(PanelDensity.allCases) { density in
                        Text(density.displayName).tag(density)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 230, alignment: .trailing)
            }

            Divider().opacity(0.4)

            labeledRow(L10n.t("settings.row_style")) {
                Picker("", selection: $prefs.rowStyle) {
                    ForEach(RowStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 230, alignment: .trailing)
            }

            Divider().opacity(0.4)

            menuBarIconRow
        }
    }

    private var menuBarIconRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.t("settings.menu_bar_icon"))
                .font(.system(size: 12))
            HStack(spacing: 6) {
                ForEach(MenuBarIcon.allCases) { icon in
                    menuBarIconButton(icon)
                }
            }
        }
    }

    private func menuBarIconButton(_ icon: MenuBarIcon) -> some View {
        let selected = prefs.menuBarIcon == icon
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return Button {
            prefs.menuBarIcon = icon
        } label: {
            Image(systemName: icon.symbolName)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(selected ? Color.accentColor : Color.primary)
                .frame(width: 32, height: 32)
                .background(shape.fill(Color.accentColor.opacity(selected ? 0.18 : 0.06)))
                .overlay(
                    shape.strokeBorder(
                        selected ? Color.accentColor.opacity(0.7) : Color.primary.opacity(0.08),
                        lineWidth: selected ? 1 : 0.5
                    )
                )
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .help(icon.displayName)
        .accessibilityLabel(icon.displayName)
    }

    private var generalSection: some View {
        SettingsCard(title: L10n.t("settings.general")) {
            toggleRow(L10n.t("settings.recording"), isOn: Binding(
                get: { store.recordingEnabled },
                set: { store.setRecordingEnabled($0) }
            ))

            Divider().opacity(0.4)

            toggleRow(L10n.t("settings.hotkey"), isOn: $store.hotkeyEnabled)

            if LaunchAtLogin.isSupported {
                Divider().opacity(0.4)

                toggleRow(
                    L10n.t("settings.launch_at_login"),
                    help: prefs.launchAtLogin == .requiresApproval
                        ? L10n.t("settings.launch_at_login_approval")
                        : nil,
                    isOn: Binding(
                        get: { prefs.launchAtLogin.isOn },
                        set: { prefs.setLaunchAtLogin($0) }
                    )
                )
            }

            Divider().opacity(0.4)

            toggleRow(
                L10n.t("settings.hover_preview"),
                help: L10n.t("settings.hover_preview_help"),
                isOn: $prefs.hoverPreviewEnabled
            )

            Divider().opacity(0.4)

            toggleRow(
                L10n.t("settings.record_source_app"),
                help: L10n.t("settings.record_source_app_help"),
                isOn: $prefs.recordSourceApp
            )

            Divider().opacity(0.4)

            toggleRow(
                L10n.t("settings.favorites_enabled"),
                help: L10n.t("settings.favorites_enabled_help"),
                isOn: $prefs.favoritesEnabled
            )

            Divider().opacity(0.4)

            toggleRow(
                L10n.t("settings.search_enabled"),
                help: L10n.t("settings.search_enabled_help"),
                isOn: $prefs.searchEnabled
            )

            Divider().opacity(0.4)

            labeledRow(L10n.t("settings.max_items")) {
                Picker("", selection: $prefs.maxItems) {
                    ForEach(AppPreferences.maxItemOptions, id: \.self) { count in
                        Text(L10n.format("settings.max_items_value", count)).tag(count)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: 120, alignment: .trailing)
            }
        }
    }

    private var privacySection: some View {
        SettingsCard(title: L10n.t("settings.privacy")) {
            toggleRow(
                L10n.t("settings.ignore_concealed"),
                help: L10n.t("settings.ignore_concealed_help"),
                isOn: $prefs.ignoreConcealed
            )

            Divider().opacity(0.4)

            appBlacklistRow
        }
    }

    private var appBlacklistRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("settings.app_blacklist"))
                        .font(.system(size: 12))
                    Text(L10n.t("settings.app_blacklist_help"))
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                addAppMenu
            }

            if prefs.blacklistedApps.isEmpty {
                Text(L10n.t("settings.app_blacklist_empty"))
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            } else {
                VStack(spacing: 4) {
                    ForEach(prefs.blacklistedApps, id: \.self) { bundleID in
                        blacklistEntry(bundleID)
                    }
                }
            }
        }
    }

    private var addAppMenu: some View {
        Menu {
            Button(L10n.t("settings.app_blacklist_frontmost")) {
                if let bundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier {
                    prefs.addBlacklistedApp(bundleID)
                }
            }
            let choices = runningAppChoices
            if !choices.isEmpty {
                Divider()
                ForEach(choices, id: \.self) { bundleID in
                    Button(appName(for: bundleID)) { prefs.addBlacklistedApp(bundleID) }
                }
            }
            Divider()
            Button(L10n.t("settings.app_blacklist_choose")) { chooseApp() }
        } label: {
            Label(L10n.t("settings.app_blacklist_add"), systemImage: "plus")
                .font(.system(size: 11))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private func blacklistEntry(_ bundleID: String) -> some View {
        HStack(spacing: 8) {
            if let icon = appIcon(for: bundleID) {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 18, height: 18)
            } else {
                Image(systemName: "app.dashed")
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
                    .frame(width: 18, height: 18)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(appName(for: bundleID))
                    .font(.system(size: 11))
                Text(bundleID)
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 4)
            Button {
                prefs.removeBlacklistedApp(bundleID)
            } label: {
                Image(systemName: "minus.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L10n.t("action.delete"))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .insetSurface(cornerRadius: 8, opacity: 0.05)
    }

    /// Running regular apps that can still be added to the blacklist.
    private var runningAppChoices: [String] {
        let current = Bundle.main.bundleIdentifier
        let existing = Set(prefs.blacklistedApps)
        var seen = Set<String>()
        var result: [String] = []
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard let bundleID = app.bundleIdentifier,
                  bundleID != current,
                  !existing.contains(bundleID),
                  !seen.contains(bundleID) else { continue }
            seen.insert(bundleID)
            result.append(bundleID)
        }
        return result
    }

    private func appName(for bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return bundleID
        }
        return FileManager.default.displayName(atPath: url.path)
    }

    private func appIcon(for bundleID: String) -> NSImage? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return nil
        }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = L10n.t("settings.app_blacklist_add")
        if panel.runModal() == .OK,
           let url = panel.url,
           let bundleID = Bundle(url: url)?.bundleIdentifier {
            prefs.addBlacklistedApp(bundleID)
        }
    }

    private var searchSection: some View {
        SettingsCard(title: L10n.t("settings.search")) {
            labeledRow(L10n.t("settings.search_engine")) {
                Picker("", selection: $prefs.searchEngine) {
                    ForEach(SearchEngine.allCases) { engine in
                        Text(engine.displayName).tag(engine)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: 170, alignment: .trailing)
            }

            if prefs.searchEngine == .custom {
                Divider().opacity(0.4)

                VStack(alignment: .leading, spacing: 4) {
                    TextField(
                        L10n.t("settings.search_engine_template_placeholder"),
                        text: $prefs.searchEngineTemplate
                    )
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11, design: .monospaced))

                    Text(
                        prefs.searchEngineTemplate.contains("%@")
                            ? L10n.t("settings.search_engine_template_help")
                            : L10n.t("settings.search_engine_template_invalid")
                    )
                    .font(.system(size: 10))
                    .foregroundStyle(prefs.searchEngineTemplate.contains("%@") ? Color.secondary : Color.red)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var dataSection: some View {
        SettingsCard(title: L10n.t("settings.data")) {
            dataRow(
                title: L10n.t("settings.clear_history"),
                subtitle: L10n.format("settings.max_items_value", store.items.count),
                disabled: store.items.isEmpty
            ) {
                confirmClearHistory = true
            }

            if prefs.favoritesEnabled {
                Divider().opacity(0.4)

                dataRow(
                    title: L10n.t("settings.clear_favorites"),
                    subtitle: L10n.format("settings.max_items_value", store.favorites.count),
                    disabled: store.favorites.isEmpty
                ) {
                    confirmClearFavorites = true
                }
            }
        }
    }

    private var diagnosticsSection: some View {
        SettingsCard(title: L10n.t("settings.diagnostics")) {
            toggleRow(
                L10n.t("settings.logging"),
                help: L10n.t("settings.logging_help"),
                isOn: $prefs.loggingEnabled
            )

            Divider().opacity(0.4)

            HStack(spacing: 8) {
                Button(L10n.t("settings.copy_logs")) {
                    let text = AppLog.shared.readAll()
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(text, forType: .string)
                }
                .modernButton()
                .controlSize(.small)

                Button(L10n.t("settings.open_log")) {
                    AppLog.shared.ensureFileExists()
                    NSWorkspace.shared.open(AppLog.shared.fileURL)
                }
                .modernButton()
                .controlSize(.small)

                Spacer()

                Button(L10n.t("settings.clear_logs")) {
                    AppLog.shared.clear()
                }
                .modernButton()
                .controlSize(.small)
            }
            .font(.system(size: 11))
        }
    }

    private var aboutRow: some View {
        Button(action: onShowAbout) {
            HStack(spacing: 10) {
                Image(systemName: "info.circle")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                Text(L10n.t("about.title"))
                    .font(.system(size: 12))
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .insetSurface(cornerRadius: 14, opacity: 0.05)
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func dataRow(title: String, subtitle: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12))
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
            Spacer()
            Button(L10n.t("action.clear"), action: action)
                .font(.system(size: 11))
                .modernButton()
                .controlSize(.small)
                .disabled(disabled)
        }
    }

    private func labeledRow<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 12))
            Spacer()
            content()
        }
    }

    /// A toggle row with the label on the left and the switch right-aligned.
    private func toggleRow(_ title: String, help: String? = nil, isOn: Binding<Bool>) -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12))
                if let help {
                    Text(help)
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
    }
}
