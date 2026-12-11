import SwiftUI
import UIKit
import UniformTypeIdentifiers
import DocumentModel

public enum SettingsSection: String, CaseIterable, Identifiable {
    case connectedServices = "Connected Services"
    case appearance = "Appearance"
    case noteEditor = "Note Editor"
    case about = "About"
    case appLogs = "App Logs & Crash Info"
    case recentlyDeleted = "Recently Deleted"

    public var id: String { rawValue }

    public var iconName: String {
        switch self {
        case .connectedServices: return "externaldrive.badge.icloud"
        case .appearance: return "paintbrush"
        case .noteEditor: return "square.and.pencil"
        case .about: return "info.circle"
        case .appLogs: return "doc.text.magnifyingglass"
        case .recentlyDeleted: return "trash"
        }
    }
}

/// Split-modal Settings sheet
/// including Sideloadly-safe Files/iCloud Drive/Google Drive folder backup, themes, gestures & 30-day Trash recovery.
public struct SettingsSheetView: View {
    @Binding public var manifest: VeritasLibraryStore.LibraryManifest
    public let store: VeritasLibraryStore
    @ObservedObject public var backupManager: FilesFolderBackupManager
    public let palette: VeritasThemePalette
    public let onSaveManifest: () -> Void
    public let onRestoreCompleted: (Int) -> Void
    public let onRecoverDeleted: ([UUID]) -> Void
    public let onPermanentDelete: ([UUID]) -> Void

    @State private var selectedSection: SettingsSection = .appearance
    @State private var selectedTrashIDs: Set<UUID> = []
    @State private var logPreviewText: String = AppLogManager.shared.recentLogText()
    @State private var exportedLogURL: URL?
    @State private var copiedLogsBanner = false
    @State private var pendingBackupExport: (url: URL, count: Int)?
    @State private var pendingCloudBackupShareURL: URL?
    @State private var showRestoreBackupFileSheet = false
    @State private var showPermanentDeleteConfirm = false
    @Environment(\.dismiss) private var dismiss

    public init(
        manifest: Binding<VeritasLibraryStore.LibraryManifest>,
        store: VeritasLibraryStore,
        backupManager: FilesFolderBackupManager,
        palette: VeritasThemePalette,
        onSaveManifest: @escaping () -> Void,
        onRestoreCompleted: @escaping (Int) -> Void,
        onRecoverDeleted: @escaping ([UUID]) -> Void,
        onPermanentDelete: @escaping ([UUID]) -> Void
    ) {
        self._manifest = manifest
        self.store = store
        self.backupManager = backupManager
        self.palette = palette
        self.onSaveManifest = onSaveManifest
        self.onRestoreCompleted = onRestoreCompleted
        self.onRecoverDeleted = onRecoverDeleted
        self.onPermanentDelete = onPermanentDelete
    }

    private var deletedSummaries: [NoteCardSummary] {
        manifest.summaries.filter { $0.deletedAt != nil }.sorted { ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast) }
    }

    public var body: some View {
        NavigationSplitView {
            List {
                ForEach(SettingsSection.allCases) { section in
                    Button {
                        selectedSection = section
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: section.iconName)
                                .foregroundStyle(section == .recentlyDeleted ? .red : palette.accentBlue)
                                .frame(width: 22)
                            Text(section.rawValue)
                                .foregroundStyle(palette.primaryText)
                            Spacer()
                            if section == .recentlyDeleted && !deletedSummaries.isEmpty {
                                Text("\(deletedSummaries.count)")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(palette.secondaryText)
                            } else if section == .appLogs && AppLogManager.shared.hasPreviousCrashReport {
                                Text("Crash")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(.red, in: Capsule())
                            }
                        }
                    }
                    .listRowBackground(selectedSection == section ? palette.sidebarSelectedRow : Color.clear)
                }
            }
            .navigationTitle("Settings")
            .scrollContentBackground(.hidden)
            .background(palette.sidebarBackground)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        onSaveManifest()
                        dismiss()
                    }
                }
            }
        } detail: {
            detailContent
                .navigationTitle(selectedSection.rawValue)
                .navigationBarTitleDisplayMode(.inline)
                .scrollContentBackground(.hidden)
                .background(palette.libraryBackground)
        }
        .preferredColorScheme(palette.isDark ? .dark : .light)
        .tint(palette.accentBlue)
        .sheet(item: Binding(
            get: { exportedLogURL.map { ExportedLogItem(url: $0) } },
            set: { item in
                if item == nil { exportedLogURL = nil }
            }
        )) { item in
            SettingsLogShareSheet(activityItems: [item.url])
        }
        .onChange(of: manifest.settings) { _, _ in
            onSaveManifest()
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        switch selectedSection {
        case .connectedServices:
            connectedServicesPane
        case .appearance:
            appearancePane
        case .noteEditor:
            noteEditorPane
        case .about:
            aboutPane
        case .appLogs:
            appLogsPane
        case .recentlyDeleted:
            recentlyDeletedPane
        }
    }

    // MARK: - Cloud & Backup (Simple iCloud / Google Drive Backup + Auto-Sync)

    private var connectedServicesPane: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Image(systemName: "icloud.and.arrow.up")
                            .font(.title2)
                            .foregroundStyle(palette.accentBlue)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Save & Restore Cloud Backup")
                                .font(.headline)
                            Text("Save a single portable backup file directly to iCloud Drive or Google Drive so your notes stay safe outside LiveContainer.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Text(backupManager.statusMessage)
                        .font(.caption)
                        .foregroundStyle(palette.accentBlue)

                    if let lastDate = backupManager.lastBackupDate {
                        Text("Last backup: \(lastDate.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)

                Button {
                    if let prepared = backupManager.prepareSingleFileCloudBackup(store: store) {
                        pendingCloudBackupShareURL = prepared.url
                    }
                } label: {
                    Label("Back Up All Notes to iCloud / Google Drive...", systemImage: "arrow.up.doc.fill")
                }

                Button {
                    showRestoreBackupFileSheet = true
                } label: {
                    Label("Restore Notes from iCloud / Google Drive...", systemImage: "arrow.down.doc")
                }

                Button {
                    if let prepared = backupManager.prepareBackupStagingFolder(store: store) {
                        pendingBackupExport = prepared
                    }
                } label: {
                    Label("Export Folder (PDFs + Notes) to Files / Drive...", systemImage: "folder.badge.gearshape")
                }
            } header: {
                Text("iCloud Drive & Google Drive Backup")
            } footer: {
                Text("Tap \"Back Up All Notes\" -> choose \"Save to Files\" (iCloud Drive or Google Drive) or tap Google Drive directly. Everything restores cleanly on any iPad.")
            }

            Section {
                HStack {
                    Image(systemName: "externaldrive.badge.icloud")
                        .foregroundStyle(palette.accentBlue)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Auto-Sync Folder")
                            .font(.subheadline.weight(.semibold))
                        Text(backupManager.destinationName ?? "Off (Notes stored inside app folder)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Button {
                    backupManager.presentNativeFolderPicker(store: store)
                } label: {
                    Label(
                        backupManager.destinationName == nil ? "Choose Auto-Sync Folder (iCloud / On My iPad)..." : "Change Auto-Sync Folder...",
                        systemImage: "folder.badge.plus"
                    )
                }

                Button {
                    backupManager.connectBuiltInDocumentsFolder(store: store)
                } label: {
                    Label("Use On My iPad -> Veritas Folder (1-Tap)", systemImage: "ipad.and.arrow.forward")
                }

                if backupManager.destinationName != nil {
                    Button {
                        backupManager.backupLibrary(store: store)
                    } label: {
                        Label("Sync Now", systemImage: "arrow.clockwise")
                    }

                    Button {
                        let count = backupManager.restoreFromBackup(into: store)
                        onRestoreCompleted(count)
                    } label: {
                        Label("Restore Notes from Synced Folder", systemImage: "square.and.arrow.down")
                    }

                    Button("Turn Off Auto-Sync", role: .destructive) {
                        backupManager.clearBookmark()
                    }
                }

                if backupManager.hasLegacyAppDocumentsBackup {
                    Button(role: .destructive) {
                        backupManager.removeLegacyAppDocumentsBackup()
                    } label: {
                        Label("Delete Old App-Folder Backup Copies", systemImage: "trash")
                    }
                }
            } header: {
                Text("Automatic Background Folder Sync")
            } footer: {
                Text("Using LiveContainer? If tapping Open inside Files doesn't select a folder, open LiveContainer -> long-press Veritas -> Settings -> turn ON \"Fix File Picker\". (Note: iPadOS blocks continuous auto-sync into third-party Google Drive folders, so use \"Back Up All Notes\" above for Google Drive.)")
            }
        }
        .sheet(item: Binding(
            get: { pendingCloudBackupShareURL.map { ExportedLogItem(url: $0) } },
            set: { item in
                if item == nil { pendingCloudBackupShareURL = nil }
            }
        )) { item in
            SettingsLogShareSheet(activityItems: [item.url])
        }
        .sheet(isPresented: $showRestoreBackupFileSheet) {
            BackupArchiveImportPickerView { pickedURL in
                let count = backupManager.restoreSingleFileCloudBackup(from: pickedURL, into: store)
                if count > 0 {
                    onRestoreCompleted(count)
                }
            }
        }
        .sheet(isPresented: Binding(
            get: { pendingBackupExport != nil },
            set: { if !$0 { pendingBackupExport = nil } }
        )) {
            if let exp = pendingBackupExport {
                BackupExportPickerView(exportURL: exp.url) { picked in
                    backupManager.markExportCompleted(count: exp.count, destinationLabel: picked?.lastPathComponent)
                }
            }
        }
    }

    // MARK: - Appearance (IMG_0244)

    private var appearancePane: some View {
        Form {
            Section("Theme Presets") {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(VeritasThemeID.allCases, id: \.self) { themeID in
                            let previewPalette = VeritasThemePalette.palette(for: themeID)
                            let isSelected = manifest.settings.theme == themeID && !manifest.settings.matchSystemAppearance
                            Button {
                                manifest.settings.matchSystemAppearance = false
                                manifest.settings.theme = themeID
                            } label: {
                                VStack(spacing: 8) {
                                    ZStack(alignment: .bottomTrailing) {
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .fill(previewPalette.libraryBackground)
                                            .frame(width: 108, height: 76)
                                            .overlay(
                                                HStack(spacing: 0) {
                                                    previewPalette.sidebarBackground
                                                        .frame(width: 28)
                                                    Spacer()
                                                }
                                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                            )
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                    .stroke(isSelected ? palette.accentBlue : previewPalette.cardBorder, lineWidth: isSelected ? 2.5 : 1)
                                            )

                                        if isSelected {
                                            Image(systemName: "checkmark.circle.fill")
                                                .foregroundStyle(palette.accentBlue)
                                                .padding(6)
                                        }
                                    }
                                    Text(themeID.rawValue)
                                        .font(.caption.weight(isSelected ? .semibold : .regular))
                                        .foregroundStyle(palette.primaryText)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 8)
                }
            }

            Section("Behavior") {
                Toggle("Match system appearance", isOn: $manifest.settings.matchSystemAppearance)
                Toggle("Content matches theme", isOn: $manifest.settings.contentMatchesTheme)
                Toggle("Colorful folders", isOn: $manifest.settings.colorfulFolders)
                Toggle("Keep iPad awake", isOn: $manifest.settings.keepScreenAwake)
            }
        }
    }

    // MARK: - Note Editor & Shortcuts (IMG_0245)

    private var noteEditorPane: some View {
        Form {
            Section("Canvas & Toolbar") {
                Picker("Default note view", selection: $manifest.settings.defaultLayoutMode) {
                    Text("Seamless").tag(CanvasLayoutMode.seamless)
                    Text("Single Page").tag(CanvasLayoutMode.singlePage)
                    Text("Whiteboard").tag(CanvasLayoutMode.whiteboard)
                    Text("Text Document").tag(CanvasLayoutMode.textDocument)
                }

                Picker("Toolbar dock position", selection: $manifest.settings.toolbarDock) {
                    Text("Top Center").tag(ToolbarDockEdge.top)
                    Text("Bottom Center").tag(ToolbarDockEdge.bottom)
                    Text("Left Edge").tag(ToolbarDockEdge.left)
                    Text("Right Edge").tag(ToolbarDockEdge.right)
                }

                Toggle("Narrow margins", isOn: $manifest.settings.narrowMargins)
                Toggle("Sharp media object corners", isOn: $manifest.settings.sharpMediaCorners)
                Toggle("Show status bar in editor", isOn: $manifest.settings.showStatusBarInEditor)
            }

            Section("Apple Pencil & Multi-Finger Gestures") {
                Toggle("Finger pans & zooms only (Pencil draws)", isOn: $manifest.settings.fingerPansOnly)
                Toggle("Two-finger tap to Undo", isOn: $manifest.settings.twoFingerTapUndoEnabled)
                Toggle("Three-finger tap to Redo", isOn: $manifest.settings.threeFingerTapRedoEnabled)
                Toggle("Apple Pencil hover nib preview", isOn: $manifest.settings.applePencilHoverEnabled)
                Toggle("Pencil barrel double-tap switches to Eraser", isOn: $manifest.settings.pencilDoubleTapTogglesEraser)
            }
        }
    }

    // MARK: - About

    private var aboutPane: some View {
        let shortVer = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.1.0"
        let buildVer = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return Form {
            Section("Veritas Note-Taking Engine") {
                LabeledContent("Version", value: "V\(shortVer) (Build \(buildVer), Offline Local-First)")
                LabeledContent("Ink Pipeline", value: "Custom UIKit 240Hz + Metal Vector")
                LabeledContent("Handwriting Search", value: "On-Device Vision OCR + SQLite FTS5")
                LabeledContent("Archive Formats", value: ".veritas, .pdf")
                LabeledContent("Build Entitlements", value: "Zero Paid Entitlements (Sideloadly Ready)")
            }

            Section {
                Text("Veritas runs 100% locally on your iPad. No cloud servers, user accounts, tracking SDKs, or network calls leave your device.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - App Logs & Crash Diagnostics

    private var appLogsPane: some View {
        VStack(spacing: 12) {
            if AppLogManager.shared.hasPreviousCrashReport {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Previous Session Crash Captured")
                            .font(.subheadline.weight(.semibold))
                        Text("Tap Share Log File below to save or send the crash report.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(12)
                .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.horizontal, 16)
                .padding(.top, 12)
            }

            HStack(spacing: 10) {
                Button {
                    if let url = AppLogManager.shared.exportCombinedReportFile() {
                        exportedLogURL = url
                    }
                } label: {
                    Label("Share Log File", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button {
                    if let url = AppLogManager.shared.exportCombinedReportFile(),
                       let text = try? String(contentsOf: url, encoding: .utf8) {
                        UIPasteboard.general.string = text
                    } else {
                        UIPasteboard.general.string = logPreviewText
                    }
                    copiedLogsBanner = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                        copiedLogsBanner = false
                    }
                } label: {
                    Label(copiedLogsBanner ? "Copied!" : "Copy All", systemImage: copiedLogsBanner ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    logPreviewText = AppLogManager.shared.recentLogText()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                Button("Clear", role: .destructive) {
                    AppLogManager.shared.clearLogs()
                    logPreviewText = AppLogManager.shared.recentLogText()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.top, AppLogManager.shared.hasPreviousCrashReport ? 0 : 12)

            Text("Also saved inside iPadOS Files app: On My iPad > Veritas > Logs > Veritas-AppLog.txt")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)

            ScrollView {
                Text(logPreviewText)
                    .font(.system(size: 11, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .textSelection(.enabled)
            }
            .background(Color(UIColor.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding([.horizontal, .bottom], 16)
        }
        .onAppear {
            logPreviewText = AppLogManager.shared.recentLogText()
        }
    }

    // MARK: - Recently Deleted (30-Day Recovery Matching IMG_0246)

    private var recentlyDeletedPane: some View {
        VStack(spacing: 0) {
            if deletedSummaries.isEmpty {
                ContentUnavailableView(
                    "No Recently Deleted Notes",
                    systemImage: "trash",
                    description: Text("Deleted notes stay recoverable here for 30 days.")
                )
            } else {
                HStack(spacing: 12) {
                    Button(selectedTrashIDs.count == deletedSummaries.count ? "Deselect All" : "Select All") {
                        if selectedTrashIDs.count == deletedSummaries.count {
                            selectedTrashIDs.removeAll()
                        } else {
                            selectedTrashIDs = Set(deletedSummaries.map(\.id))
                        }
                    }
                    .font(.caption.weight(.semibold))

                    Spacer()

                    Button("Recover") {
                        guard !selectedTrashIDs.isEmpty else { return }
                        onRecoverDeleted(Array(selectedTrashIDs))
                        selectedTrashIDs.removeAll()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(selectedTrashIDs.isEmpty)

                    Button("Delete", role: .destructive) {
                        guard !selectedTrashIDs.isEmpty else { return }
                        showPermanentDeleteConfirm = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(selectedTrashIDs.isEmpty)
                    .alert(
                        "Permanently Delete \(selectedTrashIDs.count) Note\(selectedTrashIDs.count == 1 ? "" : "s")?",
                        isPresented: $showPermanentDeleteConfirm
                    ) {
                        Button("Cancel", role: .cancel) {}
                        Button("Delete Permanently", role: .destructive) {
                            let targets = Array(selectedTrashIDs)
                            guard !targets.isEmpty else { return }
                            onPermanentDelete(targets)
                            selectedTrashIDs.removeAll()
                        }
                    } message: {
                        Text("This action cannot be undone. You will not be able to recover the selected notes.")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.bar)

                List(deletedSummaries) { card in
                    HStack {
                        Button {
                            if selectedTrashIDs.contains(card.id) {
                                selectedTrashIDs.remove(card.id)
                            } else {
                                selectedTrashIDs.insert(card.id)
                            }
                        } label: {
                            Image(systemName: selectedTrashIDs.contains(card.id) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selectedTrashIDs.contains(card.id) ? palette.accentBlue : Color.secondary)
                        }
                        .buttonStyle(.plain)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(card.title)
                                .font(.subheadline.weight(.medium))
                            if let deleted = card.deletedAt {
                                let daysLeft = max(0, 30 - Int(Date().timeIntervalSince(deleted) / 86400))
                                Text("\(daysLeft) days remaining • \(card.pageCount) pages")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if selectedTrashIDs.contains(card.id) {
                            selectedTrashIDs.remove(card.id)
                        } else {
                            selectedTrashIDs.insert(card.id)
                        }
                    }
                }
            }
        }
    }
}

private struct ExportedLogItem: Identifiable {
    let url: URL
    var id: String { url.standardizedFileURL.path }
}

private struct SettingsLogShareSheet: UIViewControllerRepresentable {
    let activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
