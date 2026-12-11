import SwiftUI
import UIKit
import PDFKit
import UniformTypeIdentifiers
import DocumentModel
import InkEngineMath
import SearchCore

public enum LibrarySidebarDestination: Hashable {
    case home
    case allNotes
    case templates
    case subject(UUID)
}

public enum NotesFilterTab: String, CaseIterable {
    case all = "All Notes"
    case recents = "Recents"
    case favorites = "Favorites"
    case unfiled = "Unfiled"
}

public enum NotesSortOption: String, CaseIterable {
    case modifiedNewest = "Modified Date"
    case createdNewest = "Created Date"
    case titleAscending = "Title (A–Z)"
    case titleDescending = "Title (Z–A)"
}

public enum GlobalSearchCategory: String, CaseIterable, Hashable, Identifiable {
    case handwriting = "Handwriting"
    case textDoc = "Text & Docs"
    case pdf = "PDFs"
    case images = "Images"
    case titles = "Titles"

    public var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .handwriting: return "scribble.variable"
        case .textDoc: return "doc.text"
        case .pdf: return "doc.richtext"
        case .images: return "photo"
        case .titles: return "textformat"
        }
    }

    var ocrSourceType: String? {
        switch self {
        case .handwriting: return "handwriting"
        case .textDoc: return "typed"
        case .pdf: return "pdf"
        case .images: return "image"
        case .titles: return nil
        }
    }
}

/// Complete offline Library View with collapsible Dividers,
/// color-coded Subjects, drag-and-drop organization, global Vision/FTS5 handwriting search, and live thumbnails.
public struct LibraryRootView: View {
    @Binding public var manifest: VeritasLibraryStore.LibraryManifest
    @Binding public var calibrationPreset: InkCalibrationPreset
    public let store: VeritasLibraryStore
    public let ocrIndexer: VisionOCRIndexer
    @ObservedObject public var audioManager: AudioSyncManager
    @ObservedObject public var backupManager: FilesFolderBackupManager
    @Binding public var activeDocument: VeritasDocument?
    @Binding public var pendingSearchJump: (pageIndex: Int, normRect: RectD)?
    @Binding public var globalSearchQuery: String
    @Binding public var globalSearchHits: [HandwritingSearchHit]

    @State private var sidebarDestination: LibrarySidebarDestination = .allNotes
    @State private var lastSelectedSubjectID: UUID?
    @State private var filterTab: NotesFilterTab = .all
    @State private var sortOption: NotesSortOption = .modifiedNewest
    @State private var isGridView = true

    @State private var isSelectingNotes = false
    @State private var selectedNoteIDs: Set<UUID> = []

    @State private var showSettingsSheet = false
    @State private var showNewSubjectAlert = false
    @State private var newSubjectName = ""
    @State private var newSubjectColorHex = VeritasThemePalette.subjectColorsHex[0]
    @State private var newSubjectDividerID: UUID?

    @State private var showNewDividerAlert = false
    @State private var newDividerName = ""

    @State private var renameTargetID: UUID?
    @State private var renameTitleDraft = ""

    @State private var showUniversalImportPicker = false
    @State private var importErrorAlertMessage: String?
    @State private var selectedTemplatePaperColor: PaperThemeColor = .white
    @State private var coverPickerCard: NoteCardSummary?
    @State private var libraryShareURLs: [URL]?
    @State private var selectedSearchCategories: Set<GlobalSearchCategory> = Set(GlobalSearchCategory.allCases)

    @Environment(\.colorScheme) private var systemColorScheme

    public init(
        manifest: Binding<VeritasLibraryStore.LibraryManifest>,
        calibrationPreset: Binding<InkCalibrationPreset>,
        store: VeritasLibraryStore,
        ocrIndexer: VisionOCRIndexer,
        audioManager: AudioSyncManager,
        backupManager: FilesFolderBackupManager,
        activeDocument: Binding<VeritasDocument?>,
        pendingSearchJump: Binding<(pageIndex: Int, normRect: RectD)?>,
        globalSearchQuery: Binding<String>,
        globalSearchHits: Binding<[HandwritingSearchHit]>
    ) {
        self._manifest = manifest
        self._calibrationPreset = calibrationPreset
        self.store = store
        self.ocrIndexer = ocrIndexer
        self.audioManager = audioManager
        self.backupManager = backupManager
        self._activeDocument = activeDocument
        self._pendingSearchJump = pendingSearchJump
        self._globalSearchQuery = globalSearchQuery
        self._globalSearchHits = globalSearchHits
    }

    private var palette: VeritasThemePalette {
        let id = manifest.settings.matchSystemAppearance
            ? (systemColorScheme == .dark ? VeritasThemeID.coreDark : VeritasThemeID.coreLight)
            : manifest.settings.theme
        return VeritasThemePalette.palette(for: id)
    }

    private var activeNotes: [NoteCardSummary] {
        manifest.summaries.filter { $0.deletedAt == nil }
    }

    private var filteredNotes: [NoteCardSummary] {
        var list = activeNotes

        // 1. Sidebar filter
        switch sidebarDestination {
        case .home:
            break
        case .allNotes:
            switch filterTab {
            case .all: break
            case .recents:
                let weekAgo = Date().addingTimeInterval(-7 * 24 * 3600)
                list = list.filter { $0.modifiedAt >= weekAgo }
            case .favorites:
                list = list.filter { $0.isFavorite }
            case .unfiled:
                list = list.filter { $0.subjectId == nil }
            }
        case .templates:
            break
        case .subject(let subjID):
            list = list.filter { $0.subjectId == subjID }
        }

        // 2. Search filter on titles
        let q = globalSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty {
            if !selectedSearchCategories.contains(.titles) {
                return []
            }
            list = list.filter { $0.title.localizedCaseInsensitiveContains(q) }
        }

        // 3. Sort
        switch sortOption {
        case .modifiedNewest:
            list.sort { $0.modifiedAt > $1.modifiedAt }
        case .createdNewest:
            list.sort { $0.createdAt > $1.createdAt }
        case .titleAscending:
            list.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case .titleDescending:
            list.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedDescending }
        }
        return list
    }

    private var currentHeaderTitle: String {
        if !globalSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Search Results"
        }
        switch sidebarDestination {
        case .home: return "Home"
        case .allNotes: return "Notes"
        case .templates: return "Templates"
        case .subject(let id):
            return manifest.subjects.first(where: { $0.id == id })?.name ?? "Subject"
        }
    }

    public var body: some View {
        HStack(spacing: 0) {
            sidebarColumn
                .frame(width: 276)
                .background(palette.sidebarBackground.ignoresSafeArea())

            Divider().overlay(palette.cardBorder)

            mainContentColumn
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.libraryBackground.ignoresSafeArea())
        }
        .sheet(isPresented: $showSettingsSheet) {
            SettingsSheetView(
                manifest: $manifest,
                store: store,
                backupManager: backupManager,
                palette: palette,
                onSaveManifest: persistManifest,
                onRestoreCompleted: { _ in
                    reloadNotesAfterRestore()
                },
                onRecoverDeleted: { ids in
                    let idSet = Set(ids)
                    for i in manifest.summaries.indices where idSet.contains(manifest.summaries[i].id) {
                        manifest.summaries[i].deletedAt = nil
                    }
                    for id in idSet {
                        if var doc = try? store.loadDocument(id: id) {
                            doc.deletedAt = nil
                            try? store.saveDocument(doc)
                            ocrIndexer.indexEntireDocument(doc)
                        }
                        ThumbnailMemoryCache.shared.invalidate(noteID: id)
                    }
                    persistManifest()
                },
                onPermanentDelete: { ids in
                    let idSet = Set(ids)
                    for id in idSet {
                        try? store.deleteDocumentPermanently(id: id)
                        ocrIndexer.removeNoteIndex(noteID: id)
                    }
                    manifest.summaries.removeAll { idSet.contains($0.id) }
                    persistManifest()
                }
            )
            .frame(minWidth: 700, minHeight: 520)
        }
        .sheet(isPresented: $showUniversalImportPicker) {
            UniversalFileImportPicker { urls in
                importExternalURLs(urls)
            }
        }
        .sheet(item: $coverPickerCard) { card in
            NoteCoverPickerSheet(
                noteTitle: card.title,
                notebookID: card.id,
                currentCover: card.coverSpec,
                assetDirectory: store.assetDirectory(for: card.id),
                palette: palette
            ) { newSpec, customImageData in
                applyNoteCover(noteID: card.id, spec: newSpec, customImageData: customImageData)
            }
        }
        .sheet(isPresented: Binding(
            get: { libraryShareURLs != nil },
            set: { if !$0 { libraryShareURLs = nil } }
        )) {
            if let urls = libraryShareURLs {
                LibraryActivityShareSheet(activityItems: urls)
            }
        }
        .alert("New Subject", isPresented: $showNewSubjectAlert) {
            TextField("Subject Name", text: $newSubjectName)
            Button("Cancel", role: .cancel) {
                newSubjectName = ""
                newSubjectDividerID = nil
            }
            Button("Create") {
                createSubject()
            }
        } message: {
            Text("Create a color-coded subject folder to organize notes offline.")
        }
        .alert("New Divider", isPresented: $showNewDividerAlert) {
            TextField("Divider Name", text: $newDividerName)
            Button("Cancel", role: .cancel) { newDividerName = "" }
            Button("Create") {
                createDivider()
            }
        } message: {
            Text("Group subjects inside a collapsible sidebar divider.")
        }
        .alert("Rename Note", isPresented: Binding(
            get: { renameTargetID != nil },
            set: { if !$0 { renameTargetID = nil } }
        )) {
            TextField("Title", text: $renameTitleDraft)
            Button("Cancel", role: .cancel) { renameTargetID = nil }
            Button("Save") {
                applyRename()
            }
        }
        .alert("Import Notice", isPresented: Binding(
            get: { importErrorAlertMessage != nil },
            set: { if !$0 { importErrorAlertMessage = nil } }
        )) {
            Button("OK", role: .cancel) { importErrorAlertMessage = nil }
        } message: {
            Text(importErrorAlertMessage ?? "")
        }
        .onAppear {
            runGlobalSearch()
            backfillMissingTextDocFlagsIfNeeded()
        }
        .onChange(of: selectedSearchCategories) { _, _ in
            runGlobalSearch()
        }
    }

    // MARK: - Left Sidebar Hierarchy

    private var sidebarColumn: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Top bar: Title + Settings Gear
            HStack {
                Text("Veritas")
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .foregroundStyle(palette.primaryText)
                Spacer()
                Button {
                    showSettingsSheet = true
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: 34, height: 34)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 18)

            // Persistent Top Search Pill
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14))
                    .foregroundStyle(palette.secondaryText)
                TextField("Search notes & handwriting", text: $globalSearchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .foregroundStyle(palette.primaryText)
                    .onChange(of: globalSearchQuery) { _, _ in
                        runGlobalSearch()
                    }
                if !globalSearchQuery.isEmpty {
                    Button {
                        globalSearchQuery = ""
                        globalSearchHits = []
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(palette.secondaryText)
                    }
                }
                Menu {
                    Button {
                        selectedSearchCategories = Set(GlobalSearchCategory.allCases)
                    } label: {
                        Label(
                            "All Sources",
                            systemImage: selectedSearchCategories.count == GlobalSearchCategory.allCases.count ? "checkmark" : "line.3.horizontal.decrease"
                        )
                    }
                    Divider()
                    ForEach(GlobalSearchCategory.allCases) { cat in
                        let isOn = selectedSearchCategories.contains(cat)
                        Button {
                            toggleSearchCategory(cat)
                        } label: {
                            Label(cat.rawValue, systemImage: isOn ? "checkmark.circle.fill" : cat.systemImage)
                        }
                    }
                } label: {
                    let isFiltered = selectedSearchCategories.count < GlobalSearchCategory.allCases.count
                    Image(systemName: isFiltered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                        .font(.system(size: 14))
                        .foregroundStyle(isFiltered ? palette.accentBlue : palette.secondaryText)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(palette.cardBackground.opacity(palette.isDark ? 0.85 : 1.0), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.cardBorder, lineWidth: 1))
            .padding(.horizontal, 14)

            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    sidebarNavRow(title: "Home", icon: "house", count: nil, dest: .home)
                    sidebarNavRow(title: "Notes", icon: "doc.text", count: activeNotes.count, dest: .allNotes)
                    sidebarNavRow(title: "Templates", icon: "square.grid.2x2", count: nil, dest: .templates)

                    // Folders header + Create Subject / Divider menu
                    HStack {
                        Text("Folders")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.secondaryText)
                            .textCase(.uppercase)
                        Spacer()
                        Menu {
                            Button {
                                newSubjectDividerID = nil
                                newSubjectColorHex = VeritasThemePalette.subjectColorsHex.randomElement() ?? "#D33157"
                                showNewSubjectAlert = true
                            } label: {
                                Label("New Subject", systemImage: "folder.badge.plus")
                            }
                            Button {
                                showNewDividerAlert = true
                            } label: {
                                Label("New Divider", systemImage: "rectangle.stack.badge.plus")
                            }
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(palette.secondaryText)
                                .frame(width: 26, height: 26)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 16)
                    .padding(.bottom, 4)

                    // Unassigned Top-level Subjects
                    ForEach(manifest.subjects.filter { $0.dividerId == nil }.sorted { $0.sortOrder < $1.sortOrder }) { subject in
                        subjectSidebarRow(subject)
                    }

                    // Collapsible Dividers with nested Subjects
                    ForEach($manifest.dividers) { $divider in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Button {
                                    withAnimation(.easeInOut(duration: 0.18)) {
                                        divider.isCollapsed.toggle()
                                        persistManifest()
                                    }
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: divider.isCollapsed ? "chevron.right" : "chevron.down")
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(palette.secondaryText)
                                        Text(divider.name)
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(palette.primaryText)
                                    }
                                }
                                .buttonStyle(.plain)

                                Spacer()

                                Button {
                                    newSubjectDividerID = divider.id
                                    newSubjectColorHex = VeritasThemePalette.subjectColorsHex.randomElement() ?? "#006FFF"
                                    showNewSubjectAlert = true
                                } label: {
                                    Image(systemName: "plus.circle")
                                        .font(.system(size: 12))
                                        .foregroundStyle(palette.secondaryText)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 6)
                            .contextMenu {
                                Button("Delete Divider", role: .destructive) {
                                    deleteDivider(id: divider.id)
                                }
                            }

                            if !divider.isCollapsed {
                                ForEach(manifest.subjects.filter { $0.dividerId == divider.id }.sorted { $0.sortOrder < $1.sortOrder }) { sub in
                                    subjectSidebarRow(sub)
                                        .padding(.leading, 12)
                                }
                            }
                        }
                    }
                }
                .padding(.bottom, 20)
            }
        }
    }

    private func sidebarNavRow(title: String, icon: String, count: Int?, dest: LibrarySidebarDestination) -> some View {
        let selected = (sidebarDestination == dest) && globalSearchQuery.isEmpty
        return Button {
            globalSearchQuery = ""
            globalSearchHits = []
            sidebarDestination = dest
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(selected ? palette.accentBlue : palette.secondaryText)
                    .frame(width: 22)
                Text(title)
                    .font(.system(size: 15, weight: selected ? .semibold : .medium))
                    .foregroundStyle(palette.primaryText)
                Spacer()
                if let count {
                    Text("\(count)")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(palette.secondaryText)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(selected ? palette.sidebarSelectedRow : Color.clear)
            )
            .contentShape(Rectangle())
            .padding(.horizontal, 10)
        }
        .buttonStyle(.plain)
    }

    private func subjectSidebarRow(_ subject: LibrarySubject) -> some View {
        let selected = (sidebarDestination == .subject(subject.id)) && globalSearchQuery.isEmpty
        let noteCount = activeNotes.filter { $0.subjectId == subject.id }.count
        let subjectColor = Color(hex: subject.colorHex)
        let rowFill: Color = {
            guard selected else { return .clear }
            return manifest.settings.colorfulFolders ? subjectColor.opacity(palette.isDark ? 0.34 : 0.16) : palette.sidebarSelectedRow
        }()

        return Button {
            globalSearchQuery = ""
            globalSearchHits = []
            lastSelectedSubjectID = subject.id
            sidebarDestination = .subject(subject.id)
        } label: {
            HStack(spacing: 10) {
                Circle()
                    .fill(subjectColor)
                    .frame(width: 9, height: 9)
                Text(subject.name)
                    .font(.system(size: 14, weight: selected ? .semibold : .regular))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)
                Spacer()
                Text("\(noteCount)")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.secondaryText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(rowFill)
            )
            .contentShape(Rectangle())
            .padding(.horizontal, 10)
        }
        .buttonStyle(.plain)
        .dropDestination(for: String.self) { droppedIDs, _ in
            guard let idString = droppedIDs.first, let noteUUID = UUID(uuidString: idString) else { return false }
            assignNote(noteID: noteUUID, toSubject: subject.id)
            return true
        }
        .contextMenu {
            Menu("Subject Color") {
                ForEach(VeritasThemePalette.subjectColorsHex, id: \.self) { hex in
                    Button(hex) {
                        if let i = manifest.subjects.firstIndex(where: { $0.id == subject.id }) {
                            manifest.subjects[i].colorHex = hex
                            persistManifest()
                        }
                    }
                }
            }
            Button("Delete Subject", role: .destructive) {
                deleteSubject(id: subject.id)
            }
        }
    }

    // MARK: - Main Workspace Area

    private var mainContentColumn: some View {
        VStack(spacing: 0) {
            mainHeaderToolbar
            Divider().overlay(palette.cardBorder)

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if !globalSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        globalSearchResultsSection
                    } else {
                        switch sidebarDestination {
                        case .home:
                            homeDashboardSection
                        case .templates:
                            templatesGallerySection
                        case .allNotes, .subject:
                            notesCollectionSection
                        }
                    }
                }
                .padding(24)
            }
        }
    }

    private var mainHeaderToolbar: some View {
        HStack(spacing: 12) {
            if isSelectingNotes {
                let visibleList = sidebarDestination == .home
                    ? Array(Set(activeNotes.filter { $0.isFavorite }.map(\.id)).union(filteredNotes.prefix(12).map(\.id)))
                    : filteredNotes.map(\.id)
                let visibleIDs = Set(visibleList)
                let allSelected = !visibleIDs.isEmpty && visibleIDs.isSubset(of: selectedNoteIDs)

                HStack(spacing: 10) {
                    Text(selectedNoteIDs.isEmpty ? "Select Notes" : "\(selectedNoteIDs.count) Selected")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)

                    Button {
                        if allSelected {
                            selectedNoteIDs.subtract(visibleIDs)
                        } else {
                            selectedNoteIDs.formUnion(visibleIDs)
                        }
                    } label: {
                        Text(allSelected ? "Deselect All" : "Select All")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.accentBlue)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(palette.accentBlue.opacity(0.11), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                }

                Spacer(minLength: 8)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if !selectedNoteIDs.isEmpty {
                            let allSelectedFavorited = !selectedNoteIDs.isEmpty && selectedNoteIDs.allSatisfy { sid in
                                manifest.summaries.first(where: { $0.id == sid })?.isFavorite == true
                            }
                            Button {
                                batchSetFavorite(!allSelectedFavorited)
                            } label: {
                                Label(allSelectedFavorited ? "Unfavorite" : "Favorite", systemImage: allSelectedFavorited ? "star.slash" : "star.fill")
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(palette.primaryText)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(palette.cardBorder, lineWidth: 1))
                            }
                            .buttonStyle(.plain)

                            Menu {
                                Button("Unfiled") { batchAssignSubject(nil) }
                                ForEach(manifest.subjects) { subj in
                                    Button(subj.name) { batchAssignSubject(subj.id) }
                                }
                            } label: {
                                Label("Move", systemImage: "folder")
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(palette.primaryText)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(palette.cardBorder, lineWidth: 1))
                            }
                            .buttonStyle(.plain)

                            Button {
                                for id in selectedNoteIDs { duplicateNote(id: id) }
                                selectedNoteIDs.removeAll()
                                isSelectingNotes = false
                            } label: {
                                Label("Duplicate", systemImage: "doc.on.doc")
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(palette.primaryText)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(palette.cardBorder, lineWidth: 1))
                            }
                            .buttonStyle(.plain)

                            Button(role: .destructive) {
                                batchMoveToTrash()
                            } label: {
                                Label("Trash (\(selectedNoteIDs.count))", systemImage: "trash")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(Color.red, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }

                        Button {
                            isSelectingNotes = false
                            selectedNoteIDs.removeAll()
                        } label: {
                            Text("Done")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                                .background(palette.accentBlue, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                    .fixedSize()
                }
            } else {
                Text(currentHeaderTitle)
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)

                if sidebarDestination == .allNotes && globalSearchQuery.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(NotesFilterTab.allCases, id: \.self) { tab in
                            Button {
                                filterTab = tab
                            } label: {
                                Text(tab.rawValue)
                                    .font(.system(size: 13, weight: filterTab == tab ? .semibold : .medium))
                                    .foregroundStyle(filterTab == tab ? palette.primaryText : palette.secondaryText)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(
                                        Capsule()
                                            .fill(filterTab == tab ? palette.cardBackground : Color.clear)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(3)
                    .background(palette.sidebarBackground.opacity(0.65), in: Capsule())
                }

                Spacer(minLength: 8)

                Button {
                    isGridView.toggle()
                } label: {
                    Image(systemName: isGridView ? "list.bullet" : "square.grid.2x2")
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: 32, height: 32)
                }

                Menu {
                    ForEach(NotesSortOption.allCases, id: \.self) { opt in
                        Button {
                            sortOption = opt
                        } label: {
                            if sortOption == opt {
                                Label(opt.rawValue, systemImage: "checkmark")
                            } else {
                                Text(opt.rawValue)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("Sort By")
                            .font(.system(size: 13, weight: .medium))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize()
                }

                Button {
                    selectedNoteIDs.removeAll()
                    isSelectingNotes = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.circle")
                            .font(.system(size: 13, weight: .semibold))
                        Text("Select Notes")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundStyle(palette.accentBlue)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(palette.accentBlue.opacity(0.11), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(palette.accentBlue.opacity(0.45), lineWidth: 1)
                    )
                    .fixedSize()
                }
                .buttonStyle(.plain)

                // Blue "+ New" menu matching IMG_0239 / IMG_0242
                Menu {
                    Button {
                        createAndOpenNote(title: "Note", layout: manifest.settings.defaultLayoutMode, pattern: .dotsMedium)
                    } label: {
                        Label("New Note", systemImage: "square.and.pencil")
                    }
                    Button {
                        createAndOpenNote(title: "Untitled Note", layout: .textDocument, size: .letter, pattern: .blank)
                    } label: {
                        Label("Text Document", systemImage: "doc.text")
                    }
                    Button {
                        createAndOpenNote(title: "Whiteboard", layout: .whiteboard, size: .whiteboard, pattern: .dotsMedium)
                    } label: {
                        Label("Whiteboard", systemImage: "scribble.variable")
                    }
                    Button {
                        createAndOpenNote(title: "Lecture Note", layout: .seamless, pattern: .linesCollege, startAudioRecording: true)
                    } label: {
                        Label("Record a Lecture", systemImage: "mic.fill")
                    }
                    Divider()
                    Button {
                        showUniversalImportPicker = true
                    } label: {
                        Label("Import (.veritas / .pdf)", systemImage: "square.and.arrow.down")
                    }
                    Button {
                        sidebarDestination = .templates
                    } label: {
                        Label("Templates", systemImage: "doc.richtext")
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "plus")
                        Text("New")
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(palette.accentBlue, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .fixedSize()
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
    }

    // MARK: - Home Dashboard (IMG_0239 Quick-Action Cards, Favorites & Recent Notes)

    private var homeDashboardSection: some View {
        let favoriteNotes = activeNotes
            .filter { $0.isFavorite }
            .sorted { $0.modifiedAt > $1.modifiedAt }
        let recentNotes = Array(filteredNotes.prefix(12))

        return VStack(alignment: .leading, spacing: 24) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 185, maximum: 240), spacing: 14)], spacing: 14) {
                quickActionCard(
                    title: "Create a whiteboard",
                    subtitle: "Infinite dot canvas",
                    icon: "scribble.variable",
                    tint: .blue
                ) {
                    createAndOpenNote(title: "Whiteboard", layout: .whiteboard, size: .whiteboard, pattern: .dotsMedium)
                }

                quickActionCard(
                    title: "Record a lecture",
                    subtitle: "Audio synced to ink",
                    icon: "mic.fill",
                    tint: .red
                ) {
                    createAndOpenNote(title: "Lecture Note", layout: .seamless, pattern: .linesCollege, startAudioRecording: true)
                }

                quickActionCard(
                    title: "Import a file",
                    subtitle: ".veritas or .pdf",
                    icon: "square.and.arrow.down.fill",
                    tint: .green
                ) {
                    showUniversalImportPicker = true
                }

                quickActionCard(
                    title: "Find a template",
                    subtitle: "Dots, Grids, Cornell",
                    icon: "doc.richtext.fill",
                    tint: .orange
                ) {
                    sidebarDestination = .templates
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 6) {
                    Image(systemName: "star.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.yellow)
                    Text("Favorites")
                        .font(.headline)
                        .foregroundStyle(palette.primaryText)
                    if !favoriteNotes.isEmpty {
                        Text("\(favoriteNotes.count)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.secondaryText)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(palette.sidebarBackground.opacity(0.8), in: Capsule())
                    }
                    Spacer()
                }

                if favoriteNotes.isEmpty {
                    HStack(spacing: 10) {
                        Image(systemName: "star")
                            .foregroundStyle(palette.secondaryText)
                        Text("Long-press any note or use Select Notes to star your favorites.")
                            .font(.subheadline)
                            .foregroundStyle(palette.secondaryText)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(palette.cardBackground.opacity(0.7), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.cardBorder, lineWidth: 1))
                } else if isGridView {
                    notesGrid(notes: Array(favoriteNotes.prefix(8)))
                } else {
                    notesList(notes: Array(favoriteNotes.prefix(8)))
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                Text("Recent notes")
                    .font(.headline)
                    .foregroundStyle(palette.primaryText)

                if isGridView {
                    notesGrid(notes: recentNotes)
                } else {
                    notesList(notes: recentNotes)
                }
            }
        }
    }

    private func quickActionCard(title: String, subtitle: String, icon: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 38, height: 38)
                    .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.primaryText)
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.secondaryText)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(palette.cardBorder, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Templates Gallery (Procedural Live Paper Pattern Previews)

    private var templatesGallerySection: some View {
        let presets: [(String, PaperTemplatePattern, PaperSizePreset, CanvasLayoutMode)] = [
            ("Infinite Whiteboard (Dots)", .dotsMedium, .whiteboard, .whiteboard),
            ("Medium Dots (Letter)", .dotsMedium, .letter, .seamless),
            ("Small Dots (Letter)", .dotsSmall, .letter, .seamless),
            ("College Ruled", .linesCollege, .letter, .seamless),
            ("Narrow Ruled", .linesNarrow, .letter, .seamless),
            ("Wide Ruled", .linesWide, .letter, .seamless),
            ("Engineering Grid", .gridEngineering, .letter, .seamless),
            ("Small Grid (A4)", .gridSmall, .a4, .seamless),
            ("Cornell Study Notes", .cornell, .letter, .seamless),
            ("Isometric", .isometric, .letter, .seamless),
            ("Music Staff", .music, .letter, .seamless),
            ("Checklist", .checklist, .letter, .seamless),
            ("Penmanship", .penmanship, .letter, .seamless),
            ("Day Planner", .dayPlanner, .letter, .seamless),
            ("Week Planner", .weekPlanner, .letter, .seamless),
            ("Storyboard (16:9)", .storyboard, .widescreen, .seamless),
            ("Blank Clean Paper", .blank, .letter, .seamless)
        ]

        let paperIsDark = selectedTemplatePaperColor.isDarkPaper
        let paperBg = Color(rgba: selectedTemplatePaperColor.lightColor)

        return VStack(alignment: .leading, spacing: 16) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    Text("Paper Tone")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                    ForEach(PaperThemeColor.allCases, id: \.self) { tone in
                        let isSelected = (selectedTemplatePaperColor == tone)
                        Button {
                            selectedTemplatePaperColor = tone
                        } label: {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(Color(rgba: tone.lightColor))
                                    .frame(width: 18, height: 18)
                                    .overlay(Circle().stroke(palette.cardBorder, lineWidth: 1))
                                Text(tone.displayName)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(palette.primaryText)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(isSelected ? palette.accentBlue.opacity(0.22) : palette.cardBackground))
                            .overlay(Capsule().stroke(isSelected ? palette.accentBlue : palette.cardBorder, lineWidth: isSelected ? 1.5 : 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 16)], spacing: 16) {
                ForEach(presets, id: \.0) { preset in
                    Button {
                        createAndOpenNote(
                            title: preset.0,
                            layout: preset.3,
                            size: preset.2,
                            pattern: preset.1,
                            paperColorOverride: selectedTemplatePaperColor
                        )
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            ZStack(alignment: .topTrailing) {
                                Canvas { ctx, size in
                                    let r = CGRect(origin: .zero, size: size)
                                    ctx.fill(Path(r), with: .color(paperBg))
                                    PaperCanvasUnderlayView.drawThumbnailPattern(
                                        in: &ctx,
                                        rect: r,
                                        pattern: preset.1,
                                        isDark: paperIsDark
                                    )
                                }
                                .frame(height: 118)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(palette.cardBorder, lineWidth: 1))

                                if preset.3 == .whiteboard {
                                    Text("Infinite")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(palette.accentBlue.opacity(0.9), in: Capsule())
                                        .padding(6)
                                }
                            }

                            Text(preset.0)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(palette.primaryText)
                                .lineLimit(1)
                        }
                        .padding(10)
                        .background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 14).stroke(palette.cardBorder, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Notes Collection (Grid or List)

    @ViewBuilder
    private var notesCollectionSection: some View {
        if filteredNotes.isEmpty {
            ContentUnavailableView(
                "No Notes Yet",
                systemImage: "doc.text",
                description: Text("Tap + New above to create a note, whiteboard, or import a .veritas / .pdf file.")
            )
            .padding(.top, 48)
        } else if isGridView {
            notesGrid(notes: filteredNotes)
        } else {
            notesList(notes: filteredNotes)
        }
    }

    private func notesGrid(notes: [NoteCardSummary]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 190, maximum: 230), spacing: 18)], spacing: 18) {
            ForEach(notes) { card in
                noteCardView(card)
            }
        }
    }

    private func notesList(notes: [NoteCardSummary]) -> some View {
        LazyVStack(spacing: 8) {
            ForEach(notes) { card in
                let isSelected = selectedNoteIDs.contains(card.id)
                HStack(spacing: 14) {
                    if isSelectingNotes {
                        selectionIndicator(for: card.id)
                    }
                    Color(rgba: card.paperColor.lightColor)
                        .frame(width: 44, height: 56)
                        .overlay(
                            CachedNoteThumbnailView(
                                card: card,
                                store: store,
                                contentMatchesTheme: manifest.settings.contentMatchesTheme
                            )
                            .frame(width: 44, height: 56)
                            .clipped()
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(palette.cardBorder, lineWidth: 1))

                    VStack(alignment: .leading, spacing: 3) {
                        Text(card.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.primaryText)
                        HStack(spacing: 6) {
                            if let subj = subjectInfo(for: card.subjectId) {
                                HStack(spacing: 4) {
                                    Circle().fill(Color(hex: subj.colorHex)).frame(width: 6, height: 6)
                                    Text(subj.name).font(.caption2.weight(.medium))
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color(hex: subj.colorHex).opacity(0.14), in: Capsule())
                            }
                            Text("\(card.pageCount)p • \(card.modifiedAt.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption)
                                .foregroundStyle(palette.secondaryText)
                        }
                    }
                    Spacer()
                    if card.isFavorite {
                        Image(systemName: "star.fill")
                            .foregroundStyle(.yellow)
                            .font(.caption)
                    }
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(isSelected ? palette.accentBlue.opacity(0.08) : palette.cardBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(isSelected ? palette.accentBlue : palette.cardBorder, lineWidth: isSelected ? 2 : 1)
                )
                .contentShape(Rectangle())
                .onTapGesture { handleCardTap(card) }
                .contextMenu { noteContextMenu(card) }
            }
        }
    }

    private func noteCardView(_ card: NoteCardSummary) -> some View {
        let isSelected = selectedNoteIDs.contains(card.id)
        let cardContent = VStack(alignment: .leading, spacing: 8) {
            Color(rgba: card.paperColor.lightColor)
                .frame(height: 145)
                .frame(maxWidth: .infinity)
                .overlay(
                    GeometryReader { geo in
                        CachedNoteThumbnailView(
                            card: card,
                            store: store,
                            contentMatchesTheme: manifest.settings.contentMatchesTheme
                        )
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                    }
                )
                .overlay {
                    if isSelected {
                        palette.accentBlue.opacity(0.14)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(palette.cardBorder, lineWidth: 1)
                )
                .overlay(alignment: .topLeading) {
                    if isSelectingNotes {
                        selectionIndicator(for: card.id)
                            .padding(8)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if card.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.caption)
                            .foregroundStyle(.yellow)
                            .padding(8)
                    }
                }

            VStack(alignment: .leading, spacing: 2) {
                Text(card.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                HStack(spacing: 5) {
                    if let subj = subjectInfo(for: card.subjectId) {
                        HStack(spacing: 3) {
                            Circle().fill(Color(hex: subj.colorHex)).frame(width: 6, height: 6)
                            Text(subj.name).lineLimit(1).truncationMode(.tail)
                        }
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(palette.primaryText.opacity(0.82))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color(hex: subj.colorHex).opacity(0.14), in: Capsule())
                    }
                    if card.isWhiteboard {
                        Image(systemName: "scribble.variable")
                            .font(.caption2)
                            .foregroundStyle(palette.accentBlue)
                    }
                    Text(card.modifiedAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isSelected ? palette.accentBlue.opacity(0.08) : palette.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(isSelected ? palette.accentBlue : palette.cardBorder, lineWidth: isSelected ? 2.2 : 1)
        )
        .contentShape(Rectangle())
        .animation(nil, value: isSelected)
        .onTapGesture { handleCardTap(card) }
        .contextMenu { noteContextMenu(card) }

        return cardContent
    }

    private func selectionIndicator(for id: UUID) -> some View {
        let selected = selectedNoteIDs.contains(id)
        return ZStack {
            Circle()
                .fill(selected ? palette.accentBlue : Color.white.opacity(0.85))
                .frame(width: 24, height: 24)
                .overlay(
                    Circle().stroke(selected ? palette.accentBlue : Color.gray.opacity(0.5), lineWidth: 1.5)
                )
            if selected {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
        .shadow(color: .black.opacity(0.14), radius: 3, y: 1)
    }

    @ViewBuilder
    private func noteContextMenu(_ card: NoteCardSummary) -> some View {
        Button {
            renameTargetID = card.id
            renameTitleDraft = card.title
        } label: {
            Label("Rename", systemImage: "pencil")
        }

        Button {
            duplicateNote(id: card.id)
        } label: {
            Label("Duplicate", systemImage: "doc.on.doc")
        }

        Button {
            toggleFavorite(id: card.id)
        } label: {
            Label(card.isFavorite ? "Unfavorite" : "Favorite", systemImage: card.isFavorite ? "star.slash" : "star")
        }

        Button {
            coverPickerCard = card
        } label: {
            Label(card.coverSpec == nil ? "Add Note Cover" : "Edit Note Cover", systemImage: "book.closed")
        }

        Divider()

        Button {
            exportNoteFromLibrary(card: card, format: .pdf)
        } label: {
            Label("Export", systemImage: "square.and.arrow.up")
        }

        Menu {
            if card.isTextDocument {
                Button {
                    exportNoteFromLibrary(card: card, format: .rtf)
                } label: {
                    Label("Document (.rtf)", systemImage: "doc.text")
                }
                Button {
                    exportNoteFromLibrary(card: card, format: .markdown)
                } label: {
                    Label("Markdown (.md)", systemImage: "doc.plaintext")
                }
                Divider()
            }
            Button {
                exportNoteFromLibrary(card: card, format: .pdf)
            } label: {
                Label("PDF (.pdf)", systemImage: "doc.richtext")
            }
            Button {
                exportNoteFromLibrary(card: card, format: .veritas)
            } label: {
                Label("Veritas Note (.veritas)", systemImage: "doc.zipper")
            }
            Button {
                exportNoteFromLibrary(card: card, format: .png)
            } label: {
                Label("Images (.png)", systemImage: "photo.on.rectangle")
            }
        } label: {
            Label("Export as...", systemImage: "arrow.up.doc")
        }

        Menu {
            Button("Unfiled") { assignNote(noteID: card.id, toSubject: nil) }
            ForEach(manifest.subjects) { subj in
                Button(subj.name) { assignNote(noteID: card.id, toSubject: subj.id) }
            }
        } label: {
            Label("Move to Subject", systemImage: "folder")
        }

        Divider()

        Button(role: .destructive) {
            moveNoteToTrash(id: card.id)
        } label: {
            Label("Move to Trash", systemImage: "trash")
        }
    }

    // MARK: - Global Vision OCR + FTS5 Handwriting Search Section

    private var selectedOCRSourceTypes: Set<String> {
        Set(selectedSearchCategories.compactMap(\.ocrSourceType))
    }

    private func toggleSearchCategory(_ cat: GlobalSearchCategory) {
        if selectedSearchCategories.contains(cat) {
            if selectedSearchCategories.count > 1 {
                selectedSearchCategories.remove(cat)
            }
        } else {
            selectedSearchCategories.insert(cat)
        }
    }

    private func runGlobalSearch() {
        let trimmed = globalSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            globalSearchHits = []
            return
        }
        let types = selectedOCRSourceTypes
        globalSearchHits = types.isEmpty ? [] : ocrIndexer.search(query: trimmed, sourceTypes: types)
    }

    private func searchHitBadge(for sourceType: String) -> (icon: String, label: String) {
        switch sourceType {
        case "handwriting": return ("scribble.variable", "Handwriting")
        case "pdf": return ("doc.richtext", "PDF")
        case "image": return ("photo", "Image")
        default: return ("text.alignleft", "Text")
        }
    }

    private var globalSearchResultsSection: some View {
        VStack(alignment: .leading, spacing: 20) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    let allSelected = selectedSearchCategories.count == GlobalSearchCategory.allCases.count
                    Button {
                        selectedSearchCategories = Set(GlobalSearchCategory.allCases)
                    } label: {
                        Text("All Sources")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                allSelected ? palette.accentBlue : palette.cardBackground,
                                in: Capsule()
                            )
                            .foregroundStyle(allSelected ? .white : palette.primaryText)
                            .overlay(Capsule().stroke(allSelected ? palette.accentBlue : palette.cardBorder, lineWidth: 1))
                    }
                    .buttonStyle(.plain)

                    ForEach(GlobalSearchCategory.allCases) { cat in
                        let isOn = selectedSearchCategories.contains(cat)
                        Button {
                            toggleSearchCategory(cat)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: isOn ? "checkmark.circle.fill" : cat.systemImage)
                                    .font(.system(size: 11, weight: .semibold))
                                Text(cat.rawValue)
                                    .font(.caption.weight(.semibold))
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(
                                isOn ? palette.accentBlue.opacity(0.16) : palette.cardBackground,
                                in: Capsule()
                            )
                            .foregroundStyle(isOn ? palette.accentBlue : palette.secondaryText)
                            .overlay(
                                Capsule().stroke(isOn ? palette.accentBlue : palette.cardBorder, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if selectedSearchCategories.contains(.titles) && !filteredNotes.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Matching Titles (\(filteredNotes.count))")
                        .font(.headline)
                        .foregroundStyle(palette.primaryText)
                    notesGrid(notes: filteredNotes)
                }
            }

            if !selectedOCRSourceTypes.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Content Matches (\(globalSearchHits.count))")
                        .font(.headline)
                        .foregroundStyle(palette.primaryText)

                    if globalSearchHits.isEmpty {
                        Text("No indexed matches found for \"\(globalSearchQuery)\" in selected sources.")
                            .font(.subheadline)
                            .foregroundStyle(palette.secondaryText)
                    } else {
                        ForEach(globalSearchHits) { hit in
                            let badge = searchHitBadge(for: hit.sourceType)
                            Button {
                                openSearchHit(hit)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: badge.icon)
                                        .foregroundStyle(palette.accentBlue)
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text("\(hit.noteTitle) • Page \(hit.pageIndex + 1)")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(palette.accentBlue)
                                            Text(badge.label)
                                                .font(.caption2.weight(.semibold))
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1)
                                                .background(palette.accentBlue.opacity(0.12), in: Capsule())
                                                .foregroundStyle(palette.accentBlue)
                                        }
                                        Text(hit.matchedText)
                                            .font(.subheadline)
                                            .foregroundStyle(palette.primaryText)
                                            .lineLimit(2)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundStyle(palette.secondaryText)
                                }
                                .padding(12)
                                .background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 12))
                                .overlay(RoundedRectangle(cornerRadius: 12).stroke(palette.cardBorder, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Actions

    private func handleCardTap(_ card: NoteCardSummary) {
        if isSelectingNotes {
            if selectedNoteIDs.contains(card.id) {
                selectedNoteIDs.remove(card.id)
            } else {
                selectedNoteIDs.insert(card.id)
            }
            return
        }
        if var loaded = try? store.loadDocument(id: card.id) {
            if card.deletedAt == nil && loaded.deletedAt != nil {
                loaded.deletedAt = nil
                try? store.saveDocument(loaded)
            }
            pendingSearchJump = nil
            activeDocument = loaded
        }
    }

    private func openSearchHit(_ hit: HandwritingSearchHit) {
        if var loaded = try? store.loadDocument(id: hit.noteID) {
            let summary = manifest.summaries.first(where: { $0.id == hit.noteID })
            if summary?.deletedAt == nil && loaded.deletedAt != nil {
                loaded.deletedAt = nil
                try? store.saveDocument(loaded)
            }
            pendingSearchJump = (hit.pageIndex, hit.normalizedRect)
            activeDocument = loaded
        }
    }

    private func subjectInfo(for id: UUID?) -> LibrarySubject? {
        guard let id else { return nil }
        return manifest.subjects.first(where: { $0.id == id })
    }

    private func resolvedTargetSubjectID() -> UUID? {
        if case .subject(let id) = sidebarDestination, manifest.subjects.contains(where: { $0.id == id }) {
            return id
        }
        if let last = lastSelectedSubjectID, manifest.subjects.contains(where: { $0.id == last }) {
            return last
        }
        if let welcome = manifest.subjects.first(where: { $0.name == "Welcome" }) {
            return welcome.id
        }
        if let first = manifest.subjects.first {
            return first.id
        }
        let welcome = LibrarySubject(name: "Welcome", colorHex: "#D33157", sortOrder: 0)
        manifest.subjects.append(welcome)
        persistManifest()
        return welcome.id
    }

    private func createAndOpenNote(
        title: String,
        layout: CanvasLayoutMode = .seamless,
        size: PaperSizePreset = .letter,
        pattern: PaperTemplatePattern = .dotsMedium,
        paperColorOverride: PaperThemeColor? = nil,
        startAudioRecording: Bool = false
    ) {
        let targetSubject = resolvedTargetSubjectID()
        let doc = VeritasDocument(
            title: title,
            subjectId: targetSubject,
            layoutMode: layout,
            paperSize: size,
            paperPattern: pattern,
            paperColor: paperColorOverride ?? (palette.isDark ? .dark : .white),
            narrowMargins: manifest.settings.narrowMargins
        )
        try? store.saveDocument(doc)
        manifest.summaries.insert(NoteCardSummary(from: doc), at: 0)
        persistManifest()
        if startAudioRecording {
            audioManager.startRecording(in: store.assetDirectory(for: doc.id))
        }
        pendingSearchJump = nil
        activeDocument = doc
    }

    private func importExternalURLs(_ urls: [URL]) {
        let targetSubject = resolvedTargetSubjectID()

        for url in urls {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let ext = url.pathExtension.lowercased()

            do {
                if ext == "pdf" {
                    var doc = VeritasDocument(
                        title: url.deletingPathExtension().lastPathComponent,
                        subjectId: targetSubject,
                        layoutMode: .seamless,
                        paperSize: .letter,
                        paperPattern: .blank,
                        paperColor: .white,
                        pages: []
                    )
                    try PDFAndExportManager.appendPDFPages(
                        pdfURL: url,
                        to: &doc,
                        assetDirectory: store.assetDirectory(for: doc.id)
                    )
                    if doc.pages.isEmpty {
                        doc.pages = [VeritasPage(index: 0)]
                    }
                    try store.saveDocument(doc)
                    manifest.summaries.insert(NoteCardSummary(from: doc), at: 0)
                    ocrIndexer.indexEntireDocument(doc)
                    AppLogManager.shared.log(.info, category: "PDF", "Imported PDF \(url.lastPathComponent): \(doc.pages.count) pages")
                } else if ext == "veritas" || ext == "json" {
                    let data = try Data(contentsOf: url)
                    let imported = try PDFAndExportManager.importVeritasArchive(from: data)
                    var doc = imported.document
                    doc.id = UUID()
                    doc.subjectId = targetSubject
                    doc.modifiedAt = Date()
                    let assetDir = store.assetDirectory(for: doc.id)
                    if !imported.assets.isEmpty {
                        try FileManager.default.createDirectory(at: assetDir, withIntermediateDirectories: true)
                        for (name, bytes) in imported.assets {
                            try? bytes.write(to: assetDir.appendingPathComponent(name))
                        }
                    }
                    try store.saveDocument(doc)
                    manifest.summaries.insert(NoteCardSummary(from: doc), at: 0)
                    ocrIndexer.indexEntireDocument(doc)
                    AppLogManager.shared.log(.info, category: "IMPORT", "Imported Veritas archive \(url.lastPathComponent): \(doc.strokes.count) strokes")
                }
                PDFAndExportManager.cleanupInboxDuplicateIfNeeded(url: url)
            } catch {
                importErrorAlertMessage = "Failed to import \(url.lastPathComponent): \(error.localizedDescription)"
                AppLogManager.shared.log(.error, category: "IMPORT", "Import failed for \(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        persistManifest()
    }

    private func backfillMissingTextDocFlagsIfNeeded() {
        let candidates = manifest.summaries.filter { !$0.isWhiteboard && $0.strokeCount == 0 && !$0.isTextDocument }
        guard !candidates.isEmpty else { return }
        let libraryStore = store
        Task.detached(priority: .utility) {
            var discoveredTextIDs: [UUID] = []
            for card in candidates {
                if let doc = try? libraryStore.loadDocument(id: card.id), doc.layoutMode == .textDocument {
                    discoveredTextIDs.append(card.id)
                }
            }
            guard !discoveredTextIDs.isEmpty else { return }
            let idSet = Set(discoveredTextIDs)
            await MainActor.run {
                var changed = false
                for idx in manifest.summaries.indices where idSet.contains(manifest.summaries[idx].id) {
                    if !manifest.summaries[idx].isTextDocument {
                        manifest.summaries[idx].isTextDocument = true
                        changed = true
                    }
                }
                if changed {
                    persistManifest()
                }
            }
        }
    }

    private func reloadNotesAfterRestore() {
        manifest = store.loadManifestOrBootstrap()
        let files = (try? FileManager.default.contentsOfDirectory(at: store.notesDirectory, includingPropertiesForKeys: nil)) ?? []
        let existingIDs = Set(manifest.summaries.map(\.id))
        for file in files where file.lastPathComponent.hasSuffix(".veritas.json") {
            let rawID = file.lastPathComponent.replacingOccurrences(of: ".veritas.json", with: "")
            if let uuid = UUID(uuidString: rawID),
               let loaded = try? store.loadDocument(id: uuid) {
                if !existingIDs.contains(uuid) {
                    manifest.summaries.append(NoteCardSummary(from: loaded))
                }
                ocrIndexer.indexEntireDocument(loaded)
                ThumbnailMemoryCache.shared.invalidate(noteID: uuid)
            }
        }
        persistManifest()
    }

    private func createSubject() {
        let clean = newSubjectName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let s = LibrarySubject(
            name: clean,
            colorHex: newSubjectColorHex,
            dividerId: newSubjectDividerID,
            sortOrder: manifest.subjects.count
        )
        manifest.subjects.append(s)
        lastSelectedSubjectID = s.id
        sidebarDestination = .subject(s.id)
        newSubjectName = ""
        newSubjectDividerID = nil
        persistManifest()
    }

    private func createDivider() {
        let clean = newDividerName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        manifest.dividers.append(LibraryDivider(name: clean, sortOrder: manifest.dividers.count))
        newDividerName = ""
        persistManifest()
    }

    private func deleteSubject(id: UUID) {
        manifest.subjects.removeAll { $0.id == id }
        for idx in manifest.summaries.indices where manifest.summaries[idx].subjectId == id {
            manifest.summaries[idx].subjectId = nil
        }
        if case .subject(let cur) = sidebarDestination, cur == id {
            sidebarDestination = .allNotes
        }
        persistManifest()
    }

    private func deleteDivider(id: UUID) {
        manifest.dividers.removeAll { $0.id == id }
        for idx in manifest.subjects.indices where manifest.subjects[idx].dividerId == id {
            manifest.subjects[idx].dividerId = nil
        }
        persistManifest()
    }

    private func assignNote(noteID: UUID, toSubject subjectID: UUID?) {
        if let idx = manifest.summaries.firstIndex(where: { $0.id == noteID }) {
            manifest.summaries[idx].subjectId = subjectID
        }
        if var doc = try? store.loadDocument(id: noteID) {
            doc.subjectId = subjectID
            doc.modifiedAt = Date()
            try? store.saveDocument(doc)
        }
        persistManifest()
    }

    private func batchAssignSubject(_ subjectID: UUID?) {
        for id in selectedNoteIDs { assignNote(noteID: id, toSubject: subjectID) }
        selectedNoteIDs.removeAll()
        isSelectingNotes = false
    }

    private func batchMoveToTrash() {
        for id in selectedNoteIDs { moveNoteToTrash(id: id) }
        selectedNoteIDs.removeAll()
        isSelectingNotes = false
    }

    private func batchSetFavorite(_ isFavorite: Bool) {
        for id in selectedNoteIDs {
            if let idx = manifest.summaries.firstIndex(where: { $0.id == id }) {
                manifest.summaries[idx].isFavorite = isFavorite
            }
            if var doc = try? store.loadDocument(id: id) {
                doc.isFavorite = isFavorite
                try? store.saveDocument(doc)
            }
        }
        persistManifest()
    }

    private func toggleFavorite(id: UUID) {
        if let idx = manifest.summaries.firstIndex(where: { $0.id == id }) {
            manifest.summaries[idx].isFavorite.toggle()
            if var doc = try? store.loadDocument(id: id) {
                doc.isFavorite = manifest.summaries[idx].isFavorite
                try? store.saveDocument(doc)
            }
            persistManifest()
        }
    }

    private func applyNoteCover(noteID: UUID, spec: VeritasCoverSpec?, customImageData: Data? = nil) {
        guard var doc = try? store.loadDocument(id: noteID) else { return }
        let assetDir = store.assetDirectory(for: noteID)
        let oldFilename = doc.coverSpec?.customImageFilename
        var updatedSpec = spec

        if var s = updatedSpec, s.style == .customImage {
            if let data = customImageData {
                try? FileManager.default.createDirectory(at: assetDir, withIntermediateDirectories: true)
                let newFilename = "cover_\(UUID().uuidString.prefix(8)).jpg"
                let destURL = assetDir.appendingPathComponent(newFilename)
                try? data.write(to: destURL, options: .atomic)
                if let oldFilename, oldFilename != newFilename {
                    try? FileManager.default.removeItem(at: assetDir.appendingPathComponent(oldFilename))
                }
                s.customImageFilename = newFilename
            }
            updatedSpec = s
        } else if let oldFilename {
            try? FileManager.default.removeItem(at: assetDir.appendingPathComponent(oldFilename))
            if var s = updatedSpec {
                s.customImageFilename = nil
                updatedSpec = s
            }
        }

        doc.coverSpec = updatedSpec
        doc.modifiedAt = Date()
        try? store.saveDocument(doc)
        if let idx = manifest.summaries.firstIndex(where: { $0.id == noteID }) {
            manifest.summaries[idx] = NoteCardSummary(from: doc)
        }
        ThumbnailMemoryCache.shared.invalidate(noteID: noteID)
        store.removeThumbnails(for: noteID)
        persistManifest()
    }

    private enum LibraryExportFormat {
        case pdf, veritas, png, rtf, markdown
    }

    private func exportNoteFromLibrary(card: NoteCardSummary, format: LibraryExportFormat) {
        guard let doc = try? store.loadDocument(id: card.id) else {
            importErrorAlertMessage = "Could not load note for export."
            return
        }
        let assetDir = store.assetDirectory(for: doc.id)
        let safeTitle = (doc.title.isEmpty ? "Untitled Note" : doc.title).replacingOccurrences(of: "/", with: "-")
        do {
            switch format {
            case .rtf:
                guard let rtf = PDFAndExportManager.exportTextDocumentRTF(document: doc) else {
                    importErrorAlertMessage = "Could not export text document as RTF."
                    return
                }
                let outURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(safeTitle).rtf")
                try rtf.write(to: outURL, options: .atomic)
                libraryShareURLs = [outURL]
            case .markdown:
                guard let mdData = PDFAndExportManager.exportTextDocumentMarkdown(document: doc) else {
                    importErrorAlertMessage = "Could not export text document as Markdown."
                    return
                }
                let outURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(safeTitle).md")
                try mdData.write(to: outURL, options: .atomic)
                libraryShareURLs = [outURL]
            case .pdf:
                let data = PDFAndExportManager.exportVectorPDF(document: doc, assetDirectory: assetDir)
                let outURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(safeTitle).pdf")
                try data.write(to: outURL, options: .atomic)
                libraryShareURLs = [outURL]
            case .veritas:
                let data = try PDFAndExportManager.exportVeritasArchive(document: doc, assetDirectory: assetDir)
                let outURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(safeTitle).veritas")
                try data.write(to: outURL, options: .atomic)
                libraryShareURLs = [outURL]
            case .png:
                let imgs = PDFAndExportManager.exportPageImages(document: doc, assetDirectory: assetDir)
                var urls: [URL] = []
                for (idx, data) in imgs.enumerated() {
                    let suffix = imgs.count > 1 ? "_Page\(idx + 1)" : ""
                    let u = FileManager.default.temporaryDirectory.appendingPathComponent("\(safeTitle)\(suffix).png")
                    try data.write(to: u, options: .atomic)
                    urls.append(u)
                }
                if urls.isEmpty {
                    importErrorAlertMessage = "This note has no non-empty pages to export as images."
                } else {
                    libraryShareURLs = urls
                }
            }
        } catch {
            importErrorAlertMessage = "Export failed: \(error.localizedDescription)"
        }
    }

    private func applyRename() {
        guard let targetID = renameTargetID else { return }
        let clean = renameTitleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { renameTargetID = nil; return }
        let now = Date()
        if let idx = manifest.summaries.firstIndex(where: { $0.id == targetID }) {
            manifest.summaries[idx].title = clean
            manifest.summaries[idx].modifiedAt = now
        }
        if var doc = try? store.loadDocument(id: targetID) {
            doc.title = clean
            doc.modifiedAt = now
            try? store.saveDocument(doc)
            ThumbnailMemoryCache.shared.invalidate(noteID: targetID)
            store.removeThumbnails(for: targetID)
            ocrIndexer.indexEntireDocument(doc)
        }
        renameTargetID = nil
        persistManifest()
    }

    private func duplicateNote(id: UUID) {
        guard var doc = try? store.loadDocument(id: id) else { return }
        doc.id = UUID()
        doc.title = "\(doc.title) Copy"
        doc.createdAt = Date()
        doc.modifiedAt = Date()
        try? store.saveDocument(doc)
        manifest.summaries.insert(NoteCardSummary(from: doc), at: 0)
        ocrIndexer.indexEntireDocument(doc)
        persistManifest()
    }

    private func moveNoteToTrash(id: UUID) {
        if let idx = manifest.summaries.firstIndex(where: { $0.id == id }) {
            manifest.summaries[idx].deletedAt = Date()
        }
        if var doc = try? store.loadDocument(id: id) {
            doc.deletedAt = Date()
            try? store.saveDocument(doc)
        }
        persistManifest()
    }

    private func persistManifest() {
        try? store.saveManifest(manifest)
        backupManager.scheduleAutoSync(store: store, delay: 2.0)
    }
}

// MARK: - Asynchronous Cached Note Thumbnail Loader (Zero Main-Thread Lag)

final class ThumbnailMemoryCache: @unchecked Sendable {
    static let shared = ThumbnailMemoryCache()
    private let cache = NSCache<NSString, UIImage>()
    private let lock = NSLock()
    private var keysByNote: [UUID: Set<String>] = [:]

    func image(for key: String) -> UIImage? {
        cache.object(forKey: key as NSString)
    }

    func store(_ img: UIImage, for key: String, noteID: UUID) {
        lock.lock()
        var set = keysByNote[noteID] ?? []
        set.insert(key)
        keysByNote[noteID] = set
        lock.unlock()
        cache.setObject(img, forKey: key as NSString)
    }

    func invalidate(noteID: UUID) {
        lock.lock()
        let keys = keysByNote.removeValue(forKey: noteID) ?? []
        lock.unlock()
        for k in keys {
            cache.removeObject(forKey: k as NSString)
        }
    }
}

private struct CachedNoteThumbnailView: View {
    let card: NoteCardSummary
    let store: VeritasLibraryStore
    let contentMatchesTheme: Bool

    @State private var renderedImage: UIImage?
    @State private var loadFailed = false

    private var coverSignature: String {
        guard let c = card.coverSpec else { return "none" }
        return "\(c.style.rawValue)_\(c.cloth.rawValue)_\(c.primaryInk.rawValue)_\(c.secondaryInk.rawValue)_\(c.seed)_\(c.customImageFilename ?? "")"
    }

    private var themeVariantTag: String {
        "\(card.paperColor.rawValue)_\(coverSignature)_\(contentMatchesTheme ? "a" : "r")"
    }

    private var cacheKey: String {
        let modMs = Int64((card.modifiedAt.timeIntervalSince1970 * 1000.0).rounded())
        return "\(card.id.uuidString)_\(modMs)_\(themeVariantTag)"
    }

    var body: some View {
        Group {
            if let img = renderedImage {
                Image(uiImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else if loadFailed {
                VStack(spacing: 6) {
                    Image(systemName: card.isWhiteboard ? "scribble.variable" : "doc.text")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(Color(rgba: card.paperColor.patternColor).opacity(0.9))
                    Text(card.title)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 8)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().controlSize(.mini)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: cacheKey) {
            await loadOrRenderThumbnail()
        }
    }

    private func loadOrRenderThumbnail() async {
        loadFailed = false
        let key = cacheKey
        if let mem = ThumbnailMemoryCache.shared.image(for: key) {
            renderedImage = mem
            return
        }

        let thumbURL = store.thumbnailURL(for: card.id, variant: themeVariantTag)
        let img: UIImage? = await Task.detached(priority: .utility) {
            // Fast path: check paper-theme-specific disk PNG if newer than card.modifiedAt
            if let attrs = try? FileManager.default.attributesOfItem(atPath: thumbURL.path),
               let modDate = attrs[.modificationDate] as? Date,
               modDate >= card.modifiedAt,
               let diskImg = UIImage(contentsOfFile: thumbURL.path) {
                return diskImg
            }
            var loadedDoc = try? store.loadDocument(id: card.id)
            if loadedDoc == nil {
                try? await Task.sleep(nanoseconds: 150_000_000)
                loadedDoc = try? store.loadDocument(id: card.id)
            }
            guard let doc = loadedDoc else { return nil }
            let rendered = Self.renderThumbnailImage(doc: doc, store: store, contentMatchesTheme: contentMatchesTheme)
            if let png = rendered.pngData() {
                try? png.write(to: thumbURL, options: .atomic)
            }
            return rendered
        }.value

        if let img {
            ThumbnailMemoryCache.shared.store(img, for: key, noteID: card.id)
            renderedImage = img
        } else {
            loadFailed = true
        }
    }

    nonisolated private static func renderThumbnailImage(
        doc: VeritasDocument,
        store: VeritasLibraryStore,
        contentMatchesTheme: Bool
    ) -> UIImage {
        let size = CGSize(width: 280, height: 200)
        if let cover = doc.coverSpec {
            if cover.style == .cloth || cover.style == .print {
                return VeritasCoverRenderer.render(
                    spec: cover,
                    title: doc.title,
                    notebookID: doc.id,
                    size: size,
                    scale: 2.0
                )
            } else if cover.style == .customImage {
                let customImg: UIImage? = cover.customImageFilename.flatMap {
                    let url = store.assetDirectory(for: doc.id).appendingPathComponent($0)
                    return UIImage(contentsOfFile: url.path)
                }
                return VeritasCoverRenderer.render(
                    spec: cover,
                    title: doc.title,
                    notebookID: doc.id,
                    customCoverImage: customImg,
                    size: size,
                    scale: 2.0
                )
            }
        }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 2.0
        let renderer = UIGraphicsImageRenderer(size: size, format: format)

        return renderer.image { ctx in
            let cg = ctx.cgContext
            let isPaperDark = doc.paperColor.isDarkPaper
            let bgColor = UIColor(rgba: doc.paperColor.lightColor)
            bgColor.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))

            if doc.layoutMode == .textDocument {
                let textCol = isPaperDark ? UIColor(white: 0.92, alpha: 1) : UIColor(white: 0.12, alpha: 1)
                let subCol = isPaperDark ? UIColor(white: 0.65, alpha: 1) : UIColor(white: 0.42, alpha: 1)
                (doc.title as NSString).draw(
                    in: CGRect(x: 16, y: 16, width: size.width - 32, height: 26),
                    withAttributes: [.font: UIFont.systemFont(ofSize: 16, weight: .bold), .foregroundColor: textCol]
                )
                let snippet = doc.richBodyPlainText.trimmingCharacters(in: .whitespacesAndNewlines)
                let previewBody = snippet.isEmpty ? "Text Document" : String(snippet.prefix(240))
                (previewBody as NSString).draw(
                    in: CGRect(x: 16, y: 46, width: size.width - 32, height: size.height - 62),
                    withAttributes: [.font: UIFont.systemFont(ofSize: 10.5), .foregroundColor: subCol]
                )
                return
            }

            // 1. If note has an imported PDF page 0, draw it crisply
            if let page0 = doc.pages.first,
               let pdfName = page0.pdfAssetFilename,
               let pdfIdx = page0.pdfPageIndex,
               let pdfDoc = PDFDocument(url: store.assetDirectory(for: doc.id).appendingPathComponent(pdfName)),
               let pdfPage = pdfDoc.page(at: pdfIdx) {
                let crop = pdfPage.bounds(for: .cropBox)
                let isRotated = (pdfPage.rotation % 180 != 0)
                let uprightW = max(1, isRotated ? crop.height : crop.width)
                let uprightH = max(1, isRotated ? crop.width : crop.height)
                cg.saveGState()
                UIColor.white.setFill()
                cg.fill(CGRect(origin: .zero, size: size))
                cg.translateBy(x: 0, y: size.height)
                cg.scaleBy(x: size.width / uprightW, y: -(size.height / uprightH))
                pdfPage.draw(with: .cropBox, to: cg)
                cg.restoreGState()
            } else if doc.paperPattern != .blank {
                // Draw subtle template lines/dots matching the note's own paper theme
                let patCol = UIColor(rgba: doc.paperColor.patternColor)
                cg.saveGState()
                cg.setStrokeColor(patCol.cgColor)
                cg.setFillColor(patCol.cgColor)
                cg.setLineWidth(0.5)
                switch doc.paperPattern {
                case .dotsSmall, .dotsMedium:
                    let step: CGFloat = doc.paperPattern == .dotsSmall ? 14 : 20
                    for y in stride(from: step, to: size.height, by: step) {
                        for x in stride(from: step, to: size.width, by: step) {
                            cg.fillEllipse(in: CGRect(x: x - 0.8, y: y - 0.8, width: 1.6, height: 1.6))
                        }
                    }
                case .gridSmall, .gridEngineering, .isometric:
                    let step: CGFloat = 18
                    for x in stride(from: step, to: size.width, by: step) {
                        cg.move(to: CGPoint(x: x, y: 0))
                        cg.addLine(to: CGPoint(x: x, y: size.height))
                    }
                    for y in stride(from: step, to: size.height, by: step) {
                        cg.move(to: CGPoint(x: 0, y: y))
                        cg.addLine(to: CGPoint(x: size.width, y: y))
                    }
                    cg.strokePath()
                default:
                    let step: CGFloat = 18
                    for y in stride(from: step, to: size.height, by: step) {
                        cg.move(to: CGPoint(x: 0, y: y))
                        cg.addLine(to: CGPoint(x: size.width, y: y))
                    }
                    cg.strokePath()
                }
                cg.restoreGState()
            }

            // 2. Render first ~250 strokes fitted into thumbnail box cleanly (supports whiteboards & large coordinates!)
            let pageStrokes = Array(doc.strokes.filter { $0.pageIndex == 0 }.prefix(250))
            guard !pageStrokes.isEmpty else { return }

            let originX: Double
            let originY: Double
            let scale: Double
            if doc.layoutMode == .whiteboard, let first = pageStrokes.first {
                var box = first.bounds
                for s in pageStrokes.dropFirst() { box = box.union(s.bounds) }
                originX = box.x - 16
                originY = box.y - 16
                let sx = Double(size.width) / max(box.width + 32, 60.0)
                let sy = Double(size.height) / max(box.height + 32, 60.0)
                scale = min(sx, sy)
            } else {
                originX = 0
                originY = 0
                let pageW = max(1.0, doc.pages.first?.width ?? 612.0)
                let pageH = max(1.0, doc.pages.first?.height ?? 792.0)
                scale = min(Double(size.width) / pageW, Double(size.height) / pageH)
            }

            let hasPDF0 = doc.pages.first?.pdfAssetFilename != nil
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            for s in pageStrokes {
                let shouldInvert = !hasPDF0 && isPaperDark && contentMatchesTheme && s.tool != .highlighter
                let col = shouldInvert ? s.color.invertedForDarkPaper() : s.color
                cg.setStrokeColor(UIColor(rgba: col).cgColor)
                cg.setLineWidth(max(0.8, CGFloat(s.baseWidth * scale)))
                for seg in s.segments {
                    cg.move(to: CGPoint(x: (seg.p0.x - originX) * scale, y: (seg.p0.y - originY) * scale))
                    cg.addCurve(
                        to: CGPoint(x: (seg.p1.x - originX) * scale, y: (seg.p1.y - originY) * scale),
                        control1: CGPoint(x: (seg.cp1.x - originX) * scale, y: (seg.cp1.y - originY) * scale),
                        control2: CGPoint(x: (seg.cp2.x - originX) * scale, y: (seg.cp2.y - originY) * scale)
                    )
                }
                cg.strokePath()
            }
        }
    }
}

private struct LibraryActivityShareSheet: UIViewControllerRepresentable {
    let activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - External File Picker (.veritas / .pdf)

private struct UniversalFileImportPicker: UIViewControllerRepresentable {
    let onPick: ([URL]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let veritasType = UTType(filenameExtension: "veritas") ?? UTType("com.veritas.notes.veritasnote") ?? .data
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [veritasType, .pdf, .json], asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void
        init(onPick: @escaping ([URL]) -> Void) { self.onPick = onPick }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPick(urls)
        }
    }
}
