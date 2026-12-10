import SwiftUI
import UIKit
import UniformTypeIdentifiers
import DocumentModel

/// Apple Notes + Notion-inspired pure rich-text document editor (`CanvasLayoutMode.textDocument`).
/// Features: live Title heading synced to note name, RTF persistence, typing + gesture Undo/Redo,
/// crisp cursor placement on empty/existing lines, `/` Slash Command menu, Heading 1-4 right-edge tick minimap & outline,
/// clickable Links, Word/Notion-style movable & text-wrapping Photos and Tables, Document (.rtf / .md / .pdf) export, and Calculator.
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
    public let isSplitSecondary: Bool
    public let onSwapSplit: (() -> Void)?
    public let onCloseSplit: (() -> Void)?

    @State private var showCalculator = false
    @State private var showSearchBar = false
    @State private var searchQuery = ""
    @State private var docUndoStack: [VeritasDocument] = []
    @State private var docRedoStack: [VeritasDocument] = []
    @State private var canTextUndo = false
    @State private var canTextRedo = false
    @State private var textCommandNonce: Int = 0
    @State private var pendingTextCommand: TextDocFormatCommand?
    @State private var activeStyleSnapshot = TextDocStyleSnapshot()
    @State private var showFontPicker = false
    @State private var fontSearchQuery = ""
    @State private var selectedTableID: UUID?
    @State private var editingTableCell: VeritasTableCellSelection?
    @State private var showCellFillPopover = false
    @State private var selectedImageID: UUID?
    @State private var toastMessage: String?
    @State private var measuredTextHeight: CGFloat = 480
    @State private var documentAreaWidth: CGFloat = 700
    @State private var activeScrollY: CGFloat = 0

    // Notion-style Heading Navigation & Slash Command Menu
    @State private var detectedHeadings: [TextDocHeadingItem] = []
    @State private var showHeadingOutlineCard = false
    @State private var slashMenuState: TextDocSlashState?
    @State private var activeCursorY: CGFloat = 120

    // Add Link & Document Export
    @State private var showAddLinkSheet = false
    @State private var linkTitleInput = ""
    @State private var linkURLInput = ""
    @State private var selectedTextForLink = ""
    @State private var linkClearSelectionForSlash = false
    @State private var activeTappedLinkURL: URL?
    @State private var exportedDocShareURL: URL?

    // Drag tracking for free-moving images & tables inside document space
    @State private var dragBaseRectByID: [UUID: RectD] = [:]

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

    private var effectiveColumnWidth: CGFloat {
        max(280, min(780, documentAreaWidth - 56))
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
        isSplitSecondary: Bool = false,
        onSwapSplit: (() -> Void)? = nil,
        onCloseSplit: (() -> Void)? = nil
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
        self.isSplitSecondary = isSplitSecondary
        self.onSwapSplit = onSwapSplit
        self.onCloseSplit = onCloseSplit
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

                GeometryReader { areaGeo in
                    ZStack(alignment: .topTrailing) {
                        ScrollViewReader { scrollProxy in
                            ScrollView(.vertical, showsIndicators: true) {
                                VStack(alignment: .leading, spacing: 14) {
                                    titleHeadingSection
                                        .id("TextDocTopAnchor")

                                    documentCanvasStage(scrollProxy: scrollProxy)

                                    Spacer(minLength: 180)
                                }
                                .frame(width: max(280, min(780, areaGeo.size.width - 56)), alignment: .leading)
                                .padding(.horizontal, 28)
                                .padding(.top, 18)
                                .frame(maxWidth: .infinity, alignment: .center)
                            }
                            .coordinateSpace(name: "TextDocScrollSpace")
                            .onAppear {
                                documentAreaWidth = areaGeo.size.width
                            }
                            .onChange(of: areaGeo.size.width) { _, w in
                                documentAreaWidth = w
                            }
                            .overlay(alignment: .trailing) {
                                if !detectedHeadings.isEmpty {
                                    TextDocHeadingOutlineOverlay(
                                        headings: detectedHeadings,
                                        isExpanded: $showHeadingOutlineCard,
                                        palette: palette,
                                        isPaperDark: isPaperDark,
                                        onSelectHeading: { item in
                                            showHeadingOutlineCard = false
                                            dispatchCommand(.scrollToCharLocation(item.charLocation))
                                            withAnimation(.easeInOut(duration: 0.22)) {
                                                scrollProxy.scrollTo(item.id, anchor: .top)
                                            }
                                        }
                                    )
                                    .padding(.trailing, 8)
                                    .padding(.top, 24)
                                }
                            }
                        }
                    }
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

            if let linkURL = activeTappedLinkURL {
                tappedLinkBanner(linkURL)
                    .zIndex(66)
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
        .sheet(isPresented: $showAddLinkSheet) {
            addLinkSheetView
        }
        .sheet(item: Binding(
            get: { exportedDocShareURL.map { TextDocShareURLItem(url: $0) } },
            set: { item in if item == nil { exportedDocShareURL = nil } }
        )) { item in
            TextDocActivityShareSheet(activityItems: [item.url])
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

    // MARK: - Unified Document Stage (Text + Floating/Wrapping Photos & Tables + Slash Menu)

    @ViewBuilder
    private func documentCanvasStage(scrollProxy: ScrollViewProxy) -> some View {
        let maxObjBottom = max(
            document.images.map { CGFloat($0.rect.maxY) }.max() ?? 0,
            document.tables.map { CGFloat($0.rect.maxY) }.max() ?? 0
        )
        let stageHeight = max(max(460, measuredTextHeight + 80), maxObjBottom + 120)

        ZStack(alignment: .topLeading) {
            ForEach(detectedHeadings) { h in
                Color.clear
                    .frame(width: 1, height: 1)
                    .allowsHitTesting(false)
                    .position(x: 1, y: max(1, h.yOffset))
                    .id(h.id)
            }

            TextDocRichTextView(
                rtfData: $document.richBodyRTFData,
                plainText: $document.richBodyPlainText,
                isPaperDark: isPaperDark,
                searchQuery: searchQuery,
                columnWidth: effectiveColumnWidth,
                exclusionRects: computeTextExclusionRects(),
                commandNonce: textCommandNonce,
                pendingCommand: $pendingTextCommand,
                styleSnapshot: $activeStyleSnapshot,
                measuredHeight: $measuredTextHeight,
                canUndo: $canTextUndo,
                canRedo: $canTextRedo,
                headings: $detectedHeadings,
                slashState: $slashMenuState,
                cursorY: $activeCursorY,
                selectedTextForLink: $selectedTextForLink,
                twoFingerUndoEnabled: settings.twoFingerTapUndoEnabled,
                threeFingerRedoEnabled: settings.threeFingerTapRedoEnabled,
                onTriggerTwoFingerUndo: { performUndo() },
                onTriggerThreeFingerRedo: { performRedo() },
                onRequestAddLinkFromMenu: { pickedText in
                    linkTitleInput = pickedText
                    linkURLInput = ""
                    linkClearSelectionForSlash = false
                    showAddLinkSheet = true
                },
                onTapLinkURL: { url in activeTappedLinkURL = url },
                onTapBackground: {
                    selectedImageID = nil
                    selectedTableID = nil
                    editingTableCell = nil
                    activeTappedLinkURL = nil
                    showHeadingOutlineCard = false
                },
                onCommitEdit: {
                    document.modifiedAt = Date()
                    store.scheduleSaveDocument(document, debounce: 0.35)
                }
            )
            .frame(width: effectiveColumnWidth, height: stageHeight, alignment: .topLeading)

            // Word / Notion-style movable & text-wrapping Photos
            ForEach(document.images, id: \.id) { imgObj in
                movableImageObjectView(imgObj)
            }

            // Movable & text-wrapping Interactive Tables
            ForEach(document.tables, id: \.id) { table in
                movableTableObjectView(table)
            }

            // Notion-style Slash Menu overlay near cursor
            if let slash = slashMenuState {
                TextDocSlashMenuCard(
                    query: slash.query,
                    palette: palette,
                    onSelectOption: { option in
                        handleSlashOptionSelected(option, state: slash)
                    },
                    onClose: {
                        slashMenuState = nil
                    }
                )
                .position(
                    x: min(max(150, slash.caretRect.minX + 145), max(150, effectiveColumnWidth - 150)),
                    y: min(max(170, slash.caretRect.maxY + 175), max(170, stageHeight - 160))
                )
                .zIndex(50)
            }
        }
        .frame(width: effectiveColumnWidth, height: stageHeight, alignment: .topLeading)
        .coordinateSpace(name: "TextDocStageSpace")
    }

    private func computeTextExclusionRects() -> [CGRect] {
        var rects: [CGRect] = []
        let colW = effectiveColumnWidth

        for img in document.images {
            switch img.textWrapMode {
            case .wrapSquare:
                rects.append(CGRect(x: max(0, img.rect.x - 8), y: max(0, img.rect.y - 6), width: img.rect.width + 16, height: img.rect.height + 12))
            case .breakText:
                rects.append(CGRect(x: 0, y: max(0, img.rect.y - 8), width: colW, height: img.rect.height + 16))
            case .inFront:
                break
            }
        }

        for tbl in document.tables {
            switch tbl.textWrapMode {
            case .wrapSquare:
                rects.append(CGRect(x: max(0, tbl.rect.x - 8), y: max(0, tbl.rect.y - 6), width: tbl.rect.width + 16, height: tbl.rect.height + 14))
            case .breakText:
                rects.append(CGRect(x: 0, y: max(0, tbl.rect.y - 10), width: colW, height: tbl.rect.height + 20))
            case .inFront:
                break
            }
        }
        return rects
    }

    // MARK: - Top Navigation & Menu Chrome

    private var topChromeBar: some View {
        let undoAvailable = canTextUndo || !docUndoStack.isEmpty
        let redoAvailable = canTextRedo || !docRedoStack.isEmpty

        return HStack(spacing: 8) {
            HStack(spacing: 4) {
                if isSplitSecondary {
                    if let onSwapSplit {
                        Button(action: onSwapSplit) {
                            Image(systemName: "arrow.left.arrow.right")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(palette.accentBlue)
                                .frame(width: 38, height: 38)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help("Swap split panes")
                    }
                    if let onCloseSplit {
                        Button(action: onCloseSplit) {
                            Image(systemName: "xmark")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(palette.secondaryText)
                                .frame(width: 38, height: 38)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help("Close split pane")
                    }
                } else {
                    Button(action: { onBack() }) {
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
            }
            .padding(.horizontal, 4)
            .background(palette.pillBackground, in: Capsule())
            .overlay(Capsule().stroke(palette.pillBorder, lineWidth: 1))

            Spacer()

            HStack(spacing: 4) {
                Button(action: performUndo) {
                    Image(systemName: "arrow.uturn.backward")
                        .frame(width: 38, height: 38)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!undoAvailable)
                .opacity(undoAvailable ? 1 : 0.35)

                Button(action: performRedo) {
                    Image(systemName: "arrow.uturn.forward")
                        .frame(width: 38, height: 38)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!redoAvailable)
                .opacity(redoAvailable ? 1 : 0.35)

                Divider().frame(height: 18)

                // Insert menu (Photos, Files, Scans, Table, Link, Checklist, Audio)
                Menu {
                    Button { onInsertPhotoLibrary() } label: {
                        Label("Photo Library", systemImage: "photo.on.rectangle")
                    }
                    Button { onInsertImageFile() } label: {
                        Label("Choose Image File", systemImage: "folder")
                    }
                    if let onScanDocument {
                        Button { onScanDocument() } label: {
                            Label("Scan Document", systemImage: "doc.viewfinder")
                        }
                    }

                    Divider()

                    Button { insertTable(atY: activeCursorY + 24) } label: {
                        Label("Insert Table", systemImage: "tablecells")
                    }
                    Button { openAddLinkPrompt() } label: {
                        Label("Add Link", systemImage: "link")
                    }
                    Button { dispatchCommand(.toggleChecklist) } label: {
                        Label("Add Checklist", systemImage: "checklist")
                    }
                    Button { dispatchCommand(.insertDivider) } label: {
                        Label("Insert Divider", systemImage: "minus")
                    }

                    Divider()

                    Button { toggleAudioRecording() } label: {
                        Label(audioManager.isRecording ? "Stop Recording" : "Record Audio", systemImage: "mic")
                    }
                } label: {
                    Image(systemName: "plus.circle")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 38, height: 38)
                        .contentShape(Rectangle())
                }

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
                    Button { exportDocumentRTF() } label: {
                        Label("Export as Document (.rtf)", systemImage: "doc.text")
                    }
                    Button { exportDocumentMarkdown() } label: {
                        Label("Export as Markdown (.md)", systemImage: "doc.plaintext")
                    }
                    Divider()
                    Button { onExportPDF() } label: {
                        Label("Export as PDF", systemImage: "doc.richtext")
                    }
                    Button { onExportVeritas() } label: {
                        Label("Export Veritas Note (.veritas)", systemImage: "archivebox")
                    }
                } label: {
                    Image(systemName: "square.and.arrow.up")
                        .frame(width: 38, height: 38)
                        .contentShape(Rectangle())
                }

                // Hamburger "..." menu (Calculator +/-, Table, Link, Heading Outline, Search, Templates, Audio Sync, Settings)
                Menu {
                    Button {
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                            showCalculator.toggle()
                        }
                    } label: {
                        Label(showCalculator ? "Hide Calculator" : "Calculator", systemImage: "plus.forwardslash.minus")
                    }

                    Button {
                        insertTable(atY: activeCursorY + 24)
                    } label: {
                        Label("Insert Table", systemImage: "tablecells")
                    }

                    Button {
                        openAddLinkPrompt()
                    } label: {
                        Label("Add Link", systemImage: "link")
                    }

                    if !detectedHeadings.isEmpty {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) { showHeadingOutlineCard.toggle() }
                        } label: {
                            Label("Headings Outline (\(detectedHeadings.count))", systemImage: "list.bullet.indent")
                        }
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
                Menu {
                    Button("Heading 1") { dispatchCommand(.applyBlockStyle(.heading1)) }
                    Button("Heading 2") { dispatchCommand(.applyBlockStyle(.heading2)) }
                    Button("Heading 3") { dispatchCommand(.applyBlockStyle(.heading3)) }
                    Button("Heading 4") { dispatchCommand(.applyBlockStyle(.heading4)) }
                    Divider()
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
                formatToggle(icon: "link", active: false) {
                    openAddLinkPrompt()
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

                Button { dispatchCommand(.adjustFontSize(-2)) } label: {
                    Text("A-").font(.caption.weight(.bold)).frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)

                Text("\(Int(activeStyleSnapshot.fontSize))")
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(palette.secondaryText)

                Button { dispatchCommand(.adjustFontSize(2)) } label: {
                    Text("A+").font(.caption.weight(.bold)).frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)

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

                ForEach(quickColors, id: \.self) { c in
                    Button {
                        dispatchCommand(.setTextColor(c))
                    } label: {
                        Circle()
                            .fill(Color(rgba: c))
                            .frame(width: 18, height: 18)
                            .overlay(Circle().stroke(Color.primary.opacity(0.25), lineWidth: 1))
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

    // MARK: - Title Heading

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
                if !document.images.isEmpty {
                    Text("•")
                    Text("\(document.images.count) photo\(document.images.count == 1 ? "" : "s")")
                }
            }
            .font(.caption)
            .foregroundStyle(paperSecondaryText)
        }
    }

    // MARK: - Movable & Text-Wrapping Photos

    @ViewBuilder
    private func movableImageObjectView(_ imgObj: VeritasImageObject) -> some View {
        let url = assetDirectory.appendingPathComponent(imgObj.assetFilename)
        let isSel = (selectedImageID == imgObj.id)
        let w = max(90, min(effectiveColumnWidth, CGFloat(imgObj.rect.width)))
        let h = max(70, CGFloat(imgObj.rect.height))
        let cx = CGFloat(imgObj.rect.x) + w * 0.5
        let cy = CGFloat(imgObj.rect.y) + h * 0.5

        ZStack(alignment: .topLeading) {
            Group {
                if let uiImage = UIImage(contentsOfFile: url.path) {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFill()
                } else {
                    Color.gray.opacity(0.2)
                }
            }
            .frame(width: w, height: h)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(isSel ? palette.accentBlue : palette.pillBorder.opacity(0.55), lineWidth: isSel ? 2.2 : 1)
            )
            .shadow(color: .black.opacity(isSel ? 0.20 : 0.08), radius: 6, y: 2)
            .contentShape(Rectangle())
            .onTapGesture {
                selectedTableID = nil
                editingTableCell = nil
                selectedImageID = isSel ? nil : imgObj.id
            }
            .gesture(
                DragGesture(minimumDistance: 3, coordinateSpace: .named("TextDocStageSpace"))
                    .onChanged { val in
                        selectedImageID = imgObj.id
                        if dragBaseRectByID[imgObj.id] == nil {
                            pushDocUndo()
                            dragBaseRectByID[imgObj.id] = imgObj.rect
                        }
                        if let base = dragBaseRectByID[imgObj.id],
                           let idx = document.images.firstIndex(where: { $0.id == imgObj.id }) {
                            let nextX = max(0, min(Double(effectiveColumnWidth) - base.width, base.x + Double(val.translation.width)))
                            let nextY = max(4, base.y + Double(val.translation.height))
                            var tx = Transaction()
                            tx.disablesAnimations = true
                            withTransaction(tx) {
                                document.images[idx].rect.x = nextX
                                document.images[idx].rect.y = nextY
                            }
                        }
                    }
                    .onEnded { _ in
                        dragBaseRectByID.removeValue(forKey: imgObj.id)
                        document.modifiedAt = Date()
                        onSaveDocument(document)
                    }
            )

            if isSel {
                // Floating Photo Controls (Wrap mode + Align + Delete)
                photoActionPill(imgObj)
                    .offset(y: -44)

                // Bottom-right Resize Handle
                Circle()
                    .fill(palette.accentBlue)
                    .frame(width: 24, height: 24)
                    .overlay(Circle().stroke(.white, lineWidth: 2))
                    .shadow(radius: 3)
                    .position(x: w, y: h)
                    .gesture(
                        DragGesture(minimumDistance: 2, coordinateSpace: .named("TextDocStageSpace"))
                            .onChanged { val in
                                if dragBaseRectByID[imgObj.id] == nil {
                                    pushDocUndo()
                                    dragBaseRectByID[imgObj.id] = imgObj.rect
                                }
                                if let base = dragBaseRectByID[imgObj.id],
                                   let idx = document.images.firstIndex(where: { $0.id == imgObj.id }) {
                                    let aspect = max(0.25, base.height / max(base.width, 1))
                                    let maxAllowedW = Double(effectiveColumnWidth) - base.x
                                    let nextW = max(90, min(maxAllowedW, base.width + Double(val.translation.width)))
                                    var tx = Transaction()
                                    tx.disablesAnimations = true
                                    withTransaction(tx) {
                                        document.images[idx].rect.width = nextW
                                        document.images[idx].rect.height = max(65, nextW * aspect)
                                    }
                                }
                            }
                            .onEnded { _ in
                                dragBaseRectByID.removeValue(forKey: imgObj.id)
                                document.modifiedAt = Date()
                                onSaveDocument(document)
                            }
                    )
            }
        }
        .frame(width: w, height: h)
        .position(x: cx, y: cy)
        .animation(nil, value: imgObj.rect)
        .zIndex(isSel ? 30 : 12)
    }

    private func photoActionPill(_ imgObj: VeritasImageObject) -> some View {
        HStack(spacing: 8) {
            Menu {
                Button {
                    setImageWrapMode(id: imgObj.id, mode: .wrapSquare)
                } label: {
                    Label("Wrap Text", systemImage: imgObj.textWrapMode == .wrapSquare ? "checkmark" : "text.alignleft")
                }
                Button {
                    setImageWrapMode(id: imgObj.id, mode: .breakText)
                } label: {
                    Label("Break Text (Above & Below)", systemImage: imgObj.textWrapMode == .breakText ? "checkmark" : "rectangle.split.1x2")
                }
                Button {
                    setImageWrapMode(id: imgObj.id, mode: .inFront)
                } label: {
                    Label("In Front of Text", systemImage: imgObj.textWrapMode == .inFront ? "checkmark" : "square.on.square")
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "text.word.spacing")
                    Text(wrapModeLabel(imgObj.textWrapMode))
                        .font(.caption2.weight(.semibold))
                }
            }

            Divider().frame(height: 16)

            Button { alignImage(id: imgObj.id, alignment: 0) } label: {
                Image(systemName: "arrow.left.to.line")
            }
            Button { alignImage(id: imgObj.id, alignment: 1) } label: {
                Image(systemName: "arrow.left.and.right")
            }
            Button { alignImage(id: imgObj.id, alignment: 2) } label: {
                Image(systemName: "arrow.right.to.line")
            }

            Divider().frame(height: 16)

            Button(role: .destructive) {
                pushDocUndo()
                document.images.removeAll { $0.id == imgObj.id }
                selectedImageID = nil
                document.modifiedAt = Date()
                onSaveDocument(document)
            } label: {
                Image(systemName: "trash").foregroundStyle(.red)
            }
        }
        .buttonStyle(.plain)
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(palette.primaryText)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(palette.pillBackground, in: Capsule())
        .overlay(Capsule().stroke(palette.pillBorder, lineWidth: 1))
        .shadow(color: .black.opacity(0.20), radius: 8, y: 2)
        .fixedSize()
    }

    // MARK: - Movable & Text-Wrapping Interactive Tables

    @ViewBuilder
    private func movableTableObjectView(_ table: VeritasTableObject) -> some View {
        let isSel = (selectedTableID == table.id || editingTableCell?.tableID == table.id)
        let w = max(160, min(effectiveColumnWidth, CGFloat(table.rect.width)))
        let h = max(72, CGFloat(table.rect.height))
        let borderCol = isPaperDark ? Color.white.opacity(0.35) : Color.black.opacity(0.28)
        let bgFill = isPaperDark ? Color(white: 0.14).opacity(0.95) : Color.white.opacity(0.96)
        let cx = CGFloat(table.rect.x) + w * 0.5
        let cy = CGFloat(table.rect.y) + h * 0.5

        ZStack(alignment: .topLeading) {
            VStack(spacing: 0) {
                // Dedicated Drag Handle Strip at top of Table so dragging/repositioning is always effortless!
                HStack(spacing: 6) {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 11, weight: .bold))
                    Text("Move Table")
                        .font(.system(size: 10, weight: .semibold))
                    Spacer()
                    Text("\(table.rows)×\(table.columns)")
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                }
                .foregroundStyle(isSel ? .white : paperSecondaryText)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(isSel ? palette.accentBlue : (isPaperDark ? Color.white.opacity(0.08) : Color.black.opacity(0.06)))
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 2, coordinateSpace: .named("TextDocStageSpace"))
                        .onChanged { val in
                            selectedTableID = table.id
                            selectedImageID = nil
                            if dragBaseRectByID[table.id] == nil {
                                pushDocUndo()
                                dragBaseRectByID[table.id] = table.rect
                            }
                            if let base = dragBaseRectByID[table.id],
                               let idx = document.tables.firstIndex(where: { $0.id == table.id }) {
                                let nextX = max(0, min(Double(effectiveColumnWidth) - base.width, base.x + Double(val.translation.width)))
                                let nextY = max(4, base.y + Double(val.translation.height))
                                var tx = Transaction()
                                tx.disablesAnimations = true
                                withTransaction(tx) {
                                    document.tables[idx].rect.x = nextX
                                    document.tables[idx].rect.y = nextY
                                }
                            }
                        }
                        .onEnded { _ in
                            dragBaseRectByID.removeValue(forKey: table.id)
                            document.modifiedAt = Date()
                            onSaveDocument(document)
                        }
                )

                ForEach(0..<max(1, table.rows), id: \.self) { r in
                    HStack(spacing: 0) {
                        ForEach(0..<max(1, table.columns), id: \.self) { c in
                            inlineTableCell(table: table, row: r, col: c, borderColor: borderCol)
                        }
                    }
                }
            }
            .frame(width: w, height: h)
            .background(bgFill)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(isSel ? palette.accentBlue : borderCol, lineWidth: isSel ? 1.8 : 1.0)
            )
            .shadow(color: .black.opacity(isSel ? 0.16 : 0.06), radius: 5, y: 2)

            if isSel {
                tableActionPillBar(table)
                    .offset(y: -48)

                // Quick Notion-style "+" Column button on right edge
                Button {
                    modifyTable(id: table.id) {
                        $0.addColumn()
                        $0.rect.width = min(Double(effectiveColumnWidth) - $0.rect.x, $0.rect.width)
                    }
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(palette.accentBlue, Color.white)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .position(x: w + 16, y: h * 0.5)

                // Quick Notion-style "+" Row button on bottom edge
                Button {
                    modifyTable(id: table.id) { $0.addRow() }
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(palette.accentBlue, Color.white)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .position(x: w * 0.5, y: h + 16)

                // Bottom-right Resize Handle
                Circle()
                    .fill(palette.accentBlue)
                    .frame(width: 24, height: 24)
                    .overlay(Circle().stroke(.white, lineWidth: 2))
                    .shadow(radius: 3)
                    .position(x: w, y: h)
                    .gesture(
                        DragGesture(minimumDistance: 2, coordinateSpace: .named("TextDocStageSpace"))
                            .onChanged { val in
                                if dragBaseRectByID[table.id] == nil {
                                    pushDocUndo()
                                    dragBaseRectByID[table.id] = table.rect
                                }
                                if let base = dragBaseRectByID[table.id],
                                   let idx = document.tables.firstIndex(where: { $0.id == table.id }) {
                                    let maxW = Double(effectiveColumnWidth) - base.x
                                    var tx = Transaction()
                                    tx.disablesAnimations = true
                                    withTransaction(tx) {
                                        document.tables[idx].rect.width = max(160, min(maxW, base.width + Double(val.translation.width)))
                                        document.tables[idx].rect.height = max(72, base.height + Double(val.translation.height))
                                    }
                                }
                            }
                            .onEnded { _ in
                                dragBaseRectByID.removeValue(forKey: table.id)
                                document.modifiedAt = Date()
                                onSaveDocument(document)
                            }
                    )
            }
        }
        .frame(width: w, height: h)
        .position(x: cx, y: cy)
        .animation(nil, value: table.rect)
        .zIndex(isSel ? 31 : 14)
    }

    private func tableActionPillBar(_ table: VeritasTableObject) -> some View {
        let edCell = (editingTableCell?.tableID == table.id) ? editingTableCell : nil
        let targetRow = max(0, min(table.rows - 1, edCell?.row ?? 0))
        let targetCol = max(0, min(table.columns - 1, edCell?.col ?? 0))

        return HStack(spacing: 10) {
            if let edCell {
                Text("R\(edCell.row + 1)C\(edCell.col + 1)")
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(palette.secondaryText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.07), in: Capsule())
            }

            Menu {
                Section(edCell != nil ? "Row \(targetRow + 1)" : "Rows") {
                    Button {
                        modifyTable(id: table.id) { $0.insertRow(at: targetRow) }
                        if edCell != nil {
                            editingTableCell = VeritasTableCellSelection(tableID: table.id, row: targetRow + 1, col: targetCol)
                        }
                    } label: {
                        Label("Insert Row Above", systemImage: "arrow.up.to.line")
                    }
                    Button {
                        let insertIdx = (edCell != nil) ? (targetRow + 1) : table.rows
                        modifyTable(id: table.id) { $0.insertRow(at: insertIdx) }
                    } label: {
                        Label("Insert Row Below", systemImage: "arrow.down.to.line")
                    }
                    if table.rows > 1 {
                        Button(role: .destructive) {
                            let delIdx = (edCell != nil) ? targetRow : (table.rows - 1)
                            modifyTable(id: table.id) { $0.removeRow(at: delIdx) }
                            editingTableCell = nil
                        } label: {
                            Label(edCell != nil ? "Delete Row \(targetRow + 1)" : "Delete Bottom Row", systemImage: "minus.rectangle")
                        }
                    }
                }
            } label: {
                Label("Row", systemImage: "rectangle.split.1x2")
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 8)
                    .frame(minHeight: 32)
                    .background(Color.primary.opacity(0.08), in: Capsule())
            }

            Menu {
                Section(edCell != nil ? "Column \(targetCol + 1)" : "Columns") {
                    Button {
                        modifyTable(id: table.id) {
                            $0.insertColumn(at: targetCol)
                            $0.rect.width = min(Double(effectiveColumnWidth) - $0.rect.x, $0.rect.width)
                        }
                        if edCell != nil {
                            editingTableCell = VeritasTableCellSelection(tableID: table.id, row: targetRow, col: targetCol + 1)
                        }
                    } label: {
                        Label("Insert Column Left", systemImage: "arrow.left.to.line")
                    }
                    Button {
                        let insertIdx = (edCell != nil) ? (targetCol + 1) : table.columns
                        modifyTable(id: table.id) {
                            $0.insertColumn(at: insertIdx)
                            $0.rect.width = min(Double(effectiveColumnWidth) - $0.rect.x, $0.rect.width)
                        }
                    } label: {
                        Label("Insert Column Right", systemImage: "arrow.right.to.line")
                    }
                    if table.columns > 1 {
                        Button(role: .destructive) {
                            let delIdx = (edCell != nil) ? targetCol : (table.columns - 1)
                            modifyTable(id: table.id) { $0.removeColumn(at: delIdx) }
                            editingTableCell = nil
                        } label: {
                            Label(edCell != nil ? "Delete Column \(targetCol + 1)" : "Delete Rightmost Column", systemImage: "minus.rectangle.portrait")
                        }
                    }
                }
            } label: {
                Label("Column", systemImage: "rectangle.split.2x1")
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 8)
                    .frame(minHeight: 32)
                    .background(Color.primary.opacity(0.08), in: Capsule())
            }

            if let ed = edCell {
                Button {
                    showCellFillPopover.toggle()
                } label: {
                    Image(systemName: "paintbrush.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 32, height: 32)
                }
                .popover(isPresented: $showCellFillPopover) {
                    tableCellFillPicker(tableID: table.id, row: ed.row, col: ed.col)
                }
            }

            Menu {
                Button {
                    modifyTable(id: table.id) { $0.textWrapMode = .wrapSquare }
                } label: {
                    Label("Wrap Text", systemImage: table.textWrapMode == .wrapSquare ? "checkmark" : "text.alignleft")
                }
                Button {
                    modifyTable(id: table.id) { $0.textWrapMode = .breakText }
                } label: {
                    Label("Break Text", systemImage: table.textWrapMode == .breakText ? "checkmark" : "rectangle.split.1x2")
                }
                Button {
                    modifyTable(id: table.id) { $0.textWrapMode = .inFront }
                } label: {
                    Label("In Front", systemImage: table.textWrapMode == .inFront ? "checkmark" : "square.on.square")
                }
            } label: {
                Text(wrapModeLabel(table.textWrapMode))
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 6)
                    .frame(minHeight: 32)
            }

            Button(role: .destructive) {
                pushDocUndo()
                document.tables.removeAll { $0.id == table.id }
                if selectedTableID == table.id { selectedTableID = nil }
                if editingTableCell?.tableID == table.id { editingTableCell = nil }
                document.modifiedAt = Date()
                onSaveDocument(document)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.red)
                    .frame(width: 32, height: 32)
            }
        }
        .buttonStyle(.plain)
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(palette.primaryText)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(palette.pillBackground, in: Capsule())
        .overlay(Capsule().stroke(palette.pillBorder, lineWidth: 1))
        .shadow(color: .black.opacity(0.20), radius: 8, y: 2)
        .fixedSize()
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
                .padding(.horizontal, 6)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background(cellFill)
                .overlay(Rectangle().stroke(palette.accentBlue, lineWidth: 1.5))
            } else {
                Text(cell.text.isEmpty ? " " : cell.text)
                    .font(.system(size: CGFloat(cell.fontSize), weight: cell.isBold ? .bold : .regular))
                    .foregroundStyle(paperForegroundColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .background(cellFill)
                    .overlay(Rectangle().stroke(borderColor.opacity(0.65), lineWidth: 0.6))
                    .contentShape(Rectangle())
                    .onTapGesture {
                        selectedImageID = nil
                        selectedTableID = table.id
                        editingTableCell = VeritasTableCellSelection(tableID: table.id, row: row, col: col)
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

    // MARK: - Link Sheet & Banner

    private var addLinkSheetView: some View {
        NavigationStack {
            Form {
                Section("Link Details") {
                    TextField("Display text (optional)", text: $linkTitleInput)
                    TextField("https://example.com", text: $linkURLInput)
                        .keyboardType(.URL)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                }
            }
            .navigationTitle("Add Link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showAddLinkSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        commitInsertedLink()
                        showAddLinkSheet = false
                    }
                    .disabled(linkURLInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .presentationDetents([.height(260)])
    }

    private func tappedLinkBanner(_ url: URL) -> some View {
        VStack {
            Spacer()
            HStack(spacing: 12) {
                Image(systemName: "link")
                    .foregroundStyle(palette.accentBlue)
                Text(url.host ?? url.absoluteString)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Button("Open Link") {
                    UIApplication.shared.open(url)
                    activeTappedLinkURL = nil
                }
                .font(.caption.weight(.bold))
                .foregroundStyle(palette.accentBlue)
                Button {
                    activeTappedLinkURL = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(palette.pillBackground, in: Capsule())
            .overlay(Capsule().stroke(palette.pillBorder, lineWidth: 1))
            .shadow(radius: 8)
            .padding(.bottom, 30)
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

    private func wrapModeLabel(_ mode: TextFlowWrapMode) -> String {
        switch mode {
        case .wrapSquare: return "Wrap"
        case .breakText: return "Break"
        case .inFront: return "Float"
        }
    }

    private func pushDocUndo() {
        docUndoStack.append(document)
        if docUndoStack.count > 40 { docUndoStack.removeFirst() }
        docRedoStack.removeAll()
    }

    private func performUndo() {
        if canTextUndo {
            dispatchCommand(.undo)
            return
        }
        guard let prev = docUndoStack.popLast() else { return }
        docRedoStack.append(document)
        document = prev
        onSaveDocument(document)
    }

    private func performRedo() {
        if canTextRedo {
            dispatchCommand(.redo)
            return
        }
        guard let next = docRedoStack.popLast() else { return }
        docUndoStack.append(document)
        document = next
        onSaveDocument(document)
    }

    private func dispatchCommand(_ cmd: TextDocFormatCommand) {
        pendingTextCommand = cmd
        textCommandNonce &+= 1
    }

    private func handleSlashOptionSelected(_ option: TextDocSlashOption, state: TextDocSlashState) {
        slashMenuState = nil
        switch option.kind {
        case .table:
            dispatchCommand(.removeSlashPrefix(location: state.slashLocation, length: state.matchLength))
            insertTable(atY: activeCursorY + 24)
        case .image:
            dispatchCommand(.removeSlashPrefix(location: state.slashLocation, length: state.matchLength))
            onInsertPhotoLibrary()
        case .link:
            dispatchCommand(.removeSlashPrefix(location: state.slashLocation, length: state.matchLength))
            DispatchQueue.main.async {
                openAddLinkPrompt(clearPrefillForSlash: true)
            }
        case .audio:
            dispatchCommand(.removeSlashPrefix(location: state.slashLocation, length: state.matchLength))
            toggleAudioRecording()
        case .calculator:
            dispatchCommand(.removeSlashPrefix(location: state.slashLocation, length: state.matchLength))
            withAnimation(.spring(response: 0.25)) { showCalculator = true }
        case .text, .heading1, .heading2, .heading3, .heading4,
             .todoList, .bulletList, .numberedList, .divider, .monospaced:
            dispatchCommand(.applySlashAction(kind: option.kind, location: state.slashLocation, length: state.matchLength))
        }
    }

    private func openAddLinkPrompt(clearPrefillForSlash: Bool = false) {
        linkClearSelectionForSlash = clearPrefillForSlash
        linkTitleInput = clearPrefillForSlash ? "" : selectedTextForLink
        linkURLInput = ""
        showAddLinkSheet = true
    }

    private func commitInsertedLink() {
        var raw = linkURLInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        if !raw.contains("://") {
            raw = "https://\(raw)"
        }
        let encoded = raw.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? raw
        guard let url = URL(string: raw) ?? URL(string: encoded) else {
            showToast("Enter a valid web address")
            return
        }
        let label = linkTitleInput.trimmingCharacters(in: .whitespacesAndNewlines)
        dispatchCommand(.insertLink(text: label.isEmpty ? raw : label, url: url))
        linkClearSelectionForSlash = false
    }

    private func insertTable(atY targetY: Double) {
        pushDocUndo()
        let w = min(440.0, Double(effectiveColumnWidth))
        let tbl = VeritasTableObject(
            rect: RectD(x: 0, y: max(20, targetY), width: w, height: 132),
            rows: 3,
            columns: 3,
            pageIndex: 0,
            textWrapMode: .breakText
        )
        document.tables.append(tbl)
        selectedTableID = tbl.id
        selectedImageID = nil
        editingTableCell = VeritasTableCellSelection(tableID: tbl.id, row: 0, col: 0)
        document.modifiedAt = Date()
        onSaveDocument(document)
        showToast("Inserted 3×3 table")
    }

    private func modifyTable(id: UUID, _ mutate: (inout VeritasTableObject) -> Void) {
        guard let idx = document.tables.firstIndex(where: { $0.id == id }) else { return }
        pushDocUndo()
        mutate(&document.tables[idx])
        document.modifiedAt = Date()
        onSaveDocument(document)
    }

    private func setImageWrapMode(id: UUID, mode: TextFlowWrapMode) {
        guard let idx = document.images.firstIndex(where: { $0.id == id }) else { return }
        pushDocUndo()
        document.images[idx].textWrapMode = mode
        document.modifiedAt = Date()
        onSaveDocument(document)
    }

    private func alignImage(id: UUID, alignment: Int) {
        guard let idx = document.images.firstIndex(where: { $0.id == id }) else { return }
        pushDocUndo()
        let colW = Double(effectiveColumnWidth)
        let imgW = min(colW, document.images[idx].rect.width)
        switch alignment {
        case 0: document.images[idx].rect.x = 0
        case 1: document.images[idx].rect.x = max(0, (colW - imgW) * 0.5)
        default: document.images[idx].rect.x = max(0, colW - imgW)
        }
        document.modifiedAt = Date()
        onSaveDocument(document)
    }

    private func exportDocumentRTF() {
        let fullAttr = buildCombinedExportAttributedString()
        guard let rtf = try? fullAttr.data(
            from: NSRange(location: 0, length: fullAttr.length),
            documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]
        ) else {
            showToast("Document export failed")
            return
        }
        let safeTitle = (document.title.isEmpty ? "Document" : document.title).replacingOccurrences(of: "/", with: "-")
        let outURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(safeTitle).rtf")
        do {
            try rtf.write(to: outURL, options: .atomic)
            exportedDocShareURL = outURL
        } catch {
            showToast("Document export failed")
        }
    }

    private func exportDocumentMarkdown() {
        var md = "# \(document.title.isEmpty ? "Untitled Note" : document.title)\n\n"
        md += document.richBodyPlainText
            .replacingOccurrences(of: VeritasDividerAttachment.tokenString, with: "---")
            .replacingOccurrences(of: "○ ", with: "- [ ] ")
            .replacingOccurrences(of: "☑ ", with: "- [x] ")
            .replacingOccurrences(of: "• ", with: "- ")
        if !document.tables.isEmpty {
            md += "\n\n"
            for tbl in document.tables {
                for r in 0..<tbl.rows {
                    let rowCells = (0..<tbl.columns).map { tbl.cell(row: r, col: $0).text.replacingOccurrences(of: "\n", with: " ") }
                    md += "| " + rowCells.joined(separator: " | ") + " |\n"
                    if r == 0 {
                        md += "| " + Array(repeating: "---", count: tbl.columns).joined(separator: " | ") + " |\n"
                    }
                }
                md += "\n"
            }
        }
        let safeTitle = (document.title.isEmpty ? "Document" : document.title).replacingOccurrences(of: "/", with: "-")
        let outURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(safeTitle).md")
        do {
            try md.write(to: outURL, atomically: true, encoding: .utf8)
            exportedDocShareURL = outURL
        } catch {
            showToast("Markdown export failed")
        }
    }

    private func buildCombinedExportAttributedString() -> NSAttributedString {
        let out = NSMutableAttributedString()
        let titleAttr = NSAttributedString(
            string: (document.title.isEmpty ? "Untitled Note" : document.title) + "\n\n",
            attributes: [
                .font: UIFont.systemFont(ofSize: 24, weight: .bold),
                .foregroundColor: UIColor.black
            ]
        )
        out.append(titleAttr)

        if let data = document.richBodyRTFData,
           let body = try? NSMutableAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil) {
            let marker = VeritasDividerAttachment.tokenString
            while true {
                let ns = body.string as NSString
                let rng = ns.range(of: marker)
                guard rng.location != NSNotFound else { break }
                body.replaceCharacters(in: rng, with: "\n────────────────────────\n")
            }
            out.append(body)
        } else {
            out.append(NSAttributedString(string: document.richBodyPlainText, attributes: [.font: UIFont.systemFont(ofSize: 14), .foregroundColor: UIColor.black]))
        }

        for tbl in document.tables {
            out.append(NSAttributedString(string: "\n\n"))
            for r in 0..<tbl.rows {
                let rowStr = (0..<tbl.columns).map { tbl.cell(row: r, col: $0).text }.joined(separator: "\t|\t")
                out.append(NSAttributedString(string: rowStr + "\n", attributes: [.font: UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)]))
            }
        }
        return out
    }

    private func toggleAudioRecording() {
        if audioManager.isRecording {
            if let track = audioManager.stopRecording() {
                pushDocUndo()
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

// MARK: - Supporting Models, Headings Outline & Notion Slash Menu

public enum TextDocBlockStyle: String, CaseIterable {
    case heading1 = "Heading 1"
    case heading2 = "Heading 2"
    case heading3 = "Heading 3"
    case heading4 = "Heading 4"
    case body = "Body"
    case monospaced = "Mono"

    var defaultFontSize: CGFloat {
        switch self {
        case .heading1: return 28
        case .heading2: return 23
        case .heading3: return 19
        case .heading4: return 16.5
        case .body: return 15.5
        case .monospaced: return 14
        }
    }

    var isDefaultBold: Bool {
        switch self {
        case .heading1, .heading2, .heading3, .heading4: return true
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
    public var fontSize: CGFloat = 15.5
}

public struct TextDocHeadingItem: Identifiable, Equatable {
    public let id: String
    public let level: Int // 1..4
    public let title: String
    public let charLocation: Int
    public let yOffset: CGFloat
}

public struct TextDocSlashState: Equatable {
    public let slashLocation: Int
    public let matchLength: Int
    public let query: String
    public let caretRect: CGRect
}

public struct TextDocSlashOption: Identifiable {
    public enum Kind {
        case text, heading1, heading2, heading3, heading4, todoList, bulletList, numberedList, divider, monospaced, table, image, link, audio, calculator
    }
    public let id: String
    public let kind: Kind
    public let title: String
    public let subtitle: String
    public let badge: String
    public let section: String
    public let keywords: String

    static let allOptions: [TextDocSlashOption] = [
        TextDocSlashOption(id: "text", kind: .text, title: "Text", subtitle: "Plain paragraph writing", badge: "T", section: "Basic blocks", keywords: "text body paragraph plain"),
        TextDocSlashOption(id: "h1", kind: .heading1, title: "Heading 1", subtitle: "Big section heading", badge: "H1", section: "Basic blocks", keywords: "heading 1 h1 title header"),
        TextDocSlashOption(id: "h2", kind: .heading2, title: "Heading 2", subtitle: "Medium section heading", badge: "H2", section: "Basic blocks", keywords: "heading 2 h2 section"),
        TextDocSlashOption(id: "h3", kind: .heading3, title: "Heading 3", subtitle: "Small section heading", badge: "H3", section: "Basic blocks", keywords: "heading 3 h3 subheading"),
        TextDocSlashOption(id: "h4", kind: .heading4, title: "Heading 4", subtitle: "Compact minor heading", badge: "H4", section: "Basic blocks", keywords: "heading 4 h4 small"),
        TextDocSlashOption(id: "todo", kind: .todoList, title: "To-do list", subtitle: "Interactive checklist items", badge: "checklist", section: "Basic blocks", keywords: "todo checklist task checkbox"),
        TextDocSlashOption(id: "bullet", kind: .bulletList, title: "Bulleted list", subtitle: "Simple bulleted list", badge: "list.bullet", section: "Basic blocks", keywords: "bullet list unordered"),
        TextDocSlashOption(id: "number", kind: .numberedList, title: "Numbered list", subtitle: "Ordered numbered steps", badge: "list.number", section: "Basic blocks", keywords: "numbered list ordered"),
        TextDocSlashOption(id: "divider", kind: .divider, title: "Divider", subtitle: "Visual horizontal separator", badge: "minus", section: "Basic blocks", keywords: "divider line hr separator"),
        TextDocSlashOption(id: "mono", kind: .monospaced, title: "Code / Monospaced", subtitle: "Fixed-width monospace block", badge: "chevron.left.forwardslash.chevron.right", section: "Basic blocks", keywords: "code mono monospace snippet"),
        TextDocSlashOption(id: "table", kind: .table, title: "Table", subtitle: "Movable editable rows & columns", badge: "tablecells", section: "Insert & Tools", keywords: "table grid cells"),
        TextDocSlashOption(id: "image", kind: .image, title: "Image", subtitle: "Add movable & text-wrapping photo", badge: "photo", section: "Insert & Tools", keywords: "image photo picture wrap"),
        TextDocSlashOption(id: "link", kind: .link, title: "Link", subtitle: "Insert clickable URL link", badge: "link", section: "Insert & Tools", keywords: "link url web hyperlink"),
        TextDocSlashOption(id: "audio", kind: .audio, title: "Audio Recording", subtitle: "Record synced voice/lecture audio", badge: "mic", section: "Insert & Tools", keywords: "audio mic voice record"),
        TextDocSlashOption(id: "calc", kind: .calculator, title: "Calculator", subtitle: "Open floating +/- calculator", badge: "plus.forwardslash.minus", section: "Insert & Tools", keywords: "calculator math")
    ]
}

public enum TextDocFormatCommand {
    case undo
    case redo
    case applyBlockStyle(TextDocBlockStyle)
    case toggleBold
    case toggleItalic
    case toggleUnderline
    case toggleStrikethrough
    case toggleChecklist
    case toggleBulletList
    case toggleNumberedList
    case insertDivider
    case setAlignment(Int)
    case adjustFontSize(CGFloat)
    case setFontFamily(String)
    case setTextColor(ColorRGBA)
    case insertText(String)
    case insertLink(text: String, url: URL)
    case removeSlashPrefix(location: Int, length: Int)
    case applySlashAction(kind: TextDocSlashOption.Kind, location: Int, length: Int)
    case scrollToCharLocation(Int)
}

/// Non-editable atomic horizontal separator attachment for rich text documents.
private final class VeritasDividerAttachment: NSTextAttachment {
    static let tokenString = "[[VERITAS_DIVIDER]]"
    var isDarkPaper: Bool
    var lineWidth: CGFloat

    init(isDark: Bool, width: CGFloat) {
        self.isDarkPaper = isDark
        self.lineWidth = max(180, width)
        super.init(data: nil, ofType: nil)
        rebuildImage()
    }

    required init?(coder: NSCoder) {
        self.isDarkPaper = false
        self.lineWidth = 600
        super.init(coder: coder)
        rebuildImage()
    }

    func updateStyle(isDark: Bool, width: CGFloat) {
        let clampedW = max(180, width)
        if self.isDarkPaper != isDark || abs(self.lineWidth - clampedW) > 4 || self.image == nil {
            self.isDarkPaper = isDark
            self.lineWidth = clampedW
            rebuildImage()
        }
    }

    private func rebuildImage() {
        let h: CGFloat = 18
        let size = CGSize(width: lineWidth, height: h)
        let strokeColor = isDarkPaper ? UIColor.white.withAlphaComponent(0.24) : UIColor.black.withAlphaComponent(0.18)
        let renderer = UIGraphicsImageRenderer(size: size)
        self.image = renderer.image { ctx in
            let cg = ctx.cgContext
            cg.setStrokeColor(strokeColor.cgColor)
            cg.setLineWidth(1.5)
            cg.move(to: CGPoint(x: 0, y: h * 0.5))
            cg.addLine(to: CGPoint(x: size.width, y: h * 0.5))
            cg.strokePath()
        }
    }

    override func attachmentBounds(
        for textContainer: NSTextContainer?,
        proposedLineFragment lineFrag: CGRect,
        glyphPosition position: CGPoint,
        characterIndex charIndex: Int
    ) -> CGRect {
        let availW = max(180, (textContainer?.size.width ?? lineFrag.width) - 4)
        return CGRect(x: 0, y: -2, width: availW, height: 18)
    }
}

private struct TextDocSlashMenuCard: View {
    let query: String
    let palette: VeritasThemePalette
    let onSelectOption: (TextDocSlashOption) -> Void
    let onClose: () -> Void

    private var filtered: [TextDocSlashOption] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return TextDocSlashOption.allOptions }
        return TextDocSlashOption.allOptions.filter {
            $0.title.localizedCaseInsensitiveContains(q) || $0.keywords.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if filtered.isEmpty {
                        Text("No matching blocks")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                            .padding(12)
                    } else {
                        let basic = filtered.filter { $0.section == "Basic blocks" }
                        let tools = filtered.filter { $0.section == "Insert & Tools" }
                        if !basic.isEmpty {
                            Text("Basic blocks")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(palette.secondaryText)
                                .padding(.horizontal, 12)
                                .padding(.top, 8)
                                .padding(.bottom, 3)
                            ForEach(basic) { opt in optionRow(opt) }
                        }
                        if !tools.isEmpty {
                            Text("Insert & Tools")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(palette.secondaryText)
                                .padding(.horizontal, 12)
                                .padding(.top, 8)
                                .padding(.bottom, 3)
                            ForEach(tools) { opt in optionRow(opt) }
                        }
                    }
                }
                .padding(.bottom, 6)
            }
            .frame(maxHeight: 280)

            Divider()

            Button(action: onClose) {
                HStack {
                    Text("Close menu")
                        .font(.caption.weight(.medium))
                    Spacer()
                    Text("esc")
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryText)
                }
                .foregroundStyle(palette.primaryText)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .frame(width: 280)
        .background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(palette.cardBorder, lineWidth: 1))
        .shadow(color: .black.opacity(0.28), radius: 14, y: 6)
    }

    private func optionRow(_ opt: TextDocSlashOption) -> some View {
        Button {
            onSelectOption(opt)
        } label: {
            HStack(spacing: 10) {
                Group {
                    if ["T", "H1", "H2", "H3", "H4"].contains(opt.badge) {
                        Text(opt.badge)
                            .font(.system(size: 12, weight: .bold, design: .rounded))
                    } else {
                        Image(systemName: opt.badge)
                            .font(.system(size: 13, weight: .semibold))
                    }
                }
                .foregroundStyle(palette.primaryText)
                .frame(width: 28, height: 28)
                .background(palette.cardBorder.opacity(0.28), in: RoundedRectangle(cornerRadius: 6))

                VStack(alignment: .leading, spacing: 1) {
                    Text(opt.title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(palette.primaryText)
                    Text(opt.subtitle)
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                }
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct TextDocHeadingOutlineOverlay: View {
    let headings: [TextDocHeadingItem]
    @Binding var isExpanded: Bool
    let palette: VeritasThemePalette
    let isPaperDark: Bool
    let onSelectHeading: (TextDocHeadingItem) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if isExpanded {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Headings")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(palette.secondaryText)
                        Spacer()
                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) { isExpanded = false }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(palette.secondaryText)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.bottom, 4)

                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(headings) { h in
                                Button {
                                    onSelectHeading(h)
                                } label: {
                                    HStack(spacing: 6) {
                                        Text("H\(h.level)")
                                            .font(.system(size: 9, weight: .bold, design: .rounded))
                                            .foregroundStyle(palette.accentBlue)
                                            .frame(width: 18, alignment: .leading)
                                        Text(h.title)
                                            .font(.system(size: h.level <= 2 ? 12.5 : 11.5, weight: h.level <= 2 ? .semibold : .regular))
                                            .foregroundStyle(palette.primaryText)
                                            .lineLimit(1)
                                    }
                                    .padding(.leading, CGFloat(max(0, h.level - 1) * 10))
                                    .padding(.vertical, 4)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(maxHeight: 280)
                }
                .padding(12)
                .frame(width: 224)
                .background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(palette.cardBorder, lineWidth: 1))
                .shadow(color: .black.opacity(0.24), radius: 12, y: 4)
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .trailing)))
            }

            // Notion-style right-edge horizontal tick bar minimap (tap or hover to open outline)
            VStack(alignment: .trailing, spacing: 7) {
                ForEach(headings) { item in
                    let tickW: CGFloat = item.level == 1 ? 18 : (item.level == 2 ? 14 : (item.level == 3 ? 10 : 7))
                    Capsule()
                        .fill(isExpanded ? palette.primaryText.opacity(0.85) : palette.secondaryText.opacity(0.55))
                        .frame(width: tickW, height: 2.2)
                }
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 8)
            .contentShape(Rectangle())
            .onHover { hovering in
                if hovering && !isExpanded {
                    withAnimation(.easeInOut(duration: 0.16)) { isExpanded = true }
                }
            }
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.16)) { isExpanded.toggle() }
            }
        }
    }
}

private struct TextDocShareURLItem: Identifiable {
    let id = UUID()
    let url: URL
}

private struct TextDocActivityShareSheet: UIViewControllerRepresentable {
    let activityItems: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - Rich UITextView Wrapper (Native Undo/Redo + Gestures + Line Tap Cursor + Exclusion Wrapping + Slash & Headings)

private struct TextDocRichTextView: UIViewRepresentable {
    @Binding var rtfData: Data?
    @Binding var plainText: String
    let isPaperDark: Bool
    let searchQuery: String
    let columnWidth: CGFloat
    let exclusionRects: [CGRect]
    let commandNonce: Int
    @Binding var pendingCommand: TextDocFormatCommand?
    @Binding var styleSnapshot: TextDocStyleSnapshot
    @Binding var measuredHeight: CGFloat
    @Binding var canUndo: Bool
    @Binding var canRedo: Bool
    @Binding var headings: [TextDocHeadingItem]
    @Binding var slashState: TextDocSlashState?
    @Binding var cursorY: CGFloat
    @Binding var selectedTextForLink: String
    let twoFingerUndoEnabled: Bool
    let threeFingerRedoEnabled: Bool
    let onTriggerTwoFingerUndo: () -> Void
    let onTriggerThreeFingerRedo: () -> Void
    let onRequestAddLinkFromMenu: (String) -> Void
    let onTapLinkURL: (URL) -> Void
    let onTapBackground: () -> Void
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
        tv.isEditable = true
        tv.isSelectable = true
        tv.backgroundColor = .clear
        tv.textContainerInset = UIEdgeInsets(top: 6, left: 0, bottom: 160, right: 0)
        tv.textContainer.lineFragmentPadding = 0
        tv.allowsEditingTextAttributes = true
        tv.inputAssistantItem.leadingBarButtonGroups = []
        tv.inputAssistantItem.trailingBarButtonGroups = []
        tv.linkTextAttributes = [
            .foregroundColor: UIColor.systemBlue,
            .underlineStyle: NSUnderlineStyle.single.rawValue
        ]
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTextTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        tv.addGestureRecognizer(tap)

        let undo2 = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTwoFingerUndo))
        undo2.numberOfTouchesRequired = 2
        undo2.cancelsTouchesInView = true
        tv.addGestureRecognizer(undo2)

        let redo3 = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleThreeFingerRedo))
        redo3.numberOfTouchesRequired = 3
        redo3.cancelsTouchesInView = true
        tv.addGestureRecognizer(redo3)

        context.coordinator.attachedTextView = tv
        loadInitialAttributedText(into: tv, coordinator: context.coordinator)
        context.coordinator.applyExclusionRects(exclusionRects, to: tv)
        DispatchQueue.main.async {
            context.coordinator.recomputeHeightAndHeadings(for: tv)
            context.coordinator.syncUndoRedoState(from: tv)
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

        if context.coordinator.lastExclusionRects != exclusionRects {
            context.coordinator.lastExclusionRects = exclusionRects
            context.coordinator.applyExclusionRects(exclusionRects, to: tv)
            context.coordinator.recomputeHeightAndHeadings(for: tv)
        }

        var executedCommandThisPass = false
        if context.coordinator.lastCommandNonce != commandNonce, let cmd = pendingCommand {
            context.coordinator.lastCommandNonce = commandNonce
            executedCommandThisPass = true
            context.coordinator.execute(cmd, on: tv)
            DispatchQueue.main.async {
                self.pendingCommand = nil
            }
        }

        if !executedCommandThisPass,
           !context.coordinator.isLocallyEditing,
           !context.coordinator.hasPendingAsyncRTFCommit,
           let rtfData,
           rtfData != context.coordinator.lastSavedRTFData {
            loadInitialAttributedText(into: tv, coordinator: context.coordinator)
            context.coordinator.recomputeHeightAndHeadings(for: tv)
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
            coordinator.restoreDividers(in: mutable, isDark: isPaperDark, width: max(220, columnWidth - 4))
            coordinator.normalizeForegroundIfNeeded(mutable, isDark: isPaperDark)
            tv.attributedText = mutable
            coordinator.lastSavedRTFData = data
        } else {
            let font = UIFont.systemFont(ofSize: 15.5, weight: .regular)
            tv.typingAttributes = [.font: font, .foregroundColor: defaultForeground]
            tv.attributedText = NSAttributedString(
                string: plainText,
                attributes: [.font: font, .foregroundColor: defaultForeground]
            )
        }
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        var parent: TextDocRichTextView
        weak var attachedTextView: UITextView?
        var lastCommandNonce: Int = 0
        var lastPaperDark: Bool?
        var lastSavedRTFData: Data?
        var lastSearchQuery: String = ""
        var lastExclusionRects: [CGRect] = []
        var isLocallyEditing = false
        var hasPendingAsyncRTFCommit = false
        var savedSelectionRange: NSRange = NSRange(location: 0, length: 0)

        init(parent: TextDocRichTextView) {
            self.parent = parent
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        @objc func handleTwoFingerUndo() {
            guard parent.twoFingerUndoEnabled else { return }
            parent.onTriggerTwoFingerUndo()
        }

        @objc func handleThreeFingerRedo() {
            guard parent.threeFingerRedoEnabled else { return }
            parent.onTriggerThreeFingerRedo()
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            isLocallyEditing = true
            captureSelection(from: textView)
            syncStyleSnapshot(from: textView)
            syncUndoRedoState(from: textView)
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            isLocallyEditing = false
            saveAttributedText(from: textView)
            syncUndoRedoState(from: textView)
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            // Keep collapsed cursor off non-editable divider attachment lines
            let sel = textView.selectedRange
            if sel.length == 0, sel.location < textView.textStorage.length {
                if textView.textStorage.attribute(.attachment, at: sel.location, effectiveRange: nil) is VeritasDividerAttachment {
                    let ns = (textView.text ?? "") as NSString
                    let nextLine = min(ns.length, NSMaxRange(ns.lineRange(for: NSRange(location: sel.location, length: 0))))
                    if nextLine != sel.location {
                        textView.selectedRange = NSRange(location: nextLine, length: 0)
                        return
                    }
                }
            }
            captureSelection(from: textView)
            syncStyleSnapshot(from: textView)
            updateCursorAndSlashMenu(in: textView)
            syncUndoRedoState(from: textView)
        }

        private func captureSelection(from tv: UITextView) {
            let sel = tv.selectedRange
            guard sel.location != NSNotFound else { return }
            let len = tv.textStorage.length
            let clampedLoc = max(0, min(sel.location, len))
            let clampedLen = max(0, min(sel.length, len - clampedLoc))
            let clamped = NSRange(location: clampedLoc, length: clampedLen)
            if tv.isFirstResponder || clamped.length > 0 {
                savedSelectionRange = clamped
            }
            let selectedSnippet: String
            if clamped.length > 0 {
                selectedSnippet = ((tv.text ?? "") as NSString).substring(with: clamped).trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                selectedSnippet = ""
            }
            DispatchQueue.main.async {
                if self.parent.selectedTextForLink != selectedSnippet {
                    self.parent.selectedTextForLink = selectedSnippet
                }
            }
        }

        func textView(
            _ textView: UITextView,
            editMenuForTextIn range: NSRange,
            suggestedActions: [UIMenuElement]
        ) -> UIMenu? {
            guard textView.isEditable else { return nil }
            let ns = (textView.text ?? "") as NSString
            let safeLoc = max(0, min(range.location, ns.length))
            let safeLen = max(0, min(range.length, ns.length - safeLoc))
            let picked = safeLen > 0 ? ns.substring(with: NSRange(location: safeLoc, length: safeLen)) : ""
            savedSelectionRange = NSRange(location: safeLoc, length: safeLen)
            let addLinkAction = UIAction(title: "Add Link...", image: UIImage(systemName: "link")) { [weak self] _ in
                guard let self else { return }
                self.savedSelectionRange = NSRange(location: safeLoc, length: safeLen)
                DispatchQueue.main.async {
                    self.parent.onRequestAddLinkFromMenu(picked)
                }
            }
            return UIMenu(children: [addLinkAction] + suggestedActions)
        }

        func textViewDidChange(_ textView: UITextView) {
            saveAttributedText(from: textView)
            recomputeHeightAndHeadings(for: textView)
            updateCursorAndSlashMenu(in: textView)
            syncUndoRedoState(from: textView)
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            // Prevent typing directly on a divider line (allow backspace/deletion only)
            let ns = (textView.text ?? "") as NSString
            if !text.isEmpty, ns.length > 0 {
                let safeLoc = min(range.location, max(0, ns.length - 1))
                let lineRng = ns.lineRange(for: NSRange(location: safeLoc, length: 0))
                var lineHasDivider = false
                textView.textStorage.enumerateAttribute(.attachment, in: lineRng, options: []) { val, _, stop in
                    if val is VeritasDividerAttachment {
                        lineHasDivider = true
                        stop.pointee = true
                    }
                }
                if lineHasDivider && range.length == 0 {
                    let bodyFont = UIFont.systemFont(ofSize: 15.5, weight: .regular)
                    let cleanAttrs: [NSAttributedString.Key: Any] = [
                        .font: bodyFont,
                        .foregroundColor: parent.defaultForeground
                    ]
                    let afterLine = min(ns.length, NSMaxRange(lineRng))
                    if text == "\n" {
                        textView.selectedRange = NSRange(location: afterLine, length: 0)
                        textView.typingAttributes = cleanAttrs
                        return true
                    }
                    let insertPos: Int
                    if afterLine < ns.length || ns.substring(with: lineRng).hasSuffix("\n") {
                        insertPos = afterLine
                    } else {
                        insertPos = ns.length
                        replaceWithUndo(in: textView, range: NSRange(location: insertPos, length: 0), replacement: NSAttributedString(string: "\n", attributes: cleanAttrs))
                    }
                    let dest = min(textView.textStorage.length, afterLine == insertPos ? insertPos : textView.textStorage.length)
                    let typed = NSAttributedString(string: text, attributes: cleanAttrs)
                    replaceWithUndo(in: textView, range: NSRange(location: dest, length: 0), replacement: typed)
                    textView.selectedRange = NSRange(location: dest + text.utf16.count, length: 0)
                    textView.typingAttributes = cleanAttrs
                    return false
                }
            }

            if text == "\n" {
                let safeLoc = min(range.location, ns.length)
                let lineRange = ns.lineRange(for: NSRange(location: safeLoc, length: 0))
                let line = ns.substring(with: lineRange)
                let trimmed = line.replacingOccurrences(of: "\n", with: "")
                if trimmed == "○ " || trimmed == "☑ " || trimmed == "• " || trimmed == "- " {
                    replaceWithUndo(in: textView, range: lineRange, replacement: NSAttributedString(string: "", attributes: textView.typingAttributes))
                    return false
                }
                if line.hasPrefix("○ ") || line.hasPrefix("☑ ") {
                    let ins = NSAttributedString(string: "\n○ ", attributes: textView.typingAttributes)
                    replaceWithUndo(in: textView, range: range, replacement: ins)
                    textView.selectedRange = NSRange(location: range.location + 3, length: 0)
                    return false
                }
                if line.hasPrefix("• ") {
                    let ins = NSAttributedString(string: "\n• ", attributes: textView.typingAttributes)
                    replaceWithUndo(in: textView, range: range, replacement: ins)
                    textView.selectedRange = NSRange(location: range.location + 3, length: 0)
                    return false
                }
            }
            return true
        }

        @objc func handleTextTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended, let tv = attachedTextView else { return }
            parent.onTapBackground()
            let pt = recognizer.location(in: tv)

            let lm = tv.layoutManager
            let tc = tv.textContainer
            let adj = CGPoint(x: max(0, pt.x - tv.textContainerInset.left), y: max(0, pt.y - tv.textContainerInset.top))
            let ns = (tv.text ?? "") as NSString

            if ns.length > 0 {
                let charIdx = lm.characterIndex(for: adj, in: tc, fractionOfDistanceBetweenInsertionPoints: nil)
                if charIdx < ns.length {
                    // Tapping on a non-editable Divider places caret cleanly on the line below it
                    let tappedLineRange = ns.lineRange(for: NSRange(location: charIdx, length: 0))
                    var tappedDividerLine = false
                    tv.textStorage.enumerateAttribute(.attachment, in: tappedLineRange, options: []) { val, _, stop in
                        if val is VeritasDividerAttachment {
                            tappedDividerLine = true
                            stop.pointee = true
                        }
                    }
                    if tappedDividerLine {
                        if !tv.isFirstResponder { tv.becomeFirstResponder() }
                        let below = min(ns.length, NSMaxRange(tappedLineRange))
                        tv.selectedRange = NSRange(location: below, length: 0)
                        tv.typingAttributes = [
                            .font: UIFont.systemFont(ofSize: 15.5, weight: .regular),
                            .foregroundColor: parent.defaultForeground
                        ]
                        return
                    }

                    // Check link tap
                    if let url = tv.textStorage.attribute(.link, at: charIdx, effectiveRange: nil) as? URL {
                        parent.onTapLinkURL(url)
                    }

                    // Toggle checklist if tapped near checkbox symbol
                    let line = ns.substring(with: tappedLineRange)
                    if (line.hasPrefix("○ ") || line.hasPrefix("☑ ")) && charIdx <= tappedLineRange.location + 1 && pt.x <= 34 {
                        let checked = line.hasPrefix("☑ ")
                        let updatedLine = NSMutableAttributedString(attributedString: tv.attributedText.attributedSubstring(from: tappedLineRange))
                        updatedLine.replaceCharacters(in: NSRange(location: 0, length: 1), with: checked ? "○" : "☑")
                        let bodySub = NSRange(location: 2, length: max(0, updatedLine.length - 2))
                        if bodySub.length > 0 {
                            if checked {
                                updatedLine.removeAttribute(.strikethroughStyle, range: bodySub)
                            } else {
                                updatedLine.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: bodySub)
                            }
                        }
                        replaceWithUndo(in: tv, range: tappedLineRange, replacement: updatedLine)
                        return
                    }
                }
            }

            // Guarantee focus & exact cursor placement on any tapped line (including empty Enter lines)
            if !tv.isFirstResponder {
                tv.becomeFirstResponder()
            }
            if let textPos = tv.closestPosition(to: pt) {
                tv.selectedTextRange = tv.textRange(from: textPos, to: textPos)
            }
        }

        func applyExclusionRects(_ rects: [CGRect], to tv: UITextView) {
            let paths = rects.map { r -> UIBezierPath in
                let adj = CGRect(
                    x: max(0, r.origin.x - tv.textContainerInset.left),
                    y: max(0, r.origin.y - tv.textContainerInset.top),
                    width: r.width,
                    height: r.height
                )
                return UIBezierPath(rect: adj)
            }
            tv.textContainer.exclusionPaths = paths
        }

        func execute(_ cmd: TextDocFormatCommand, on tv: UITextView) {
            let sel = tv.selectedRange
            let storage = tv.textStorage

            switch cmd {
            case .undo:
                tv.undoManager?.undo()
                saveAttributedText(from: tv)
                recomputeHeightAndHeadings(for: tv)
                syncUndoRedoState(from: tv)
                return

            case .redo:
                tv.undoManager?.redo()
                saveAttributedText(from: tv)
                recomputeHeightAndHeadings(for: tv)
                syncUndoRedoState(from: tv)
                return

            case .scrollToCharLocation(let loc):
                let safe = max(0, min(loc, storage.length))
                tv.selectedRange = NSRange(location: safe, length: 0)
                return

            case .removeSlashPrefix(let slashLoc, let len):
                let fullLen = storage.length
                if slashLoc >= 0, slashLoc + len <= fullLen {
                    let rng = NSRange(location: slashLoc, length: len)
                    replaceWithUndo(in: tv, range: rng, replacement: NSAttributedString(string: "", attributes: tv.typingAttributes))
                    tv.selectedRange = NSRange(location: slashLoc, length: 0)
                }
                return

            case .applySlashAction(let kind, let slashLoc, let len):
                let fullLen = storage.length
                var cursorAfterSlash = min(sel.location, fullLen)
                if slashLoc >= 0, slashLoc + len <= fullLen {
                    let rng = NSRange(location: slashLoc, length: len)
                    replaceWithUndo(in: tv, range: rng, replacement: NSAttributedString(string: "", attributes: tv.typingAttributes))
                    cursorAfterSlash = slashLoc
                    tv.selectedRange = NSRange(location: cursorAfterSlash, length: 0)
                    savedSelectionRange = tv.selectedRange
                }
                if !tv.isFirstResponder {
                    tv.becomeFirstResponder()
                }
                switch kind {
                case .text:
                    execute(.applyBlockStyle(.body), on: tv)
                case .heading1:
                    execute(.applyBlockStyle(.heading1), on: tv)
                case .heading2:
                    execute(.applyBlockStyle(.heading2), on: tv)
                case .heading3:
                    execute(.applyBlockStyle(.heading3), on: tv)
                case .heading4:
                    execute(.applyBlockStyle(.heading4), on: tv)
                case .todoList:
                    execute(.toggleChecklist, on: tv)
                case .bulletList:
                    execute(.toggleBulletList, on: tv)
                case .numberedList:
                    execute(.toggleNumberedList, on: tv)
                case .divider:
                    execute(.insertDivider, on: tv)
                case .monospaced:
                    execute(.applyBlockStyle(.monospaced), on: tv)
                case .table, .image, .link, .audio, .calculator:
                    break
                }
                return

            case .applyBlockStyle(let block):
                if !tv.isFirstResponder {
                    tv.becomeFirstResponder()
                }
                let targetRange = lineScopeRange(in: tv)
                let family = (block == .monospaced) ? "Menlo" : parent.styleSnapshot.fontFamily
                let newFont = resolveUIFont(family: family, size: block.defaultFontSize, bold: block.isDefaultBold, italic: false)
                if targetRange.length > 0 {
                    let prev = NSAttributedString(attributedString: tv.attributedText)
                    registerAttributedSnapshotUndo(tv: tv, previous: prev)
                    storage.beginEditing()
                    storage.addAttribute(.font, value: newFont, range: targetRange)
                    storage.endEditing()
                }
                tv.typingAttributes[.font] = newFont
                tv.typingAttributes[.foregroundColor] = tv.typingAttributes[.foregroundColor] ?? parent.defaultForeground

            case .toggleBold, .toggleItalic:
                let targetRange = sel.length > 0 ? sel : NSRange(location: 0, length: 0)
                if targetRange.length > 0 {
                    let prev = NSAttributedString(attributedString: tv.attributedText)
                    registerAttributedSnapshotUndo(tv: tv, previous: prev)
                    storage.beginEditing()
                    storage.enumerateAttribute(.font, in: targetRange) { val, subRange, _ in
                        let cur = (val as? UIFont) ?? UIFont.systemFont(ofSize: 15.5)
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
                    let cur = (tv.typingAttributes[.font] as? UIFont) ?? UIFont.systemFont(ofSize: 15.5)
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
                replaceWithUndo(in: tv, range: range, replacement: NSAttributedString(string: numbered, attributes: tv.typingAttributes))

            case .insertDivider:
                let ns = (tv.text ?? "") as NSString
                let rawLoc = (tv.isFirstResponder || sel.location > 0) ? min(sel.location, storage.length) : min(savedSelectionRange.location, storage.length)
                let len = (sel.location == rawLoc) ? min(sel.length, storage.length - rawLoc) : 0
                let lineStart = ns.lineRange(for: NSRange(location: rawLoc, length: 0)).location
                let needLeadingNewline = rawLoc > lineStart
                let out = NSMutableAttributedString()
                let cleanBodyAttrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 15.5, weight: .regular),
                    .foregroundColor: parent.defaultForeground
                ]
                if needLeadingNewline {
                    out.append(NSAttributedString(string: "\n", attributes: cleanBodyAttrs))
                }
                let att = VeritasDividerAttachment(isDark: parent.isPaperDark, width: max(220, parent.columnWidth - 4))
                let attStr = NSMutableAttributedString(attachment: att)
                attStr.addAttributes([.font: UIFont.systemFont(ofSize: 15.5, weight: .regular)], range: NSRange(location: 0, length: attStr.length))
                out.append(attStr)
                out.append(NSAttributedString(string: "\n", attributes: cleanBodyAttrs))
                replaceWithUndo(in: tv, range: NSRange(location: rawLoc, length: len), replacement: out)
                let newPos = min(storage.length, rawLoc + out.length)
                tv.selectedRange = NSRange(location: newPos, length: 0)
                savedSelectionRange = tv.selectedRange
                tv.typingAttributes = cleanBodyAttrs

            case .setAlignment(let raw):
                let range = lineScopeRange(in: tv)
                let para = NSMutableParagraphStyle()
                para.alignment = (raw == 1) ? .center : ((raw == 2) ? .right : .left)
                if range.length > 0 {
                    registerAttributedSnapshotUndo(tv: tv, previous: NSAttributedString(attributedString: tv.attributedText))
                    storage.beginEditing()
                    storage.addAttribute(.paragraphStyle, value: para, range: range)
                    storage.endEditing()
                }
                tv.typingAttributes[.paragraphStyle] = para

            case .adjustFontSize(let delta):
                let range = sel.length > 0 ? sel : NSRange(location: 0, length: 0)
                if range.length > 0 {
                    registerAttributedSnapshotUndo(tv: tv, previous: NSAttributedString(attributedString: tv.attributedText))
                    storage.beginEditing()
                    storage.enumerateAttribute(.font, in: range) { val, subRange, _ in
                        let cur = (val as? UIFont) ?? UIFont.systemFont(ofSize: 15.5)
                        let nextSize = max(10, min(64, cur.pointSize + delta))
                        storage.addAttribute(.font, value: cur.withSize(nextSize), range: subRange)
                    }
                    storage.endEditing()
                } else {
                    let cur = (tv.typingAttributes[.font] as? UIFont) ?? UIFont.systemFont(ofSize: 15.5)
                    let nextSize = max(10, min(64, cur.pointSize + delta))
                    tv.typingAttributes[.font] = cur.withSize(nextSize)
                }

            case .setFontFamily(let family):
                if sel.length > 0 {
                    registerAttributedSnapshotUndo(tv: tv, previous: NSAttributedString(attributedString: tv.attributedText))
                    storage.beginEditing()
                    storage.enumerateAttribute(.font, in: sel) { val, subRange, _ in
                        let cur = (val as? UIFont) ?? UIFont.systemFont(ofSize: 15.5)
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
                    let cur = (tv.typingAttributes[.font] as? UIFont) ?? UIFont.systemFont(ofSize: 15.5)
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
                    registerAttributedSnapshotUndo(tv: tv, previous: NSAttributedString(attributedString: tv.attributedText))
                    storage.beginEditing()
                    storage.addAttribute(.foregroundColor, value: uiColor, range: sel)
                    storage.endEditing()
                }
                tv.typingAttributes[.foregroundColor] = uiColor

            case .insertText(let snippet):
                let insertion = NSAttributedString(string: snippet, attributes: tv.typingAttributes)
                let loc = min(sel.location, storage.length)
                replaceWithUndo(in: tv, range: NSRange(location: loc, length: sel.length), replacement: insertion)
                tv.selectedRange = NSRange(location: loc + snippet.utf16.count, length: 0)

            case .insertLink(let linkText, let url):
                let useSel: NSRange
                if tv.isFirstResponder && sel.location != NSNotFound && sel.location <= storage.length && (sel.length > 0 || savedSelectionRange.length == 0) {
                    useSel = NSRange(location: sel.location, length: min(sel.length, storage.length - sel.location))
                } else {
                    let sLoc = max(0, min(savedSelectionRange.location, storage.length))
                    let sLen = max(0, min(savedSelectionRange.length, storage.length - sLoc))
                    useSel = NSRange(location: sLoc, length: sLen)
                }
                if !tv.isFirstResponder {
                    tv.becomeFirstResponder()
                }
                let existingSlice = useSel.length > 0 ? ((tv.text ?? "") as NSString).substring(with: useSel) : ""
                if useSel.length > 0 && existingSlice.trimmingCharacters(in: .whitespacesAndNewlines) == linkText.trimmingCharacters(in: .whitespacesAndNewlines) {
                    let prev = NSAttributedString(attributedString: tv.attributedText)
                    registerAttributedSnapshotUndo(tv: tv, previous: prev)
                    storage.beginEditing()
                    storage.addAttribute(.link, value: url, range: useSel)
                    storage.addAttribute(.foregroundColor, value: UIColor.systemBlue, range: useSel)
                    storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: useSel)
                    storage.endEditing()
                    tv.selectedRange = NSRange(location: min(storage.length, NSMaxRange(useSel)), length: 0)
                } else {
                    var attrs = tv.typingAttributes
                    if attrs[.font] == nil {
                        attrs[.font] = UIFont.systemFont(ofSize: 15.5, weight: .regular)
                    }
                    attrs[.link] = url
                    attrs[.foregroundColor] = UIColor.systemBlue
                    attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                    let linkStr = NSAttributedString(string: linkText, attributes: attrs)
                    replaceWithUndo(in: tv, range: useSel, replacement: linkStr)
                    tv.selectedRange = NSRange(location: min(storage.length, useSel.location + linkStr.length), length: 0)
                }
                savedSelectionRange = tv.selectedRange
                tv.typingAttributes.removeValue(forKey: .link)
                tv.typingAttributes.removeValue(forKey: .underlineStyle)
                tv.typingAttributes[.foregroundColor] = parent.defaultForeground
            }

            saveAttributedText(from: tv)
            syncStyleSnapshot(from: tv)
            recomputeHeightAndHeadings(for: tv)
            syncUndoRedoState(from: tv)
        }

        private func replaceWithUndo(in tv: UITextView, range: NSRange, replacement: NSAttributedString) {
            let safeLoc = max(0, min(range.location, tv.textStorage.length))
            let safeLen = max(0, min(range.length, tv.textStorage.length - safeLoc))
            let safeRange = NSRange(location: safeLoc, length: safeLen)
            let prev = NSAttributedString(attributedString: tv.attributedText)
            registerAttributedSnapshotUndo(tv: tv, previous: prev)
            tv.textStorage.beginEditing()
            tv.textStorage.replaceCharacters(in: safeRange, with: replacement)
            tv.textStorage.endEditing()
            saveAttributedText(from: tv)
            recomputeHeightAndHeadings(for: tv)
            syncUndoRedoState(from: tv)
        }

        private func registerAttributedSnapshotUndo(tv: UITextView, previous: NSAttributedString) {
            let prevSel = tv.selectedRange
            tv.undoManager?.registerUndo(withTarget: self) { target in
                guard let liveTV = target.attachedTextView else { return }
                let current = NSAttributedString(attributedString: liveTV.attributedText)
                target.registerAttributedSnapshotUndo(tv: liveTV, previous: current)
                liveTV.attributedText = previous
                let safeLoc = min(prevSel.location, previous.length)
                liveTV.selectedRange = NSRange(location: safeLoc, length: 0)
                target.saveAttributedText(from: liveTV)
                target.recomputeHeightAndHeadings(for: liveTV)
                target.syncUndoRedoState(from: liveTV)
            }
        }

        private func toggleBoolAttribute(_ key: NSAttributedString.Key, on tv: UITextView, range: NSRange) {
            if range.length > 0 {
                registerAttributedSnapshotUndo(tv: tv, previous: NSAttributedString(attributedString: tv.attributedText))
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
            if line.hasPrefix(prefix) {
                replaceWithUndo(in: tv, range: NSRange(location: range.location, length: prefix.utf16.count), replacement: NSAttributedString(string: ""))
                tv.selectedRange = NSRange(location: max(range.location, tv.selectedRange.location), length: 0)
            } else {
                var replaced = false
                for alt in altPrefixes where line.hasPrefix(alt) {
                    replaceWithUndo(in: tv, range: NSRange(location: range.location, length: alt.utf16.count), replacement: NSAttributedString(string: prefix, attributes: tv.typingAttributes))
                    tv.selectedRange = NSRange(location: range.location + prefix.utf16.count, length: 0)
                    replaced = true
                    break
                }
                if !replaced {
                    let attrPrefix = NSAttributedString(string: prefix, attributes: tv.typingAttributes)
                    replaceWithUndo(in: tv, range: NSRange(location: range.location, length: 0), replacement: attrPrefix)
                    tv.selectedRange = NSRange(location: range.location + prefix.utf16.count, length: 0)
                }
            }
            savedSelectionRange = tv.selectedRange
        }

        private func lineScopeRange(in tv: UITextView) -> NSRange {
            let ns = (tv.text ?? "") as NSString
            guard ns.length > 0 else { return NSRange(location: 0, length: 0) }
            let loc = max(0, min(tv.selectedRange.location, ns.length))
            let len = max(0, min(tv.selectedRange.length, ns.length - loc))
            return ns.lineRange(for: NSRange(location: loc, length: len))
        }

        func adaptDefaultForeground(in tv: UITextView, isDark: Bool) {
            let storage = tv.textStorage
            guard storage.length > 0 else {
                tv.typingAttributes[.foregroundColor] = parent.defaultForeground
                return
            }
            let mutable = NSMutableAttributedString(attributedString: storage)
            mutable.enumerateAttribute(.attachment, in: NSRange(location: 0, length: mutable.length), options: []) { val, _, _ in
                if let div = val as? VeritasDividerAttachment {
                    div.updateStyle(isDark: isDark, width: max(220, parent.columnWidth - 4))
                }
            }
            normalizeForegroundIfNeeded(mutable, isDark: isDark)
            let sel = tv.selectedRange
            tv.attributedText = mutable
            tv.selectedRange = sel
            tv.typingAttributes[.foregroundColor] = parent.defaultForeground
        }

        func restoreDividers(in mutable: NSMutableAttributedString, isDark: Bool, width: CGFloat) {
            let markers = [VeritasDividerAttachment.tokenString, "────────────────────────"]
            for marker in markers {
                while true {
                    let ns = mutable.string as NSString
                    let found = ns.range(of: marker)
                    guard found.location != NSNotFound else { break }
                    let att = VeritasDividerAttachment(isDark: isDark, width: width)
                    let attStr = NSMutableAttributedString(attachment: att)
                    attStr.addAttributes([.font: UIFont.systemFont(ofSize: 15.5, weight: .regular)], range: NSRange(location: 0, length: attStr.length))
                    mutable.replaceCharacters(in: found, with: attStr)
                }
            }
        }

        func normalizeForegroundIfNeeded(_ attr: NSMutableAttributedString, isDark: Bool) {
            let targetDefault = isDark ? UIColor(white: 0.93, alpha: 1) : UIColor(red: 0.11, green: 0.12, blue: 0.14, alpha: 1)
            attr.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: attr.length)) { val, range, _ in
                if attr.attribute(.link, at: range.location, effectiveRange: nil) != nil {
                    return
                }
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

        func syncUndoRedoState(from tv: UITextView) {
            let u = tv.undoManager?.canUndo ?? false
            let r = tv.undoManager?.canRedo ?? false
            DispatchQueue.main.async {
                if self.parent.canUndo != u { self.parent.canUndo = u }
                if self.parent.canRedo != r { self.parent.canRedo = r }
            }
        }

        private func updateCursorAndSlashMenu(in tv: UITextView) {
            guard let selRange = tv.selectedTextRange else { return }
            let caretRect = tv.caretRect(for: selRange.start)
            let yVal = caretRect.isNull || caretRect.isInfinite ? 120 : caretRect.maxY

            let ns = (tv.text ?? "") as NSString
            let loc = min(tv.selectedRange.location, ns.length)
            var foundSlash: TextDocSlashState?
            if loc > 0 {
                let lineStart = ns.lineRange(for: NSRange(location: loc, length: 0)).location
                let prefixLen = loc - lineStart
                if prefixLen > 0 && prefixLen <= 32 {
                    let sub = ns.substring(with: NSRange(location: lineStart, length: prefixLen))
                    if let slashRange = sub.range(of: "/", options: .backwards) {
                        let beforeIdx = slashRange.lowerBound
                        let isWordBoundary = (beforeIdx == sub.startIndex) || sub[sub.index(before: beforeIdx)].isWhitespace
                        if isWordBoundary {
                            let query = String(sub[sub.index(after: beforeIdx)...])
                            if !query.contains(" ") && !query.contains("\n") {
                                let utf16Offset = sub[..<beforeIdx].utf16.count
                                foundSlash = TextDocSlashState(
                                    slashLocation: lineStart + utf16Offset,
                                    matchLength: prefixLen - utf16Offset,
                                    query: query,
                                    caretRect: caretRect.isNull ? CGRect(x: 20, y: 120, width: 2, height: 22) : caretRect
                                )
                            }
                        }
                    }
                }
            }

            DispatchQueue.main.async {
                if abs(self.parent.cursorY - yVal) > 4 {
                    self.parent.cursorY = yVal
                }
                if self.parent.slashState != foundSlash {
                    self.parent.slashState = foundSlash
                }
            }
        }

        private func syncStyleSnapshot(from tv: UITextView) {
            let attrs: [NSAttributedString.Key: Any]
            let ns = (tv.text ?? "") as NSString
            let selLoc = max(0, min(tv.selectedRange.location, ns.length))
            let curLine = ns.length > 0 ? ns.substring(with: ns.lineRange(for: NSRange(location: selLoc, length: 0))).trimmingCharacters(in: .newlines) : ""
            if tv.selectedRange.length > 0, selLoc < tv.textStorage.length {
                attrs = tv.textStorage.attributes(at: selLoc, effectiveRange: nil)
            } else if curLine.isEmpty || selLoc >= tv.textStorage.length {
                attrs = tv.typingAttributes
            } else {
                attrs = tv.textStorage.attributes(at: selLoc, effectiveRange: nil)
            }
            let font = (attrs[.font] as? UIFont) ?? UIFont.systemFont(ofSize: 15.5)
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
            } else if font.pointSize >= 26 {
                block = .heading1
            } else if font.pointSize >= 21.5 {
                block = .heading2
            } else if font.pointSize >= 18 {
                block = .heading3
            } else if font.pointSize >= 16 && traits.contains(.traitBold) {
                block = .heading4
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
            let rtfCopy = NSMutableAttributedString(attributedString: attr)
            var dividerRanges: [NSRange] = []
            rtfCopy.enumerateAttribute(.attachment, in: NSRange(location: 0, length: rtfCopy.length), options: []) { val, rng, _ in
                if val is VeritasDividerAttachment {
                    dividerRanges.append(rng)
                }
            }
            for rng in dividerRanges.reversed() {
                rtfCopy.replaceCharacters(
                    in: rng,
                    with: NSAttributedString(
                        string: VeritasDividerAttachment.tokenString,
                        attributes: [.font: UIFont.systemFont(ofSize: 12), .foregroundColor: UIColor.tertiaryLabel]
                    )
                )
            }
            let plain = rtfCopy.string.replacingOccurrences(of: VeritasDividerAttachment.tokenString, with: "---")
            let data = try? rtfCopy.data(
                from: NSRange(location: 0, length: rtfCopy.length),
                documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]
            )
            lastSavedRTFData = data
            hasPendingAsyncRTFCommit = true
            DispatchQueue.main.async {
                self.parent.plainText = plain
                self.parent.rtfData = data
                self.hasPendingAsyncRTFCommit = false
                self.parent.onCommitEdit()
            }
        }

        func recomputeHeightAndHeadings(for tv: UITextView) {
            let lm = tv.layoutManager
            let tc = tv.textContainer
            tc.size = CGSize(width: max(260, parent.columnWidth), height: .greatestFiniteMagnitude)
            lm.ensureLayout(for: tc)
            let used = lm.usedRect(for: tc)
            let extraMaxY = lm.extraLineFragmentRect.isEmpty ? 0 : lm.extraLineFragmentRect.maxY
            let contentH = max(used.maxY, extraMaxY) + tv.textContainerInset.top + tv.textContainerInset.bottom
            let totalH = max(460, contentH)

            // Scan Heading 1..4 lines for Notion-style right-edge outline
            let ns = (tv.text ?? "") as NSString
            var foundHeadings: [TextDocHeadingItem] = []
            var cursor = 0
            while cursor < ns.length {
                let lineRange = ns.lineRange(for: NSRange(location: cursor, length: 0))
                let rawLine = ns.substring(with: lineRange).trimmingCharacters(in: .whitespacesAndNewlines)
                if !rawLine.isEmpty && lineRange.location < tv.textStorage.length {
                    if let f = tv.textStorage.attribute(.font, at: lineRange.location, effectiveRange: nil) as? UIFont {
                        let bold = f.fontDescriptor.symbolicTraits.contains(.traitBold)
                        let lvl: Int?
                        if f.pointSize >= 26 { lvl = 1 }
                        else if f.pointSize >= 21.5 { lvl = 2 }
                        else if f.pointSize >= 18 { lvl = 3 }
                        else if f.pointSize >= 16 && bold { lvl = 4 }
                        else { lvl = nil }
                        if let lvl {
                            let glyphRng = lm.glyphRange(forCharacterRange: lineRange, actualCharacterRange: nil)
                            let lineRect = lm.boundingRect(forGlyphRange: glyphRng, in: tc)
                            let yPos = max(1, lineRect.minY + tv.textContainerInset.top)
                            foundHeadings.append(TextDocHeadingItem(
                                id: "\(lineRange.location)-\(lvl)",
                                level: lvl,
                                title: rawLine,
                                charLocation: lineRange.location,
                                yOffset: yPos
                            ))
                        }
                    }
                }
                cursor = NSMaxRange(lineRange)
            }

            DispatchQueue.main.async {
                if abs(self.parent.measuredHeight - totalH) > 2 {
                    self.parent.measuredHeight = totalH
                }
                if self.parent.headings != foundHeadings {
                    self.parent.headings = foundHeadings
                }
            }
        }
    }
}
