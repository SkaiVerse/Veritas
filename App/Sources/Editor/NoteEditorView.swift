import SwiftUI
import UIKit
import Vision
import PDFKit
import UniformTypeIdentifiers
import DocumentModel
import InkEngineMath
import SearchCore

/// Primary Notability-matched note editor hosting the 240Hz UIKit+Metal vector ink engine,
/// procedural paper & PDF underlays, dockable dual-tier floating toolbar, multi-note split view,
/// page manager drawer, live calibration HUD, audio ink sync, shapes/fill, ruler, tape, and OCR search.
public struct NoteEditorView: View {
    @Binding public var document: VeritasDocument
    @Binding public var settings: VeritasSettings
    @Binding public var calibrationPreset: InkCalibrationPreset
    public let store: VeritasLibraryStore
    public let ocrIndexer: VisionOCRIndexer
    @ObservedObject public var audioManager: AudioSyncManager
    public let allSummaries: [NoteCardSummary]
    public let onSaveDocument: (VeritasDocument) -> Void
    public let onDismiss: () -> Void
    public let onOpenSettings: () -> Void
    public let initialSearchJump: (pageIndex: Int, normRect: RectD)?

    // Tool & canvas state
    @State private var activeTool: ActiveEditorTool = .fountain
    @State private var previousInkTool: ActiveEditorTool = .fountain
    @State private var eraserMode: EraserMode = .partial
    @State private var eraserRadius: Double = 14.0
    @State private var styleState = ToolbarToolStyleState()
    @State private var viewport = CanvasViewportTransform(offset: CGPoint(x: 80, y: 92), zoom: 1.0)
    @State private var currentPageIndex: Int = 0
    @State private var spatialIndex = SpatialStrokeIndex()

    // History stacks (2-finger Undo / 3-finger Redo)
    @State private var undoStack: [VeritasDocument] = []
    @State private var redoStack: [VeritasDocument] = []

    // Drawers, popovers & overlays
    @State private var showPageManager = false
    @State private var showNoteSwitcher = false
    @State private var secondaryDocument: VeritasDocument?
    @State private var showCalibrationHUD = false
    @State private var showPaperTemplateSheet = false
    @State private var showPDFImportPicker = false
    @State private var showInNoteSearch = false
    @State private var searchQuery = ""
    @State private var searchHits: [HandwritingSearchHit] = []
    @State private var highlightedHitRect: (pageIndex: Int, normRect: RectD)?
    @State private var sharePDFURL: URL?

    // Lasso contextual bar & handwriting-to-text state
    @State private var lassoSelectedStrokeIDs: [UUID] = []
    @State private var lassoSelectionRect: RectD = .zero
    @State private var isConvertingHandwriting = false

    // Inline Text Box editor state
    @State private var editingTextBoxID: UUID?

    // Audio playback / transcript sheet
    @State private var showAudioSheet = false
    @State private var toastMessage: String?

    @Environment(\.colorScheme) private var systemColorScheme

    public init(
        document: Binding<VeritasDocument>,
        settings: Binding<VeritasSettings>,
        calibrationPreset: Binding<InkCalibrationPreset>,
        store: VeritasLibraryStore,
        ocrIndexer: VisionOCRIndexer,
        audioManager: AudioSyncManager,
        allSummaries: [NoteCardSummary],
        onSaveDocument: @escaping (VeritasDocument) -> Void,
        onDismiss: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        initialSearchJump: (pageIndex: Int, normRect: RectD)? = nil
    ) {
        self._document = document
        self._settings = settings
        self._calibrationPreset = calibrationPreset
        self.store = store
        self.ocrIndexer = ocrIndexer
        self.audioManager = audioManager
        self.allSummaries = allSummaries
        self.onSaveDocument = onSaveDocument
        self.onDismiss = onDismiss
        self.onOpenSettings = onOpenSettings
        self.initialSearchJump = initialSearchJump
    }

    private var palette: VeritasThemePalette {
        let effectiveTheme: VeritasThemeID
        if settings.matchSystemAppearance {
            effectiveTheme = (systemColorScheme == .dark) ? .coreDark : .coreLight
        } else {
            effectiveTheme = settings.theme
        }
        return VeritasThemePalette.palette(for: effectiveTheme)
    }

    private var assetDirectory: URL {
        store.assetDirectory(for: document.id)
    }

    private var activeStrokeColor: ColorRGBA {
        switch activeTool {
        case .pencil: return styleState.pencilColor
        case .highlighter: return styleState.highlighterColor
        default: return styleState.penColor
        }
    }

    private var activeStrokeWidth: Double {
        switch activeTool {
        case .pencil: return styleState.pencilWidth
        case .highlighter: return styleState.highlighterWidth
        default: return styleState.penWidth
        }
    }

    public var body: some View {
        HStack(spacing: 2) {
            primaryEditorCanvas
            if let secondaryBinding = secondaryDocumentBinding {
                Divider().overlay(palette.accentBlue)
                SecondarySplitPaneView(
                    document: secondaryBinding,
                    palette: palette,
                    assetDirectory: store.assetDirectory(for: secondaryBinding.wrappedValue.id),
                    onClose: {
                        try? store.saveDocument(secondaryBinding.wrappedValue)
                        secondaryDocument = nil
                    }
                )
            }
        }
        .background(palette.libraryBackground.ignoresSafeArea())
        .statusBarHidden(!settings.showStatusBarInEditor)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = settings.keepScreenAwake
            spatialIndex.rebuild(from: document.strokes)
            syncDefaultColorsToThemeIfNeeded()
            if let jump = initialSearchJump {
                jumpToPage(index: jump.pageIndex)
                highlightedHitRect = jump
            }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            onSaveDocument(document)
            ocrIndexer.indexEntireDocument(document)
        }
        .onChange(of: document.id) { _, _ in
            undoStack.removeAll()
            redoStack.removeAll()
            spatialIndex.rebuild(from: document.strokes)
        }
        .onChange(of: activeTool) { _, newTool in
            if [.pen, .fountain, .pencil, .calligraphy, .highlighter].contains(newTool) {
                previousInkTool = newTool
            }
        }
        .sheet(isPresented: $showPaperTemplateSheet) {
            PaperTemplateConfigSheet(document: $document, palette: palette)
        }
        .sheet(isPresented: $showAudioSheet) {
            AudioRecordingsSheet(
                document: $document,
                assetDirectory: assetDirectory,
                audioManager: audioManager,
                palette: palette
            )
        }
        .sheet(isPresented: $showPDFImportPicker) {
            PDFImportDocumentPicker { url in
                importPDFIntoCurrentNote(url: url)
            }
        }
        .sheet(item: Binding(
            get: { sharePDFURL.map { ShareURLItem(url: $0) } },
            set: { item in
                if item == nil { sharePDFURL = nil }
            }
        )) { item in
            ActivityShareSheet(activityItems: [item.url])
        }
    }

    private var secondaryDocumentBinding: Binding<VeritasDocument>? {
        guard secondaryDocument != nil else { return nil }
        return Binding(
            get: { secondaryDocument ?? document },
            set: { updated in
                secondaryDocument = updated
                try? store.saveDocument(updated)
            }
        )
    }

    // MARK: - Primary Editor Canvas & Chrome

    private var primaryEditorCanvas: some View {
        ZStack {
            // 1. Imported PDF page underlays aligned with canvas pages
            PDFBackgroundCanvasLayer(
                document: document,
                viewport: viewport,
                assetDirectory: assetDirectory
            )

            // 2. Procedural dot/grid/ruled paper, geometric shapes, tapes & search highlight box
            PaperCanvasUnderlayView(
                document: document,
                palette: palette,
                viewport: viewport,
                assetDirectory: assetDirectory,
                highlightedHitRect: highlightedHitRect
            )

            // 3. 240Hz Raw UIKit Touch + Metal Vector Ink Layer
            InkCanvasViewRepresentable(
                document: $document,
                spatialIndex: spatialIndex,
                activeTool: activeTool,
                eraserMode: eraserMode,
                eraserRadius: eraserRadius,
                activeColor: activeStrokeColor,
                activeBaseWidth: activeStrokeWidth,
                activeDashPattern: styleState.dashPattern,
                activeNibAngle: styleState.calligraphyAngleDegrees * .pi / 180.0,
                calibrationPreset: calibrationPreset,
                settings: settings,
                palette: palette,
                activeAudioTimeProvider: { audioManager.activeSyncTimestamp },
                pageIndexForPoint: { pageIndex(at: $0) },
                onViewportChange: { newViewport in
                    viewport = newViewport
                },
                onCommitStroke: { stroke in
                    pushUndoSnapshot()
                    document.strokes.append(stroke)
                    document.modifiedAt = Date()
                    spatialIndex.insert(stroke)
                    scheduleOCRAndSave(pageIndex: stroke.pageIndex)
                },
                onHoldShapeSnap: { rawStroke in
                    handleHoldShapeSnap(rawStroke: rawStroke)
                },
                onEraseWhole: { ids in
                    pushUndoSnapshot()
                    let idSet = Set(ids)
                    document.strokes.removeAll { idSet.contains($0.id) }
                    for id in ids { spatialIndex.remove(id: id) }
                    document.modifiedAt = Date()
                    scheduleOCRAndSave(pageIndex: currentPageIndex)
                },
                onPartialErase: { removedIDs, replacements in
                    pushUndoSnapshot()
                    let removedSet = Set(removedIDs)
                    document.strokes.removeAll { removedSet.contains($0.id) }
                    for id in removedIDs { spatialIndex.remove(id: id) }
                    for rep in replacements {
                        document.strokes.append(rep)
                        spatialIndex.insert(rep)
                    }
                    document.modifiedAt = Date()
                    scheduleOCRAndSave(pageIndex: currentPageIndex)
                },
                onCompleteLasso: { _, selectedIDs in
                    lassoSelectedStrokeIDs = selectedIDs
                    let selected = document.strokes.filter { selectedIDs.contains($0.id) }
                    if let first = selected.first {
                        var union = first.bounds
                        for s in selected.dropFirst() {
                            union = union.union(s.bounds)
                        }
                        lassoSelectionRect = union
                    }
                },
                onTapStrokeAudio: { offsetSeconds in
                    playFirstAudioTrack(seekTo: offsetSeconds)
                },
                onCreateTapeStrip: { start, end in
                    pushUndoSnapshot()
                    let tape = TapeStrip(
                        start: start,
                        end: end,
                        thickness: 28.0,
                        color: ColorRGBA(hex: "#414754"),
                        isRevealed: false,
                        pageIndex: pageIndex(at: start)
                    )
                    document.tapes.append(tape)
                    document.modifiedAt = Date()
                    onSaveDocument(document)
                },
                onTapFillShape: { canvasPoint in
                    fillClosedShapeOrStroke(at: canvasPoint)
                },
                onTwoFingerUndo: { performUndo() },
                onThreeFingerRedo: { performRedo() },
                onPencilDoubleTap: { togglePencilEraser() },
                viewportExternal: viewport
            )

            // 4. Interactive Text Boxes & Active-Recall Tape Tap Targets
            interactiveOverlaysLayer

            // 5. Floating Interactive Ruler (when Ruler tool active)
            if activeTool == .ruler {
                RulerOverlayView(
                    isPresented: Binding(
                        get: { activeTool == .ruler },
                        set: { if !$0 && activeTool == .ruler { activeTool = .pen } }
                    )
                )
            }

            // 6. Dockable Floating Toolbar, Top Controls, Zoom Pill, Search, Audio & Drawers
            editorChromeLayer

            // 7. Live Ink Calibration HUD overlay for Split View tuning
            if showCalibrationHUD {
                InkCalibrationHUD(preset: $calibrationPreset, isPresented: $showCalibrationHUD)
                    .zIndex(50)
            }

            // 8. Transient Toast Notification
            if let toastMessage {
                VStack {
                    Spacer()
                    Text(toastMessage)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.ultraThickMaterial, in: Capsule())
                        .shadow(radius: 6)
                        .padding(.bottom, 72)
                }
                .transition(.opacity)
                .allowsHitTesting(false)
            }
        }
        // Left-edge swipe-out for Multi-Note Switcher (IMG_0248 / prompt requirement)
        .gesture(
            DragGesture(minimumDistance: 24, coordinateSpace: .local)
                .onEnded { value in
                    if value.startLocation.x < 32 && value.translation.width > 70 {
                        withAnimation(.spring(response: 0.28)) { showNoteSwitcher = true }
                    }
                }
        )
    }

    // MARK: - Interactive Tape Tap Targets & Text Boxes

    private var interactiveOverlaysLayer: some View {
        ZStack(alignment: .topLeading) {
            // Tap any Tape strip to hide/reveal for active recall
            ForEach($document.tapes) { $tape in
                let midCanvas = Vec2((tape.start.x + tape.end.x) * 0.5, (tape.start.y + tape.end.y) * 0.5)
                let midView = viewport.canvasToView(midCanvas)
                let len = CGFloat(tape.start.distance(to: tape.end)) * viewport.zoom
                let angle = atan2(tape.end.y - tape.start.y, tape.end.x - tape.start.x)
                RoundedRectangle(cornerRadius: 4)
                    .fill(tape.isRevealed ? Color.orange.opacity(0.10) : Color.clear)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(tape.isRevealed ? Color.orange.opacity(0.65) : Color.clear, style: StrokeStyle(lineWidth: 1.2, dash: [4, 4]))
                    )
                    .frame(width: max(36, len), height: max(24, CGFloat(tape.thickness) * viewport.zoom))
                    .rotationEffect(.radians(angle))
                    .position(midView)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        tape.isRevealed.toggle()
                        document.modifiedAt = Date()
                        onSaveDocument(document)
                    }
                    .contextMenu {
                        Button(tape.isRevealed ? "Mask Answer" : "Reveal Answer") {
                            tape.isRevealed.toggle()
                        }
                        Button("Delete Tape", role: .destructive) {
                            pushUndoSnapshot()
                            document.tapes.removeAll { $0.id == tape.id }
                            onSaveDocument(document)
                        }
                    }
            }

            // Text boxes with narrow margins and RTL toggle support
            ForEach($document.textBoxes) { $box in
                let tl = viewport.canvasToView(Vec2(box.rect.x, box.rect.y))
                let w = max(140, CGFloat(box.rect.width) * viewport.zoom)
                let h = max(44, CGFloat(box.rect.height) * viewport.zoom)
                Group {
                    if editingTextBoxID == box.id {
                        VStack(spacing: 4) {
                            HStack(spacing: 8) {
                                Button(box.isRTL ? "RTL" : "LTR") {
                                    box.isRTL.toggle()
                                }
                                .font(.caption2.weight(.bold))
                                .buttonStyle(.bordered)
                                .controlSize(.mini)

                                Button(box.narrowMargins ? "Narrow" : "Standard") {
                                    box.narrowMargins.toggle()
                                }
                                .font(.caption2)
                                .buttonStyle(.bordered)
                                .controlSize(.mini)

                                Spacer()
                                Button("Done") {
                                    editingTextBoxID = nil
                                    document.modifiedAt = Date()
                                    scheduleOCRAndSave(pageIndex: box.pageIndex)
                                }
                                .font(.caption2.weight(.semibold))
                            }
                            TextEditor(text: $box.text)
                                .font(.system(size: CGFloat(box.fontSize) * viewport.zoom))
                                .foregroundStyle(Color(rgba: palette.isDark ? box.color.invertedForDarkPaper() : box.color))
                                .environment(\.layoutDirection, box.isRTL ? .rightToLeft : .leftToRight)
                                .scrollContentBackground(.hidden)
                                .padding(box.narrowMargins ? 2 : 8)
                        }
                        .padding(6)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(palette.accentBlue, lineWidth: 1.5))
                    } else {
                        Text(box.text.isEmpty ? "Tap to edit text" : box.text)
                            .font(.system(size: CGFloat(box.fontSize) * viewport.zoom))
                            .foregroundStyle(Color(rgba: palette.isDark ? box.color.invertedForDarkPaper() : box.color))
                            .multilineTextAlignment(box.isRTL ? .trailing : .leading)
                            .environment(\.layoutDirection, box.isRTL ? .rightToLeft : .leftToRight)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: box.isRTL ? .topTrailing : .topLeading)
                            .padding(box.narrowMargins ? 2 : 8)
                            .background(Color.clear)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                editingTextBoxID = box.id
                            }
                    }
                }
                .frame(width: w, height: h)
                .position(x: tl.x + w * 0.5, y: tl.y + h * 0.5)
            }

            // Tap anywhere when Text tool is active to drop a new inline text box
            if activeTool == .textBox {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { location in
                        let canvasPt = viewport.viewToCanvas(location)
                        let newBox = NoteTextBox(
                            rect: RectD(x: canvasPt.x, y: canvasPt.y, width: 260, height: 84),
                            text: "",
                            fontSize: document.defaultFontSize,
                            color: palette.defaultInkColor,
                            isRTL: false,
                            narrowMargins: document.narrowMargins,
                            pageIndex: pageIndex(at: canvasPt)
                        )
                        pushUndoSnapshot()
                        document.textBoxes.append(newBox)
                        editingTextBoxID = newBox.id
                    }
            }
        }
    }

    // MARK: - Top / Floating Toolbar / Zoom Pill / Drawers

    private var editorChromeLayer: some View {
        ZStack {
            // Top bar anchors (Back button left, Floating Toolbar top/left/right, Actions pill right)
            VStack(spacing: 8) {
                HStack(alignment: .top, spacing: 12) {
                    // Top-left `<` back button & edge switcher pill
                    HStack(spacing: 6) {
                        Button {
                            onSaveDocument(document)
                            onDismiss()
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(palette.pillIcon)
                                .frame(width: 40, height: 40)
                                .background(palette.pillBackground, in: Circle())
                                .overlay(Circle().stroke(palette.pillBorder, lineWidth: 1))
                                .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
                        }

                        Button {
                            withAnimation(.spring(response: 0.28)) { showNoteSwitcher.toggle() }
                        } label: {
                            Image(systemName: "sidebar.left")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(palette.pillIcon)
                                .frame(width: 36, height: 36)
                                .background(palette.pillBackground, in: Circle())
                                .overlay(Circle().stroke(palette.pillBorder, lineWidth: 1))
                        }
                    }

                    Spacer()

                    if settings.toolbarDock == .top {
                        floatingToolbar
                    }

                    Spacer()

                    // Top-right Undo | Redo | Share | More pill matching IMG_0248
                    HStack(spacing: 4) {
                        Button { performUndo() } label: {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(undoStack.isEmpty ? palette.secondaryText.opacity(0.45) : palette.pillIcon)
                                .frame(width: 34, height: 34)
                        }
                        .disabled(undoStack.isEmpty)

                        Button { performRedo() } label: {
                            Image(systemName: "arrow.uturn.forward")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(redoStack.isEmpty ? palette.secondaryText.opacity(0.45) : palette.pillIcon)
                                .frame(width: 34, height: 34)
                        }
                        .disabled(redoStack.isEmpty)

                        Divider().frame(height: 18).overlay(palette.pillBorder)

                        Button { exportVectorPDFToShareSheet() } label: {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(palette.pillIcon)
                                .frame(width: 34, height: 34)
                        }

                        Menu {
                            Button {
                                withAnimation(.easeInOut(duration: 0.2)) { showInNoteSearch.toggle() }
                            } label: {
                                Label("Search in Note", systemImage: "magnifyingglass")
                            }
                            Button { showPaperTemplateSheet = true } label: {
                                Label("Templates & Paper", systemImage: "doc.richtext")
                            }
                            Button { showCalibrationHUD.toggle() } label: {
                                Label("Ink Calibration HUD", systemImage: "slider.horizontal.3")
                            }
                            Button {
                                withAnimation(.spring(response: 0.28)) { showNoteSwitcher.toggle() }
                            } label: {
                                Label("Multi-Note Split View", systemImage: "rectangle.split.2x1")
                            }
                            Divider()
                            Menu("View Mode") {
                                Button {
                                    document.layoutMode = .seamless
                                    onSaveDocument(document)
                                } label: {
                                    Label("Seamless Vertical Scroll", systemImage: document.layoutMode == .seamless ? "checkmark" : "arrow.up.and.down")
                                }
                                Button {
                                    document.layoutMode = .singlePage
                                    onSaveDocument(document)
                                } label: {
                                    Label("Single Page Swipe", systemImage: document.layoutMode == .singlePage ? "checkmark" : "arrow.left.and.right")
                                }
                                Button {
                                    document.layoutMode = .whiteboard
                                    onSaveDocument(document)
                                } label: {
                                    Label("Infinite Whiteboard", systemImage: document.layoutMode == .whiteboard ? "checkmark" : "scribble.variable")
                                }
                            }
                            Button {
                                document.isHighlighterBehindText.toggle()
                                onSaveDocument(document)
                            } label: {
                                Label(
                                    document.isHighlighterBehindText ? "Highlighter: Behind Ink" : "Highlighter: Over Ink",
                                    systemImage: "highlighter"
                                )
                            }
                            Divider()
                            Button { onOpenSettings() } label: {
                                Label("App Settings", systemImage: "gearshape")
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(palette.pillIcon)
                                .frame(width: 34, height: 34)
                        }
                    }
                    .padding(.horizontal, 6)
                    .frame(height: 40)
                    .background(palette.pillBackground, in: Capsule())
                    .overlay(Capsule().stroke(palette.pillBorder, lineWidth: 1))
                    .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)

                // In-note Search Bar when toggled
                if showInNoteSearch {
                    inNoteSearchPanel
                        .padding(.horizontal, 24)
                }

                // Audio playback/recording pill when active
                if audioManager.isRecording || !document.audioTracks.isEmpty {
                    audioBarPill
                }

                Spacer()

                // Lasso action pill when strokes are selected
                if !lassoSelectedStrokeIDs.isEmpty {
                    lassoActionPill
                        .padding(.bottom, 12)
                }

                // Bottom row: single-page pager controls (when singlePage mode) + bottom-right Zoom pill
                HStack {
                    if document.layoutMode == .singlePage {
                        HStack(spacing: 8) {
                            Button {
                                jumpToPage(index: max(0, currentPageIndex - 1))
                            } label: {
                                Image(systemName: "chevron.left")
                                    .frame(width: 28, height: 28)
                            }
                            .disabled(currentPageIndex <= 0)

                            Text("Page \(currentPageIndex + 1) of \(document.pages.count)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(palette.primaryText)

                            Button {
                                jumpToPage(index: min(document.pages.count - 1, currentPageIndex + 1))
                            } label: {
                                Image(systemName: "chevron.right")
                                    .frame(width: 28, height: 28)
                            }
                            .disabled(currentPageIndex >= document.pages.count - 1)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(palette.pillBackground, in: Capsule())
                        .overlay(Capsule().stroke(palette.pillBorder, lineWidth: 1))
                    }

                    Spacer()

                    // Bottom-right Zoom Pill [- | 100% v | +] matching IMG_0248
                    zoomPillControl
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 14)
            }

            // Left / Right docked toolbar placements
            if settings.toolbarDock == .left {
                HStack {
                    floatingToolbar
                        .padding(.leading, 12)
                    Spacer()
                }
            } else if settings.toolbarDock == .right {
                HStack {
                    Spacer()
                    floatingToolbar
                        .padding(.trailing, 12)
                }
            }

            // Left-edge Multi-Note Switcher Drawer
            if showNoteSwitcher {
                HStack {
                    MultiNoteSwitcherDrawer(
                        summaries: allSummaries,
                        currentPrimaryID: document.id,
                        secondaryNoteID: secondaryDocument?.id,
                        palette: palette,
                        onOpenPrimary: { chosenID in
                            if let loaded = try? store.loadDocument(id: chosenID) {
                                onSaveDocument(document)
                                document = loaded
                                showNoteSwitcher = false
                            }
                        },
                        onOpenSecondary: { chosenID in
                            if let loaded = try? store.loadDocument(id: chosenID) {
                                secondaryDocument = loaded
                                showNoteSwitcher = false
                            }
                        },
                        onCloseSecondary: {
                            secondaryDocument = nil
                        },
                        onDismiss: { showNoteSwitcher = false }
                    )
                    Spacer()
                }
                .transition(.move(edge: .leading))
                .zIndex(40)
            }

            // Right-edge Slide-out Page Manager Drawer
            if showPageManager {
                HStack {
                    Spacer()
                    PageManagerDrawer(
                        document: $document,
                        currentPageIndex: $currentPageIndex,
                        isPresented: $showPageManager,
                        palette: palette,
                        onSelectPage: { idx in
                            jumpToPage(index: idx)
                        }
                    )
                }
                .transition(.move(edge: .trailing))
                .zIndex(40)
            }
        }
    }

    private var floatingToolbar: some View {
        FloatingToolbarView(
            activeTool: $activeTool,
            eraserMode: $eraserMode,
            eraserRadius: $eraserRadius,
            styleState: $styleState,
            calibrationPreset: $calibrationPreset,
            dockEdge: $settings.toolbarDock,
            palette: palette,
            isRecordingAudio: audioManager.isRecording,
            onTogglePageManager: {
                withAnimation(.easeInOut(duration: 0.2)) { showPageManager.toggle() }
            },
            onInsertAction: {
                showPDFImportPicker = true
            },
            onToggleAudioRecording: {
                if let newTrack = audioManager.toggleRecording(in: assetDirectory) {
                    pushUndoSnapshot()
                    document.audioTracks.append(newTrack)
                    onSaveDocument(document)
                    showToast("Audio saved (\(Int(newTrack.durationSeconds))s)")
                } else if audioManager.isRecording {
                    showToast("Recording audio synced to ink...")
                }
            },
            onOpenEditorSettings: {
                onOpenSettings()
            },
            onOpenCalibrationHUD: {
                withAnimation(.spring(response: 0.25)) {
                    showCalibrationHUD.toggle()
                }
            },
            onColorPickCustom: { swiftUIColor in
                let uiColor = UIColor(swiftUIColor)
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
                uiColor.getRed(&r, green: &g, blue: &b, alpha: &a)
                let picked = ColorRGBA(r: Double(r), g: Double(g), b: Double(b), a: Double(a))
                switch activeTool {
                case .pencil: styleState.pencilColor = picked
                case .highlighter: styleState.highlighterColor = ColorRGBA(r: Double(r), g: Double(g), b: Double(b), a: 0.42)
                default: styleState.penColor = picked
                }
            }
        )
    }

    private var zoomPillControl: some View {
        HStack(spacing: 4) {
            Button {
                applyZoomPreset(max(0.10, viewport.zoom - 0.25))
            } label: {
                Image(systemName: "minus")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.pillIcon)
                    .frame(width: 28, height: 28)
            }

            Menu {
                ForEach([0.10, 0.25, 0.50, 0.75, 1.0, 2.0, 3.0, 4.0, 5.0], id: \.self) { z in
                    Button("\(Int(z * 100))%") {
                        applyZoomPreset(z)
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Text("\(Int((viewport.zoom * 100).rounded()))%")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                }
                .foregroundStyle(palette.pillIcon)
                .padding(.horizontal, 6)
            }

            Button {
                applyZoomPreset(min(10.0, viewport.zoom + 0.25))
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.pillIcon)
                    .frame(width: 28, height: 28)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(palette.pillBackground, in: Capsule())
        .overlay(Capsule().stroke(palette.pillBorder, lineWidth: 1))
        .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
    }

    private var audioBarPill: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(audioManager.isRecording ? Color.red : palette.accentBlue)
                .frame(width: 8, height: 8)
            Text(audioManager.isRecording
                 ? "REC \(formatSeconds(audioManager.currentTimeSeconds))"
                 : "\(document.audioTracks.count) Audio")
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(palette.primaryText)

            if !audioManager.isRecording, let firstTrack = document.audioTracks.first {
                Button {
                    playFirstAudioTrack(seekTo: nil)
                } label: {
                    Image(systemName: audioManager.isPlaying ? "pause.fill" : "play.fill")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

                Button("Tracks & Transcript") {
                    showAudioSheet = true
                }
                .font(.caption2.weight(.medium))
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help(firstTrack.filename)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(palette.pillBackground, in: Capsule())
        .overlay(Capsule().stroke(palette.pillBorder, lineWidth: 1))
    }

    private var lassoActionPill: some View {
        HStack(spacing: 10) {
            Text("\(lassoSelectedStrokeIDs.count) selected")
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.primaryText)

            Button {
                convertSelectedStrokesToText()
            } label: {
                if isConvertingHandwriting {
                    ProgressView().controlSize(.mini)
                } else {
                    Label("Convert to Text", systemImage: "textformat.abc")
                        .font(.caption.weight(.semibold))
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.mini)

            Menu("Color") {
                ForEach(VeritasThemePalette.subjectColorsHex, id: \.self) { hex in
                    Button(hex) {
                        recolorSelectedStrokes(ColorRGBA(hex: hex))
                    }
                }
            }
            .font(.caption)

            Button("Delete", role: .destructive) {
                deleteSelectedStrokes()
            }
            .font(.caption.weight(.semibold))

            Button {
                lassoSelectedStrokeIDs.removeAll()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(palette.pillBackground, in: Capsule())
        .overlay(Capsule().stroke(palette.pillBorder, lineWidth: 1))
        .shadow(radius: 10)
    }

    private var inNoteSearchPanel: some View {
        VStack(spacing: 8) {
            HStack {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(palette.secondaryText)
                TextField("Search handwriting, text boxes, or PDFs...", text: $searchQuery)
                    .textFieldStyle(.plain)
                    .foregroundStyle(palette.primaryText)
                    .onChange(of: searchQuery) { _, q in
                        searchHits = ocrIndexer.search(query: q, noteID: document.id)
                    }
                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                        searchHits = []
                        highlightedHitRect = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(palette.secondaryText)
                    }
                }
                Button("Close") {
                    showInNoteSearch = false
                    highlightedHitRect = nil
                }
                .font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(palette.pillBackground, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(palette.pillBorder, lineWidth: 1))

            if !searchHits.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(searchHits) { hit in
                            Button {
                                jumpToPage(index: hit.pageIndex)
                                highlightedHitRect = (hit.pageIndex, hit.normalizedRect)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Page \(hit.pageIndex + 1)")
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(palette.accentBlue)
                                    Text(hit.matchedText)
                                        .font(.caption)
                                        .foregroundStyle(palette.primaryText)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(palette.cardBorder, lineWidth: 1))
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Actions & Business Logic

    private func pushUndoSnapshot() {
        undoStack.append(document)
        if undoStack.count > 40 {
            undoStack.removeFirst()
        }
        redoStack.removeAll()
    }

    private func performUndo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(document)
        document = previous
        spatialIndex.rebuild(from: document.strokes)
        onSaveDocument(document)
        showToast("Undo")
    }

    private func performRedo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(document)
        document = next
        spatialIndex.rebuild(from: document.strokes)
        onSaveDocument(document)
        showToast("Redo")
    }

    private func togglePencilEraser() {
        if activeTool == .eraser {
            activeTool = previousInkTool
            showToast("Switched to \(previousInkTool.rawValue.capitalized)")
        } else {
            activeTool = .eraser
            showToast("Eraser")
        }
    }

    private func applyZoomPreset(_ z: CGFloat) {
        viewport.zoom = z
        if document.layoutMode == .singlePage {
            jumpToPage(index: currentPageIndex)
        }
    }

    private func pageIndex(at canvasPoint: Vec2) -> Int {
        guard document.layoutMode != .whiteboard, !document.pages.isEmpty else { return 0 }
        var cumulativeY = 0.0
        for (idx, page) in document.pages.enumerated() {
            let nextY = cumulativeY + page.height + 16.0
            if canvasPoint.y < nextY || idx == document.pages.count - 1 {
                return idx
            }
            cumulativeY = nextY
        }
        return 0
    }

    private func jumpToPage(index: Int) {
        guard index >= 0, index < document.pages.count else { return }
        currentPageIndex = index
        var yOffset = 0.0
        for i in 0..<index {
            yOffset += document.pages[i].height + 16.0
        }
        withAnimation(.easeOut(duration: 0.22)) {
            viewport.offset = CGPoint(x: 80, y: 92 - CGFloat(yOffset) * viewport.zoom)
        }
    }

    private func scheduleOCRAndSave(pageIndex: Int) {
        onSaveDocument(document)
        ocrIndexer.scheduleIncrementalIndex(document: document, pageIndex: pageIndex)
    }

    private func handleHoldShapeSnap(rawStroke: InkStroke) {
        if let recognized = HoldToSnapRecognizer.recognize(stroke: rawStroke) {
            pushUndoSnapshot()
            let shape: ShapeObject?
            switch recognized {
            case .line(let start, let end):
                // Replace raw curve with razor-straight InkStroke line
                let seg = CubicInkSegment(
                    p0: start,
                    cp1: Vec2((start.x * 2 + end.x) / 3, (start.y * 2 + end.y) / 3),
                    cp2: Vec2((start.x + end.x * 2) / 3, (start.y + end.y * 2) / 3),
                    p1: end,
                    width0: rawStroke.baseWidth,
                    width1: rawStroke.baseWidth
                )
                let lineStroke = InkStroke(
                    tool: rawStroke.tool,
                    dashPattern: styleState.dashPattern,
                    color: rawStroke.color,
                    baseWidth: rawStroke.baseWidth,
                    pageIndex: rawStroke.pageIndex,
                    segments: [seg]
                )
                document.strokes.append(lineStroke)
                spatialIndex.insert(lineStroke)
                shape = nil

            case .circle(let center, let radius):
                shape = ShapeObject(
                    kind: .circle,
                    rect: RectD(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2),
                    strokeColor: rawStroke.color,
                    fillColor: styleState.shapeFilled ? rawStroke.color.withAlpha(0.28) : nil,
                    strokeWidth: rawStroke.baseWidth,
                    dashPattern: styleState.dashPattern,
                    pageIndex: rawStroke.pageIndex
                )

            case .rectangle(let rect):
                shape = ShapeObject(
                    kind: .rectangle,
                    rect: rect,
                    strokeColor: rawStroke.color,
                    fillColor: styleState.shapeFilled ? rawStroke.color.withAlpha(0.28) : nil,
                    strokeWidth: rawStroke.baseWidth,
                    dashPattern: styleState.dashPattern,
                    pageIndex: rawStroke.pageIndex
                )

            case .triangle(let vertices):
                let triBounds = RectD.bounding(points: vertices)
                shape = ShapeObject(
                    kind: .triangle,
                    rect: triBounds,
                    strokeColor: rawStroke.color,
                    fillColor: styleState.shapeFilled ? rawStroke.color.withAlpha(0.28) : nil,
                    strokeWidth: rawStroke.baseWidth,
                    dashPattern: styleState.dashPattern,
                    pageIndex: rawStroke.pageIndex
                )
            }
            if let shape {
                document.shapes.append(shape)
            }
            document.modifiedAt = Date()
            onSaveDocument(document)
            showToast("Snapped Shape")
        } else {
            // If user picked Shapes tool explicitly, synthesize selected preset geometric shape bounds
            if activeTool == .shapes, rawStroke.bounds.width > 12 {
                pushUndoSnapshot()
                let shape = ShapeObject(
                    kind: styleState.activeShapeKind,
                    rect: rawStroke.bounds,
                    strokeColor: rawStroke.color,
                    fillColor: styleState.shapeFilled ? rawStroke.color.withAlpha(0.28) : nil,
                    strokeWidth: rawStroke.baseWidth,
                    dashPattern: styleState.dashPattern,
                    pageIndex: rawStroke.pageIndex
                )
                document.shapes.append(shape)
                onSaveDocument(document)
            } else {
                pushUndoSnapshot()
                document.strokes.append(rawStroke)
                spatialIndex.insert(rawStroke)
                onSaveDocument(document)
            }
        }
    }

    private func fillClosedShapeOrStroke(at point: Vec2) {
        if let idx = document.shapes.lastIndex(where: { $0.rect.contains(point) }) {
            pushUndoSnapshot()
            let fill = ColorRGBA(r: activeStrokeColor.r, g: activeStrokeColor.g, b: activeStrokeColor.b, a: 0.36)
            document.shapes[idx].fillColor = fill
            document.modifiedAt = Date()
            onSaveDocument(document)
            showToast("Shape Filled")
        }
    }

    private func convertSelectedStrokesToText() {
        let selected = document.strokes.filter { lassoSelectedStrokeIDs.contains($0.id) }
        guard !selected.isEmpty else { return }
        isConvertingHandwriting = true

        let box = lassoSelectionRect
        let targetPage = selected.first?.pageIndex ?? 0
        let lang = document.handwritingLanguage.replacingOccurrences(of: "_", with: "-")

        DispatchQueue.global(qos: .userInitiated).async {
            let pad = 20.0
            let w = max(200.0, (box.width + pad * 2) * 2.0)
            let h = max(120.0, (box.height + pad * 2) * 2.0)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1.0
            let imgRenderer = UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: format)
            let image = imgRenderer.image { ctx in
                UIColor.white.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
                let cg = ctx.cgContext
                cg.scaleBy(x: 2.0, y: 2.0)
                cg.translateBy(x: -box.x + pad, y: -box.y + pad)
                cg.setStrokeColor(UIColor.black.cgColor)
                cg.setLineCap(.round)
                cg.setLineJoin(.round)
                for s in selected {
                    for seg in s.segments {
                        cg.setLineWidth(CGFloat(max(2.0, (seg.width0 + seg.width1) * 0.5)))
                        cg.move(to: CGPoint(x: seg.p0.x, y: seg.p0.y))
                        cg.addCurve(
                            to: CGPoint(x: seg.p1.x, y: seg.p1.y),
                            control1: CGPoint(x: seg.cp1.x, y: seg.cp1.y),
                            control2: CGPoint(x: seg.cp2.x, y: seg.cp2.y)
                        )
                        cg.strokePath()
                    }
                }
            }

            var recognizedLines: [String] = []
            if let cgImg = image.cgImage {
                let req = VNRecognizeTextRequest()
                req.recognitionLevel = .accurate
                req.usesLanguageCorrection = true
                req.recognitionLanguages = [lang]
                let handler = VNImageRequestHandler(cgImage: cgImg, options: [:])
                if (try? handler.perform([req])) != nil, let res = req.results {
                    recognizedLines = res.compactMap { $0.topCandidates(1).first?.string }
                }
            }

            let joinedText = recognizedLines.joined(separator: "\n")
            DispatchQueue.main.async {
                self.isConvertingHandwriting = false
                if !joinedText.isEmpty {
                    self.pushUndoSnapshot()
                    let ids = Set(self.lassoSelectedStrokeIDs)
                    self.document.strokes.removeAll { ids.contains($0.id) }
                    for id in ids { self.spatialIndex.remove(id: id) }
                    let newBox = NoteTextBox(
                        rect: RectD(x: box.x, y: box.y, width: max(180, box.width), height: max(48, box.height)),
                        text: joinedText,
                        fontSize: self.document.defaultFontSize,
                        color: self.palette.defaultInkColor,
                        isRTL: false,
                        narrowMargins: self.document.narrowMargins,
                        pageIndex: targetPage
                    )
                    self.document.textBoxes.append(newBox)
                    self.lassoSelectedStrokeIDs.removeAll()
                    self.scheduleOCRAndSave(pageIndex: targetPage)
                    self.showToast("Converted to Text")
                } else {
                    self.showToast("No handwriting recognized")
                }
            }
        }
    }

    private func recolorSelectedStrokes(_ newColor: ColorRGBA) {
        let idSet = Set(lassoSelectedStrokeIDs)
        pushUndoSnapshot()
        for idx in document.strokes.indices where idSet.contains(document.strokes[idx].id) {
            document.strokes[idx].color = newColor
            spatialIndex.insert(document.strokes[idx])
        }
        lassoSelectedStrokeIDs.removeAll()
        document.modifiedAt = Date()
        onSaveDocument(document)
    }

    private func deleteSelectedStrokes() {
        let idSet = Set(lassoSelectedStrokeIDs)
        pushUndoSnapshot()
        document.strokes.removeAll { idSet.contains($0.id) }
        for id in idSet { spatialIndex.remove(id: id) }
        lassoSelectedStrokeIDs.removeAll()
        document.modifiedAt = Date()
        onSaveDocument(document)
    }

    private func playFirstAudioTrack(seekTo: Double?) {
        guard let track = document.audioTracks.first else { return }
        let url = assetDirectory.appendingPathComponent(track.filename)
        audioManager.playOrPause(url: url, seekTo: seekTo)
    }

    private func importPDFIntoCurrentNote(url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        pushUndoSnapshot()
        do {
            try PDFAndExportManager.appendPDFPages(pdfURL: url, to: &document, assetDirectory: assetDirectory)
            document.modifiedAt = Date()
            scheduleOCRAndSave(pageIndex: max(0, document.pages.count - 1))
            showToast("Imported \(url.lastPathComponent)")
        } catch {
            showToast("PDF import failed: \(error.localizedDescription)")
        }
    }

    private func exportVectorPDFToShareSheet() {
        let data = PDFAndExportManager.exportVectorPDF(document: document, assetDirectory: assetDirectory)
        let safeTitle = document.title.replacingOccurrences(of: "/", with: "-")
        let outURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(safeTitle).pdf")
        do {
            try data.write(to: outURL, options: .atomic)
            sharePDFURL = outURL
        } catch {
            showToast("Export failed")
        }
    }

    private func syncDefaultColorsToThemeIfNeeded() {
        if palette.isDark && styleState.penColor == .black {
            styleState.penColor = .white
        }
    }

    private func showToast(_ msg: String) {
        withAnimation { toastMessage = msg }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            if toastMessage == msg {
                withAnimation { toastMessage = nil }
            }
        }
    }

    private func formatSeconds(_ t: Double) -> String {
        let secs = max(0, Int(t.rounded()))
        return String(format: "%02d:%02d", secs / 60, secs % 60)
    }
}

private extension ColorRGBA {
    func withAlpha(_ alpha: Double) -> ColorRGBA {
        ColorRGBA(r: r, g: g, b: b, a: alpha)
    }
}

// MARK: - UIViewRepresentable Bridge to InkCanvasView

private struct InkCanvasViewRepresentable: UIViewRepresentable {
    @Binding var document: VeritasDocument
    let spatialIndex: SpatialStrokeIndex
    let activeTool: ActiveEditorTool
    let eraserMode: EraserMode
    let eraserRadius: Double
    let activeColor: ColorRGBA
    let activeBaseWidth: Double
    let activeDashPattern: InkDashPattern
    let activeNibAngle: Double
    let calibrationPreset: InkCalibrationPreset
    let settings: VeritasSettings
    let palette: VeritasThemePalette
    let activeAudioTimeProvider: () -> Double?
    let pageIndexForPoint: (Vec2) -> Int

    let onViewportChange: (CanvasViewportTransform) -> Void
    let onCommitStroke: (InkStroke) -> Void
    let onHoldShapeSnap: (InkStroke) -> Void
    let onEraseWhole: ([UUID]) -> Void
    let onPartialErase: ([UUID], [InkStroke]) -> Void
    let onCompleteLasso: ([Vec2], [UUID]) -> Void
    let onTapStrokeAudio: (Double) -> Void
    let onCreateTapeStrip: (Vec2, Vec2) -> Void
    let onTapFillShape: (Vec2) -> Void
    let onTwoFingerUndo: () -> Void
    let onThreeFingerRedo: () -> Void
    let onPencilDoubleTap: () -> Void
    let viewportExternal: CanvasViewportTransform

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> InkCanvasView {
        let canvas = InkCanvasView(frame: .zero)
        canvas.interactionDelegate = context.coordinator
        canvas.spatialIndex = spatialIndex
        canvas.renderer?.committedStrokesProvider = { [weak coordinator = context.coordinator] visibleRect in
            coordinator?.strokes(in: visibleRect) ?? []
        }
        applyConfig(to: canvas, coordinator: context.coordinator)
        return canvas
    }

    func updateUIView(_ uiView: InkCanvasView, context: Context) {
        context.coordinator.parent = self
        applyConfig(to: uiView, coordinator: context.coordinator)
    }

    private func applyConfig(to canvas: InkCanvasView, coordinator: Coordinator) {
        canvas.activeTool = activeTool
        canvas.eraserMode = eraserMode
        canvas.eraserRadius = eraserRadius
        canvas.activeColor = activeColor
        canvas.activeBaseWidth = activeBaseWidth
        canvas.activeDashPattern = activeDashPattern
        canvas.activeNibAngle = activeNibAngle
        canvas.calibrationPreset = calibrationPreset
        canvas.settings = settings
        canvas.spatialIndex = spatialIndex
        canvas.activeAudioOffsetProvider = activeAudioTimeProvider
        canvas.pageHeightProvider = pageIndexForPoint
        canvas.setPanOneFingerEnabled(activeTool == .pan)

        if let renderer = canvas.renderer {
            renderer.isDarkPaper = palette.isDark
            renderer.contentMatchesTheme = settings.contentMatchesTheme
            renderer.isHighlighterBehindText = document.isHighlighterBehindText
            if renderer.viewport != viewportExternal {
                renderer.viewport = viewportExternal
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, InkCanvasInteractionDelegate {
        var parent: InkCanvasViewRepresentable

        init(parent: InkCanvasViewRepresentable) {
            self.parent = parent
        }

        func strokes(in visibleRect: RectD) -> [InkStroke] {
            parent.spatialIndex.queryStrokes(in: visibleRect)
        }

        func canvasDidCommitStroke(_ stroke: InkStroke) {
            parent.onCommitStroke(stroke)
        }

        func canvasDidRequestHoldShapeSnap(for stroke: InkStroke) {
            parent.onHoldShapeSnap(stroke)
        }

        func canvasDidEraseWholeStrokes(_ ids: [UUID]) {
            parent.onEraseWhole(ids)
        }

        func canvasDidPartialErase(removed: [UUID], replacements: [InkStroke]) {
            parent.onPartialErase(removed, replacements)
        }

        func canvasDidCompleteLasso(polygon: [Vec2], selectedIDs: [UUID]) {
            parent.onCompleteLasso(polygon, selectedIDs)
        }

        func canvasDidTapStrokeWithAudio(offsetSeconds: Double) {
            parent.onTapStrokeAudio(offsetSeconds)
        }

        func canvasDidCreateTapeStrip(start: Vec2, end: Vec2) {
            parent.onCreateTapeStrip(start, end)
        }

        func canvasDidTapFillShape(at point: Vec2) {
            parent.onTapFillShape(point)
        }

        func canvasDidRequestTwoFingerUndo() {
            parent.onTwoFingerUndo()
        }

        func canvasDidRequestThreeFingerRedo() {
            parent.onThreeFingerRedo()
        }

        func canvasDidRequestPencilDoubleTapToggle() {
            parent.onPencilDoubleTap()
        }

        func canvasDidUpdateViewport(_ viewport: CanvasViewportTransform) {
            parent.onViewportChange(viewport)
        }
    }
}

// MARK: - PDF Page Underlay View (UIView subclass for crisp vector PDF pages)

private struct PDFBackgroundCanvasLayer: UIViewRepresentable {
    let document: VeritasDocument
    let viewport: CanvasViewportTransform
    let assetDirectory: URL

    func makeUIView(context: Context) -> PDFCanvasHostView {
        let v = PDFCanvasHostView()
        v.isUserInteractionEnabled = false
        v.backgroundColor = .clear
        return v
    }

    func updateUIView(_ uiView: PDFCanvasHostView, context: Context) {
        uiView.document = document
        uiView.viewport = viewport
        uiView.assetDirectory = assetDirectory
        uiView.setNeedsDisplay()
    }

    final class PDFCanvasHostView: UIView {
        var document: VeritasDocument?
        var viewport = CanvasViewportTransform()
        var assetDirectory: URL?
        private var cachedPDFDocs: [String: PDFDocument] = [:]

        override func draw(_ rect: CGRect) {
            guard let document, let assetDirectory, let cg = UIGraphicsGetCurrentContext() else { return }
            guard document.layoutMode != .whiteboard else { return }

            var cumulativeY = 0.0
            for page in document.pages {
                let origin = viewport.canvasToView(Vec2(0, cumulativeY))
                let w = CGFloat(page.width) * viewport.zoom
                let h = CGFloat(page.height) * viewport.zoom
                let pageRect = CGRect(x: origin.x, y: origin.y, width: w, height: h)

                if pageRect.intersects(bounds),
                   let filename = page.pdfAssetFilename,
                   let pdfIdx = page.pdfPageIndex {
                    let pdfDoc: PDFDocument?
                    if let cached = cachedPDFDocs[filename] {
                        pdfDoc = cached
                    } else {
                        let loaded = PDFDocument(url: assetDirectory.appendingPathComponent(filename))
                        cachedPDFDocs[filename] = loaded
                        pdfDoc = loaded
                    }

                    if let pdfPage = pdfDoc?.page(at: pdfIdx) {
                        let media = pdfPage.bounds(for: .mediaBox)
                        cg.saveGState()
                        cg.clip(to: pageRect)
                        cg.translateBy(x: pageRect.minX, y: pageRect.maxY)
                        cg.scaleBy(
                            x: pageRect.width / max(media.width, 1),
                            y: -(pageRect.height / max(media.height, 1))
                        )
                        pdfPage.draw(with: .mediaBox, to: cg)
                        cg.restoreGState()
                    }
                }
                cumulativeY += page.height + 16.0
            }
        }
    }
}

// MARK: - Secondary Side-by-Side Split Note Pane

private struct SecondarySplitPaneView: View {
    @Binding var document: VeritasDocument
    let palette: VeritasThemePalette
    let assetDirectory: URL
    let onClose: () -> Void

    @State private var viewport = CanvasViewportTransform(offset: CGPoint(x: 40, y: 70), zoom: 0.72)
    @State private var spatialIndex = SpatialStrokeIndex()

    var body: some View {
        ZStack(alignment: .topTrailing) {
            PaperCanvasUnderlayView(
                document: document,
                palette: palette,
                viewport: viewport,
                assetDirectory: assetDirectory,
                highlightedHitRect: nil
            )

            InkCanvasViewRepresentable(
                document: $document,
                spatialIndex: spatialIndex,
                activeTool: .pen,
                eraserMode: .partial,
                eraserRadius: 14,
                activeColor: palette.defaultInkColor,
                activeBaseWidth: 3.1875,
                activeDashPattern: .solid,
                activeNibAngle: .pi / 4.0,
                calibrationPreset: .notabilityDefault,
                settings: VeritasSettings(),
                palette: palette,
                activeAudioTimeProvider: { nil },
                pageIndexForPoint: { _ in 0 },
                onViewportChange: { viewport = $0 },
                onCommitStroke: { stroke in
                    document.strokes.append(stroke)
                    spatialIndex.insert(stroke)
                },
                onHoldShapeSnap: { stroke in
                    document.strokes.append(stroke)
                    spatialIndex.insert(stroke)
                },
                onEraseWhole: { ids in
                    let s = Set(ids)
                    document.strokes.removeAll { s.contains($0.id) }
                    for id in ids { spatialIndex.remove(id: id) }
                },
                onPartialErase: { removed, reps in
                    let s = Set(removed)
                    document.strokes.removeAll { s.contains($0.id) }
                    for id in removed { spatialIndex.remove(id: id) }
                    for r in reps {
                        document.strokes.append(r)
                        spatialIndex.insert(r)
                    }
                },
                onCompleteLasso: { _, _ in },
                onTapStrokeAudio: { _ in },
                onCreateTapeStrip: { _, _ in },
                onTapFillShape: { _ in },
                onTwoFingerUndo: {},
                onThreeFingerRedo: {},
                onPencilDoubleTap: {},
                viewportExternal: viewport
            )

            HStack(spacing: 8) {
                Text(document.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)
                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(palette.secondaryText)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(palette.pillBackground, in: Capsule())
            .overlay(Capsule().stroke(palette.pillBorder, lineWidth: 1))
            .padding(12)
        }
        .onAppear {
            spatialIndex.rebuild(from: document.strokes)
        }
    }
}

// MARK: - Helper Sheets (Templates, Audio Transcripts, Pickers, Share)

private struct PaperTemplateConfigSheet: View {
    @Binding var document: VeritasDocument
    let palette: VeritasThemePalette
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Paper Pattern") {
                    Picker("Pattern", selection: $document.paperPattern) {
                        Text("Blank").tag(PaperTemplatePattern.blank)
                        Text("Small Dots").tag(PaperTemplatePattern.dotsSmall)
                        Text("Medium Dots").tag(PaperTemplatePattern.dotsMedium)
                        Text("Narrow Ruled").tag(PaperTemplatePattern.linesNarrow)
                        Text("College Ruled").tag(PaperTemplatePattern.linesCollege)
                        Text("Wide Ruled").tag(PaperTemplatePattern.linesWide)
                        Text("Small Grid").tag(PaperTemplatePattern.gridSmall)
                        Text("Engineering Grid").tag(PaperTemplatePattern.gridEngineering)
                        Text("Cornell").tag(PaperTemplatePattern.cornell)
                        Text("Isometric").tag(PaperTemplatePattern.isometric)
                    }
                }

                Section("Paper Color & Size") {
                    Picker("Color", selection: $document.paperColor) {
                        Text("White").tag(PaperThemeColor.white)
                        Text("Cream / Sepia").tag(PaperThemeColor.cream)
                        Text("Dark").tag(PaperThemeColor.dark)
                    }
                    Picker("Paper Size", selection: $document.paperSize) {
                        Text("US Letter").tag(PaperSizePreset.letter)
                        Text("US Legal").tag(PaperSizePreset.legal)
                        Text("Tabloid").tag(PaperSizePreset.tabloid)
                        Text("A4").tag(PaperSizePreset.a4)
                        Text("A5").tag(PaperSizePreset.a5)
                        Text("A3").tag(PaperSizePreset.a3)
                        Text("Whiteboard").tag(PaperSizePreset.whiteboard)
                    }
                }

                Section("Text & Margins") {
                    Toggle("Narrow Margins", isOn: $document.narrowMargins)
                    Picker("Handwriting Language", selection: $document.handwritingLanguage) {
                        Text("English (US)").tag("en_US")
                        Text("English (UK)").tag("en_GB")
                        Text("Arabic").tag("ar_SA")
                        Text("Hebrew").tag("he_IL")
                        Text("Spanish").tag("es_ES")
                        Text("French").tag("fr_FR")
                        Text("German").tag("de_DE")
                        Text("Japanese").tag("ja_JP")
                        Text("Chinese (Simplified)").tag("zh_Hans")
                    }
                }
            }
            .navigationTitle("Templates & Paper")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

private struct AudioRecordingsSheet: View {
    @Binding var document: VeritasDocument
    let assetDirectory: URL
    @ObservedObject var audioManager: AudioSyncManager
    let palette: VeritasThemePalette
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(document.audioTracks.indices, id: \.self) { idx in
                    let track = document.audioTracks[idx]
                    let fileURL = assetDirectory.appendingPathComponent(track.filename)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Button {
                                audioManager.playOrPause(url: fileURL)
                            } label: {
                                Image(systemName: audioManager.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                                    .font(.title2)
                            }
                            VStack(alignment: .leading) {
                                Text(track.filename)
                                    .font(.subheadline.weight(.semibold))
                                Text("\(Int(track.durationSeconds))s recorded")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Transcribe Offline") {
                                Task {
                                    let segs = await audioManager.transcribeOnDevice(
                                        url: fileURL,
                                        localeIdentifier: document.handwritingLanguage
                                    )
                                    document.audioTracks[idx].transcriptSegments = segs
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }

                        if !track.transcriptSegments.isEmpty {
                            Divider()
                            ForEach(track.transcriptSegments, id: \.startSeconds) { seg in
                                Button {
                                    audioManager.playOrPause(url: fileURL, seekTo: seg.startSeconds)
                                } label: {
                                    HStack(alignment: .top, spacing: 6) {
                                        Text(String(format: "%02d:%02d", Int(seg.startSeconds) / 60, Int(seg.startSeconds) % 60))
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.blue)
                                        Text(seg.text)
                                            .font(.caption)
                                            .foregroundStyle(.primary)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .navigationTitle("Audio Recordings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

private struct PDFImportDocumentPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.pdf])
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void
        init(onPick: @escaping (URL) -> Void) { self.onPick = onPick }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let first = urls.first { onPick(first) }
        }
    }
}

private struct ShareURLItem: Identifiable {
    let id = UUID()
    let url: URL
}

private struct ActivityShareSheet: UIViewControllerRepresentable {
    let activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
