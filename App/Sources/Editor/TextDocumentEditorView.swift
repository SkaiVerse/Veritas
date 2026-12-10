import SwiftUI
import UIKit
import DocumentModel

/// Apple Notes-style pure rich-text document editor (`CanvasLayoutMode.textDocument`).
/// Zero ink canvas or drawing toolbar — focused on fast structured writing, headings synced to note title,
/// checklists, formatting, inline images, interactive tables, audio recording sync, and on-screen calculator.
public struct TextDocumentEditorView: View {
    @Binding public var document: VeritasDocument
    @Binding public var settings: VeritasSettings
    public let store: VeritasLibraryStore
    public let ocrIndexer: VisionOCRIndexer
    @ObservedObject public var audioManager: AudioSyncManager
    public let palette: VeritasThemePalette
    public let assetDirectory: URL
    public let hasNoteSwitcherTarget: Bool
    public let onBack: () -> Void
    public let onToggleSwitcher: () -> Void
    public let onSaveDocument: (VeritasDocument) -> Void
    public let onOpenSettings: () -> Void
    public let onOpenTemplates: () -> Void
    public let onOpenAudioSheet: () -> Void
    public let onInsertPhotoLibrary: () -> Void
    public let onInsertImageFile: () -> Void
    public let onScanDocument: (() -> Void)?
    public let onExportPDF: () -> Void
    public let onExportVeritas: () -> Void
    public let onSwitchLayoutMode: (CanvasLayoutMode) -> Void

    @State private var showCalculator = false
    @State private var showSearchBar = false
    @State private var searchQuery = ""
    @State private var undoStack: [VeritasDocument] = []
    @State private var redoStack: [VeritasDocument] = []
    @State private var textCommandNonce: Int = 0
    @State private var pendingTextCommand: TextDocFormatCommand?
    @State private var activeStyleSnapshot = TextDocStyleSnapshot()
    @State private var showFontPicker = false
    @State private var fontSearchQuery = ""
    @State private var selectedTableID: UUID?
    @State private var editingTableCell: (tableID: UUID, row: Int, col: Int)?
    @State private var showCellFillPopover = false
    @State private var toastMessage: String?
    @State private var measuredTextHeight: CGFloat = 460
    @FocusState private var isTitleFocused: Bool

    private var isPaperDark: Bool {
        document.paperColor.isDarkPaper
    }

    private var paperBackgroundColor: Color {
        Color(rgba: document.paperColor.lightColor)
    }

    private var paperForegroundColor: Color {
        isPaperDark ? Color(white: 0.94) : Color(red: 0.10, green: 0.11, blue: 0.14)
    }

    private var paperSecondaryText: Color {
        isPaperDark ? Color(white: 0.62) : Color(white: 0.45)
    }

    public init(
        document: Binding<VeritasDocument>,
        settings: Binding<VeritasSettings>,
        store: VeritasLibraryStore,
        ocrIndexer: VisionOCRIndexer,
        audioManager: AudioSyncManager,
        palette: VeritasThemePalette,
        assetDirectory: URL,
        hasNoteSwitcherTarget: Bool,
        onBack: @escaping () -> Void,
        onToggleSwitcher: @escaping () -> Void,
        onSaveDocument: @escaping (VeritasDocument) -> Void,
        onOpenSettings: @escaping () -> Void,
        onOpenTemplates: @escaping () -> Void,
        onOpenAudioSheet: @escaping () -> Void,
        onInsertPhotoLibrary: @escaping () -> Void,
        onInsertImageFile: @escaping () -> Void,
        onScanDocument: (() -> Void)?,
        onExportPDF: @escaping () -> Void,
        onExportVeritas: @escaping () -> Void,
        onSwitchLayoutMode: @escaping (CanvasLayoutMode) -> Void
    ) {
        self._document = document
        self._settings = settings
        self.store = store
        self.ocrIndexer = ocrIndexer
        self.audioManager = audioManager
        self.palette = palette
        self.assetDirectory = assetDirectory
        self.hasNoteSwitcherTarget = hasNoteSwitcherTarget
        self.onBack = onBack
        self.onToggleSwitcher = onToggleSwitcher
        self.onSaveDocument = onSaveDocument
        self.onOpenSettings = onOpenSettings
        self.onOpenTemplates = onOpenTemplates
        self.onOpenAudioSheet = onOpenAudioSheet
        self.onInsertPhotoLibrary = onInsertPhotoLibrary
        self.onInsertImageFile = onInsertImageFile
        self.onScanDocument = onScanDocument
        self.onExportPDF = onExportPDF
        self.onExportVeritas = onExportVeritas
        self.onSwitchLayoutMode = onSwitchLayoutMode
    }

    public var body: some View {
        ZStack {
            paperBackgroundColor
                .ignoresSafeArea()

            VStack(spacing: 0) {
                topChromeBar
                    .zIndex(42)

                if showSearchBar {
                    inNoteSearchStrip
                }

                if audioManager.isRecording || !document.audioTracks.isEmpty {
                    audioSyncBanner
                }

                formattingToolbarStrip

                Divider()
                    .opacity(0.28)

                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 14) {
                        titleHeadingSection

                        richBodyEditorSection

                        if !document.tables.isEmpty {
                            tablesSection
                        }

                        if !document.images.isEmpty {
                            imagesSection
                        }

                        Spacer(minLength: 140)
                    }
                    .frame(maxWidth: 780, alignment: .leading)
                    .padding(.horizontal, 28)
                    .padding(.top, 18)
                    .frame(maxWidth: .infinity, alignment: .center)
                }
            }

            if showCalculator {
                FloatingCalculatorView(
                    isPresented: $showCalculator,
                    palette: palette,
                    onInsertResult: { result in
                        dispatchCommand(.insertText(result))
                        showToast("Inserted \(result)")
                    }
                )
                .zIndex(65)
            }

            if let toastMessage {
                VStack {
                    Spacer()
                    Text(toastMessage)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.ultraThickMaterial, in: Capsule())
                        .shadow(radius: 6)
                        .padding(.bottom, 28)
                }
                .allowsHitTesting(false)
                .zIndex(70)
            }
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = settings.keepScreenAwake
        }
        .onDisappear {
            if !settings.keepScreenAwake {
                UIApplication.shared.isIdleTimerDisabled = false
            }
            onSaveDocument(document)
            ocrIndexer.indexEntireDocument(document)
        }
    }

    // MARK: - Top Navigation & Menu Chrome

    private var topChromeBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                Button(action: {
                    onBack()
                }) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(palette.primaryText)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)

                if hasNoteSwitcherTarget {
                    Button(action: onToggleSwitcher) {
                        Image(systemName: "sidebar.left")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(palette.primaryText)
                            .frame(width: 40, height: 40)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 4)
            .background(palette.pillBackground, in: Capsule())
            .overlay(Capsule().stroke(palette.pillBorder, lineWidth: 1))

            Spacer()

            HStack(spacing: 4) {
                Button {
                    performUndo()
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                        .frame(width: 38, height: 38)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(undoStack.isEmpty)
                .opacity(undoStack.isEmpty ? 0.35 : 1)

                Button {
                    performRedo()
                } label: {
                    Image(systemName: "arrow.uturn.forward")
                        .frame(width: 38, height: 38)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(redoStack.isEmpty)
                .opacity(redoStack.isEmpty ? 0.35 : 1)

                Divider().frame(height: 18)

                // Insert menu (Photos, Files, Scans, Table, Checklist, Audio)
                Menu {
                    Button {
                        onInsertPhotoLibrary()
                    } label: {
                        Label("Photo Library", systemImage: "photo.on.rectangle")
                    }
                    Button {
                        onInsertImageFile()
                    } label: {
                        Label("Choose Image File", systemImage: "folder")
                    }
                    if let onScanDocument {
                        Button {
                            onScanDocument()
                        } label: {
                            Label("Scan Document", systemImage: "doc.viewfinder")
                        }
                    }

                    Divider()

                    Button {
                        insertTable()
                    } label: {
                        Label("Insert Table", systemImage: "tablecells")
                    }
                    Button {
                        dispatchCommand(.toggleChecklist)
                    } label: {
                        Label("Add Checklist", systemImage: "checklist")
                    }

                    Divider()

                    Button {
                        toggleAudioRecording()
                    } label: {
                        Label(audioManager.isRecording ? "Stop Recording" : "Record Audio", systemImage: "mic")
                    }
                } label: {
                    Image(systemName: "plus.circle")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 38, height: 38)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                // Mic button for quick lecture/voice recording
                Button {
                    toggleAudioRecording()
                } label: {
                    Image(systemName: audioManager.isRecording ? "mic.fill" : "mic")
                        .foregroundStyle(audioManager.isRecording ? Color.red : palette.primaryText)
                        .frame(width: 36, height: 38)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Menu {
                    Button { onExportPDF() } label: {
                        Label("Export as PDF", systemImage: "doc.richtext")
                    }
                    Button { onExportVeritas() } label: {
                        Label("Export Veritas Note (.veritas)", systemImage: "square.and.arrow.up")
                    }
                } label: {
                    Image(systemName: "square.and.arrow.up")
                        .frame(width: 38, height: 38)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                // Hamburger "..." menu (Calculator, Table, Search, Templates, Audio Sync, Mode, Settings)
                Menu {
                    Button {
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                            showCalculator.toggle()
                        }
                    } label: {
                        Label(showCalculator ? "Hide Calculator" : "Calculator", systemImage: "function")
                    }

                    Button {
                        insertTable()
                    } label: {
                        Label("Insert Table", systemImage: "tablecells")
                    }

                    Divider()

                    Button {
                        showSearchBar.toggle()
                        if !showSearchBar { searchQuery = "" }
                    } label: {
                        Label("Search in Note", systemImage: "magnifyingglass")
                    }

                    Button {
                        onOpenTemplates()
                    } label: {
                        Label("Paper Background & Theme", systemImage: "doc.text.image")
                    }

                    Button {
                        onOpenAudioSheet()
                    } label: {
                        Label("Audio Recordings & Sync", systemImage: "waveform")
                    }

                    Divider()

                    Menu {
                        Button("Standard Paged Note") { onSwitchLayoutMode(.seamless) }
                        Button("Single Page") { onSwitchLayoutMode(.singlePage) }
                        Button("Infinite Whiteboard") { onSwitchLayoutMode(.whiteboard) }
                    } label: {
                        Label("Switch Note Mode", systemImage: "rectangle.on.rectangle")
                    }

                    Button {
                        onOpenSettings()
                    } label: {
                        Label("App Settings", systemImage: "gearshape")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .frame(width: 38, height: 38)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .foregroundStyle(palette.primaryText)
            .padding(.horizontal, 6)
            .background(palette.pillBackground, in: Capsule())
            .overlay(Capsule().stroke(palette.pillBorder, lineWidth: 1))
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    // MARK: - Search & Audio Banners

    private var inNoteSearchStrip: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(palette.secondaryText)
            TextField("Search text in document...", text: $searchQuery)
                .textFieldStyle(.plain)
                .font(.subheadline)
            if !searchQuery.isEmpty {
                let matches = countSearchMatches(searchQuery)
                Text("\(matches) match\(matches == 1 ? "" : "es")")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(palette.accentBlue)
            }
            Button {
                searchQuery = ""
                showSearchBar = false
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(palette.secondaryText)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(palette.pillBackground, in: Capsule())
        .overlay(Capsule().stroke(palette.pillBorder, lineWidth: 1))
        .padding(.horizontal, 24)
        .padding(.bottom, 6)
    }

    private var audioSyncBanner: some View {
        HStack(spacing: 10) {
            if audioManager.isRecording {
                Circle().fill(Color.red).frame(width: 9, height: 9)
                Text("Recording  \(formatClock(audioManager.currentTimeSeconds))")
                    .font(.caption.monospacedDigit().weight(.semibold))
                Spacer()
                Button("Stop") {
                    toggleAudioRecording()
                }
                .font(.caption.weight(.bold))
                .foregroundStyle(.red)
            } else {
                Image(systemName: "waveform")
                    .foregroundStyle(palette.accentBlue)
                Text("\(document.audioTracks.count) Audio Recording\(document.audioTracks.count == 1 ? "" : "s")")
                    .font(.caption.weight(.semibold))
                Spacer()
                if let last = document.audioTracks.last {
                    let trackURL = assetDirectory.appendingPathComponent(last.filename)
                    Button {
                        audioManager.playOrPause(url: trackURL)
                    } label: {
                        Image(systemName: audioManager.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(palette.accentBlue)
                    }
                    .buttonStyle(.plain)
                }
                Button("Open") {
                    onOpenAudioSheet()
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.accentBlue)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(palette.pillBackground, in: Capsule())
        .overlay(Capsule().stroke(palette.pillBorder, lineWidth: 1))
        .padding(.horizontal, 24)
        .padding(.bottom, 6)
    }

    // MARK: - Rich Text Formatting Bar

    private var formattingToolbarStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                // Paragraph style menu
                Menu {
                    Button("Title") { dispatchCommand(.applyBlockStyle(.title)) }
                    Button("Heading") { dispatchCommand(.applyBlockStyle(.heading)) }
                    Button("Subheading") { dispatchCommand(.applyBlockStyle(.subheading)) }
                    Button("Body") { dispatchCommand(.applyBlockStyle(.body)) }
                    Button("Monospaced") { dispatchCommand(.applyBlockStyle(.monospaced)) }
                } label: {
                    HStack(spacing: 4) {
                        Text(activeStyleSnapshot.blockStyle.rawValue)
                            .font(.caption.weight(.semibold))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .bold))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(palette.pillBackground, in: Capsule())
                    .overlay(Capsule().stroke(palette.pillBorder, lineWidth: 1))
                }

                Divider().frame(height: 18)

                formatToggle(icon: "bold", active: activeStyleSnapshot.isBold) {
                    dispatchCommand(.toggleBold)
                }
                formatToggle(icon: "italic", active: activeStyleSnapshot.isItalic) {
                    dispatchCommand(.toggleItalic)
                }
                formatToggle(icon: "underline", active: activeStyleSnapshot.isUnderline) {
                    dispatchCommand(.toggleUnderline)
                }
                formatToggle(icon: "strikethrough", active: activeStyleSnapshot.isStrikethrough) {
                    dispatchCommand(.toggleStrikethrough)
                }

                Divider().frame(height: 18)

                formatToggle(icon: "checklist", active: false) {
                    dispatchCommand(.toggleChecklist)
                }
                formatToggle(icon: "list.bullet", active: false) {
                    dispatchCommand(.toggleBulletList)
                }
                formatToggle(icon: "list.number", active: false) {
                    dispatchCommand(.toggleNumberedList)
                }

                Divider().frame(height: 18)

                formatToggle(icon: "text.alignleft", active: activeStyleSnapshot.alignmentRaw == 0) {
                    dispatchCommand(.setAlignment(0))
                }
                formatToggle(icon: "text.aligncenter", active: activeStyleSnapshot.alignmentRaw == 1) {
                    dispatchCommand(.setAlignment(1))
                }
                formatToggle(icon: "text.alignright", active: activeStyleSnapshot.alignmentRaw == 2) {
                    dispatchCommand(.setAlignment(2))
                }

                Divider().frame(height: 18)

                Button {
                    dispatchCommand(.adjustFontSize(-2))
                } label: {
                    Text("A-").font(.caption.weight(.bold)).frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)

                Text("\(Int(activeStyleSnapshot.fontSize))")
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(palette.secondaryText)

                Button {
                    dispatchCommand(.adjustFontSize(2))
                } label: {
                    Text("A+").font(.caption.weight(.bold)).frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)

                // Font family picker
                Button {
                    showFontPicker.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Text(activeStyleSnapshot.fontFamily)
                            .font(.caption)
                            .lineLimit(1)
                            .frame(maxWidth: 88, alignment: .leading)
                        Image(systemName: "chevron.down").font(.system(size: 9))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(palette.pillBackground, in: Capsule())
                    .overlay(Capsule().stroke(palette.pillBorder, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showFontPicker) {
                    fontFamilyPopover
                }

                // Quick text colors
                ForEach(quickColors, id: \.self) { c in
                    Button {
                        dispatchCommand(.setTextColor(c))
                    } label: {
                        Circle()
                            .fill(Color(rgba: c))
                            .frame(width: 18, height: 18)
                            .overlay(
                                Circle()
                                    .stroke(Color.primary.opacity(0.25), lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .foregroundStyle(palette.primaryText)
            .padding(.horizontal, 20)
            .padding(.vertical, 7)
        }
    }

    private func formatToggle(icon: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(active ? Color.white : palette.primaryText)
                .frame(width: 30, height: 28)
                .background(active ? palette.accentBlue : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var fontFamilyPopover: some View {
        let allFamilies = ["System", "Inter"] + UIFont.familyNames.sorted()
        let filtered = allFamilies.filter {
            fontSearchQuery.trimmingCharacters(in: .whitespaces).isEmpty ||
                $0.localizedCaseInsensitiveContains(fontSearchQuery)
        }
        return VStack(spacing: 8) {
            TextField("Search Fonts...", text: $fontSearchQuery)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 12)
                .padding(.top, 10)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(filtered, id: \.self) { family in
                        Button {
                            dispatchCommand(.setFontFamily(family))
                            showFontPicker = false
                        } label: {
                            HStack {
                                Text(family)
                                    .font(.custom(family, size: 15))
                                Spacer()
                                if family == activeStyleSnapshot.fontFamily {
                                    Image(systemName: "checkmark").foregroundStyle(palette.accentBlue)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .frame(width: 270, height: 340)
    }

    // MARK: - Title Heading & Rich Text Body

    private var titleHeadingSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField(
                "Note Heading",
                text: Binding(
                    get: { document.title },
                    set: { newTitle in
                        document.title = newTitle
                        document.modifiedAt = Date()
                        store.scheduleSaveDocument(document, debounce: 0.35)
                    }
                ),
                axis: .vertical
            )
            .focused($isTitleFocused)
            .font(.system(size: 31, weight: .bold))
            .foregroundStyle(paperForegroundColor)
            .lineLimit(1...4)
            .submitLabel(.next)

            HStack(spacing: 10) {
                Text(document.modifiedAt.formatted(date: .abbreviated, time: .shortened))
                Text("•")
                Text("\(wordCount) words")
                if !document.tables.isEmpty {
                    Text("•")
                    Text("\(document.tables.count) table\(document.tables.count == 1 ? "" : "s")")
                }
            }
            .font(.caption)
            .foregroundStyle(paperSecondaryText)
        }
    }

    private var richBodyEditorSection: some View {
        TextDocRichTextView(
            rtfData: $document.richBodyRTFData,
            plainText: $document.richBodyPlainText,
            isPaperDark: isPaperDark,
            searchQuery: searchQuery,
            commandNonce: textCommandNonce,
            pendingCommand: $pendingTextCommand,
            styleSnapshot: $activeStyleSnapshot,
            measuredHeight: $measuredTextHeight,
            onCommitEdit: {
                document.modifiedAt = Date()
                store.scheduleSaveDocument(document, debounce: 0.35)
            }
        )
        .frame(maxWidth: .infinity)
        .frame(height: max(280, measuredTextHeight))
    }

    // MARK: - Inline Editable Tables

    private var tablesSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(document.tables, id: \.id) { table in
                inlineTableCard(table)
            }
        }
        .padding(.top, 6)
    }

    private func inlineTableCard(_ table: VeritasTableObject) -> some View {
        let isSel = (selectedTableID == table.id)
        let borderCol = isPaperDark ? Color.white.opacity(0.35) : Color.black.opacity(0.28)
        let bgFill = isPaperDark ? Color.white.opacity(0.05) : Color.black.opacity(0.025)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label("\(table.rows) × \(table.columns) Table", systemImage: "tablecells")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(paperSecondaryText)

                Spacer()

                if isSel || editingTableCell?.tableID == table.id {
                    HStack(spacing: 6) {
                        Button("+ Row") {
                            modifyTable(id: table.id) { $0.addRow() }
                        }
                        .font(.caption2.weight(.semibold))

                        Button("+ Col") {
                            modifyTable(id: table.id) { $0.addColumn() }
                        }
                        .font(.caption2.weight(.semibold))

                        if let ed = editingTableCell, ed.tableID == table.id {
                            Button {
                                showCellFillPopover.toggle()
                            } label: {
                                Image(systemName: "paintbrush.fill")
                                    .font(.caption)
                            }
                            .popover(isPresented: $showCellFillPopover) {
                                tableCellFillPicker(tableID: table.id, row: ed.row, col: ed.col)
                            }
                        }

                        if table.rows > 1 {
                            Button {
                                modifyTable(id: table.id) { $0.removeRow(at: table.rows - 1) }
                            } label: {
                                Image(systemName: "minus.rectangle")
                                    .font(.caption)
                            }
                        }

                        if table.columns > 1 {
                            Button {
                                modifyTable(id: table.id) { $0.removeColumn(at: table.columns - 1) }
                            } label: {
                                Image(systemName: "rectangle.badge.minus")
                                    .font(.caption)
                            }
                        }

                        Button(role: .destructive) {
                            pushUndo()
                            document.tables.removeAll { $0.id == table.id }
                            if selectedTableID == table.id { selectedTableID = nil }
                            if editingTableCell?.tableID == table.id { editingTableCell = nil }
                            document.modifiedAt = Date()
                            onSaveDocument(document)
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(palette.pillBackground, in: Capsule())
                    .overlay(Capsule().stroke(palette.pillBorder, lineWidth: 1))
                }
            }

            VStack(spacing: 0) {
                ForEach(0..<max(1, table.rows), id: \.self) { r in
                    HStack(spacing: 0) {
                        ForEach(0..<max(1, table.columns), id: \.self) { c in
                            inlineTableCell(table: table, row: r, col: c, borderColor: borderCol)
                        }
                    }
                }
            }
            .background(bgFill)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(isSel ? palette.accentBlue : borderCol, lineWidth: isSel ? 1.8 : 1.0)
            )
            .contentShape(Rectangle())
            .onTapGesture {
                selectedTableID = table.id
            }
        }
    }

    private func inlineTableCell(
        table: VeritasTableObject,
        row: Int,
        col: Int,
        borderColor: Color
    ) -> some View {
        let cell = table.cell(row: row, col: col)
        let isEditing = (editingTableCell?.tableID == table.id && editingTableCell?.row == row && editingTableCell?.col == col)
        let cellFill: Color = cell.fillColor.map { Color(rgba: $0) } ?? Color.clear

        return Group {
            if isEditing {
                TextField(
                    "",
                    text: Binding(
                        get: {
                            document.tables.first(where: { $0.id == table.id })?.cell(row: row, col: col).text ?? ""
                        },
                        set: { newVal in
                            guard let idx = document.tables.firstIndex(where: { $0.id == table.id }) else { return }
                            var updated = document.tables[idx].cell(row: row, col: col)
                            updated.text = newVal
                            document.tables[idx].updateCell(updated)
                            document.modifiedAt = Date()
                            store.scheduleSaveDocument(document, debounce: 0.35)
                        }
                    ),
                    axis: .vertical
                )
                .font(.system(size: CGFloat(cell.fontSize), weight: cell.isBold ? .bold : .regular))
                .foregroundStyle(paperForegroundColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                .background(cellFill)
                .overlay(Rectangle().stroke(palette.accentBlue, lineWidth: 1.5))
            } else {
                Text(cell.text.isEmpty ? " " : cell.text)
                    .font(.system(size: CGFloat(cell.fontSize), weight: cell.isBold ? .bold : .regular))
                    .foregroundStyle(paperForegroundColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                    .background(cellFill)
                    .overlay(Rectangle().stroke(borderColor.opacity(0.65), lineWidth: 0.6))
                    .contentShape(Rectangle())
                    .onTapGesture {
                        selectedTableID = table.id
                        editingTableCell = (table.id, row, col)
                    }
            }
        }
    }

    private func tableCellFillPicker(tableID: UUID, row: Int, col: Int) -> some View {
        let swatchHexes = ["#00000000", "#FEF08A", "#BAE6FD", "#BBF7D0", "#FBCFE8", "#DDD6FE", "#FED7AA", "#E2E8F0", "#334155"]
        return HStack(spacing: 8) {
            ForEach(swatchHexes, id: \.self) { hex in
                Button {
                    modifyTable(id: tableID) { tbl in
                        var cell = tbl.cell(row: row, col: col)
                        cell.fillColor = (hex == "#00000000") ? nil : ColorRGBA(hex: hex)
                        tbl.updateCell(cell)
                    }
                    showCellFillPopover = false
                } label: {
                    if hex == "#00000000" {
                        Image(systemName: "slash.circle")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    } else {
                        Circle()
                            .fill(Color(rgba: ColorRGBA(hex: hex)))
                            .frame(width: 24, height: 24)
                            .overlay(Circle().stroke(Color.primary.opacity(0.2), lineWidth: 1))
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
    }

    // MARK: - Inline Images

    private var imagesSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(document.images, id: \.id) { imgObj in
                inlineImageCard(imgObj)
            }
        }
        .padding(.top, 6)
    }

    private func inlineImageCard(_ imgObj: VeritasImageObject) -> some View {
        let url = assetDirectory.appendingPathComponent(imgObj.assetFilename)
        return VStack(alignment: .leading, spacing: 6) {
            if let uiImage = UIImage(contentsOfFile: url.path) {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: max(180, min(720, CGFloat(imgObj.rect.width))))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(palette.pillBorder, lineWidth: 1)
                    )
            }

            HStack(spacing: 12) {
                Button {
                    resizeInlineImage(id: imgObj.id, deltaWidth: -60)
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                }
                .buttonStyle(.plain)

                Button {
                    resizeInlineImage(id: imgObj.id, deltaWidth: 60)
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                }
                .buttonStyle(.plain)

                Spacer()

                Button(role: .destructive) {
                    pushUndo()
                    document.images.removeAll { $0.id == imgObj.id }
                    document.modifiedAt = Date()
                    onSaveDocument(document)
                } label: {
                    Label("Remove", systemImage: "trash")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                .buttonStyle(.plain)
            }
            .font(.caption)
            .foregroundStyle(paperSecondaryText)
            .padding(.horizontal, 4)
        }
    }

    // MARK: - Actions & Helpers

    private var quickColors: [ColorRGBA] {
        [
            isPaperDark ? ColorRGBA(r: 0.94, g: 0.94, b: 0.95, a: 1) : ColorRGBA(r: 0.10, g: 0.11, b: 0.13, a: 1),
            ColorRGBA(hex: "#2563EB"),
            ColorRGBA(hex: "#DC2626"),
            ColorRGBA(hex: "#16A34A"),
            ColorRGBA(hex: "#CA8A04"),
            ColorRGBA(hex: "#9333EA")
        ]
    }

    private var wordCount: Int {
        document.richBodyPlainText
            .split { $0.isWhitespace || $0.isNewline }
            .count
    }

    private func pushUndo() {
        undoStack.append(document)
        if undoStack.count > 40 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    private func performUndo() {
        guard let prev = undoStack.popLast() else { return }
        redoStack.append(document)
        document = prev
        onSaveDocument(document)
    }

    private func performRedo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(document)
        document = next
        onSaveDocument(document)
    }

    private func dispatchCommand(_ cmd: TextDocFormatCommand) {
        pushUndo()
        pendingTextCommand = cmd
        textCommandNonce &+= 1
    }

    private func insertTable() {
        pushUndo()
        let yBase = 120.0 + Double(document.tables.count) * 180.0
        let tbl = VeritasTableObject(
            rect: RectD(x: 40, y: yBase, width: 520, height: 120),
            rows: 3,
            columns: 3,
            pageIndex: 0
        )
        document.tables.append(tbl)
        selectedTableID = tbl.id
        editingTableCell = (tbl.id, 0, 0)
        document.modifiedAt = Date()
        onSaveDocument(document)
        showToast("Inserted 3×3 table")
    }

    private func modifyTable(id: UUID, _ mutate: (inout VeritasTableObject) -> Void) {
        guard let idx = document.tables.firstIndex(where: { $0.id == id }) else { return }
        pushUndo()
        mutate(&document.tables[idx])
        document.modifiedAt = Date()
        onSaveDocument(document)
    }

    private func resizeInlineImage(id: UUID, deltaWidth: Double) {
        guard let idx = document.images.firstIndex(where: { $0.id == id }) else { return }
        pushUndo()
        let oldW = max(120, document.images[idx].rect.width)
        let newW = max(140, min(720, oldW + deltaWidth))
        let ratio = newW / oldW
        document.images[idx].rect.width = newW
        document.images[idx].rect.height *= ratio
        document.modifiedAt = Date()
        onSaveDocument(document)
    }

    private func toggleAudioRecording() {
        if audioManager.isRecording {
            if let track = audioManager.stopRecording() {
                pushUndo()
                document.audioTracks.append(track)
                document.modifiedAt = Date()
                onSaveDocument(document)
                showToast("Saved recording")
            }
        } else {
            audioManager.startRecording(in: assetDirectory)
            showToast("Recording started")
        }
    }

    private func countSearchMatches(_ query: String) -> Int {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return 0 }
        let hay = ([document.title, document.richBodyPlainText] + document.tables.flatMap { $0.cells.map { $0.text } })
            .joined(separator: "\n")
        return hay.lowercased().components(separatedBy: q.lowercased()).count - 1
    }

    private func formatClock(_ secs: Double) -> String {
        let s = max(0, Int(secs.rounded(.down)))
        return String(format: "%02d:%02d", s / 60, s % 60)
    }

    private func showToast(_ msg: String) {
        toastMessage = msg
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            if toastMessage == msg { toastMessage = nil }
        }
    }
}

// MARK: - Rich Text Commands & Style Snapshot

public enum TextDocBlockStyle: String, CaseIterable {
    case title = "Title"
    case heading = "Heading"
    case subheading = "Subheading"
    case body = "Body"
    case monospaced = "Mono"

    var defaultFontSize: CGFloat {
        switch self {
        case .title: return 26
        case .heading: return 21
        case .subheading: return 18
        case .body: return 16
        case .monospaced: return 14
        }
    }

    var isDefaultBold: Bool {
        switch self {
        case .title, .heading, .subheading: return true
        default: return false
        }
    }
}

public struct TextDocStyleSnapshot: Equatable {
    public var blockStyle: TextDocBlockStyle = .body
    public var isBold: Bool = false
    public var isItalic: Bool = false
    public var isUnderline: Bool = false
    public var isStrikethrough: Bool = false
    public var alignmentRaw: Int = 0
    public var fontFamily: String = "System"
    public var fontSize: CGFloat = 16
}

public enum TextDocFormatCommand {
    case applyBlockStyle(TextDocBlockStyle)
    case toggleBold
    case toggleItalic
    case toggleUnderline
    case toggleStrikethrough
    case toggleChecklist
    case toggleBulletList
    case toggleNumberedList
    case setAlignment(Int)
    case adjustFontSize(CGFloat)
    case setFontFamily(String)
    case setTextColor(ColorRGBA)
    case insertText(String)
}

// MARK: - Apple Notes-Style Rich UITextView Wrapper (RTF + Interactive Checklists)

private struct TextDocRichTextView: UIViewRepresentable {
    @Binding var rtfData: Data?
    @Binding var plainText: String
    let isPaperDark: Bool
    let searchQuery: String
    let commandNonce: Int
    @Binding var pendingCommand: TextDocFormatCommand?
    @Binding var styleSnapshot: TextDocStyleSnapshot
    @Binding var measuredHeight: CGFloat
    let onCommitEdit: () -> Void

    private var defaultForeground: UIColor {
        isPaperDark ? UIColor(white: 0.93, alpha: 1) : UIColor(red: 0.11, green: 0.12, blue: 0.14, alpha: 1)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.delegate = context.coordinator
        tv.isScrollEnabled = false
        tv.backgroundColor = .clear
        tv.textContainerInset = UIEdgeInsets(top: 6, left: 0, bottom: 24, right: 0)
        tv.textContainer.lineFragmentPadding = 0
        tv.allowsEditingTextAttributes = true
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTextTap(_:)))
        tap.cancelsTouchesInView = false
        tv.addGestureRecognizer(tap)
        context.coordinator.attachedTextView = tv

        loadInitialAttributedText(into: tv, coordinator: context.coordinator)
        DispatchQueue.main.async {
            context.coordinator.recomputeHeight(for: tv)
        }
        return tv
    }

    func updateUIView(_ tv: UITextView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.attachedTextView = tv

        if context.coordinator.lastPaperDark != isPaperDark {
            context.coordinator.lastPaperDark = isPaperDark
            context.coordinator.adaptDefaultForeground(in: tv, isDark: isPaperDark)
        }

        if context.coordinator.lastCommandNonce != commandNonce, let cmd = pendingCommand {
            context.coordinator.lastCommandNonce = commandNonce
            context.coordinator.execute(cmd, on: tv)
            DispatchQueue.main.async {
                self.pendingCommand = nil
            }
        }

        if !context.coordinator.isLocallyEditing, let rtfData, rtfData != context.coordinator.lastSavedRTFData {
            loadInitialAttributedText(into: tv, coordinator: context.coordinator)
            context.coordinator.recomputeHeight(for: tv)
        }

        if context.coordinator.lastSearchQuery != searchQuery {
            context.coordinator.lastSearchQuery = searchQuery
            context.coordinator.highlightSearch(query: searchQuery, in: tv)
        }
    }

    private func loadInitialAttributedText(into tv: UITextView, coordinator: Coordinator) {
        if let data = rtfData,
           let attr = try? NSAttributedString(
               data: data,
               options: [.documentType: NSAttributedString.DocumentType.rtf],
               documentAttributes: nil
           ) {
            let mutable = NSMutableAttributedString(attributedString: attr)
            coordinator.normalizeForegroundIfNeeded(mutable, isDark: isPaperDark)
            tv.attributedText = mutable
            coordinator.lastSavedRTFData = data
        } else {
            let font = UIFont.systemFont(ofSize: 16, weight: .regular)
            tv.typingAttributes = [.font: font, .foregroundColor: defaultForeground]
            tv.attributedText = NSAttributedString(
                string: plainText,
                attributes: [.font: font, .foregroundColor: defaultForeground]
            )
        }
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: TextDocRichTextView
        weak var attachedTextView: UITextView?
        var lastCommandNonce: Int = 0
        var lastPaperDark: Bool?
        var lastSavedRTFData: Data?
        var lastSearchQuery: String = ""
        var isLocallyEditing = false

        init(parent: TextDocRichTextView) {
            self.parent = parent
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            isLocallyEditing = true
            syncStyleSnapshot(from: textView)
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            isLocallyEditing = false
            saveAttributedText(from: textView)
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            syncStyleSnapshot(from: textView)
        }

        func textViewDidChange(_ textView: UITextView) {
            saveAttributedText(from: textView)
            recomputeHeight(for: textView)
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            // Auto-continue checklists & bullets on Return
            if text == "\n" {
                let ns = (textView.text ?? "") as NSString
                let lineRange = ns.lineRange(for: NSRange(location: range.location, length: 0))
                let line = ns.substring(with: lineRange)
                let trimmed = line.replacingOccurrences(of: "\n", with: "")
                if trimmed == "○ " || trimmed == "☑ " || trimmed == "• " || trimmed == "- " {
                    // Empty list line -> exit list mode
                    textView.textStorage.replaceCharacters(in: lineRange, with: "")
                    saveAttributedText(from: textView)
                    return false
                }
                if line.hasPrefix("○ ") || line.hasPrefix("☑ ") {
                    let insert = "\n○ "
                    textView.textStorage.replaceCharacters(in: range, with: NSAttributedString(string: insert, attributes: textView.typingAttributes))
                    textView.selectedRange = NSRange(location: range.location + insert.utf16.count, length: 0)
                    saveAttributedText(from: textView)
                    recomputeHeight(for: textView)
                    return false
                }
                if line.hasPrefix("• ") {
                    let insert = "\n• "
                    textView.textStorage.replaceCharacters(in: range, with: NSAttributedString(string: insert, attributes: textView.typingAttributes))
                    textView.selectedRange = NSRange(location: range.location + insert.utf16.count, length: 0)
                    saveAttributedText(from: textView)
                    recomputeHeight(for: textView)
                    return false
                }
            }
            return true
        }

        @objc func handleTextTap(_ recognizer: UITapGestureRecognizer) {
            guard let tv = attachedTextView else { return }
            let pt = recognizer.location(in: tv)
            let lm = tv.layoutManager
            let tc = tv.textContainer
            let adj = CGPoint(x: pt.x - tv.textContainerInset.left, y: pt.y - tv.textContainerInset.top)
            let charIdx = lm.characterIndex(for: adj, in: tc, fractionOfDistanceBetweenInsertionPoints: nil)
            let ns = (tv.text ?? "") as NSString
            guard charIdx < ns.length else { return }
            let lineRange = ns.lineRange(for: NSRange(location: charIdx, length: 0))
            let line = ns.substring(with: lineRange)
            if (line.hasPrefix("○ ") || line.hasPrefix("☑ ")) && charIdx <= lineRange.location + 2 {
                let checked = line.hasPrefix("☑ ")
                let replacement = checked ? "○" : "☑"
                let storage = tv.textStorage
                storage.beginEditing()
                storage.replaceCharacters(in: NSRange(location: lineRange.location, length: 1), with: replacement)
                let contentRange = NSRange(location: lineRange.location + 2, length: max(0, lineRange.length - 2))
                if contentRange.length > 0 {
                    if checked {
                        storage.removeAttribute(.strikethroughStyle, range: contentRange)
                    } else {
                        storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: contentRange)
                    }
                }
                storage.endEditing()
                saveAttributedText(from: tv)
            }
        }

        func execute(_ cmd: TextDocFormatCommand, on tv: UITextView) {
            let sel = tv.selectedRange
            let storage = tv.textStorage

            switch cmd {
            case .applyBlockStyle(let block):
                let targetRange = lineScopeRange(in: tv)
                let family = (block == .monospaced) ? "Menlo" : parent.styleSnapshot.fontFamily
                let newFont = resolveUIFont(family: family, size: block.defaultFontSize, bold: block.isDefaultBold, italic: false)
                if targetRange.length > 0 {
                    storage.beginEditing()
                    storage.addAttribute(.font, value: newFont, range: targetRange)
                    storage.endEditing()
                }
                tv.typingAttributes[.font] = newFont

            case .toggleBold, .toggleItalic:
                let targetRange = sel.length > 0 ? sel : NSRange(location: 0, length: 0)
                if targetRange.length > 0 {
                    storage.beginEditing()
                    storage.enumerateAttribute(.font, in: targetRange) { val, subRange, _ in
                        let cur = (val as? UIFont) ?? UIFont.systemFont(ofSize: 16)
                        let traits = cur.fontDescriptor.symbolicTraits
                        var nextTraits = traits
                        if case .toggleBold = cmd {
                            if traits.contains(.traitBold) { nextTraits.remove(.traitBold) } else { nextTraits.insert(.traitBold) }
                        } else {
                            if traits.contains(.traitItalic) { nextTraits.remove(.traitItalic) } else { nextTraits.insert(.traitItalic) }
                        }
                        if let desc = cur.fontDescriptor.withSymbolicTraits(nextTraits) {
                            storage.addAttribute(.font, value: UIFont(descriptor: desc, size: cur.pointSize), range: subRange)
                        }
                    }
                    storage.endEditing()
                } else {
                    let cur = (tv.typingAttributes[.font] as? UIFont) ?? UIFont.systemFont(ofSize: 16)
                    var nextTraits = cur.fontDescriptor.symbolicTraits
                    if case .toggleBold = cmd {
                        if nextTraits.contains(.traitBold) { nextTraits.remove(.traitBold) } else { nextTraits.insert(.traitBold) }
                    } else {
                        if nextTraits.contains(.traitItalic) { nextTraits.remove(.traitItalic) } else { nextTraits.insert(.traitItalic) }
                    }
                    if let desc = cur.fontDescriptor.withSymbolicTraits(nextTraits) {
                        tv.typingAttributes[.font] = UIFont(descriptor: desc, size: cur.pointSize)
                    }
                }

            case .toggleUnderline:
                toggleBoolAttribute(.underlineStyle, on: tv, range: sel)

            case .toggleStrikethrough:
                toggleBoolAttribute(.strikethroughStyle, on: tv, range: sel)

            case .toggleChecklist:
                toggleLinePrefix("○ ", altPrefixes: ["☑ ", "• "], on: tv)

            case .toggleBulletList:
                toggleLinePrefix("• ", altPrefixes: ["○ ", "☑ "], on: tv)

            case .toggleNumberedList:
                let ns = (tv.text ?? "") as NSString
                let range = lineScopeRange(in: tv)
                let textBlock = ns.substring(with: range)
                let lines = textBlock.components(separatedBy: "\n")
                let numbered = lines.enumerated().map { idx, line in
                    line.isEmpty ? "" : "\(idx + 1). \(line)"
                }.joined(separator: "\n")
                storage.replaceCharacters(in: range, with: NSAttributedString(string: numbered, attributes: tv.typingAttributes))

            case .setAlignment(let raw):
                let range = lineScopeRange(in: tv)
                let para = NSMutableParagraphStyle()
                para.alignment = (raw == 1) ? .center : ((raw == 2) ? .right : .left)
                if range.length > 0 {
                    storage.beginEditing()
                    storage.addAttribute(.paragraphStyle, value: para, range: range)
                    storage.endEditing()
                }
                tv.typingAttributes[.paragraphStyle] = para

            case .adjustFontSize(let delta):
                let range = sel.length > 0 ? sel : NSRange(location: 0, length: 0)
                if range.length > 0 {
                    storage.beginEditing()
                    storage.enumerateAttribute(.font, in: range) { val, subRange, _ in
                        let cur = (val as? UIFont) ?? UIFont.systemFont(ofSize: 16)
                        let nextSize = max(10, min(64, cur.pointSize + delta))
                        storage.addAttribute(.font, value: cur.withSize(nextSize), range: subRange)
                    }
                    storage.endEditing()
                } else {
                    let cur = (tv.typingAttributes[.font] as? UIFont) ?? UIFont.systemFont(ofSize: 16)
                    let nextSize = max(10, min(64, cur.pointSize + delta))
                    tv.typingAttributes[.font] = cur.withSize(nextSize)
                }

            case .setFontFamily(let family):
                if sel.length > 0 {
                    storage.beginEditing()
                    storage.enumerateAttribute(.font, in: sel) { val, subRange, _ in
                        let cur = (val as? UIFont) ?? UIFont.systemFont(ofSize: 16)
                        let traits = cur.fontDescriptor.symbolicTraits
                        let next = resolveUIFont(
                            family: family,
                            size: cur.pointSize,
                            bold: traits.contains(.traitBold),
                            italic: traits.contains(.traitItalic)
                        )
                        storage.addAttribute(.font, value: next, range: subRange)
                    }
                    storage.endEditing()
                } else {
                    let cur = (tv.typingAttributes[.font] as? UIFont) ?? UIFont.systemFont(ofSize: 16)
                    let traits = cur.fontDescriptor.symbolicTraits
                    tv.typingAttributes[.font] = resolveUIFont(
                        family: family,
                        size: cur.pointSize,
                        bold: traits.contains(.traitBold),
                        italic: traits.contains(.traitItalic)
                    )
                }

            case .setTextColor(let rgba):
                let uiColor = UIColor(rgba: rgba)
                if sel.length > 0 {
                    storage.beginEditing()
                    storage.addAttribute(.foregroundColor, value: uiColor, range: sel)
                    storage.endEditing()
                }
                tv.typingAttributes[.foregroundColor] = uiColor

            case .insertText(let snippet):
                let insertion = NSAttributedString(string: snippet, attributes: tv.typingAttributes)
                let loc = min(sel.location, storage.length)
                storage.replaceCharacters(in: NSRange(location: loc, length: sel.length), with: insertion)
                tv.selectedRange = NSRange(location: loc + snippet.utf16.count, length: 0)
            }

            saveAttributedText(from: tv)
            syncStyleSnapshot(from: tv)
            recomputeHeight(for: tv)
        }

        private func toggleBoolAttribute(_ key: NSAttributedString.Key, on tv: UITextView, range: NSRange) {
            if range.length > 0 {
                let current = (tv.textStorage.attribute(key, at: range.location, effectiveRange: nil) as? Int) ?? 0
                let next = (current == 0) ? NSUnderlineStyle.single.rawValue : 0
                tv.textStorage.beginEditing()
                if next == 0 {
                    tv.textStorage.removeAttribute(key, range: range)
                } else {
                    tv.textStorage.addAttribute(key, value: next, range: range)
                }
                tv.textStorage.endEditing()
            } else {
                let current = (tv.typingAttributes[key] as? Int) ?? 0
                if current == 0 {
                    tv.typingAttributes[key] = NSUnderlineStyle.single.rawValue
                } else {
                    tv.typingAttributes.removeValue(forKey: key)
                }
            }
        }

        private func toggleLinePrefix(_ prefix: String, altPrefixes: [String], on tv: UITextView) {
            let range = lineScopeRange(in: tv)
            let ns = (tv.text ?? "") as NSString
            let line = ns.substring(with: range)
            let storage = tv.textStorage
            if line.hasPrefix(prefix) {
                storage.replaceCharacters(in: NSRange(location: range.location, length: prefix.utf16.count), with: "")
            } else {
                var replaced = false
                for alt in altPrefixes where line.hasPrefix(alt) {
                    storage.replaceCharacters(in: NSRange(location: range.location, length: alt.utf16.count), with: prefix)
                    replaced = true
                    break
                }
                if !replaced {
                    let attrPrefix = NSAttributedString(string: prefix, attributes: tv.typingAttributes)
                    storage.insert(attrPrefix, at: range.location)
                }
            }
        }

        private func lineScopeRange(in tv: UITextView) -> NSRange {
            let ns = (tv.text ?? "") as NSString
            guard ns.length > 0 else { return NSRange(location: 0, length: 0) }
            let loc = min(tv.selectedRange.location, max(0, ns.length - 1))
            let len = min(tv.selectedRange.length, ns.length - loc)
            return ns.lineRange(for: NSRange(location: loc, length: len))
        }

        func adaptDefaultForeground(in tv: UITextView, isDark: Bool) {
            let storage = tv.textStorage
            guard storage.length > 0 else {
                tv.typingAttributes[.foregroundColor] = parent.defaultForeground
                return
            }
            let mutable = NSMutableAttributedString(attributedString: storage)
            normalizeForegroundIfNeeded(mutable, isDark: isDark)
            let sel = tv.selectedRange
            tv.attributedText = mutable
            tv.selectedRange = sel
            tv.typingAttributes[.foregroundColor] = parent.defaultForeground
        }

        func normalizeForegroundIfNeeded(_ attr: NSMutableAttributedString, isDark: Bool) {
            let targetDefault = isDark ? UIColor(white: 0.93, alpha: 1) : UIColor(red: 0.11, green: 0.12, blue: 0.14, alpha: 1)
            attr.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: attr.length)) { val, range, _ in
                guard let col = val as? UIColor else {
                    attr.addAttribute(.foregroundColor, value: targetDefault, range: range)
                    return
                }
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                col.getRed(&r, green: &g, blue: &b, alpha: &a)
                let lum = 0.299 * r + 0.587 * g + 0.114 * b
                if (isDark && lum < 0.25) || (!isDark && lum > 0.80) {
                    attr.addAttribute(.foregroundColor, value: targetDefault, range: range)
                }
            }
        }

        func highlightSearch(query: String, in tv: UITextView) {
            let storage = tv.textStorage
            let full = NSRange(location: 0, length: storage.length)
            storage.beginEditing()
            storage.removeAttribute(.backgroundColor, range: full)
            let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if !q.isEmpty, let regex = try? NSRegularExpression(pattern: NSRegularExpression.escapedPattern(for: q), options: .caseInsensitive) {
                let matches = regex.matches(in: tv.text ?? "", range: full)
                for m in matches {
                    storage.addAttribute(.backgroundColor, value: UIColor.systemYellow.withAlphaComponent(0.45), range: m.range)
                }
            }
            storage.endEditing()
        }

        private func resolveUIFont(family: String, size: CGFloat, bold: Bool, italic: Bool) -> UIFont {
            var base: UIFont
            if family == "System" || family == "Inter" {
                base = UIFont.systemFont(ofSize: size, weight: bold ? .bold : .regular)
            } else if let custom = UIFont(name: family, size: size) {
                base = custom
            } else {
                base = UIFont.systemFont(ofSize: size, weight: bold ? .bold : .regular)
            }
            var traits: UIFontDescriptor.SymbolicTraits = []
            if bold { traits.insert(.traitBold) }
            if italic { traits.insert(.traitItalic) }
            if !traits.isEmpty, let desc = base.fontDescriptor.withSymbolicTraits(traits) {
                return UIFont(descriptor: desc, size: size)
            }
            return base
        }

        private func syncStyleSnapshot(from tv: UITextView) {
            let attrs: [NSAttributedString.Key: Any]
            if tv.selectedRange.location < tv.textStorage.length {
                attrs = tv.textStorage.attributes(at: tv.selectedRange.location, effectiveRange: nil)
            } else {
                attrs = tv.typingAttributes
            }
            let font = (attrs[.font] as? UIFont) ?? UIFont.systemFont(ofSize: 16)
            let traits = font.fontDescriptor.symbolicTraits
            let para = attrs[.paragraphStyle] as? NSParagraphStyle
            let alignRaw: Int
            switch para?.alignment ?? .left {
            case .center: alignRaw = 1
            case .right: alignRaw = 2
            default: alignRaw = 0
            }
            var block: TextDocBlockStyle = .body
            if font.fontName.lowercased().contains("menlo") {
                block = .monospaced
            } else if font.pointSize >= 24 {
                block = .title
            } else if font.pointSize >= 20 {
                block = .heading
            } else if font.pointSize >= 17.5 {
                block = .subheading
            }
            let snap = TextDocStyleSnapshot(
                blockStyle: block,
                isBold: traits.contains(.traitBold),
                isItalic: traits.contains(.traitItalic),
                isUnderline: ((attrs[.underlineStyle] as? Int) ?? 0) != 0,
                isStrikethrough: ((attrs[.strikethroughStyle] as? Int) ?? 0) != 0,
                alignmentRaw: alignRaw,
                fontFamily: font.familyName.isEmpty ? "System" : font.familyName,
                fontSize: font.pointSize
            )
            DispatchQueue.main.async {
                if self.parent.styleSnapshot != snap {
                    self.parent.styleSnapshot = snap
                }
            }
        }

        private func saveAttributedText(from tv: UITextView) {
            let attr = tv.attributedText ?? NSAttributedString(string: "")
            let plain = attr.string
            let data = try? attr.data(
                from: NSRange(location: 0, length: attr.length),
                documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]
            )
            lastSavedRTFData = data
            DispatchQueue.main.async {
                self.parent.plainText = plain
                self.parent.rtfData = data
                self.parent.onCommitEdit()
            }
        }

        func recomputeHeight(for tv: UITextView) {
            let width = max(260, tv.bounds.width)
            let fitted = tv.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
            let target = max(280, fitted.height + 24)
            if abs(parent.measuredHeight - target) > 2 {
                DispatchQueue.main.async {
                    self.parent.measuredHeight = target
                }
            }
        }
    }
}
