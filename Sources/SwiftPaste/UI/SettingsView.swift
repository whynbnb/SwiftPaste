import SwiftUI

struct SettingsView: View {
    @ObservedObject var store: ClipboardStore
    @ObservedObject var prefs: AppPreferences
    var onBack: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    appearanceSection
                    generalSection
                }
                .padding(16)
            }
        }
        // Force rebuild of titles when language changes.
        .id(prefs.localizationRevision)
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
            // Balance trailing space with back button width.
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
