import SwiftUI

struct SettingsView: View {
    @ObservedObject var store: ClipboardStore
    @ObservedObject var prefs: AppPreferences
    var onBack: () -> Void

    @State private var confirmClearHistory = false
    @State private var confirmClearFavorites = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    appearanceSection
                    generalSection
                    dataSection
                }
                .padding(16)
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
                    Text(L10n.t("action.back"))
                }
                .font(.system(size: 13, weight: .medium))
            }
            .buttonStyle(.plain)
            Spacer()
            Text(L10n.t("settings.title"))
                .font(.headline)
            Spacer()
            Color.clear.frame(width: 52, height: 1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var appearanceSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle(L10n.t("settings.appearance"))

            labeledRow(L10n.t("settings.language")) {
                Picker("", selection: $prefs.language) {
                    ForEach(AppLanguage.allCases) { lang in
                        Text(lang.displayName).tag(lang)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: 160)
            }

            labeledRow(L10n.t("settings.theme")) {
                Picker("", selection: $prefs.theme) {
                    ForEach(AppTheme.allCases) { theme in
                        Text(theme.displayName).tag(theme)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 220)
            }
        }
    }

    private var generalSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle(L10n.t("settings.general"))

            Toggle(isOn: Binding(
                get: { store.recordingEnabled },
                set: { store.setRecordingEnabled($0) }
            )) {
                Text(L10n.t("settings.recording"))
            }
            .toggleStyle(.switch)
            .controlSize(.small)

            Toggle(isOn: $store.hotkeyEnabled) {
                Text(L10n.t("settings.hotkey"))
            }
            .toggleStyle(.switch)
            .controlSize(.small)

            Toggle(isOn: $prefs.favoritesEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("settings.favorites_enabled"))
                    Text(L10n.t("settings.favorites_enabled_help"))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)

            labeledRow(L10n.t("settings.max_items")) {
                Picker("", selection: $prefs.maxItems) {
                    ForEach(AppPreferences.maxItemOptions, id: \.self) { count in
                        Text(L10n.format("settings.max_items_value", count)).tag(count)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: 120)
            }
        }
    }

    private var dataSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle(L10n.t("settings.data"))

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("settings.clear_history"))
                    Text(L10n.format("settings.max_items_value", store.items.count))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                Button(L10n.t("action.clear")) {
                    confirmClearHistory = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(store.items.isEmpty)
            }

            if prefs.favoritesEnabled {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.t("settings.clear_favorites"))
                        Text(L10n.format("settings.max_items_value", store.favorites.count))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer()
                    Button(L10n.t("action.clear")) {
                        confirmClearFavorites = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(store.favorites.isEmpty)
                }
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
    }

    private func labeledRow<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack {
            Text(title)
            Spacer()
            content()
        }
    }
}
