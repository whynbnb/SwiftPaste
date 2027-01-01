import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Shared backup operation state so navigating away from Settings (or
/// reopening the panel) can't hide an in-flight export/import or start a
/// second one concurrently.
struct PendingBackupImport: Identifiable {
    let id = UUID()
    let backup: BackupService.ImportedBackup
    let historyCount: Int
    let favoriteCount: Int
    let snippetCount: Int
    let skippedCount: Int
    let mode: BackupImportMode
}

@MainActor
final class BackupCoordinator: ObservableObject {
    static let shared = BackupCoordinator()

    enum Operation {
        case export
        case importBackup
    }

    @Published var operation: Operation?
    @Published var pendingImport: PendingBackupImport?
    @Published var notice: String?
    @Published var error: String?

    private init() {}
}

/// Shared maintenance state so a long database compaction or cleanup notice
/// survives navigating away from Settings and prevents overlapping operations.
@MainActor
final class MaintenanceCoordinator: ObservableObject {
    static let shared = MaintenanceCoordinator()

    @Published var isCompacting = false
    @Published var notice: String?
    @Published var error: String?

    private init() {}
}

private struct PendingTrim: Identifiable {
    let id = UUID()
    let limit: Int
    let removedCount: Int
    let bytes: Int64
}

private struct PendingCleanup: Identifiable {
    let id = UUID()
    let count: Int
    let cutoff: Date
}

private struct PendingOrphanCleanup: Identifiable {
    let id = UUID()
    let count: Int
    let bytes: Int64
}

private struct PendingStorageCleanup: Identifiable {
    let id = UUID()
    let plan: StorageLimitPlanResult
}

private struct PendingTypeCleanup: Identifiable {
    let id = UUID()
    let plan: TypeCleanupPlanResult
}

private struct StorageStatsKey: Equatable {
    let historyCount: Int
    let favoriteCount: Int
    let maxItems: Int
    let refreshToken: Int
}

struct SettingsView: View {
    @ObservedObject var store: ClipboardStore
    @ObservedObject var prefs: AppPreferences
    @ObservedObject var router: PanelRouter
    var onBack: () -> Void
    var onShowAbout: () -> Void

    @State private var confirmClearHistory = false
    @State private var confirmClearFavorites = false
    @State private var customLimitText = ""
    @State private var showCustomLimitEditor = false
    @State private var pendingTrim: PendingTrim?
    @State private var trimRequestID = UUID()
    @State private var storageBytes: Int64?
    @State private var databaseStats: DatabaseMaintenanceStats?
    @State private var payloadBreakdown: StorageBreakdown?
    @State private var storageRevision = 0
    @State private var pendingCleanup: PendingCleanup?
    @State private var pendingOrphanCleanup: PendingOrphanCleanup?
    @State private var pendingStorageCleanup: PendingStorageCleanup?
    @State private var pendingTypeCleanup: PendingTypeCleanup?
    @State private var typeCleanupBusy = false
    @State private var showCustomStorageLimitEditor = false
    @State private var customStorageLimitText = ""
    @State private var storageLimitBusy = false
    @State private var pendingSettingsImport: SettingsBackup?
    @State private var settingsNotice: String?
    @State private var settingsError: String?
    @State private var isCheckingIntegrity = false
    @State private var integrityNotice: String?
    @State private var integrityFailed = false
    @State private var cleanupAmountText = ""
    @State private var panelWidthText = ""
    @State private var panelHeightText = ""
    @FocusState private var cleanupAmountFocused: Bool
    @State private var backupRange: BackupRangePreset = .all
    @State private var backupImportMode: BackupImportMode = .merge
    @State private var backupPassword = ""
    @State private var newContentPattern = ""
    @State private var backupCustomStart = Calendar.current.date(
        byAdding: .month,
        value: -1,
        to: Date()
    ) ?? Date()
    @State private var backupCustomEnd = Date()
    @AppStorage("settingsAdvancedMode") private var showAdvanced = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var snippets = SnippetStore.shared
    @ObservedObject private var backup = BackupCoordinator.shared
    @ObservedObject private var backupScheduler = BackupScheduler.shared
    @ObservedObject private var maintenance = MaintenanceCoordinator.shared

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.5)
            ThinScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    overviewCard
                    appearanceSection
                    generalSection
                    privacySection
                    maintenanceSection
                    if showAdvanced {
                        searchSection
                    }
                    dataSection
                    if showAdvanced {
                        diagnosticsSection
                    } else {
                        advancedHintCard
                    }
                    aboutRow
                }
                .padding(14)
                .animation(
                    reduceMotion ? nil : .easeInOut(duration: 0.18),
                    value: showAdvanced
                )
            }
        }
        .id(prefs.localizationRevision)
        .onAppear {
            cleanupAmountText = String(prefs.cleanupAmount)
            panelWidthText = String(prefs.panelWidth)
            panelHeightText = String(prefs.panelHeight)
        }
        .onChange(of: prefs.cleanupAmount) { _, newValue in
            cleanupAmountText = String(newValue)
        }
        .onChange(of: prefs.panelWidth) { _, newValue in
            panelWidthText = String(newValue)
        }
        .onChange(of: prefs.panelHeight) { _, newValue in
            panelHeightText = String(newValue)
        }
        .task(id: storageStatsKey) {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let itemsSnapshot = store.items
            let favoritesSnapshot = store.favorites
            let currentPayloadPath = store.currentClipboard?.payloadRelativePath
            let result = await Task.detached(priority: .utility) {
                (
                    DiskStorage.shared.storageSizeOnDisk(
                        excludingTopLevelDirectories: DiskStorage.transientStorageDirectories
                    ),
                    DiskStorage.shared.databaseMaintenanceStats(),
                    DiskStorage.shared.storageBreakdown(
                        items: itemsSnapshot,
                        favorites: favoritesSnapshot,
                        currentPayloadPath: currentPayloadPath
                    )
                )
            }.value
            guard !Task.isCancelled else { return }
            storageBytes = result.0
            databaseStats = result.1
            payloadBreakdown = result.2
        }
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
        .alert(
            L10n.t(backup.pendingImport?.mode == .replace
                   ? "backup.replace_confirm_title"
                   : "backup.import_confirm_title"),
            isPresented: Binding(
                get: { backup.pendingImport != nil },
                set: { if !$0, backup.pendingImport != nil { cancelPendingImport() } }
            ),
            presenting: backup.pendingImport
        ) { pending in
            Button(L10n.t("action.cancel"), role: .cancel) {
                cancelPendingImport()
            }
            if pending.mode == .replace {
                Button(L10n.t("action.replace"), role: .destructive) {
                    confirmPendingImport(pending)
                }
            } else {
                Button(L10n.t("action.import")) {
                    confirmPendingImport(pending)
                }
            }
        } message: { pending in
            if pending.mode == .replace {
                Text(L10n.format(
                    "backup.replace_confirm_message",
                    pending.historyCount,
                    pending.favoriteCount,
                    pending.snippetCount
                ))
            } else {
                Text(L10n.format(
                    "backup.import_confirm_message",
                    pending.historyCount,
                    pending.favoriteCount,
                    pending.snippetCount,
                    pending.skippedCount
                ))
            }
        }
        .alert(
            L10n.t("backup.failed"),
            isPresented: Binding(
                get: { backup.error != nil },
                set: { if !$0 { backup.error = nil } }
            )
        ) {
            Button(L10n.t("action.ok"), role: .cancel) {}
        } message: {
            Text(backup.error ?? "")
        }
        .alert(
            L10n.t("maintenance.failed"),
            isPresented: Binding(
                get: { maintenance.error != nil },
                set: { if !$0 { maintenance.error = nil } }
            )
        ) {
            Button(L10n.t("action.ok"), role: .cancel) {}
        } message: {
            Text(maintenance.error ?? "")
        }
        .alert(
            L10n.t("maintenance.cleanup_confirm_title"),
            isPresented: Binding(
                get: { pendingCleanup != nil },
                set: { if !$0 { pendingCleanup = nil } }
            ),
            presenting: pendingCleanup
        ) { pending in
            Button(L10n.t("action.cancel"), role: .cancel) { pendingCleanup = nil }
            Button(L10n.t("action.confirm"), role: .destructive) {
                pendingCleanup = nil
                let removed = store.cleanupHistory(olderThan: pending.cutoff)
                if removed > 0 {
                    maintenance.notice = L10n.format("maintenance.cleanup_done", removed)
                    storageRevision &+= 1
                    if prefs.autoCompactAfterCleanup {
                        beginCompactDatabase()
                    }
                }
            }
        } message: { pending in
            Text(L10n.format(
                "maintenance.cleanup_confirm_message",
                pending.count,
                pending.cutoff.formatted(date: .abbreviated, time: .omitted)
            ))
        }
        .alert(
            L10n.t("maintenance.orphan_confirm_title"),
            isPresented: Binding(
                get: { pendingOrphanCleanup != nil },
                set: { if !$0 { pendingOrphanCleanup = nil } }
            ),
            presenting: pendingOrphanCleanup
        ) { pending in
            Button(L10n.t("action.cancel"), role: .cancel) { pendingOrphanCleanup = nil }
            Button(L10n.t("action.confirm"), role: .destructive) {
                pendingOrphanCleanup = nil
                beginOrphanCleanup()
            }
        } message: { pending in
            Text(L10n.format(
                "maintenance.orphan_confirm_message",
                pending.count,
                Self.formatBytes(pending.bytes)
            ))
        }
        .alert(
            L10n.t("settings.import_confirm_title"),
            isPresented: Binding(
                get: { pendingSettingsImport != nil },
                set: { if !$0 { pendingSettingsImport = nil } }
            ),
            presenting: pendingSettingsImport
        ) { settings in
            Button(L10n.t("action.cancel"), role: .cancel) { pendingSettingsImport = nil }
            Button(L10n.t("action.confirm")) {
                pendingSettingsImport = nil
                SettingsTransfer.apply(settings, to: prefs)
                settingsNotice = L10n.t("settings.import_done")
                storageRevision &+= 1
                Task { @MainActor in
                    if let result = await store.enforceStorageLimitIfNeeded(),
                       result.removedCount > 0 {
                        maintenance.notice = L10n.format(
                            "maintenance.storage_limit_done",
                            result.removedCount,
                            Self.formatBytes(result.estimatedBytes)
                        )
                        storageRevision &+= 1
                    }
                }
            }
        } message: { _ in
            Text(L10n.t("settings.import_confirm_message"))
        }
        .alert(
            L10n.t("settings.transfer_failed"),
            isPresented: Binding(
                get: { settingsError != nil },
                set: { if !$0 { settingsError = nil } }
            )
        ) {
            Button(L10n.t("action.ok"), role: .cancel) {}
        } message: {
            Text(settingsError ?? "")
        }
        .alert(
            L10n.t("maintenance.storage_limit_confirm_title"),
            isPresented: Binding(
                get: { pendingStorageCleanup != nil },
                set: { if !$0 { pendingStorageCleanup = nil } }
            ),
            presenting: pendingStorageCleanup
        ) { pending in
            Button(L10n.t("action.cancel"), role: .cancel) { pendingStorageCleanup = nil }
            Button(L10n.t("action.confirm"), role: .destructive) {
                pendingStorageCleanup = nil
                let result = store.applyStorageLimitPlan(pending.plan)
                if result.removedCount > 0 {
                    maintenance.notice = L10n.format(
                        "maintenance.storage_limit_done",
                        result.removedCount,
                        Self.formatBytes(result.estimatedBytes)
                    )
                    storageRevision &+= 1
                }
            }
        } message: { pending in
            Text(L10n.format(
                "maintenance.storage_limit_confirm_message",
                pending.plan.itemIDs.count,
                Self.formatBytes(pending.plan.estimatedBytes)
            ))
        }
        .alert(
            L10n.t("maintenance.type_cleanup_confirm_title"),
            isPresented: Binding(
                get: { pendingTypeCleanup != nil },
                set: { if !$0 { pendingTypeCleanup = nil } }
            ),
            presenting: pendingTypeCleanup
        ) { pending in
            Button(L10n.t("action.cancel"), role: .cancel) { pendingTypeCleanup = nil }
            Button(L10n.t("action.confirm"), role: .destructive) {
                pendingTypeCleanup = nil
                let removed = store.applyTypeCleanup(pending.plan)
                if removed > 0 {
                    maintenance.notice = L10n.format(
                        "maintenance.type_cleanup_done",
                        removed,
                        Self.typeName(pending.plan.type),
                        Self.formatBytes(pending.plan.estimatedBytes)
                    )
                    storageRevision &+= 1
                    if prefs.autoCompactAfterCleanup {
                        beginCompactDatabase()
                    }
                }
            }
        } message: { pending in
            Text(L10n.format(
                "maintenance.type_cleanup_confirm_message",
                pending.plan.itemIDs.count,
                Self.typeName(pending.plan.type),
                Self.formatBytes(pending.plan.estimatedBytes)
            ))
        }
        .alert(
            L10n.t("settings.storage_limit_custom_title"),
            isPresented: $showCustomStorageLimitEditor
        ) {
            TextField(L10n.t("settings.storage_limit_custom_placeholder"), text: $customStorageLimitText)
            Button(L10n.t("action.cancel"), role: .cancel) {}
            Button(L10n.t("action.confirm")) {
                let digits = customStorageLimitText.filter(\.isNumber)
                guard let value = Int(digits), value > 0 else { return }
                let clamped = AppPreferences.normalizedStorageLimitMB(value)
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(120))
                    prefs.storageLimitMB = clamped
                    applyStorageLimitAfterChangeIfNeeded()
                }
            }
        } message: {
            Text(L10n.t("settings.storage_limit_custom_message"))
        }
        .alert(
            L10n.t("settings.max_items_custom_title"),
            isPresented: $showCustomLimitEditor
        ) {
            TextField(L10n.t("settings.max_items_custom_placeholder"), text: $customLimitText)
            Button(L10n.t("action.cancel"), role: .cancel) {}
            Button(L10n.t("action.confirm")) {
                let digits = customLimitText.filter(\.isNumber)
                guard let value = Int(digits), value > 0 else { return }
                let clamped = min(
                    max(value, AppPreferences.customLimitRange.lowerBound),
                    AppPreferences.customLimitRange.upperBound
                )
                // Let this alert dismiss before a possible trim confirmation.
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(120))
                    requestLimitChange(clamped)
                }
            }
        } message: {
            Text(L10n.t("settings.max_items_custom_message"))
        }
        .alert(
            L10n.t("settings.max_items_trim_title"),
            isPresented: Binding(
                get: { pendingTrim != nil },
                set: { if !$0 { pendingTrim = nil } }
            ),
            presenting: pendingTrim
        ) { pending in
            Button(L10n.t("action.cancel"), role: .cancel) { pendingTrim = nil }
            Button(L10n.t("action.confirm"), role: .destructive) {
                pendingTrim = nil
                prefs.maxItems = pending.limit
            }
        } message: { pending in
            Text(L10n.format(
                "settings.max_items_trim_message",
                pending.removedCount,
                Self.formatBytes(pending.bytes)
            ))
        }
    }

    private var storageStatsKey: StorageStatsKey {
        StorageStatsKey(
            historyCount: store.items.count,
            favoriteCount: store.favorites.count,
            maxItems: prefs.maxItems,
            refreshToken: storageRevision
        )
    }

    private var storageUsageText: String {
        let bytes = storageBytes.map(Self.formatBytes) ?? "…"
        return L10n.format("settings.max_items_usage", store.items.count, bytes)
    }

    private var header: some View {
        ZStack {
            VStack(spacing: 1) {
                Text(L10n.t("settings.title"))
                    .font(.system(size: 14, weight: .semibold))
                Text(L10n.t(
                    showAdvanced
                        ? "settings.mode.advanced_mode"
                        : "settings.mode.simple"
                ))
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(.tertiary)
            }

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
                    setAdvanced(!showAdvanced)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 10, weight: .semibold))
                        Text(L10n.t("settings.mode.advanced"))
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(showAdvanced ? Color.accentColor : Color.secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        (showAdvanced ? Color.accentColor : Color.primary)
                            .opacity(showAdvanced ? 0.15 : 0.06),
                        in: Capsule()
                    )
                    .overlay(
                        Capsule().strokeBorder(
                            showAdvanced
                                ? Color.accentColor.opacity(0.45)
                                : Color.primary.opacity(0.08),
                            lineWidth: 0.5
                        )
                    )
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(L10n.t(
                    showAdvanced
                        ? "settings.mode.show_simple"
                        : "settings.mode.show_advanced"
                ))
                .accessibilityLabel(L10n.t(
                    showAdvanced
                        ? "settings.mode.show_simple"
                        : "settings.mode.show_advanced"
                ))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private func setAdvanced(_ enabled: Bool) {
        if !enabled {
            // Hidden advanced controls must not silently affect simple-mode actions.
            backupImportMode = .merge
            backupRange = .all
            backupPassword = ""
        }
        if reduceMotion {
            showAdvanced = enabled
        } else {
            withAnimation(.easeInOut(duration: 0.18)) {
                showAdvanced = enabled
            }
        }
    }

    private var overviewCard: some View {
        HStack(spacing: 8) {
            overviewMetric(
                icon: "clock.arrow.circlepath",
                tint: .blue,
                value: "\(store.items.count)",
                label: L10n.t("tab.history")
            )
            overviewMetric(
                icon: "star.fill",
                tint: .orange,
                value: "\(store.favorites.count)",
                label: L10n.t("tab.favorites")
            )
            overviewMetric(
                icon: "bookmark.fill",
                tint: .purple,
                value: "\(snippets.snippets.count)",
                label: L10n.t("snippets.title")
            )
            overviewMetric(
                icon: "internaldrive.fill",
                tint: .green,
                value: storageBytes.map(Self.formatBytes) ?? "…",
                label: L10n.t("settings.overview.storage")
            )
        }
        .padding(10)
        .frame(maxWidth: .infinity)
        .insetSurface(cornerRadius: 14, opacity: 0.05)
    }

    private func overviewMetric(
        icon: String,
        tint: Color,
        value: String,
        label: String
    ) -> some View {
        VStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 22, height: 22)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .accessibilityHidden(true)
            Text(value)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label) \(value)")
    }

    private var advancedHintCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("settings.advanced_hint_title"))
                        .font(.system(size: 12, weight: .medium))
                    Text(L10n.t("settings.advanced_hint_body"))
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Button {
                setAdvanced(true)
            } label: {
                HStack(spacing: 4) {
                    Text(L10n.t("settings.advanced_show"))
                        .font(.system(size: 11, weight: .medium))
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                }
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    Color.accentColor.opacity(0.10),
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                )
                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.t("settings.advanced_show"))
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .insetSurface(cornerRadius: 14, opacity: 0.05)
    }

    private var appearanceSection: some View {
        SettingsCard(
            title: L10n.t("settings.appearance"),
            systemImage: "paintbrush.fill",
            tint: .pink
        ) {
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

            if showAdvanced {
                Divider().opacity(0.4)

                VStack(alignment: .leading, spacing: 6) {
                    toggleRow(
                        L10n.t("settings.custom_panel_size"),
                        help: L10n.t("settings.custom_panel_size_help"),
                        isOn: $prefs.useCustomPanelSize,
                        advanced: true
                    )
                    if prefs.useCustomPanelSize {
                        HStack(spacing: 10) {
                            panelDimensionField(
                                title: L10n.t("settings.panel_width"),
                                text: $panelWidthText,
                                range: Int(PanelMetrics.minWidth)...Int(PanelMetrics.maxWidth),
                                commit: commitPanelDimensions
                            )
                            panelDimensionField(
                                title: L10n.t("settings.panel_height"),
                                text: $panelHeightText,
                                range: Int(PanelMetrics.minHeight)...Int(PanelMetrics.maxHeight),
                                commit: commitPanelDimensions
                            )
                        }
                    }
                }

                Divider().opacity(0.4)

                VStack(alignment: .leading, spacing: 6) {
                    labeledRow(L10n.t("settings.image_thumbnail"), advanced: true) {
                        Picker("", selection: $prefs.imageThumbnailStrategy) {
                            ForEach(ImageThumbnailStrategy.allCases) { strategy in
                                Text(strategy.displayName).tag(strategy)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 230, alignment: .trailing)
                    }
                    Text(L10n.t("settings.image_thumbnail_help"))
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Divider().opacity(0.4)

                labeledRow(L10n.t("settings.history_layout"), advanced: true) {
                    Picker("", selection: $prefs.historyListLayout) {
                        ForEach(HistoryListLayout.allCases) { layout in
                            Text(layout.displayName).tag(layout)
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
    }

    private func panelDimensionField(
        title: String,
        text: Binding<String>,
        range: ClosedRange<Int>,
        commit: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            TextField("", text: text)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11, design: .monospaced))
                .multilineTextAlignment(.trailing)
                .frame(width: 58)
                .onSubmit(commit)
                .accessibilityLabel(title)
            Text("pt")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
        }
        .help("\(range.lowerBound)–\(range.upperBound) pt")
    }

    private func commitPanelDimensions() {
        if let value = Int(panelWidthText.trimmingCharacters(in: .whitespaces)) {
            prefs.panelWidth = value
        }
        if let value = Int(panelHeightText.trimmingCharacters(in: .whitespaces)) {
            prefs.panelHeight = value
        }
        panelWidthText = String(prefs.panelWidth)
        panelHeightText = String(prefs.panelHeight)
    }

    private var menuBarIconRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            rowTitle(L10n.t("settings.menu_bar_icon"), advanced: true)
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
        SettingsCard(
            title: L10n.t("settings.general"),
            systemImage: "gearshape.fill",
            tint: .gray
        ) {
            toggleRow(L10n.t("settings.recording"), isOn: Binding(
                get: { store.recordingEnabled },
                set: { store.setRecordingEnabled($0) }
            ))

            Divider().opacity(0.4)

            toggleRow(L10n.t("settings.hotkey"), isOn: $store.hotkeyEnabled)

            Divider().opacity(0.4)

            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("settings.hotkey_shortcut"))
                        .font(.system(size: 12))
                    Text(L10n.t("settings.hotkey_help"))
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                ShortcutRecorderView(prefs: prefs, router: router)
                    .disabled(!store.hotkeyEnabled)
                    .opacity(store.hotkeyEnabled ? 1 : 0.4)
            }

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

            if showAdvanced {
                Divider().opacity(0.4)

                toggleRow(
                    L10n.t("settings.record_source_app"),
                    help: L10n.t("settings.record_source_app_help"),
                    isOn: $prefs.recordSourceApp,
                    advanced: true
                )

                Divider().opacity(0.4)

                toggleRow(
                    L10n.t("settings.promote_on_copy"),
                    help: L10n.t("settings.promote_on_copy_help"),
                    isOn: $prefs.promoteOnCopy,
                    advanced: true
                )

                Divider().opacity(0.4)

                toggleRow(
                    L10n.t("settings.favorites_enabled"),
                    help: L10n.t("settings.favorites_enabled_help"),
                    isOn: $prefs.favoritesEnabled,
                    advanced: true
                )

                Divider().opacity(0.4)

                toggleRow(
                    L10n.t("settings.search_enabled"),
                    help: L10n.t("settings.search_enabled_help"),
                    isOn: $prefs.searchEnabled,
                    advanced: true
                )
            }
        }
    }

    private var privacySection: some View {
        SettingsCard(
            title: L10n.t("settings.privacy"),
            systemImage: "hand.raised.fill",
            tint: .blue
        ) {
            toggleRow(
                L10n.t("settings.lock_panel"),
                help: L10n.t("settings.lock_panel_help"),
                isOn: $prefs.lockPanel
            )

            Divider().opacity(0.4)

            toggleRow(
                L10n.t("settings.ignore_sensitive"),
                help: L10n.t("settings.ignore_sensitive_help"),
                isOn: $prefs.ignoreSensitiveContent
            )

            Divider().opacity(0.4)

            clearClipboardRow

            if showAdvanced {
                Divider().opacity(0.4)

                toggleRow(
                    L10n.t("settings.ignore_concealed"),
                    help: L10n.t("settings.ignore_concealed_help"),
                    isOn: $prefs.ignoreConcealed,
                    advanced: true
                )

                Divider().opacity(0.4)

                contentPatternRow

                Divider().opacity(0.4)

                toggleRow(
                    L10n.t("settings.clear_clipboard_sleep"),
                    help: L10n.t("settings.clear_clipboard_sleep_help"),
                    isOn: $prefs.clearClipboardOnSleep,
                    advanced: true
                )

                Divider().opacity(0.4)

                toggleRow(
                    L10n.t("settings.clear_clipboard_quit"),
                    help: L10n.t("settings.clear_clipboard_quit_help"),
                    isOn: $prefs.clearClipboardOnQuit,
                    advanced: true
                )

                Divider().opacity(0.4)

                appBlacklistRow
            }
        }
    }

    private var clearClipboardRow: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.t("settings.clear_clipboard"))
                    .font(.system(size: 12))
                Text(L10n.t("settings.clear_clipboard_help"))
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Picker("", selection: $prefs.clipboardClearMinutes) {
                Text(L10n.t("settings.clear_clipboard_off")).tag(0)
                ForEach(AppSettings.clipboardClearOptions, id: \.self) { minutes in
                    Text(L10n.format("settings.clear_clipboard_minutes", minutes)).tag(minutes)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(maxWidth: 120, alignment: .trailing)
        }
    }

    private var contentPatternRow: some View {
        let trimmedPattern = newContentPattern.trimmingCharacters(in: .whitespacesAndNewlines)
        let patternValid = ContentPrivacyFilter.validates(pattern: trimmedPattern)
        return VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                rowTitle(L10n.t("settings.content_patterns"), advanced: true)
                Text(L10n.t("settings.content_patterns_help"))
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !prefs.ignoredContentPatterns.isEmpty {
                VStack(spacing: 2) {
                    ForEach(prefs.ignoredContentPatterns, id: \.self) { pattern in
                        HStack(spacing: 6) {
                            Text(pattern)
                                .font(.system(size: 11, design: .monospaced))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 4)
                            Button {
                                prefs.removeIgnoredContentPattern(pattern)
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(L10n.t("action.delete"))
                            .accessibilityLabel(L10n.t("action.delete"))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .insetSurface(cornerRadius: 8, opacity: 0.05)
                    }
                }
            }
            HStack(spacing: 6) {
                TextField(L10n.t("settings.content_patterns_placeholder"), text: $newContentPattern)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11, design: .monospaced))
                    .onSubmit {
                        if patternValid {
                            prefs.addIgnoredContentPattern(trimmedPattern)
                            newContentPattern = ""
                        }
                    }
                Button {
                    prefs.addIgnoredContentPattern(trimmedPattern)
                    newContentPattern = ""
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(patternValid ? Color.accentColor : Color.secondary.opacity(0.4))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!patternValid)
                .help(L10n.t("settings.content_patterns_add"))
                .accessibilityLabel(L10n.t("settings.content_patterns_add"))
            }
            if !trimmedPattern.isEmpty, !patternValid {
                Text(L10n.t("settings.content_patterns_invalid"))
                    .font(.system(size: 10))
                    .foregroundStyle(.red)
            }
        }
    }

    private var appBlacklistRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    rowTitle(L10n.t("settings.app_blacklist"), advanced: true)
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
                let bundleID = MenuBarController.lastExternalBundleID
                    ?? NSWorkspace.shared.frontmostApplication?.bundleIdentifier
                if let bundleID {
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
            .accessibilityLabel(L10n.t("action.delete"))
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
        AppInfo.name(forBundleID: bundleID)
    }

    private func appIcon(for bundleID: String) -> NSImage? {
        AppInfo.icon(forBundleID: bundleID)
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
        SettingsCard(
            title: L10n.t("settings.search"),
            systemImage: "magnifyingglass",
            tint: .blue
        ) {
            labeledRow(L10n.t("settings.search_engine"), advanced: true) {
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

    private var maintenanceSection: some View {
        SettingsCard(
            title: L10n.t("settings.maintenance"),
            systemImage: "internaldrive.fill",
            tint: .green
        ) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(L10n.t("settings.max_items"))
                        .font(.system(size: 12))
                    Spacer()
                    Picker("", selection: Binding(
                        get: { prefs.maxItems },
                        set: { newValue in
                            if newValue == AppPreferences.customLimitTag {
                                customLimitText = prefs.maxItems > 0
                                    ? String(prefs.maxItems)
                                    : ""
                                showCustomLimitEditor = true
                            } else {
                                requestLimitChange(newValue)
                            }
                        }
                    )) {
                        ForEach(AppPreferences.maxItemOptions, id: \.self) { count in
                            Text(L10n.format("settings.max_items_value", count)).tag(count)
                        }
                        Text(L10n.t("settings.max_items_unlimited"))
                            .tag(AppPreferences.unlimitedLimit)
                        if prefs.maxItems > 0,
                           !AppPreferences.maxItemOptions.contains(prefs.maxItems) {
                            Text(L10n.format("settings.max_items_value", prefs.maxItems))
                                .tag(prefs.maxItems)
                        }
                        Divider()
                        Text(L10n.t("settings.max_items_custom"))
                            .tag(AppPreferences.customLimitTag)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(maxWidth: 140, alignment: .trailing)
                }
                Text(storageUsageText)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }

            Divider().opacity(0.4)

            toggleRow(
                L10n.t("settings.auto_cleanup"),
                help: L10n.t("settings.auto_cleanup_help"),
                isOn: $prefs.autoCleanupEnabled
            )

            Divider().opacity(0.4)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(L10n.t("settings.cleanup_older_than"))
                        .font(.system(size: 12))
                    Spacer(minLength: 6)
                    TextField("", text: $cleanupAmountText)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11, design: .monospaced))
                        .multilineTextAlignment(.trailing)
                        .frame(width: 52)
                        .focused($cleanupAmountFocused)
                        .onSubmit { commitCleanupAmount() }
                        .onChange(of: cleanupAmountFocused) { _, focused in
                            if !focused { commitCleanupAmount() }
                        }
                    Picker("", selection: $prefs.cleanupUnit) {
                        ForEach(CleanupUnit.allCases) { unit in
                            Text(unit.displayName).tag(unit)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 126)
                }
                Text(cleanupRuleSummary)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if showAdvanced || expiredHistoryCount > 0 {
                Divider().opacity(0.4)

                dataRow(
                    title: L10n.t("settings.manual_cleanup"),
                    subtitle: cleanupExpiredSubtitle,
                    actionTitle: L10n.t("action.clean_now"),
                    disabled: backup.operation != nil || maintenance.isCompacting || expiredHistoryCount == 0,
                    advanced: true
                ) {
                    requestManualCleanup()
                }
            }

            Divider().opacity(0.4)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(L10n.t("settings.storage_limit"))
                        .font(.system(size: 12))
                    Spacer(minLength: 6)
                    Picker("", selection: Binding(
                        get: { prefs.storageLimitMB },
                        set: { handleStorageLimitSelection($0) }
                    )) {
                        Text(L10n.t("settings.storage_limit_off"))
                            .tag(0)
                        ForEach(AppPreferences.storageLimitOptionsMB, id: \.self) { mb in
                            Text(Self.formatBytes(Int64(mb) * 1024 * 1024)).tag(mb)
                        }
                        if prefs.storageLimitMB > 0,
                           !AppPreferences.storageLimitOptionsMB.contains(prefs.storageLimitMB) {
                            Text(Self.formatBytes(Int64(prefs.storageLimitMB) * 1024 * 1024))
                                .tag(prefs.storageLimitMB)
                        }
                        Divider()
                        Text(L10n.t("settings.storage_limit_custom"))
                            .tag(AppPreferences.customStorageLimitTag)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(maxWidth: 140, alignment: .trailing)
                    .disabled(storageLimitBusy)
                }
                Text(storageLimitRuleSummary)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if showAdvanced || storageLimitExceeded {
                Divider().opacity(0.4)

                dataRow(
                    title: L10n.t("maintenance.storage_limit_cleanup"),
                    subtitle: storageLimitCleanupSubtitle,
                    actionTitle: L10n.t("action.clean_now"),
                    disabled: backup.operation != nil
                        || maintenance.isCompacting
                        || storageLimitBusy
                        || !storageLimitExceeded,
                    advanced: true
                ) {
                    requestStorageLimitCleanup()
                }
            }

            if showAdvanced {
                Divider().opacity(0.4)

                toggleRow(
                    L10n.t("settings.storage_limit_no_auto_cleanup"),
                    help: L10n.t("settings.storage_limit_no_auto_cleanup_help"),
                    isOn: $prefs.storageLimitAutoCleanupDisabled,
                    advanced: true
                )

                Divider().opacity(0.4)

                toggleRow(
                    L10n.t("settings.auto_compact"),
                    help: L10n.t("settings.auto_compact_help"),
                    isOn: $prefs.autoCompactAfterCleanup,
                    advanced: true
                )

                Divider().opacity(0.4)

                dataRow(
                    title: L10n.t("settings.compact_database"),
                    subtitle: databaseSubtitle,
                    actionTitle: L10n.t("action.compact"),
                    disabled: backup.operation != nil || maintenance.isCompacting,
                    advanced: true
                ) {
                    beginCompactDatabase()
                }

                Divider().opacity(0.4)

                dataRow(
                    title: L10n.t("settings.orphan_cleanup"),
                    subtitle: orphanSubtitle,
                    actionTitle: L10n.t("action.clean_orphans"),
                    disabled: backup.operation != nil
                        || maintenance.isCompacting
                        || (payloadBreakdown?.orphanCount ?? 0) == 0,
                    advanced: true
                ) {
                    requestOrphanCleanup()
                }

                Divider().opacity(0.4)

                Text(storageBreakdownText)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)

                Divider().opacity(0.4)

                dataRow(
                    title: L10n.t("settings.clean_text_history"),
                    subtitle: typeCleanupSubtitle(.text),
                    actionTitle: L10n.t("action.clean_now"),
                    disabled: backup.operation != nil
                        || maintenance.isCompacting
                        || typeCleanupBusy
                        || !store.items.contains { $0.type == .text },
                    advanced: true
                ) {
                    requestTypeCleanup(.text)
                }

                Divider().opacity(0.4)

                dataRow(
                    title: L10n.t("settings.clean_image_history"),
                    subtitle: typeCleanupSubtitle(.image),
                    actionTitle: L10n.t("action.clean_now"),
                    disabled: backup.operation != nil
                        || maintenance.isCompacting
                        || typeCleanupBusy
                        || !store.items.contains { $0.type == .image },
                    advanced: true
                ) {
                    requestTypeCleanup(.image)
                }
            }

            if maintenance.isCompacting {
                Divider().opacity(0.4)

                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                    Text(L10n.t("maintenance.compacting"))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            } else if let notice = maintenance.notice {
                Divider().opacity(0.4)

                Text(notice)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var cleanupCutoff: Date {
        CleanupRetention.cutoff(
            now: Date(),
            amount: prefs.cleanupAmount,
            unit: prefs.cleanupUnit
        )
    }

    private var expiredHistoryCount: Int {
        let cutoff = cleanupCutoff
        return store.items.reduce(0) { $0 + ($1.createdAt < cutoff ? 1 : 0) }
    }

    private var cleanupDurationText: String {
        if prefs.cleanupUnit == .months {
            return prefs.cleanupAmount == 1
                ? L10n.t("cleanup.one_month")
                : L10n.format("cleanup.months", prefs.cleanupAmount)
        }
        return prefs.cleanupAmount == 1
            ? L10n.t("cleanup.one_year")
            : L10n.format("cleanup.years", prefs.cleanupAmount)
    }

    private var cleanupRuleSummary: String {
        let dateText = cleanupCutoff.formatted(date: .abbreviated, time: .omitted)
        return L10n.format("settings.cleanup_rule_summary", cleanupDurationText, dateText)
    }

    private var cleanupExpiredSubtitle: String {
        let cutoff = cleanupCutoff
        let dateText = cutoff.formatted(date: .abbreviated, time: .omitted)
        let count = expiredHistoryCount
        return count > 0
            ? L10n.format("maintenance.cleanup_ready", count, dateText)
            : L10n.format("maintenance.cleanup_none", dateText)
    }

    private var storageLimitBytes: Int64 {
        Int64(prefs.storageLimitMB) * 1024 * 1024
    }

    private var storageLimitExceeded: Bool {
        guard prefs.storageLimitMB > 0, let bytes = storageBytes else { return false }
        return bytes > storageLimitBytes
    }

    private var storageLimitRuleSummary: String {
        guard prefs.storageLimitMB > 0 else {
            return L10n.t("maintenance.storage_limit_off")
        }
        let limitText = Self.formatBytes(storageLimitBytes)
        guard let bytes = storageBytes else {
            return L10n.t("maintenance.storage_loading")
        }
        let autoOff = prefs.storageLimitAutoCleanupDisabled
        if bytes > storageLimitBytes {
            return L10n.format(
                autoOff
                    ? "maintenance.storage_limit_summary_over_paused"
                    : "maintenance.storage_limit_summary_over",
                limitText,
                Self.formatBytes(bytes),
                Self.formatBytes(bytes - storageLimitBytes)
            )
        }
        return L10n.format(
            autoOff
                ? "maintenance.storage_limit_summary_paused"
                : "maintenance.storage_limit_summary",
            limitText,
            Self.formatBytes(bytes)
        )
    }

    private var storageLimitCleanupSubtitle: String {
        guard prefs.storageLimitMB > 0 else {
            return L10n.t("maintenance.storage_limit_off")
        }
        guard let bytes = storageBytes else {
            return L10n.t("maintenance.storage_loading")
        }
        if bytes > storageLimitBytes {
            return L10n.format(
                "maintenance.storage_limit_over_short",
                Self.formatBytes(bytes - storageLimitBytes)
            )
        }
        return L10n.t("maintenance.storage_limit_within")
    }

    private func handleStorageLimitSelection(_ newValue: Int) {
        if newValue == AppPreferences.customStorageLimitTag {
            customStorageLimitText = prefs.storageLimitMB > 0
                ? String(prefs.storageLimitMB)
                : ""
            showCustomStorageLimitEditor = true
            return
        }
        prefs.storageLimitMB = newValue
        applyStorageLimitAfterChangeIfNeeded()
    }

    private func applyStorageLimitAfterChangeIfNeeded() {
        guard !storageLimitBusy else { return }
        guard prefs.storageLimitMB > 0 else {
            Task { @MainActor in
                await store.refreshStorageLimitStatus()
            }
            return
        }
        storageLimitBusy = true
        Task { @MainActor in
            defer { storageLimitBusy = false }
            guard let result = await store.enforceStorageLimitIfNeeded() else { return }
            if result.removedCount > 0 {
                maintenance.notice = L10n.format(
                    "maintenance.storage_limit_done",
                    result.removedCount,
                    Self.formatBytes(result.estimatedBytes)
                )
                storageRevision &+= 1
            }
        }
    }

    private func requestStorageLimitCleanup() {
        guard prefs.storageLimitMB > 0, !storageLimitBusy else { return }
        maintenance.notice = nil
        maintenance.error = nil
        storageLimitBusy = true
        Task { @MainActor in
            defer { storageLimitBusy = false }
            if let plan = await store.planStorageLimitCleanup() {
                pendingStorageCleanup = PendingStorageCleanup(plan: plan)
            } else {
                maintenance.notice = L10n.t("maintenance.storage_limit_none")
            }
        }
    }

    private var databaseSubtitle: String {
        guard let stats = databaseStats else {
            return L10n.t("maintenance.database_loading")
        }
        return L10n.format(
            "maintenance.database_summary",
            Self.formatBytes(stats.databaseBytes),
            Self.formatBytes(stats.reclaimableBytes)
        )
    }

    private var orphanSubtitle: String {
        guard let breakdown = payloadBreakdown else {
            return L10n.t("maintenance.storage_loading")
        }
        if breakdown.orphanCount == 0 {
            return L10n.t("maintenance.orphan_none")
        }
        return L10n.format(
            "maintenance.orphan_summary",
            breakdown.orphanCount,
            Self.formatBytes(breakdown.orphanBytes)
        )
    }

    private var storageBreakdownText: String {
        guard let breakdown = payloadBreakdown else {
            return L10n.t("maintenance.storage_loading")
        }
        return L10n.format(
            "maintenance.storage_breakdown",
            Self.formatBytes(breakdown.textPayloadBytes),
            Self.formatBytes(breakdown.imagePayloadBytes),
            Self.formatBytes(breakdown.favoritePayloadBytes),
            Self.formatBytes(storageBytes ?? 0)
        )
    }

    private var typeCleanupSubtitle: (ClipboardContentType) -> String {
        { type in
            let count = store.items.reduce(0) { $0 + ($1.type == type ? 1 : 0) }
            guard count > 0 else {
                return L10n.format("maintenance.type_cleanup_none", Self.typeName(type))
            }
            return L10n.format("maintenance.type_cleanup_summary", count, Self.typeName(type))
        }
    }

    private static func typeName(_ type: ClipboardContentType) -> String {
        L10n.t("type.\(type.rawValue)")
    }

    private func requestTypeCleanup(_ type: ClipboardContentType) {
        guard !typeCleanupBusy else { return }
        maintenance.notice = nil
        maintenance.error = nil
        typeCleanupBusy = true
        Task { @MainActor in
            defer { typeCleanupBusy = false }
            if let plan = await store.planTypeCleanup(type: type) {
                pendingTypeCleanup = PendingTypeCleanup(plan: plan)
            } else {
                maintenance.notice = L10n.format(
                    "maintenance.type_cleanup_none",
                    Self.typeName(type)
                )
            }
        }
    }

    private func requestOrphanCleanup() {
        guard let breakdown = payloadBreakdown, breakdown.orphanCount > 0 else { return }
        maintenance.notice = nil
        maintenance.error = nil
        pendingOrphanCleanup = PendingOrphanCleanup(
            count: breakdown.orphanCount,
            bytes: breakdown.orphanBytes
        )
    }

    private func beginOrphanCleanup() {
        guard backup.operation == nil, !maintenance.isCompacting else { return }
        let itemsSnapshot = store.items
        let favoritesSnapshot = store.favorites
        let currentPayloadPath = store.currentClipboard?.payloadRelativePath
        maintenance.notice = nil
        maintenance.error = nil
        Task { @MainActor in
            let result = await Task.detached(priority: .utility) {
                DiskStorage.shared.cleanOrphanPayloads(
                    items: itemsSnapshot,
                    favorites: favoritesSnapshot,
                    currentPayloadPath: currentPayloadPath
                )
            }.value
            if result.count > 0 {
                maintenance.notice = L10n.format(
                    "maintenance.orphan_done",
                    result.count,
                    Self.formatBytes(result.bytes)
                )
            } else {
                maintenance.notice = L10n.t("maintenance.orphan_finished_none")
            }
            storageRevision &+= 1
        }
    }

    private func commitCleanupAmount() {
        let digits = cleanupAmountText.filter(\.isNumber)
        let parsed = Int(digits) ?? prefs.cleanupAmount
        prefs.cleanupAmount = AppPreferences.normalizedCleanupAmount(
            parsed,
            unit: prefs.cleanupUnit
        )
        cleanupAmountText = String(prefs.cleanupAmount)
    }

    private func requestManualCleanup() {
        let cutoff = cleanupCutoff
        let count = store.items.reduce(0) { $0 + ($1.createdAt < cutoff ? 1 : 0) }
        guard count > 0 else { return }
        maintenance.notice = nil
        maintenance.error = nil
        pendingCleanup = PendingCleanup(count: count, cutoff: cutoff)
    }

    private func beginCompactDatabase() {
        guard !maintenance.isCompacting, backup.operation == nil else { return }
        maintenance.notice = nil
        maintenance.error = nil
        maintenance.isCompacting = true
        Task { @MainActor in
            defer { maintenance.isCompacting = false }
            let reclaimed: Int64? = await Task.detached(priority: .utility) {
                DiskStorage.shared.compactDatabase()
            }.value
            if let reclaimed {
                maintenance.notice = reclaimed > 0
                    ? L10n.format("maintenance.compact_done", Self.formatBytes(reclaimed))
                    : L10n.t("maintenance.compact_noop")
                storageRevision &+= 1
            } else {
                maintenance.error = L10n.t("maintenance.compact_failed")
            }
        }
    }

    private var dataSection: some View {
        SettingsCard(
            title: L10n.t("settings.data"),
            systemImage: "tray.and.arrow.down.fill",
            tint: .teal
        ) {
            if showAdvanced {
                toggleRow(
                    L10n.t("settings.auto_backup"),
                    help: L10n.t("settings.auto_backup_help"),
                    isOn: $prefs.autoBackupEnabled,
                    advanced: true
                )

                Divider().opacity(0.4)

                dataRow(
                    title: L10n.t("settings.auto_backup_folder"),
                    subtitle: autoBackupFolderSubtitle,
                    actionTitle: L10n.t("settings.auto_backup_choose"),
                    disabled: false,
                    advanced: true
                ) {
                    chooseAutoBackupDirectory()
                }

                Divider().opacity(0.4)

                HStack(spacing: 8) {
                    rowTitle(L10n.t("settings.auto_backup_interval"), advanced: true)
                    Spacer(minLength: 6)
                    Picker("", selection: $prefs.autoBackupIntervalHours) {
                        ForEach(AppPreferences.autoBackupIntervalOptions, id: \.self) { hours in
                            Text(AppPreferences.autoBackupIntervalLabel(hours)).tag(hours)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(maxWidth: 140, alignment: .trailing)
                }

                Divider().opacity(0.4)

                HStack(spacing: 8) {
                    rowTitle(L10n.t("settings.auto_backup_keep"), advanced: true)
                    Spacer(minLength: 6)
                    Picker("", selection: $prefs.autoBackupKeepCount) {
                        ForEach(AppPreferences.autoBackupKeepOptions, id: \.self) { count in
                            Text(L10n.format("auto_backup.keep_count", count)).tag(count)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(maxWidth: 140, alignment: .trailing)
                }

                Divider().opacity(0.4)

                Text(autoBackupStatusText)
                    .font(.system(size: 10))
                    .foregroundStyle(backupScheduler.lastError == nil ? Color.secondary : Color.red)
                    .fixedSize(horizontal: false, vertical: true)

                Divider().opacity(0.4)
            }

            dataRow(
                title: L10n.t("backup.export"),
                subtitle: backup.operation == .export
                    ? L10n.t("backup.exporting")
                    : L10n.format(
                        "backup.export_subtitle",
                        backupFilteredCounts.history,
                        backupFilteredCounts.favorites,
                        snippets.snippets.count
                    ),
                actionTitle: L10n.t("action.export"),
                disabled: backup.operation != nil
                    || backup.pendingImport != nil
                    || maintenance.isCompacting
                    || (backupFilteredCounts.history == 0
                        && backupFilteredCounts.favorites == 0
                        && snippets.snippets.isEmpty)
            ) {
                beginExportBackup()
            }

            if showAdvanced {
                Divider().opacity(0.4)

                backupRangeControls

                Divider().opacity(0.4)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        rowTitle(L10n.t("backup.password"), advanced: true)
                        Spacer(minLength: 6)
                        SecureField(L10n.t("backup.password_placeholder"), text: $backupPassword)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11))
                            .frame(width: 170)
                            .accessibilityLabel(L10n.t("backup.password"))
                    }
                    Text(L10n.t("backup.password_help"))
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Divider().opacity(0.4)

                dataRow(
                    title: L10n.t("settings.safety_backup"),
                    subtitle: safetyBackupSubtitle,
                    actionTitle: L10n.t("action.show_in_folder"),
                    disabled: SafetyBackupService.latest() == nil,
                    advanced: true
                ) {
                    let folder = SafetyBackupService.directory()
                    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    NSWorkspace.shared.activateFileViewerSelecting(
                        SafetyBackupService.latest().map { [$0] } ?? [folder]
                    )
                }

                Divider().opacity(0.4)

                HStack(spacing: 8) {
                    rowTitle(L10n.t("backup.import_mode"), advanced: true)
                    Spacer(minLength: 6)
                    Picker("", selection: $backupImportMode) {
                        ForEach(BackupImportMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 170, alignment: .trailing)
                }
            }

            Divider().opacity(0.4)

            dataRow(
                title: L10n.t("backup.import"),
                subtitle: backup.operation == .importBackup
                    ? L10n.t("backup.importing")
                    : L10n.t(backupImportMode == .replace
                             ? "backup.import_subtitle_replace"
                             : "backup.import_subtitle"),
                actionTitle: L10n.t("action.import"),
                disabled: backup.operation != nil
                    || backup.pendingImport != nil
                    || maintenance.isCompacting
            ) {
                beginImportBackup()
            }

            if showAdvanced {
                Divider().opacity(0.4)

                dataRow(
                    title: L10n.t("settings.export_settings"),
                    subtitle: L10n.t("settings.export_settings_subtitle"),
                    actionTitle: L10n.t("action.export"),
                    disabled: maintenance.isCompacting || backup.operation != nil,
                    advanced: true
                ) {
                    beginExportSettings()
                }

                Divider().opacity(0.4)

                dataRow(
                    title: L10n.t("settings.import_settings"),
                    subtitle: L10n.t("settings.import_settings_subtitle"),
                    actionTitle: L10n.t("action.import"),
                    disabled: maintenance.isCompacting || backup.operation != nil,
                    advanced: true
                ) {
                    beginImportSettings()
                }

                if let notice = settingsNotice {
                    Divider().opacity(0.4)

                    Text(notice)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Divider().opacity(0.4)

            dataRow(
                title: L10n.t("settings.clear_history"),
                subtitle: L10n.format("settings.max_items_value", store.items.count),
                disabled: store.items.isEmpty
                    || maintenance.isCompacting
                    || backup.operation != nil
            ) {
                confirmClearHistory = true
            }

            if prefs.favoritesEnabled {
                Divider().opacity(0.4)

                dataRow(
                    title: L10n.t("settings.clear_favorites"),
                    subtitle: L10n.format("settings.max_items_value", store.favorites.count),
                    disabled: store.favorites.isEmpty
                        || maintenance.isCompacting
                        || backup.operation != nil
                ) {
                    confirmClearFavorites = true
                }
            }

            if let operation = backup.operation {
                Divider().opacity(0.4)

                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                    Text(operation == .export
                         ? L10n.t("backup.exporting")
                         : L10n.t("backup.importing"))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            } else if let notice = backup.notice {
                Divider().opacity(0.4)

                Text(notice)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Settings transfer

    private func beginExportSettings() {
        let panel = NSSavePanel()
        panel.title = L10n.t("settings.export_settings")
        panel.prompt = L10n.t("action.export")
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = SettingsTransfer.suggestedFileName()
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        settingsNotice = nil
        settingsError = nil
        do {
            try SettingsTransfer.export(to: url)
            settingsNotice = L10n.t("settings.export_done")
        } catch {
            settingsError = error.localizedDescription
        }
    }

    private func beginImportSettings() {
        let panel = NSOpenPanel()
        panel.title = L10n.t("settings.import_settings")
        panel.prompt = L10n.t("action.import")
        panel.allowedContentTypes = [.json]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        settingsNotice = nil
        settingsError = nil
        Task { @MainActor in
            do {
                let imported = try await Task.detached(priority: .userInitiated) {
                    try SettingsTransfer.read(from: url)
                }.value
                pendingSettingsImport = imported
            } catch {
                settingsError = error.localizedDescription
            }
        }
    }

    // MARK: - Backup

    private var safetyBackupSubtitle: String {
        let backups = SafetyBackupService.backups()
        guard let latest = backups.first else {
            return L10n.t("settings.safety_backup_none")
        }
        let date = (try? latest.resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate) ?? Date()
        return L10n.format(
            "settings.safety_backup_latest",
            backups.count,
            date.formatted(date: .abbreviated, time: .shortened)
        )
    }

    private var autoBackupFolderSubtitle: String {
        prefs.autoBackupDirectoryPath.isEmpty
            ? L10n.t("settings.auto_backup_folder_none")
            : prefs.autoBackupDirectoryPath
    }

    private var autoBackupStatusText: String {
        if let error = backupScheduler.lastError {
            return L10n.format("auto_backup.status_error", error)
        }
        if let date = backupScheduler.lastBackupDate {
            return L10n.format(
                "auto_backup.status_last",
                date.formatted(date: .abbreviated, time: .shortened)
            )
        }
        return L10n.t("auto_backup.status_none")
    }

    private func chooseAutoBackupDirectory() {
        let panel = NSOpenPanel()
        panel.title = L10n.t("settings.auto_backup_folder")
        panel.prompt = L10n.t("action.confirm")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if !prefs.autoBackupDirectoryPath.isEmpty {
            let current = URL(fileURLWithPath: prefs.autoBackupDirectoryPath)
            if FileManager.default.fileExists(atPath: current.path) {
                panel.directoryURL = current
            }
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        prefs.autoBackupDirectoryPath = url.path
    }

    private var backupTimeFilter: BackupTimeFilter {
        BackupTimeFilter.make(
            preset: backupRange,
            customStart: backupCustomStart,
            customEnd: backupCustomEnd
        )
    }

    private var backupFilteredCounts: (history: Int, favorites: Int) {
        if backupRange == .all {
            return (store.items.count, store.favorites.count)
        }
        let filter = backupTimeFilter
        return (
            store.items.reduce(0) { $0 + (filter.contains($1.createdAt) ? 1 : 0) },
            store.favorites.reduce(0) { $0 + (filter.contains($1.createdAt) ? 1 : 0) }
        )
    }

    private var backupRangeSummary: String {
        let filter = backupTimeFilter
        let counts = backupFilteredCounts
        if let start = filter.start, let end = filter.endExclusive {
            let lastDay = end.addingTimeInterval(-1)
            return L10n.format(
                "backup.range_summary",
                start.formatted(date: .abbreviated, time: .omitted),
                lastDay.formatted(date: .abbreviated, time: .omitted),
                counts.history,
                counts.favorites,
                snippets.snippets.count
            )
        }
        if let start = filter.start {
            return L10n.format(
                "backup.range_summary_open",
                start.formatted(date: .abbreviated, time: .omitted),
                counts.history,
                counts.favorites,
                snippets.snippets.count
            )
        }
        return L10n.format(
            "backup.range_summary_all",
            counts.history,
            counts.favorites,
            snippets.snippets.count
        )
    }

    private var backupRangeControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                rowTitle(L10n.t("backup.range"), advanced: true)
                Spacer()
                Picker("", selection: $backupRange) {
                    ForEach(BackupRangePreset.allCases) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: 170, alignment: .trailing)
            }
            if backupRange == .custom {
                HStack(spacing: 6) {
                    DatePicker("", selection: $backupCustomStart, displayedComponents: .date)
                        .labelsHidden()
                        .datePickerStyle(.compact)
                    Text("–")
                        .foregroundStyle(.tertiary)
                    DatePicker("", selection: $backupCustomEnd, displayedComponents: .date)
                        .labelsHidden()
                        .datePickerStyle(.compact)
                    Spacer(minLength: 0)
                }
            }
            Text(backupRangeSummary)
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func beginExportBackup() {
        guard backup.operation == nil, !maintenance.isCompacting else { return }
        let filter = backupTimeFilter
        let history = filter.filter(store.items)
        let favorites = filter.filter(store.favorites)
        let snippetSnapshot = snippets.snippets
        guard !history.isEmpty || !favorites.isEmpty || !snippetSnapshot.isEmpty else { return }

        let password = backupPassword.isEmpty ? nil : backupPassword
        let panel = NSSavePanel()
        panel.title = L10n.t("backup.export")
        panel.prompt = L10n.t("action.export")
        if password != nil {
            panel.allowedContentTypes = [
                UTType(filenameExtension: BackupService.encryptedExtension) ?? .data
            ]
        } else {
            panel.allowedContentTypes = [.zip]
        }
        panel.nameFieldStringValue = BackupService.suggestedFileName(encrypted: password != nil)
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        backup.notice = nil
        backup.error = nil
        backup.operation = .export

        Task { @MainActor in
            BackupActivity.begin()
            defer {
                BackupActivity.end()
                backup.operation = nil
            }
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try BackupService.export(
                        history: history,
                        favorites: favorites,
                        snippets: snippetSnapshot,
                        password: password,
                        to: url
                    )
                }.value
                backup.notice = L10n.format(
                    "backup.export_done",
                    result.historyCount,
                    result.favoriteCount,
                    result.snippetCount
                )
            } catch {
                backup.error = error.localizedDescription
            }
        }
    }

    private func beginImportBackup() {
        guard backup.operation == nil,
              backup.pendingImport == nil,
              !maintenance.isCompacting else { return }
        let panel = NSOpenPanel()
        panel.title = L10n.t("backup.import")
        panel.prompt = L10n.t("action.import")
        panel.allowedContentTypes = [
            .zip,
            UTType(filenameExtension: BackupService.encryptedExtension) ?? .data
        ]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }

        backup.notice = nil
        backup.error = nil
        backup.operation = .importBackup
        let password = backupPassword.isEmpty ? nil : backupPassword

        Task { @MainActor in
            BackupActivity.begin()
            defer {
                BackupActivity.end()
                backup.operation = nil
            }
            do {
                let imported = try await Task.detached(priority: .userInitiated) {
                    try BackupService.readBackup(from: url, password: password)
                }.value
                let mode = backupImportMode
                if mode == .replace {
                    backup.pendingImport = PendingBackupImport(
                        backup: imported,
                        historyCount: imported.history.count,
                        favoriteCount: imported.favorites.count,
                        snippetCount: imported.snippets.filter {
                            !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        }.count,
                        skippedCount: imported.invalidCount,
                        mode: mode
                    )
                } else {
                    let preview = store.previewImportedBackup(imported)
                    let snippetPreview = snippets.previewMerge(imported: imported.snippets)
                    backup.pendingImport = PendingBackupImport(
                        backup: imported,
                        historyCount: preview.historyCount,
                        favoriteCount: preview.favoriteCount,
                        snippetCount: snippetPreview.added + snippetPreview.updated,
                        skippedCount: preview.skippedCount + snippetPreview.skipped,
                        mode: mode
                    )
                }
            } catch {
                backup.error = error.localizedDescription
            }
        }
    }

    private func confirmPendingImport(_ pending: PendingBackupImport) {
        backup.pendingImport = nil
        backup.notice = nil
        backup.error = nil
        backup.operation = .importBackup
        Task { @MainActor in
            BackupActivity.begin()
            defer {
                BackupActivity.end()
                backup.operation = nil
            }
            if pending.mode == .replace {
                let result = await store.replaceWithImportedBackup(pending.backup)
                let snippetCount = snippets.replace(imported: pending.backup.snippets)
                HotkeyManager.shared.applyFromSettings()
                backup.notice = L10n.format(
                    "backup.restore_done",
                    result.historyCount,
                    result.favoriteCount,
                    snippetCount,
                    result.skippedCount
                )
                storageRevision &+= 1
                return
            }
            let result = await store.applyImportedBackup(pending.backup)
            let snippetResult = snippets.merge(imported: pending.backup.snippets)
            HotkeyManager.shared.applyFromSettings()
            backup.notice = L10n.format(
                "backup.import_done",
                result.historyCount,
                result.favoriteCount,
                snippetResult.added + snippetResult.updated,
                result.skippedCount + snippetResult.skipped
            )
            storageRevision &+= 1
        }
    }

    private func cancelPendingImport() {
        guard let pending = backup.pendingImport else { return }
        backup.pendingImport = nil
        let imported = pending.backup
        Task.detached(priority: .utility) {
            BackupService.discardImportedPayloads(imported)
        }
    }

    private var diagnosticsSection: some View {
        SettingsCard(
            title: L10n.t("settings.diagnostics"),
            systemImage: "stethoscope",
            tint: .orange
        ) {
            toggleRow(
                L10n.t("settings.logging"),
                help: L10n.t("settings.logging_help"),
                isOn: $prefs.loggingEnabled,
                advanced: true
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

            Divider().opacity(0.4)

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    rowTitle(L10n.t("settings.integrity"), advanced: true)
                    Text(integrityNotice ?? L10n.t("settings.integrity_help"))
                        .font(.system(size: 10))
                        .foregroundStyle(integrityFailed ? Color.red : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button(L10n.t("action.check")) {
                    beginIntegrityCheck()
                }
                .modernButton()
                .controlSize(.small)
                .disabled(isCheckingIntegrity || maintenance.isCompacting || backup.operation != nil)
            }
        }
    }

    private func beginIntegrityCheck() {
        guard !isCheckingIntegrity else { return }
        isCheckingIntegrity = true
        integrityNotice = nil
        integrityFailed = false
        Task { @MainActor in
            defer { isCheckingIntegrity = false }
            let result = await Task.detached(priority: .utility) {
                DiskStorage.shared.checkIntegrity()
            }.value
            integrityFailed = !result.ok
            integrityNotice = result.ok
                ? L10n.t("maintenance.integrity_ok")
                : L10n.format("maintenance.integrity_failed", result.message)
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

    /// Applies a limit change, asking first when it would delete many items.
    private func requestLimitChange(_ newValue: Int) {
        let normalized = AppPreferences.normalizedLimit(newValue)
        guard normalized != prefs.maxItems else { return }
        let removed: [ClipboardItem]
        if normalized > 0, store.items.count > normalized {
            removed = Array(store.items.dropFirst(normalized))
        } else {
            removed = []
        }
        let requestID = UUID()
        trimRequestID = requestID
        guard removed.count > AppPreferences.trimConfirmationThreshold else {
            pendingTrim = nil
            prefs.maxItems = normalized
            return
        }
        pendingTrim = nil
        Task { @MainActor in
            let bytes = await Task.detached(priority: .utility) {
                var total: Int64 = 0
                for item in removed {
                    if item.type == .text, item.payloadRelativePath == nil {
                        total += DiskStorage.shared.textByteSize(itemID: item.id) ?? 0
                    } else {
                        total += DiskStorage.shared.payloadByteSize(
                            relativePath: item.payloadRelativePath
                        ) ?? 0
                    }
                }
                return total
            }.value
            guard trimRequestID == requestID else { return }
            pendingTrim = PendingTrim(
                limit: normalized,
                removedCount: removed.count,
                bytes: bytes
            )
        }
    }

    private static func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB, .useBytes]
        return formatter.string(fromByteCount: bytes)
    }

    private func dataRow(
        title: String,
        subtitle: String,
        actionTitle: String = L10n.t("action.clear"),
        disabled: Bool,
        advanced: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                rowTitle(title, advanced: advanced)
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
            Spacer()
            Button(actionTitle, action: action)
                .font(.system(size: 11))
                .modernButton()
                .controlSize(.small)
                .disabled(disabled)
        }
    }

    private func labeledRow<Content: View>(
        _ title: String,
        advanced: Bool = false,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack {
            rowTitle(title, advanced: advanced)
            Spacer()
            content()
        }
    }

    /// Small, low-contrast marker shown on settings introduced by advanced mode.
    private func rowTitle(_ title: String, advanced: Bool = false) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.system(size: 12))
            if advanced {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 7, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .help(L10n.t("settings.mode.advanced"))
                    .accessibilityHidden(true)
            }
        }
    }

    /// A toggle row with the label on the left and the switch right-aligned.
    private func toggleRow(
        _ title: String,
        help: String? = nil,
        isOn: Binding<Bool>,
        advanced: Bool = false
    ) -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                rowTitle(title, advanced: advanced)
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

/// Records a global shortcut. While recording it captures key-down events and
/// validates the combination before committing it to preferences.
@MainActor
final class ShortcutRecorderModel: ObservableObject {
    @Published private(set) var isRecording = false
    @Published var errorText: String?

    /// Called with a validated shortcut; the view persists it.
    var onCommit: ((Hotkey) -> Void)?

    private var monitor: Any?
    private weak var router: PanelRouter?

    func toggle(router: PanelRouter) {
        if isRecording { stop() } else { start(router: router) }
    }

    func start(router: PanelRouter) {
        guard !isRecording else { return }
        self.router = router
        errorText = nil
        isRecording = true
        // Suspend the active global hotkey so pressing it (or a combo it
        // shadows) is captured by the recorder instead of firing.
        HotkeyManager.shared.unregister()
        // Let the panel's key monitor pass events through to us (Esc included).
        router.keyboardNavigationEnabled = false
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
    }

    func stop() {
        guard isRecording else { return }
        isRecording = false
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        router?.keyboardNavigationEnabled = true
        router = nil
        // Restore the (possibly newly committed) hotkey.
        HotkeyManager.shared.applyFromSettings()
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        if event.keyCode == 53 { // Esc cancels recording
            stop()
            return nil
        }
        guard !event.isARepeat else { return nil }

        let hotkey = Hotkey(
            keyCode: UInt32(event.keyCode),
            modifiers: Hotkey.carbonModifiers(from: event.modifierFlags)
        )
        switch hotkey.validate() {
        case .ok:
            onCommit?(hotkey)
            stop()
        case .needsModifier:
            errorText = L10n.t("settings.hotkey_need_modifier")
        case .reserved(let name):
            errorText = L10n.format("settings.hotkey_reserved", name)
        }
        return nil
    }
}

/// A button that shows the current shortcut and records a new one when clicked.
struct ShortcutRecorderView: View {
    @ObservedObject var prefs: AppPreferences
    @ObservedObject var router: PanelRouter

    @StateObject private var model = ShortcutRecorderModel()

    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            HStack(spacing: 6) {
                Button {
                    model.stop()
                    prefs.hotkey = .default
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .background(Color.primary.opacity(0.06), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(prefs.hotkey == .default)
                .opacity(prefs.hotkey == .default ? 0.35 : 1)
                .help(L10n.t("settings.hotkey_reset"))

                Button {
                    model.toggle(router: router)
                } label: {
                    Text(model.isRecording ? L10n.t("settings.hotkey_recording") : HotkeyDisplay.string(prefs.hotkey))
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .frame(minWidth: 78)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.primary.opacity(model.isRecording ? 0.14 : 0.07))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(
                                    model.isRecording ? Color.accentColor : Color.primary.opacity(0.12),
                                    lineWidth: 0.5
                                )
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            if let error = model.errorText {
                Text(error)
                    .font(.system(size: 10))
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { model.onCommit = { prefs.hotkey = $0 } }
        .onDisappear { model.stop() }
        .onChange(of: router.presentationCount) { _, _ in model.stop() }
        .onChange(of: router.keyboardNavigationEnabled) { _, enabled in
            if enabled { model.stop() }
        }
    }
}
