import SwiftUI
import UIKit
import PhotosUI
import Vision
import PDFKit
#if canImport(VisionKit)
import VisionKit
#endif
import UniformTypeIdentifiers
import DocumentModel
import InkEngineMath
import SearchCore

/// Primary Notability-matched note editor hosting the 240Hz UIKit+Metal vector ink engine,
/// layered Paper Fill -> Vector PDF -> Procedural Patterns/Shapes/Tape -> Metal Ink,
/// 4-edge dockable dual-tier toolbar, live Shape/Lasso manipulation, interactive full-screen Ruler
/// with straight-edge snapping, UIKit UITextView Type tool, multi-note split view, and Vision OCR search.
public struct NoteEditorView: View {
    @Binding public var document: VeritasDocument
    @Binding public var settings: VeritasSettings
    @Binding public var calibrationPreset: InkCalibrationPreset
    public let store: VeritasLibraryStore
    public let ocrIndexer: VisionOCRIndexer
    @ObservedObject public var audioManager: AudioSyncManager
    public let allSummaries: [NoteCardSummary]
    public let onSaveDocument: (VeritasDocument) -> Void
    public let onDismissWithDocument: (VeritasDocument) -> Void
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

    // Ruler state
    @State private var rulerCenter: CGPoint = CGPoint(x: 512, y: 384)
    @State private var rulerAngleDegrees: Double = 0.0
    @State private var rulerUnit: RulerUnit = .cm
    @State private var containerSize: CGSize = CGSize(width: 1024, height: 768)

    // History stacks (2-finger Undo / 3-finger Redo)
    @State private var undoStack: [VeritasDocument] = []
    @State private var redoStack: [VeritasDocument] = []
    @State private var didExplicitlyDismiss = false

    // Drawers, popovers & overlays
    @State private var showPageManager = false
    @State private var showNoteSwitcher = false
    @State private var secondaryDocument: VeritasDocument?
    @State private var showCalibrationHUD = false
    @State private var showPaperTemplateSheet = false
    @State private var showPDFImportPicker = false
    @State private var showInsertActionDialog = false
    @State private var showPhotoPicker = false
    @State private var showImageFilePicker = false
    @State private var showDocumentScanner = false
    @State private var selectedImageID: UUID?
    @State private var imageDragStartRect: RectD?
    @State private var showInNoteSearch = false
    @State private var searchQuery = ""
    @State private var searchHits: [HandwritingSearchHit] = []
    @State private var selectedSearchHitIndex: Int = 0
    @State private var highlightedHitRect: (pageIndex: Int, normRect: RectD)?
    @State private var sharePDFURL: URL?
    @State private var hideNewNoteQuickBar = false

    // Interactive Shape selection & editing (`Tools.mp4` + `23-32-08_1.mp4`)
    @State private var selectedShapeID: UUID?
    @State private var editingShapeLabelID: UUID?
    @State private var shapeDragStartRect: RectD?
    @State private var shapeRotateStartAngle: Double?
    @State private var liveShapeTransform: (id: UUID, rect: RectD, rotation: Double)?

    // Eraser gesture batching (1 undo + 1 async save per swipe -> zero .ntb lag)
    @State private var hasPushedUndoInEraseGesture = false
    @State private var didEraseMutateDocument = false

    // Lasso selection box & translation (`Tools.mp4` + `23-45-43_1.mp4`)
    enum LassoCombineMode {
        case replace, add, subtract
    }
    @State private var lassoCombineMode: LassoCombineMode = .replace
    @State private var lassoSelectedStrokeIDs: [UUID] = []
    @State private var lassoSelectedShapeIDs: [UUID] = []
    @State private var lassoSelectedTextBoxIDs: [UUID] = []
    @State private var lassoSelectedImageIDs: [UUID] = []
    @State private var lassoSelectionPolygon: [Vec2] = []
    @State private var lassoSelectionRect: RectD = .zero
    @State private var lassoDragTranslationCanvas: Vec2 = .zero
    @State private var copiedLassoPayload: (strokes: [InkStroke], shapes: [ShapeObject], textBoxes: [NoteTextBox], images: [VeritasImageObject])?
    @State private var isConvertingHandwriting = false
    @State private var hasAppliedInitialCentering = false
    @State private var userHasManuallyNavigated = false

    // Native UITextView Text Box editor state & clipboard
    @State private var selectedTextBoxID: UUID?
    @State private var editingTextBoxID: UUID?
    @State private var copiedTextBoxPayload: NoteTextBox?

    // Audio playback / transcript sheet
    @State private var showAudioSheet = false
    @State private var toastMessage: String?
    @State private var toolbarDockDropTarget: ToolbarDockEdge? = nil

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
        onDismissWithDocument: @escaping (VeritasDocument) -> Void,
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
        self.onDismissWithDocument = onDismissWithDocument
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
        case .shapes: return styleState.shapeStrokeWidth
        case .pointer: return styleState.pointerWidth
        default: return styleState.penWidth
        }
    }

    private var currentRulerGeometry: ActiveRulerGeometry? {
        guard activeTool == .ruler || showRulerAlongsideTools else { return nil }
        return RulerOverlayView.edgeGeometry(
            center: rulerCenter,
            angleDegrees: rulerAngleDegrees,
            viewport: viewport,
            containerSize: containerSize
        )
    }

    @State private var showRulerPersistent = false
    private var showRulerAlongsideTools: Bool { showRulerPersistent }

    private var shiftedLassoRect: RectD? {
        guard hasLassoSelection, lassoSelectionRect.width > 0, lassoSelectionRect.height > 0 else { return nil }
        return RectD(
            x: lassoSelectionRect.x + lassoDragTranslationCanvas.x,
            y: lassoSelectionRect.y + lassoDragTranslationCanvas.y,
            width: lassoSelectionRect.width,
            height: lassoSelectionRect.height
        )
    }

    private var shiftedLassoPolygon: [Vec2] {
        guard hasLassoSelection, lassoSelectionPolygon.count >= 3 else { return [] }
        return lassoSelectionPolygon.map { $0 + lassoDragTranslationCanvas }
    }

    public var body: some View {
        HStack(spacing: 2) {
            primaryEditorCanvas
            if let secondaryBinding = secondaryDocumentBinding {
                Divider().overlay(palette.accentBlue)
                SecondarySplitPaneView(
                    document: secondaryBinding,
                    palette: palette,
                    contentMatchesTheme: settings.contentMatchesTheme,
                    assetDirectory: store.assetDirectory(for: secondaryBinding.wrappedValue.id),
                    onSwapWithPrimary: {
                        guard let currentSec = secondaryDocument else { return }
                        let currentPri = document
                        onSaveDocument(currentPri)
                        try? store.saveDocument(currentSec)
                        document = currentSec
                        secondaryDocument = currentPri
                        spatialIndex.rebuild(from: document.strokes)
                        ocrIndexer.indexEntireDocument(document)
                        showToast("Swapped split panes")
                    },
                    onClose: {
                        try? store.saveDocument(secondaryBinding.wrappedValue)
                        secondaryDocument = nil
                    }
                )
            }
        }
        .background(palette.libraryBackground.ignoresSafeArea())
        .preferredColorScheme(palette.isDark ? .dark : .light)
        .statusBarHidden(!settings.showStatusBarInEditor)
        .onAppear {
            didExplicitlyDismiss = false
            UIApplication.shared.isIdleTimerDisabled = settings.keepScreenAwake
            spatialIndex.rebuild(from: document.strokes)
            syncDefaultColorsToThemeIfNeeded()
            let pdfPageCount = document.pages.filter { $0.pdfAssetFilename != nil }.count
            AppLogManager.shared.log(
                .info,
                category: "NOTE",
                "Opened note '\(document.title)' (pages=\(document.pages.count), pdfPages=\(pdfPageCount), strokes=\(document.strokes.count), shapes=\(document.shapes.count))"
            )
            if pdfPageCount > 0 {
                ocrIndexer.indexEntireDocument(document)
            }
            if let jump = initialSearchJump {
                jumpToPage(index: jump.pageIndex)
                highlightedHitRect = jump
            }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            if !didExplicitlyDismiss {
                onSaveDocument(document)
                ocrIndexer.indexEntireDocument(document)
            }
        }
        .onChange(of: document.id) { _, _ in
            undoStack.removeAll()
            redoStack.removeAll()
            selectedShapeID = nil
            editingShapeLabelID = nil
            liveShapeTransform = nil
            selectedTextBoxID = nil
            editingTextBoxID = nil
            clearLassoSelection()
            spatialIndex.rebuild(from: document.strokes)
            hasAppliedInitialCentering = false
            userHasManuallyNavigated = false
            centerDocumentInViewport(size: containerSize)
            hasAppliedInitialCentering = true
        }
        .onChange(of: showRulerPersistent) { _, shown in
            if shown {
                rulerCenter = CGPoint(x: containerSize.width * 0.5, y: containerSize.height * 0.5)
            }
        }
        .onChange(of: activeTool) { _, newTool in
            if [.pen, .fountain, .pencil, .calligraphy, .highlighter].contains(newTool) {
                previousInkTool = newTool
            }
            if newTool != .shapes {
                selectedShapeID = nil
                editingShapeLabelID = nil
                liveShapeTransform = nil
            }
            if newTool != .textBox {
                editingTextBoxID = nil
                selectedTextBoxID = nil
            }
            if newTool != .lasso {
                clearLassoSelection()
            }
            if newTool != .lasso && newTool != .shapes {
                selectedImageID = nil
            }
        }
        .confirmationDialog("Insert into Note", isPresented: $showInsertActionDialog, titleVisibility: .visible) {
            Button("Import PDF Document") {
                showPDFImportPicker = true
            }
            Button("Choose Photo from Library") {
                showPhotoPicker = true
            }
            Button("Insert Image File") {
                showImageFilePicker = true
            }
            #if canImport(VisionKit) && !targetEnvironment(macCatalyst)
            if VNDocumentCameraViewController.isSupported {
                Button("Scan Document (Camera)") {
                    showDocumentScanner = true
                }
            }
            #endif
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: $showPaperTemplateSheet) {
            PaperTemplateConfigSheet(document: $document, palette: palette)
        }
        .sheet(isPresented: $showAudioSheet) {
            AudioRecordingsSheet(
                document: $document,
                assetDirectory: assetDirectory,
                audioManager: audioManager,
                palette: palette,
                onSave: {
                    document.modifiedAt = Date()
                    onSaveDocument(document)
                }
            )
        }
        .sheet(isPresented: $showPDFImportPicker) {
            PDFImportDocumentPicker { url in
                importPDFIntoCurrentNote(url: url)
            }
        }
        .sheet(isPresented: $showPhotoPicker) {
            PhotoLibraryPickerView { images in
                for img in images {
                    insertImageIntoCurrentNote(img)
                }
            }
        }
        .sheet(isPresented: $showImageFilePicker) {
            ImageFileDocumentPicker { url in
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url), let img = UIImage(data: data) {
                    insertImageIntoCurrentNote(img)
                }
            }
        }
        #if canImport(VisionKit) && !targetEnvironment(macCatalyst)
        .sheet(isPresented: $showDocumentScanner) {
            DocumentCameraScannerView { scannedImages in
                for img in scannedImages {
                    insertImageIntoCurrentNote(img)
                }
            }
        }
        #endif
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
        GeometryReader { geo in
            ZStack {
                // 1. Opaque Paper Sheet Backing (BELOW PDFs so PDF pages are NEVER buried!)
                PaperBackgroundFillLayer(
                    document: document,
                    palette: palette,
                    viewport: viewport
                )

                // 2. Imported PDF Vector Pages (VISIBLE above Paper Backing, below Ink & Annotations)
                PDFBackgroundCanvasLayer(
                    document: document,
                    viewport: viewport,
                    assetDirectory: assetDirectory
                )

                // 3. Pattern dots/lines/grid + Embedded Images + Geometric Shapes (+ center labels) + Tileable Tape Strips + Search Highlights
                PaperCanvasUnderlayView(
                    document: document,
                    palette: palette,
                    viewport: viewport,
                    contentMatchesTheme: settings.contentMatchesTheme,
                    highlightedHitRect: highlightedHitRect,
                    assetDirectory: assetDirectory,
                    liveShapeOverride: liveShapeTransform
                )

                // 4. 240Hz Raw UIKit Touch + Metal Vector Ink Layer (Pencil-safe direct gestures & straight-edge snap)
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
                    activeShapeKind: styleState.activeShapeKind,
                    activeShapeHasStroke: styleState.shapeHasStroke,
                    activeShapeFillColor: styleState.shapeFillColor,
                    activeTapeColor: styleState.tapeColor,
                    activeTapeThickness: styleState.tapeThickness,
                    activePointerColor: styleState.pointerColor,
                    activePointerHasTail: styleState.pointerHasTail,
                    lassoBoxMode: styleState.lassoBoxMode,
                    lassoCombineModeIsReplace: lassoCombineMode == .replace,
                    lassoSelectionRect: shiftedLassoRect,
                    lassoSelectionPolygon: shiftedLassoPolygon,
                    selectedStrokeIDs: Set(lassoSelectedStrokeIDs),
                    selectedStrokeTranslation: lassoDragTranslationCanvas,
                    existingTapes: document.tapes,
                    layoutMode: document.layoutMode,
                    basePageWidth: document.pages.first?.width ?? document.paperSize.pointSize.width,
                    activeRulerGeometry: currentRulerGeometry,
                    calibrationPreset: calibrationPreset,
                    settings: settings,
                    palette: palette,
                    audioPlaybackHighlightTime: audioManager.isPlaying ? audioManager.currentTimeSeconds : nil,
                    activeAudioTimeProvider: { audioManager.activeSyncTimestamp },
                    pageIndexForPoint: { pageIndex(at: $0) },
                    pageBoundsForPoint: document.layoutMode == .whiteboard ? nil : { pageBounds(at: $0) },
                    onViewportChange: { newViewport in
                        userHasManuallyNavigated = true
                        viewport = clampedViewport(newViewport, containerWidth: geo.size.width)
                    },
                    onCommitStroke: { stroke in
                        pushUndoSnapshot()
                        hideNewNoteQuickBar = true
                        document.strokes.append(stroke)
                        appendPageIfTouchedLastPage(pageIndex: stroke.pageIndex)
                        document.modifiedAt = Date()
                        spatialIndex.insert(stroke)
                        scheduleOCRAndSave(pageIndex: stroke.pageIndex)
                    },
                    onHoldShapeSnap: { rawStroke in
                        handleHoldShapeSnap(rawStroke: rawStroke)
                    },
                    onCreateInteractiveShape: { kind, rect in
                        pushUndoSnapshot()
                        hideNewNoteQuickBar = true
                        let pIdx = pageIndex(at: Vec2(rect.x, rect.y))
                        let shape = ShapeObject(
                            kind: kind,
                            rect: rect,
                            strokeColor: styleState.penColor,
                            fillColor: styleState.shapeFillColor,
                            strokeWidth: styleState.shapeHasStroke ? styleState.shapeStrokeWidth : 0.0,
                            dashPattern: styleState.dashPattern,
                            pageIndex: pIdx,
                            polygonSides: kind == .hexagon ? 6 : nil
                        )
                        document.shapes.append(shape)
                        appendPageIfTouchedLastPage(pageIndex: pIdx)
                        document.modifiedAt = Date()
                        selectedShapeID = shape.id
                        AppLogManager.shared.log(.info, category: "SHAPE", "Created interactive shape \(kind.rawValue) on page \(shape.pageIndex + 1)")
                        onSaveDocument(document)
                    },
                    onBeginEraseGesture: {
                        hasPushedUndoInEraseGesture = false
                        didEraseMutateDocument = false
                    },
                    onEraseWhole: { ids in
                        if !hasPushedUndoInEraseGesture {
                            pushUndoSnapshot()
                            hasPushedUndoInEraseGesture = true
                        }
                        let idSet = Set(ids)
                        document.strokes.removeAll { idSet.contains($0.id) }
                        for id in ids { spatialIndex.remove(id: id) }
                        didEraseMutateDocument = true
                    },
                    onPartialErase: { removedIDs, replacements in
                        if !hasPushedUndoInEraseGesture {
                            pushUndoSnapshot()
                            hasPushedUndoInEraseGesture = true
                        }
                        let removedSet = Set(removedIDs)
                        document.strokes.removeAll { removedSet.contains($0.id) }
                        for id in removedIDs { spatialIndex.remove(id: id) }
                        for rep in replacements {
                            document.strokes.append(rep)
                            spatialIndex.insert(rep)
                        }
                        didEraseMutateDocument = true
                    },
                    onEraseShapesAndTapes: { a, b, radius in
                        eraseShapesAndTapes(from: a, to: b, radius: radius)
                    },
                    onEndEraseGesture: {
                        if didEraseMutateDocument {
                            document.modifiedAt = Date()
                            scheduleOCRAndSave(pageIndex: currentPageIndex)
                            didEraseMutateDocument = false
                        }
                        hasPushedUndoInEraseGesture = false
                    },
                    onCompleteLasso: { polygon, selectedStrokeIDs in
                        handleLassoCompleted(polygon: polygon, strokeIDs: selectedStrokeIDs)
                    },
                    onUpdateLassoDrag: { translation, ended in
                        if ended {
                            lassoDragTranslationCanvas = translation
                            commitLassoTranslation()
                        } else {
                            lassoDragTranslationCanvas = translation
                        }
                    },
                    onClearLassoSelection: {
                        clearLassoSelection()
                    },
                    onTapStrokeAudio: { offsetSeconds in
                        playFirstAudioTrack(seekTo: offsetSeconds)
                    },
                    onCreateTapeStrip: { points in
                        guard let first = points.first, let last = points.last, points.count >= 2 else { return }
                        pushUndoSnapshot()
                        hideNewNoteQuickBar = true
                        let pIdx = pageIndex(at: first)
                        let tape = TapeStrip(
                            start: first,
                            end: last,
                            points: points,
                            thickness: styleState.tapeThickness,
                            color: styleState.tapeColor,
                            pattern: styleState.tapePattern,
                            isRevealed: false,
                            pageIndex: pIdx
                        )
                        document.tapes.append(tape)
                        appendPageIfTouchedLastPage(pageIndex: pIdx)
                        document.modifiedAt = Date()
                        onSaveDocument(document)
                    },
                    onTapTapeStrip: { tapeID in
                        if let idx = document.tapes.firstIndex(where: { $0.id == tapeID }) {
                            document.tapes[idx].isRevealed.toggle()
                            document.modifiedAt = Date()
                            onSaveDocument(document)
                        }
                    },
                    onTapTextCanvas: { canvasPt in
                        handleTapTextCanvas(at: canvasPt)
                    },
                    onTapFillShape: { canvasPoint in
                        fillClosedShapeOrStroke(at: canvasPoint)
                    },
                    onTwoFingerUndo: { performUndo() },
                    onThreeFingerRedo: { performRedo() },
                    onPencilDoubleTap: { togglePencilEraser() },
                    onMultiNoteSwitcher: {
                        withAnimation(.spring(response: 0.28)) { showNoteSwitcher = true }
                    },
                    viewportExternal: viewport
                )

                // 5. Interactive Overlays (Shapes drag/resize/center-text + Lasso move box + Tape tap-to-reveal + Native UITextView Type Tool)
                interactiveOverlaysLayer

                // 6. Full-Viewport Compass Ruler Overlay (`Tools.mp4` 0:29–1:05)
                if showRulerAlongsideTools {
                    RulerOverlayView(
                        isPresented: Binding(
                            get: { showRulerAlongsideTools },
                            set: { show in
                                showRulerPersistent = show
                                if !show && activeTool == .ruler {
                                    activeTool = previousInkTool
                                }
                            }
                        ),
                        center: $rulerCenter,
                        angleDegrees: $rulerAngleDegrees,
                        unit: $rulerUnit,
                        viewport: viewport,
                        containerSize: geo.size,
                        palette: palette
                    )
                }

                // 7. Dockable 4-Edge Toolbar, Top Controls, Zoom Pill, Search, Text Bar & Drawers
                editorChromeLayer(containerSize: geo.size)

                // 8. Live Ink Calibration HUD overlay for Split View tuning
                if showCalibrationHUD {
                    InkCalibrationHUD(preset: $calibrationPreset, isPresented: $showCalibrationHUD)
                        .zIndex(50)
                }

                // 9. Transient Toast Notification
                if let toastMessage {
                    VStack {
                        Spacer()
                        Text(toastMessage)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(.ultraThickMaterial, in: Capsule())
                            .shadow(radius: 6)
                            .padding(.bottom, 76)
                    }
                    .transition(.opacity)
                    .allowsHitTesting(false)
                }
            }
            .coordinateSpace(name: "EditorCanvasSpace")
            .onAppear {
                containerSize = geo.size
                rulerCenter = CGPoint(x: geo.size.width * 0.5, y: geo.size.height * 0.5)
                if !hasAppliedInitialCentering && geo.size.width > 120 && geo.size.height > 120 {
                    centerDocumentInViewport(size: geo.size)
                    hasAppliedInitialCentering = true
                }
            }
            .onChange(of: geo.size) { _, newSize in
                containerSize = newSize
                if newSize.width > 120 && newSize.height > 120 {
                    if !userHasManuallyNavigated {
                        centerDocumentInViewport(size: newSize)
                        hasAppliedInitialCentering = true
                    } else {
                        viewport = clampedViewport(viewport, containerWidth: newSize.width)
                    }
                }
            }
        }
    }

    // MARK: - Interactive Overlays: Shapes (No-Vibration), Lasso Move, Word-Style Type Tool

    private var interactiveOverlaysLayer: some View {
        let lassoShiftedShapes = Set(lassoSelectedShapeIDs)
        let lassoShiftedBoxes = Set(lassoSelectedTextBoxIDs)

        return ZStack(alignment: .topLeading) {
            // A. Interactive Shapes (Zero-Lag liveShapeTransform drag/resize/rotate -> commits once on .onEnded)
            if activeTool == .shapes || activeTool == .lasso || selectedShapeID != nil || editingShapeLabelID != nil {
                ForEach($document.shapes) { $shape in
                    if shape.kind != .connector {
                        let isLassoMoving = lassoShiftedShapes.contains(shape.id) && !shape.isLocked
                        let dxCanvas = isLassoMoving ? lassoDragTranslationCanvas.x : 0
                        let dyCanvas = isLassoMoving ? lassoDragTranslationCanvas.y : 0
                        let liveOv = (liveShapeTransform?.id == shape.id) ? liveShapeTransform : nil
                        let activeRect = liveOv?.rect ?? shape.rect
                        let activeRot = liveOv?.rotation ?? shape.rotation
                        let tl = viewport.canvasToView(Vec2(activeRect.x + dxCanvas, activeRect.y + dyCanvas))
                        let w = max(24, CGFloat(activeRect.width) * viewport.zoom)
                        let h = max(24, CGFloat(activeRect.height) * viewport.zoom)
                        let isSel = (selectedShapeID == shape.id)
                        let isEditingLabel = (editingShapeLabelID == shape.id)

                        ZStack {
                            // Hit target covers entire interior EVEN with No Fill
                            Color.white.opacity(0.001)
                                .contentShape(Rectangle())
                                .gesture(
                                    DragGesture(minimumDistance: 4, coordinateSpace: .named("EditorCanvasSpace"))
                                        .onChanged { value in
                                            guard (activeTool == .shapes || selectedShapeID == shape.id), !shape.isLocked else { return }
                                            selectedShapeID = shape.id
                                            selectedTextBoxID = nil
                                            if shapeDragStartRect == nil {
                                                pushUndoSnapshot()
                                                shapeDragStartRect = shape.rect
                                            }
                                            if let base = shapeDragStartRect {
                                                let moved = RectD(
                                                    x: base.x + Double(value.translation.width / viewport.zoom),
                                                    y: base.y + Double(value.translation.height / viewport.zoom),
                                                    width: base.width,
                                                    height: base.height
                                                )
                                                liveShapeTransform = (shape.id, moved, shape.rotation)
                                            }
                                        }
                                        .onEnded { _ in
                                            if let fin = liveShapeTransform, fin.id == shape.id {
                                                shape.rect = fin.rect
                                            }
                                            shapeDragStartRect = nil
                                            liveShapeTransform = nil
                                            document.modifiedAt = Date()
                                            onSaveDocument(document)
                                        }
                                )
                                .onTapGesture(count: 2) {
                                    selectedShapeID = shape.id
                                    selectedTextBoxID = nil
                                    editingShapeLabelID = shape.id
                                }
                                .onTapGesture {
                                    if editingShapeLabelID != nil && editingShapeLabelID != shape.id {
                                        editingShapeLabelID = nil
                                        onSaveDocument(document)
                                    }
                                    selectedTextBoxID = nil
                                    selectedShapeID = shape.id
                                }

                            if isEditingLabel {
                                let fillContrast: ColorRGBA = {
                                    if let fill = shape.fillColor {
                                        let lum = 0.2126 * fill.r + 0.7152 * fill.g + 0.0722 * fill.b
                                        return lum > 0.52 ? .black : .white
                                    }
                                    return (palette.isDark && settings.contentMatchesTheme) ? .white : .black
                                }()
                                RichTextBoxHostView(
                                    text: Binding(
                                        get: { shape.labelText ?? "" },
                                        set: { shape.labelText = $0 }
                                    ),
                                    fontFamily: $document.defaultFontFamily,
                                    fontSize: .constant(14.0),
                                    isBold: .constant(false),
                                    isItalic: .constant(false),
                                    isUnderline: .constant(false),
                                    textAlignmentRaw: .constant(1),
                                    isRTL: .constant(false),
                                    narrowMargins: .constant(true),
                                    color: .constant(fillContrast),
                                    isEditing: true,
                                    isCentered: true,
                                    zoom: viewport.zoom,
                                    canvasWidth: max(60, activeRect.width - 12),
                                    displayTextColor: fillContrast,
                                    onCommit: {
                                        document.modifiedAt = Date()
                                        onSaveDocument(document)
                                    },
                                    onEndEditing: {
                                        if editingShapeLabelID == shape.id {
                                            editingShapeLabelID = nil
                                        }
                                        document.modifiedAt = Date()
                                        onSaveDocument(document)
                                    }
                                )
                                .frame(width: max(36, w - 16), height: max(24, h - 16))
                                .clipped()
                            } else if isSel && (shape.labelText ?? "").isEmpty {
                                Text("Add text")
                                    .font(.system(size: max(10, 13 * viewport.zoom)))
                                    .foregroundStyle(palette.secondaryText)
                                    .onTapGesture {
                                        editingShapeLabelID = shape.id
                                    }
                            }

                            if isSel {
                                Rectangle()
                                    .stroke(shape.isLocked ? Color.orange : palette.accentBlue, lineWidth: 1.6)
                                    .allowsHitTesting(false)

                                if shape.isLocked {
                                    Image(systemName: "lock.fill")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundStyle(.white)
                                        .padding(5)
                                        .background(Color.orange, in: Circle())
                                        .position(x: w - 6, y: 6)
                                        .allowsHitTesting(false)
                                } else {
                                    shapeResizeHandles(shape: $shape, width: w, height: h)
                                    shapeRotateKnob(shape: $shape, width: w, height: h, centerScreen: CGPoint(x: tl.x + w * 0.5, y: tl.y + h * 0.5))
                                }
                            }
                        }
                        .rotationEffect(.radians(activeRot))
                        .frame(width: w, height: h)
                        .position(x: tl.x + w * 0.5, y: tl.y + h * 0.5)
                    }
                }
            }

            // B. Word-Style Continuous Type Blocks + Floating Selection Border (`23-27-33_1.mp4`)
            ForEach($document.textBoxes) { $box in
                let isLassoMoving = lassoShiftedBoxes.contains(box.id) && !box.isLocked
                let dxCanvas = isLassoMoving ? lassoDragTranslationCanvas.x : 0
                let dyCanvas = isLassoMoving ? lassoDragTranslationCanvas.y : 0
                let tl = viewport.canvasToView(Vec2(box.rect.x + dxCanvas, box.rect.y + dyCanvas))
                let w = max(140, CGFloat(box.rect.width) * viewport.zoom)
                let h = max(36, CGFloat(box.rect.height) * viewport.zoom)
                let isEditing = (editingTextBoxID == box.id)
                let isSelectedBox = (selectedTextBoxID == box.id)
                let displayCol = (palette.isDark && settings.contentMatchesTheme)
                    ? box.color.invertedForDarkPaper()
                    : box.color

                ZStack(alignment: .topLeading) {
                    if box.cornerRadius > 0.5 {
                        RoundedRectangle(cornerRadius: CGFloat(box.cornerRadius) * viewport.zoom, style: .continuous)
                            .fill(palette.isDark ? Color.white.opacity(0.06) : Color.black.opacity(0.035))
                            .overlay(
                                RoundedRectangle(cornerRadius: CGFloat(box.cornerRadius) * viewport.zoom, style: .continuous)
                                    .stroke(palette.cardBorder, lineWidth: 1)
                            )
                            .allowsHitTesting(false)
                    }

                    RichTextBoxHostView(
                        text: $box.text,
                        fontFamily: $box.fontFamily,
                        fontSize: $box.fontSize,
                        isBold: $box.isBold,
                        isItalic: $box.isItalic,
                        isUnderline: $box.isUnderline,
                        textAlignmentRaw: $box.textAlignmentRaw,
                        isRTL: $box.isRTL,
                        narrowMargins: $box.narrowMargins,
                        color: $box.color,
                        isEditing: isEditing,
                        isCentered: false,
                        zoom: viewport.zoom,
                        canvasWidth: box.rect.width,
                        displayTextColor: displayCol,
                        onMeasuredCanvasHeight: { measuredH in
                            if abs(box.rect.height - measuredH) > 4.0 {
                                box.rect.height = measuredH
                            }
                        },
                        onCommit: {
                            document.modifiedAt = Date()
                            onSaveDocument(document)
                        },
                        onEndEditing: {
                            if editingTextBoxID == box.id {
                                editingTextBoxID = nil
                                if box.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    document.textBoxes.removeAll { $0.id == box.id }
                                    if selectedTextBoxID == box.id { selectedTextBoxID = nil }
                                } else {
                                    scheduleOCRAndSave(pageIndex: box.pageIndex)
                                }
                            }
                        }
                    )

                    if isSelectedBox && !isEditing {
                        RoundedRectangle(cornerRadius: max(4, CGFloat(box.cornerRadius) * viewport.zoom), style: .continuous)
                            .stroke(box.isLocked ? Color.orange : palette.accentBlue, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
                            .allowsHitTesting(false)

                        if box.isLocked {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(4)
                                .background(Color.orange, in: Circle())
                                .position(x: w - 6, y: 6)
                                .allowsHitTesting(false)
                        }
                    }
                }
                .frame(width: w, height: h)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 5, coordinateSpace: .named("EditorCanvasSpace"))
                        .onChanged { val in
                            guard activeTool == .textBox, isSelectedBox, !isEditing, !box.isLocked else { return }
                            if imageDragStartRect == nil {
                                pushUndoSnapshot()
                                imageDragStartRect = box.rect
                            }
                            if let base = imageDragStartRect {
                                box.rect.x = base.x + Double(val.translation.width / viewport.zoom)
                                box.rect.y = base.y + Double(val.translation.height / viewport.zoom)
                            }
                        }
                        .onEnded { _ in
                            if imageDragStartRect != nil {
                                imageDragStartRect = nil
                                document.modifiedAt = Date()
                                onSaveDocument(document)
                            }
                        }
                )
                .onTapGesture(count: 2) {
                    if activeTool == .textBox || isSelectedBox || isEditing {
                        selectedShapeID = nil
                        selectedTextBoxID = box.id
                        editingTextBoxID = box.id
                    }
                }
                .onTapGesture {
                    if activeTool == .textBox || isEditing {
                        selectedShapeID = nil
                        if isSelectedBox {
                            editingTextBoxID = box.id
                        } else {
                            selectedTextBoxID = box.id
                        }
                    }
                }
                .allowsHitTesting(activeTool == .textBox || isEditing || isSelectedBox)
                .position(x: tl.x + w * 0.5, y: tl.y + h * 0.5)
            }

            // C. Lasso Visual Selection Outline (Freeform keeps true freeform contour; Box keeps clean rect)
            if let sRect = shiftedLassoRect {
                let tl = viewport.canvasToView(Vec2(sRect.x, sRect.y))
                let w = max(44, CGFloat(sRect.width) * viewport.zoom)
                let h = max(44, CGFloat(sRect.height) * viewport.zoom)

                if !styleState.lassoBoxMode && shiftedLassoPolygon.count >= 3 {
                    Path { p in
                        let vPts = shiftedLassoPolygon.map { viewport.canvasToView($0) }
                        p.move(to: vPts[0])
                        for pt in vPts.dropFirst() {
                            p.addLine(to: pt)
                        }
                        p.closeSubpath()
                    }
                    .fill(palette.accentBlue.opacity(0.06))
                    .overlay(
                        Path { p in
                            let vPts = shiftedLassoPolygon.map { viewport.canvasToView($0) }
                            p.move(to: vPts[0])
                            for pt in vPts.dropFirst() {
                                p.addLine(to: pt)
                            }
                            p.closeSubpath()
                        }
                        .stroke(palette.accentBlue, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    )
                    .allowsHitTesting(false)
                } else {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(palette.accentBlue.opacity(0.06))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(palette.accentBlue, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                        )
                        .frame(width: w, height: h)
                        .allowsHitTesting(false)
                        .position(x: tl.x + w * 0.5, y: tl.y + h * 0.5)
                }

                // Compact bounded grab handle at top-left edge so touch OR Pencil can also drag cleanly
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                        .font(.system(size: 11, weight: .bold))
                    Text("Move")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(palette.accentBlue, in: Capsule())
                .shadow(radius: 4)
                .contentShape(Capsule())
                .gesture(
                    DragGesture(minimumDistance: 2, coordinateSpace: .named("EditorCanvasSpace"))
                        .onChanged { val in
                            lassoDragTranslationCanvas = Vec2(
                                Double(val.translation.width / viewport.zoom),
                                Double(val.translation.height / viewport.zoom)
                            )
                        }
                        .onEnded { _ in
                            commitLassoTranslation()
                        }
                )
                .position(x: tl.x + 36, y: max(26, tl.y - 16))
            }

            // D. Embedded Photos & Scanned Document Images (drag & 4-corner resize when selected or manipulating media)
            ForEach($document.images) { $imgObj in
                let isLassoMoving = Set(lassoSelectedImageIDs).contains(imgObj.id)
                let dxCanvas = isLassoMoving ? lassoDragTranslationCanvas.x : 0
                let dyCanvas = isLassoMoving ? lassoDragTranslationCanvas.y : 0
                let tl = viewport.canvasToView(Vec2(imgObj.rect.x + dxCanvas, imgObj.rect.y + dyCanvas))
                let w = max(32, CGFloat(imgObj.rect.width) * viewport.zoom)
                let h = max(32, CGFloat(imgObj.rect.height) * viewport.zoom)
                let isSel = (selectedImageID == imgObj.id)

                if isSel || activeTool == .shapes || activeTool == .lasso {
                    ZStack {
                        Color.white.opacity(0.001)
                            .contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance: 4, coordinateSpace: .named("EditorCanvasSpace"))
                                    .onChanged { val in
                                        selectedImageID = imgObj.id
                                        if imageDragStartRect == nil {
                                            pushUndoSnapshot()
                                            imageDragStartRect = imgObj.rect
                                        }
                                        if let base = imageDragStartRect {
                                            imgObj.rect.x = base.x + Double(val.translation.width / viewport.zoom)
                                            imgObj.rect.y = base.y + Double(val.translation.height / viewport.zoom)
                                        }
                                    }
                                    .onEnded { _ in
                                        imageDragStartRect = nil
                                        document.modifiedAt = Date()
                                        onSaveDocument(document)
                                    }
                            )
                            .onTapGesture {
                                selectedImageID = isSel ? nil : imgObj.id
                            }

                        if isSel {
                            Rectangle()
                                .stroke(palette.accentBlue, style: StrokeStyle(lineWidth: 2, dash: [5, 3]))
                                .allowsHitTesting(false)
                            imageResizeHandles(image: $imgObj, width: w, height: h)
                        }
                    }
                    .frame(width: w, height: h)
                    .position(x: tl.x + w * 0.5, y: tl.y + h * 0.5)
                }
            }
        }
    }

    @ViewBuilder
    private func imageResizeHandles(image: Binding<VeritasImageObject>, width: CGFloat, height: CGFloat) -> some View {
        let corners: [(CGFloat, CGFloat, Bool, Bool)] = [
            (0, 0, true, true),
            (1, 0, false, true),
            (0, 1, true, false),
            (1, 1, false, false)
        ]
        ForEach(0..<corners.count, id: \.self) { i in
            let spec = corners[i]
            Circle()
                .fill(Color.white)
                .overlay(Circle().stroke(palette.accentBlue, lineWidth: 2))
                .frame(width: 14, height: 14)
                .contentShape(Circle().inset(by: -10))
                .gesture(
                    DragGesture(minimumDistance: 2, coordinateSpace: .named("EditorCanvasSpace"))
                        .onChanged { val in
                            if imageDragStartRect == nil {
                                pushUndoSnapshot()
                                imageDragStartRect = image.wrappedValue.rect
                            }
                            guard let base = imageDragStartRect else { return }
                            let dx = Double(val.translation.width / viewport.zoom)
                            let dy = Double(val.translation.height / viewport.zoom)
                            var nx = base.x
                            var ny = base.y
                            var nw = base.width
                            var nh = base.height
                            if spec.2 {
                                let shift = min(dx, base.width - 36)
                                nx += shift
                                nw -= shift
                            } else {
                                nw = max(36, base.width + dx)
                            }
                            if spec.3 {
                                let shift = min(dy, base.height - 36)
                                ny += shift
                                nh -= shift
                            } else {
                                nh = max(36, base.height + dy)
                            }
                            image.wrappedValue.rect = RectD(x: nx, y: ny, width: nw, height: nh)
                        }
                        .onEnded { _ in
                            imageDragStartRect = nil
                            document.modifiedAt = Date()
                            onSaveDocument(document)
                        }
                )
                .position(x: spec.0 * width, y: spec.1 * height)
        }
    }

    @ViewBuilder
    private func shapeResizeHandles(shape: Binding<ShapeObject>, width: CGFloat, height: CGFloat) -> some View {
        let handleOffsets: [(CGFloat, CGFloat, Bool, Bool, Bool, Bool)] = [
            // (nx, ny, movesMinX, movesMinY, movesMaxX, movesMaxY)
            (0, 0, true, true, false, false),
            (0.5, 0, false, true, false, false),
            (1, 0, false, true, true, false),
            (0, 0.5, true, false, false, false),
            (1, 0.5, false, false, true, false),
            (0, 1, true, false, false, true),
            (0.5, 1, false, false, false, true),
            (1, 1, false, false, true, true)
        ]

        ForEach(0..<handleOffsets.count, id: \.self) { i in
            let spec = handleOffsets[i]
            Circle()
                .fill(Color.white)
                .overlay(Circle().stroke(palette.accentBlue, lineWidth: 2))
                .frame(width: 12, height: 12)
                .contentShape(Circle().inset(by: -10))
                .gesture(
                    DragGesture(minimumDistance: 2, coordinateSpace: .named("EditorCanvasSpace"))
                        .onChanged { val in
                            if shapeDragStartRect == nil {
                                pushUndoSnapshot()
                                shapeDragStartRect = shape.wrappedValue.rect
                            }
                            guard let base = shapeDragStartRect else { return }
                            let dx = Double(val.translation.width / viewport.zoom)
                            let dy = Double(val.translation.height / viewport.zoom)
                            var newX = base.x
                            var newY = base.y
                            var newW = base.width
                            var newH = base.height
                            if spec.2 { let d = min(dx, base.width - 20); newX += d; newW -= d }
                            if spec.3 { let d = min(dy, base.height - 20); newY += d; newH -= d }
                            if spec.4 { newW = max(20, base.width + dx) }
                            if spec.5 { newH = max(20, base.height + dy) }
                            let nextRect = RectD(x: newX, y: newY, width: newW, height: newH)
                            liveShapeTransform = (shape.wrappedValue.id, nextRect, shape.wrappedValue.rotation)
                        }
                        .onEnded { _ in
                            if let fin = liveShapeTransform, fin.id == shape.wrappedValue.id {
                                shape.wrappedValue.rect = fin.rect
                            }
                            shapeDragStartRect = nil
                            liveShapeTransform = nil
                            document.modifiedAt = Date()
                            onSaveDocument(document)
                        }
                )
                .position(x: spec.0 * width, y: spec.1 * height)
        }
    }

    @ViewBuilder
    private func shapeRotateKnob(shape: Binding<ShapeObject>, width: CGFloat, height: CGFloat, centerScreen: CGPoint) -> some View {
        ZStack {
            Rectangle()
                .fill(palette.accentBlue.opacity(0.65))
                .frame(width: 1.5, height: 18)
                .position(x: width * 0.5, y: height + 9)
                .allowsHitTesting(false)

            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(palette.accentBlue)
                .frame(width: 24, height: 24)
                .background(Color.white, in: Circle())
                .overlay(Circle().stroke(palette.accentBlue, lineWidth: 1.8))
                .shadow(radius: 3)
                .contentShape(Circle().inset(by: -10))
                .gesture(
                    DragGesture(minimumDistance: 2, coordinateSpace: .named("EditorCanvasSpace"))
                        .onChanged { val in
                            if shapeRotateStartAngle == nil {
                                pushUndoSnapshot()
                                shapeRotateStartAngle = shape.wrappedValue.rotation
                            }
                            let dx = val.location.x - centerScreen.x
                            let dy = val.location.y - centerScreen.y
                            var rawAngle = atan2(dy, dx) - (.pi * 0.5)
                            // Snap lightly near 0/45/90 deg increments
                            let step = Double.pi / 4.0
                            let snapped = (rawAngle / step).rounded() * step
                            if abs(rawAngle - snapped) < 0.055 { rawAngle = snapped }
                            let baseRect = (liveShapeTransform?.id == shape.wrappedValue.id) ? liveShapeTransform!.rect : shape.wrappedValue.rect
                            liveShapeTransform = (shape.wrappedValue.id, baseRect, rawAngle)
                        }
                        .onEnded { _ in
                            if let fin = liveShapeTransform, fin.id == shape.wrappedValue.id {
                                shape.wrappedValue.rotation = fin.rotation
                            }
                            shapeRotateStartAngle = nil
                            liveShapeTransform = nil
                            document.modifiedAt = Date()
                            onSaveDocument(document)
                        }
                )
                .position(x: width * 0.5, y: height + 26)
        }
    }

    // MARK: - Top / Bottom / Left / Right Floating Toolbar & Chrome

    private func editorChromeLayer(containerSize: CGSize) -> some View {
        let isEditingRichText = (editingTextBoxID != nil || editingShapeLabelID != nil)
        let isBottomDockOverlapZoom = (settings.toolbarDock == .bottom && containerSize.width < 840)

        return ZStack {
            // 4 Translucent Edge Drop Zones shown while dragging the dockable toolbar
            if let dropTarget = toolbarDockDropTarget {
                toolbarDockDropZonesOverlay(highlighted: dropTarget)
                    .allowsHitTesting(false)
                    .zIndex(5)
            }

            VStack(spacing: 8) {
                // Top Row: Back + Switcher | Optional Top Toolbar | Undo/Redo/Share/More
                HStack(alignment: .top, spacing: 12) {
                    HStack(spacing: 6) {
                        Button {
                            didExplicitlyDismiss = true
                            onSaveDocument(document)
                            onDismissWithDocument(document)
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
                                .frame(width: 38, height: 38)
                                .background(palette.pillBackground, in: Circle())
                                .overlay(Circle().stroke(palette.pillBorder, lineWidth: 1))
                        }
                    }

                    Spacer(minLength: 4)

                    if settings.toolbarDock == .top {
                        floatingToolbar(containerSize: containerSize)
                    }

                    Spacer(minLength: 4)

                    // Undo | Redo | Share | More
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

                        Menu {
                            Button { exportVectorPDFToShareSheet() } label: {
                                Label("Export Vector PDF", systemImage: "doc.richtext")
                            }
                            Button { exportVeritasNoteToShareSheet() } label: {
                                Label("Export Veritas Note (.veritas)", systemImage: "archivebox")
                            }
                        } label: {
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

                if showInNoteSearch {
                    inNoteSearchPanel.padding(.horizontal, 24)
                }

                if audioManager.isRecording || !document.audioTracks.isEmpty {
                    audioBarPill
                }

                Spacer()

                // Contextual action bars (Image / Shape / Text Box / Lasso / Empty Note Quick Setup)
                if let imgSelID = selectedImageID, let imIdx = document.images.firstIndex(where: { $0.id == imgSelID }) {
                    imageSelectedActionPill(imageIndex: imIdx)
                } else if let selID = selectedShapeID, let sIdx = document.shapes.firstIndex(where: { $0.id == selID }), editingShapeLabelID == nil {
                    shapeSelectedActionPill(shapeIndex: sIdx)
                } else if let boxSelID = selectedTextBoxID, let bIdx = document.textBoxes.firstIndex(where: { $0.id == boxSelID }), editingTextBoxID == nil {
                    textBoxSelectedActionPill(boxIndex: bIdx)
                } else if hasLassoSelection {
                    lassoActionPill
                } else if shouldShowNewNoteQuickBar {
                    newNoteQuickBar
                }

                // Single-row flush bottom baseline (`floatingToolbar` sits right at the bottom edge with zero dead space; `zoomPillControl` tucks into bottom-right)
                ZStack(alignment: .bottom) {
                    HStack {
                        if document.layoutMode == .singlePage {
                            HStack(spacing: 8) {
                                Button {
                                    jumpToPage(index: max(0, currentPageIndex - 1))
                                } label: {
                                    Image(systemName: "chevron.left").frame(width: 28, height: 28)
                                }
                                .disabled(currentPageIndex <= 0)

                                Text("Page \(currentPageIndex + 1) of \(document.pages.count)")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(palette.primaryText)

                                Button {
                                    jumpToPage(index: min(document.pages.count - 1, currentPageIndex + 1))
                                } label: {
                                    Image(systemName: "chevron.right").frame(width: 28, height: 28)
                                }
                                .disabled(currentPageIndex >= document.pages.count - 1)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(palette.pillBackground, in: Capsule())
                            .overlay(Capsule().stroke(palette.pillBorder, lineWidth: 1))
                        }

                        Spacer()
                        zoomPillControl
                            .padding(.bottom, isBottomDockOverlapZoom ? 104 : 0)
                    }
                    .padding(.horizontal, 16)

                    if settings.toolbarDock == .bottom {
                        floatingToolbar(containerSize: containerSize)
                    }
                }
                .padding(.bottom, isEditingRichText ? 6 : 8)

                // Full-width Notability Bottom Text Formatting Bar (shows when typing in Type mode or inside Shapes!)
                if let editID = editingTextBoxID, let bIdx = document.textBoxes.firstIndex(where: { $0.id == editID }) {
                    fullWidthTextFormattingBar(boxIndex: bIdx)
                } else if let shapeEditID = editingShapeLabelID, let sIdx = document.shapes.firstIndex(where: { $0.id == shapeEditID }) {
                    shapeTextFormattingBar(shapeIndex: sIdx)
                }
            }

            // Left / Right Docked Toolbars constrained cleanly between top navigation controls and bottom zoom pill
            if settings.toolbarDock == .left {
                HStack {
                    floatingToolbar(containerSize: containerSize)
                        .padding(.leading, 12)
                        .padding(.top, 64)
                        .padding(.bottom, 54)
                    Spacer()
                }
            } else if settings.toolbarDock == .right {
                HStack {
                    Spacer()
                    floatingToolbar(containerSize: containerSize)
                        .padding(.trailing, 12)
                        .padding(.top, 64)
                        .padding(.bottom, 54)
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
                        onCloseSecondary: { secondaryDocument = nil },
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
                        onSelectPage: { idx in jumpToPage(index: idx) }
                    )
                }
                .transition(.move(edge: .trailing))
                .zIndex(40)
            }
        }
    }

    @ViewBuilder
    private func toolbarDockDropZonesOverlay(highlighted: ToolbarDockEdge) -> some View {
        ZStack {
            VStack {
                dockDropZoneCapsule(edge: .top, highlighted: highlighted == .top)
                    .frame(width: 340, height: 42)
                    .padding(.top, 14)
                Spacer()
                dockDropZoneCapsule(edge: .bottom, highlighted: highlighted == .bottom)
                    .frame(width: 340, height: 42)
                    .padding(.bottom, 14)
            }
            HStack {
                dockDropZoneCapsule(edge: .left, highlighted: highlighted == .left)
                    .frame(width: 46, height: 320)
                    .padding(.leading, 14)
                Spacer()
                dockDropZoneCapsule(edge: .right, highlighted: highlighted == .right)
                    .frame(width: 46, height: 320)
                    .padding(.trailing, 14)
            }
        }
    }

    private func dockDropZoneCapsule(edge: ToolbarDockEdge, highlighted: Bool) -> some View {
        RoundedRectangle(cornerRadius: 20, style: .continuous)
            .fill(highlighted ? palette.accentBlue.opacity(0.28) : palette.pillBackground.opacity(0.45))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(
                        highlighted ? palette.accentBlue : palette.pillBorder.opacity(0.7),
                        style: StrokeStyle(lineWidth: highlighted ? 2.5 : 1.2, dash: highlighted ? [] : [6, 4])
                    )
            )
            .animation(.easeOut(duration: 0.14), value: highlighted)
    }

    private func floatingToolbar(containerSize: CGSize) -> some View {
        FloatingToolbarView(
            activeTool: $activeTool,
            isRulerVisible: $showRulerPersistent,
            eraserMode: $eraserMode,
            eraserRadius: $eraserRadius,
            styleState: $styleState,
            calibrationPreset: $calibrationPreset,
            dockEdge: $settings.toolbarDock,
            palette: palette,
            containerSize: containerSize,
            isRecordingAudio: audioManager.isRecording,
            onTogglePageManager: {
                withAnimation(.easeInOut(duration: 0.2)) { showPageManager.toggle() }
            },
            onInsertAction: {
                showInsertActionDialog = true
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
            onOpenEditorSettings: { onOpenSettings() },
            onOpenCalibrationHUD: {
                withAnimation(.spring(response: 0.25)) { showCalibrationHUD.toggle() }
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
            },
            onClearAllTapes: {
                clearAllTapes()
            },
            onDragDockStateChanged: { hovered in
                if toolbarDockDropTarget != hovered {
                    toolbarDockDropTarget = hovered
                }
            }
        )
    }

    private var shouldShowNewNoteQuickBar: Bool {
        !hideNewNoteQuickBar &&
        document.strokes.isEmpty &&
        document.shapes.isEmpty &&
        document.textBoxes.isEmpty &&
        document.tapes.isEmpty &&
        document.pages.allSatisfy { $0.pdfAssetFilename == nil }
    }

    /// Matching `New Note.mp4`: generously sized bottom quick setup bar inside freshly opened blank notes.
    private var newNoteQuickBar: some View {
        HStack(spacing: 16) {
            quickSetupChip("Whiteboard", icon: "scribble.variable") {
                document.layoutMode = .whiteboard
                document.paperSize = .whiteboard
                document.paperPattern = .dotsMedium
                centerDocumentInViewport(size: containerSize)
                onSaveDocument(document)
            }
            quickSetupChip("Rule", icon: "line.3.horizontal") {
                document.layoutMode = .seamless
                document.paperSize = .letter
                document.paperPattern = .linesCollege
                centerDocumentInViewport(size: containerSize)
                onSaveDocument(document)
            }
            quickSetupChip("Grid", icon: "grid") {
                document.layoutMode = .seamless
                document.paperSize = .letter
                document.paperPattern = .gridEngineering
                centerDocumentInViewport(size: containerSize)
                onSaveDocument(document)
            }
            quickSetupChip("Dot", icon: "circle.grid.3x3") {
                document.layoutMode = .seamless
                document.paperSize = .letter
                document.paperPattern = .dotsMedium
                centerDocumentInViewport(size: containerSize)
                onSaveDocument(document)
            }
            quickSetupChip("Import PDF", icon: "square.and.arrow.down") {
                showPDFImportPicker = true
            }
            quickSetupChip("Templates", icon: "doc.richtext") {
                showPaperTemplateSheet = true
            }
            Button {
                withAnimation { hideNewNoteQuickBar = true }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(palette.secondaryText)
                    .frame(width: 28, height: 28)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(palette.pillBackground, in: Capsule())
        .overlay(Capsule().stroke(palette.pillBorder, lineWidth: 1))
        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
        .padding(.bottom, 8)
    }

    private func quickSetupChip(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                Text(title)
                    .font(.system(size: 14, weight: .medium))
            }
            .foregroundStyle(palette.pillIcon)
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
    }

    /// Notability floating Shape Capsule Menu (`ScreenRecording_12-04-2026 23-32-08_1.mp4`)
    private func shapeSelectedActionPill(shapeIndex: Int) -> some View {
        let shape = document.shapes[shapeIndex]
        return HStack(spacing: 10) {
            // 1. Shape Switcher + Polygon Sides (5 / 6 / 7 / 8)
            Menu {
                Button("Circle") { updateShapeKind(at: shapeIndex, kind: .circle, sides: nil, cornerRadius: 0) }
                Button("Rectangle") { updateShapeKind(at: shapeIndex, kind: .rectangle, sides: nil, cornerRadius: 0) }
                Button("Rounded Rectangle") { updateShapeKind(at: shapeIndex, kind: .rectangle, sides: nil, cornerRadius: 16) }
                Button("Triangle") { updateShapeKind(at: shapeIndex, kind: .triangle, sides: nil, cornerRadius: 0) }
                Button("Diamond") { updateShapeKind(at: shapeIndex, kind: .diamond, sides: nil, cornerRadius: 0) }
                Button("Star") { updateShapeKind(at: shapeIndex, kind: .star, sides: nil, cornerRadius: 0) }
                Divider()
                Menu("Polygon Sides") {
                    ForEach([5, 6, 7, 8], id: \.self) { sides in
                        Button("\(sides) Sides") { updateShapeKind(at: shapeIndex, kind: .hexagon, sides: sides, cornerRadius: 0) }
                    }
                }
            } label: {
                Image(systemName: shape.kind == .circle ? "circle" : (shape.kind == .triangle ? "triangle" : (shape.kind == .star ? "star" : (shape.kind == .diamond ? "diamond" : (shape.kind == .hexagon ? "hexagon" : "square")))))
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }

            // 2. Fill Color + No Fill
            Menu {
                Button("No Fill") {
                    pushUndoSnapshot()
                    document.shapes[shapeIndex].fillColor = nil
                    document.modifiedAt = Date()
                    onSaveDocument(document)
                }
                Divider()
                ForEach(ToolbarToolStyleState.palette24Hex.prefix(12), id: \.self) { hex in
                    Button {
                        pushUndoSnapshot()
                        document.shapes[shapeIndex].fillColor = ColorRGBA(hex: hex)
                        document.modifiedAt = Date()
                        onSaveDocument(document)
                    } label: {
                        Label(hex, systemImage: "circle.fill")
                    }
                }
            } label: {
                ZStack {
                    Circle()
                        .fill(shape.fillColor.map { Color(rgba: $0) } ?? Color.clear)
                        .frame(width: 20, height: 20)
                        .overlay(Circle().stroke(palette.pillBorder, lineWidth: 1.5))
                    if shape.fillColor == nil {
                        Rectangle()
                            .fill(Color.red)
                            .frame(width: 18, height: 1.6)
                            .rotationEffect(.degrees(-45))
                    }
                }
                .frame(width: 34, height: 34)
                .contentShape(Rectangle())
            }

            // 3. Stroke Width / Dash / Color
            Menu {
                Menu("Stroke Style") {
                    Button("Solid") { updateShapeStroke(at: shapeIndex, dash: .solid) }
                    Button("Dashed") { updateShapeStroke(at: shapeIndex, dash: .dashed) }
                    Button("Dotted") { updateShapeStroke(at: shapeIndex, dash: .dotted) }
                    Divider()
                    Button("No Stroke") { updateShapeStroke(at: shapeIndex, width: 0) }
                }
                Menu("Stroke Width") {
                    ForEach([1.5, 3.1875, 5.0, 8.0, 12.0], id: \.self) { w in
                        Button("\(Int(w.rounded())) pt") { updateShapeStroke(at: shapeIndex, width: w) }
                    }
                }
                Divider()
                ForEach(ToolbarToolStyleState.palette24Hex.prefix(10), id: \.self) { hex in
                    Button {
                        updateShapeStroke(at: shapeIndex, color: ColorRGBA(hex: hex))
                    } label: {
                        Label("Stroke \(hex)", systemImage: "circle")
                    }
                }
            } label: {
                Circle()
                    .stroke(shape.strokeWidth > 0 ? Color(rgba: shape.strokeColor) : Color.red, lineWidth: 2.4)
                    .frame(width: 20, height: 20)
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }

            // 4. Edit Text inside Shape
            Button {
                editingShapeLabelID = shape.id
            } label: {
                Image(systemName: "textformat.abc")
                    .font(.system(size: 16, weight: .medium))
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // 5. Duplicate Shape
            Button {
                duplicateShape(at: shapeIndex)
            } label: {
                Image(systemName: "plus.square.on.square")
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // 6. More (Mirror H/V, Lock, Layer Order)
            Menu {
                Button("Mirror Horizontal") {
                    pushUndoSnapshot()
                    if let verts = document.shapes[shapeIndex].customVertices {
                        document.shapes[shapeIndex].customVertices = verts.map { Vec2(1.0 - $0.x, $0.y) }
                    }
                    document.shapes[shapeIndex].rotation = -document.shapes[shapeIndex].rotation
                    document.modifiedAt = Date()
                    onSaveDocument(document)
                }
                Button("Mirror Vertical") {
                    pushUndoSnapshot()
                    if let verts = document.shapes[shapeIndex].customVertices {
                        document.shapes[shapeIndex].customVertices = verts.map { Vec2($0.x, 1.0 - $0.y) }
                    }
                    document.shapes[shapeIndex].rotation = .pi - document.shapes[shapeIndex].rotation
                    document.modifiedAt = Date()
                    onSaveDocument(document)
                }
                Divider()
                Button(shape.isLocked ? "Unlock Shape" : "Lock Shape") {
                    pushUndoSnapshot()
                    document.shapes[shapeIndex].isLocked.toggle()
                    document.modifiedAt = Date()
                    onSaveDocument(document)
                }
                Button("Bring to Front") {
                    pushUndoSnapshot()
                    let item = document.shapes.remove(at: shapeIndex)
                    document.shapes.append(item)
                    document.modifiedAt = Date()
                    onSaveDocument(document)
                }
                Button("Send to Back") {
                    pushUndoSnapshot()
                    let item = document.shapes.remove(at: shapeIndex)
                    document.shapes.insert(item, at: 0)
                    document.modifiedAt = Date()
                    onSaveDocument(document)
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 16, weight: .medium))
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }

            // 7. Delete Shape
            Button(role: .destructive) {
                pushUndoSnapshot()
                document.shapes.remove(at: shapeIndex)
                selectedShapeID = nil
                editingShapeLabelID = nil
                liveShapeTransform = nil
                document.modifiedAt = Date()
                onSaveDocument(document)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.red)
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // 8. Done
            Button {
                selectedShapeID = nil
                editingShapeLabelID = nil
                liveShapeTransform = nil
                onSaveDocument(document)
            } label: {
                Image(systemName: "checkmark")
                    .font(.system(size: 14, weight: .bold))
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(palette.pillIcon)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(palette.pillBackground, in: Capsule())
        .overlay(Capsule().stroke(palette.pillBorder, lineWidth: 1))
        .shadow(radius: 10)
        .padding(.bottom, 6)
    }

    private func updateShapeKind(at idx: Int, kind: GeometricShapeKind, sides: Int?, cornerRadius: Double) {
        guard document.shapes.indices.contains(idx) else { return }
        pushUndoSnapshot()
        document.shapes[idx].kind = kind
        document.shapes[idx].customVertices = nil
        document.shapes[idx].polygonSides = sides
        document.shapes[idx].cornerRadius = cornerRadius
        document.modifiedAt = Date()
        onSaveDocument(document)
    }

    private func updateShapeStroke(at idx: Int, color: ColorRGBA? = nil, width: Double? = nil, dash: InkDashPattern? = nil) {
        guard document.shapes.indices.contains(idx) else { return }
        pushUndoSnapshot()
        if let color {
            document.shapes[idx].strokeColor = color
            if document.shapes[idx].strokeWidth <= 0 { document.shapes[idx].strokeWidth = 3.1875 }
        }
        if let width { document.shapes[idx].strokeWidth = width }
        if let dash { document.shapes[idx].dashPattern = dash }
        document.modifiedAt = Date()
        onSaveDocument(document)
    }

    private func duplicateShape(at idx: Int) {
        guard document.shapes.indices.contains(idx) else { return }
        pushUndoSnapshot()
        var copy = document.shapes[idx]
        copy.id = UUID()
        copy.rect.x += 28
        copy.rect.y += 28
        copy.isLocked = false
        document.shapes.append(copy)
        selectedShapeID = copy.id
        document.modifiedAt = Date()
        onSaveDocument(document)
    }

    /// Notability floating Text Box Capsule Menu (`ScreenRecording_12-04-2026 23-27-33_1.mp4`)
    private func textBoxSelectedActionPill(boxIndex: Int) -> some View {
        let box = document.textBoxes[boxIndex]
        let hasWideFlow = box.rect.width > 340
        return HStack(spacing: 10) {
            // 1. Style / Edit Formatting
            Button {
                editingTextBoxID = box.id
            } label: {
                Image(systemName: "textformat")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // 2. Duplicate
            Button {
                pushUndoSnapshot()
                var copy = box
                copy.id = UUID()
                copy.rect.x += 24
                copy.rect.y += 24
                copy.isLocked = false
                document.textBoxes.append(copy)
                selectedTextBoxID = copy.id
                document.modifiedAt = Date()
                onSaveDocument(document)
            } label: {
                Image(systemName: "plus.square.on.square")
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // 3. Cut
            Button {
                copiedTextBoxPayload = box
                UIPasteboard.general.string = box.text
                pushUndoSnapshot()
                document.textBoxes.remove(at: boxIndex)
                selectedTextBoxID = nil
                editingTextBoxID = nil
                document.modifiedAt = Date()
                onSaveDocument(document)
                showToast("Cut text box")
            } label: {
                Image(systemName: "scissors")
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // 4. Copy
            Button {
                copiedTextBoxPayload = box
                UIPasteboard.general.string = box.text
                showToast("Copied text box")
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // 5. Paste
            if copiedTextBoxPayload != nil {
                Button {
                    guard var pasted = copiedTextBoxPayload else { return }
                    pushUndoSnapshot()
                    pasted.id = UUID()
                    pasted.rect.x = box.rect.x + 28
                    pasted.rect.y = box.rect.maxY + 14
                    pasted.isLocked = false
                    document.textBoxes.append(pasted)
                    selectedTextBoxID = pasted.id
                    document.modifiedAt = Date()
                    onSaveDocument(document)
                } label: {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            // 6. More (Disable/Enable Text Wrap, Round Corners, Lock, Bring Front/Send Back)
            Menu {
                Button("Edit Text") {
                    editingTextBoxID = box.id
                }
                Button(hasWideFlow ? "Disable Text Wrap (Compact Card)" : "Enable Text Wrap (Full Page Width)") {
                    pushUndoSnapshot()
                    if hasWideFlow {
                        document.textBoxes[boxIndex].rect.width = max(180, min(260, box.rect.width * 0.52))
                    } else {
                        let pageW = document.pages.indices.contains(box.pageIndex) ? document.pages[box.pageIndex].width : 612.0
                        let margin = document.narrowMargins ? 24.0 : 42.0
                        document.textBoxes[boxIndex].rect.width = max(240, pageW - box.rect.x - margin)
                    }
                    document.modifiedAt = Date()
                    onSaveDocument(document)
                }
                Button(box.cornerRadius > 0.5 ? "Square Corners" : "Round Corners") {
                    pushUndoSnapshot()
                    document.textBoxes[boxIndex].cornerRadius = box.cornerRadius > 0.5 ? 0 : 12
                    document.modifiedAt = Date()
                    onSaveDocument(document)
                }
                Divider()
                Button(box.isLocked ? "Unlock Text Box" : "Lock Text Box") {
                    pushUndoSnapshot()
                    document.textBoxes[boxIndex].isLocked.toggle()
                    document.modifiedAt = Date()
                    onSaveDocument(document)
                }
                Button("Bring to Front") {
                    pushUndoSnapshot()
                    let item = document.textBoxes.remove(at: boxIndex)
                    document.textBoxes.append(item)
                    document.modifiedAt = Date()
                    onSaveDocument(document)
                }
                Button("Send to Back") {
                    pushUndoSnapshot()
                    let item = document.textBoxes.remove(at: boxIndex)
                    document.textBoxes.insert(item, at: 0)
                    document.modifiedAt = Date()
                    onSaveDocument(document)
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 16, weight: .medium))
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }

            // 7. Delete
            Button(role: .destructive) {
                pushUndoSnapshot()
                document.textBoxes.remove(at: boxIndex)
                selectedTextBoxID = nil
                editingTextBoxID = nil
                document.modifiedAt = Date()
                onSaveDocument(document)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.red)
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // 8. Done
            Button {
                selectedTextBoxID = nil
                editingTextBoxID = nil
            } label: {
                Image(systemName: "checkmark")
                    .font(.system(size: 14, weight: .bold))
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(palette.pillIcon)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(palette.pillBackground, in: Capsule())
        .overlay(Capsule().stroke(palette.pillBorder, lineWidth: 1))
        .shadow(radius: 10)
        .padding(.bottom, 6)
    }

    private func fullWidthTextFormattingBar(boxIndex: Int) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                Menu {
                    Button("Title (24pt Bold)") {
                        document.textBoxes[boxIndex].fontSize = 24
                        document.textBoxes[boxIndex].isBold = true
                        onSaveDocument(document)
                    }
                    Button("Heading (18pt Bold)") {
                        document.textBoxes[boxIndex].fontSize = 18
                        document.textBoxes[boxIndex].isBold = true
                        onSaveDocument(document)
                    }
                    Button("Body (14pt)") {
                        document.textBoxes[boxIndex].fontSize = 14
                        document.textBoxes[boxIndex].isBold = false
                        onSaveDocument(document)
                    }
                } label: {
                    Text(document.textBoxes[boxIndex].fontSize >= 22 ? "Title" : (document.textBoxes[boxIndex].fontSize >= 17 ? "Heading" : "Body"))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(palette.primaryText)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 8))
                }

                Menu {
                    ForEach(["Inter", "Helvetica Neue", "Georgia", "Menlo", "Marker Felt"], id: \.self) { fam in
                        Button(fam) {
                            document.textBoxes[boxIndex].fontFamily = fam
                            onSaveDocument(document)
                        }
                    }
                } label: {
                    Text(document.textBoxes[boxIndex].fontFamily)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(palette.primaryText)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 8))
                }

                HStack(spacing: 8) {
                    Button {
                        document.textBoxes[boxIndex].fontSize = max(9, document.textBoxes[boxIndex].fontSize - 2)
                        onSaveDocument(document)
                    } label: {
                        Image(systemName: "minus.circle").font(.body)
                    }
                    Text("\(Int(document.textBoxes[boxIndex].fontSize))")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(palette.primaryText)
                    Button {
                        document.textBoxes[boxIndex].fontSize = min(72, document.textBoxes[boxIndex].fontSize + 2)
                        onSaveDocument(document)
                    } label: {
                        Image(systemName: "plus.circle").font(.body)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 8))

                Menu {
                    ForEach(ToolbarToolStyleState.palette24Hex.prefix(12), id: \.self) { hex in
                        Button(hex) {
                            document.textBoxes[boxIndex].color = ColorRGBA(hex: hex)
                            onSaveDocument(document)
                        }
                    }
                } label: {
                    Circle()
                        .fill(Color(rgba: document.textBoxes[boxIndex].color))
                        .frame(width: 22, height: 22)
                        .overlay(Circle().stroke(palette.pillBorder, lineWidth: 1.5))
                }

                Divider().frame(height: 20)

                Group {
                    Button {
                        document.textBoxes[boxIndex].isBold.toggle()
                        onSaveDocument(document)
                    } label: {
                        Text("B").font(.headline.bold())
                            .foregroundStyle(document.textBoxes[boxIndex].isBold ? palette.accentBlue : palette.primaryText)
                            .frame(width: 28, height: 28)
                    }
                    Button {
                        document.textBoxes[boxIndex].isItalic.toggle()
                        onSaveDocument(document)
                    } label: {
                        Text("I").font(.headline.italic())
                            .foregroundStyle(document.textBoxes[boxIndex].isItalic ? palette.accentBlue : palette.primaryText)
                            .frame(width: 28, height: 28)
                    }
                    Button {
                        document.textBoxes[boxIndex].isUnderline.toggle()
                        onSaveDocument(document)
                    } label: {
                        Text("U").font(.headline).underline()
                            .foregroundStyle(document.textBoxes[boxIndex].isUnderline ? palette.accentBlue : palette.primaryText)
                            .frame(width: 28, height: 28)
                    }
                }

                Divider().frame(height: 20)

                Group {
                    Button {
                        let sep = document.textBoxes[boxIndex].text.isEmpty || document.textBoxes[boxIndex].text.hasSuffix("\n") ? "" : "\n"
                        document.textBoxes[boxIndex].text += "\(sep)☐ "
                        onSaveDocument(document)
                    } label: {
                        Image(systemName: "checkmark.circle").frame(width: 28, height: 28)
                    }
                    Button {
                        let sep = document.textBoxes[boxIndex].text.isEmpty || document.textBoxes[boxIndex].text.hasSuffix("\n") ? "" : "\n"
                        document.textBoxes[boxIndex].text += "\(sep)• "
                        onSaveDocument(document)
                    } label: {
                        Image(systemName: "list.bullet").frame(width: 28, height: 28)
                    }
                    Button {
                        let sep = document.textBoxes[boxIndex].text.isEmpty || document.textBoxes[boxIndex].text.hasSuffix("\n") ? "" : "\n"
                        document.textBoxes[boxIndex].text += "\(sep)1. "
                        onSaveDocument(document)
                    } label: {
                        Image(systemName: "list.number").frame(width: 28, height: 28)
                    }
                    Button {
                        document.textBoxes[boxIndex].textAlignmentRaw = (document.textBoxes[boxIndex].textAlignmentRaw + 1) % 3
                        onSaveDocument(document)
                    } label: {
                        Image(systemName: document.textBoxes[boxIndex].textAlignmentRaw == 1 ? "text.aligncenter" : (document.textBoxes[boxIndex].textAlignmentRaw == 2 ? "text.alignright" : "text.alignleft"))
                            .frame(width: 28, height: 28)
                    }
                    Button(document.textBoxes[boxIndex].isRTL ? "RTL" : "LTR") {
                        document.textBoxes[boxIndex].isRTL.toggle()
                        onSaveDocument(document)
                    }
                    .font(.caption.weight(.semibold))
                }

                Button("Done") {
                    editingTextBoxID = nil
                    onSaveDocument(document)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .foregroundStyle(palette.primaryText)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(palette.pillBackground)
        .overlay(Rectangle().frame(height: 1).foregroundStyle(palette.pillBorder), alignment: .top)
    }

    private func shapeTextFormattingBar(shapeIndex: Int) -> some View {
        HStack(spacing: 14) {
            Text("Shape Text")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.primaryText)
            Spacer()
            Button("Done") {
                editingShapeLabelID = nil
                onSaveDocument(document)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(palette.pillBackground)
        .overlay(Rectangle().frame(height: 1).foregroundStyle(palette.pillBorder), alignment: .top)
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
                    Button("\(Int(z * 100))%") { applyZoomPreset(z) }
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
            if audioManager.isRecording {
                Circle()
                    .fill(Color.red)
                    .frame(width: 8 + CGFloat(audioManager.recordingMeterLevel) * 5, height: 8 + CGFloat(audioManager.recordingMeterLevel) * 5)
                    .animation(.easeOut(duration: 0.1), value: audioManager.recordingMeterLevel)
                Text("REC \(formatSeconds(audioManager.currentTimeSeconds))")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.red)
                Button("Stop") {
                    if let newTrack = audioManager.stopRecording() {
                        pushUndoSnapshot()
                        document.audioTracks.append(newTrack)
                        onSaveDocument(document)
                        showToast("Audio saved (\(Int(newTrack.durationSeconds))s)")
                    }
                }
                .font(.caption2.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.mini)
            } else if let firstTrack = document.audioTracks.first {
                Circle()
                    .fill(palette.accentBlue)
                    .frame(width: 8, height: 8)
                Text(audioManager.isPlaying || audioManager.currentTimeSeconds > 0
                     ? "\(formatSeconds(audioManager.currentTimeSeconds)) / \(formatSeconds(max(audioManager.durationSeconds, firstTrack.durationSeconds)))"
                     : "\(document.audioTracks.count) Audio")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(palette.primaryText)

                if audioManager.isPlaying {
                    Button { audioManager.skip(by: -15) } label: {
                        Image(systemName: "gobackward.15").font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }

                Button {
                    playFirstAudioTrack(seekTo: nil)
                } label: {
                    Image(systemName: audioManager.isPlaying ? "pause.fill" : "play.fill")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

                if audioManager.isPlaying {
                    Button { audioManager.skip(by: 15) } label: {
                        Image(systemName: "goforward.15").font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }

                Button {
                    audioManager.cyclePlaybackRate()
                } label: {
                    Text(String(format: "%.2gx", audioManager.playbackRate))
                        .font(.caption2.monospacedDigit().weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

                Button("Tracks & Transcript") { showAudioSheet = true }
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

    private var hasLassoSelection: Bool {
        !lassoSelectedStrokeIDs.isEmpty || !lassoSelectedShapeIDs.isEmpty || !lassoSelectedTextBoxIDs.isEmpty || !lassoSelectedImageIDs.isEmpty
    }

    /// Notability floating Lasso Capsule Menu (`ScreenRecording_12-04-2026 23-45-43_1.mp4`) + Photoshop `+` / `−` selection modes
    private var lassoActionPill: some View {
        HStack(spacing: 8) {
            // 1. Add (+) / Subtract (−) selection modes
            Button {
                lassoCombineMode = (lassoCombineMode == .add) ? .replace : .add
            } label: {
                Image(systemName: "plus.circle\(lassoCombineMode == .add ? ".fill" : "")")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(lassoCombineMode == .add ? .white : palette.accentBlue)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(lassoCombineMode == .add ? palette.accentBlue : palette.cardBackground))
            }
            .help("Add next lasso to selection")

            Button {
                lassoCombineMode = (lassoCombineMode == .subtract) ? .replace : .subtract
            } label: {
                Image(systemName: "minus.circle\(lassoCombineMode == .subtract ? ".fill" : "")")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(lassoCombineMode == .subtract ? .white : .orange)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(lassoCombineMode == .subtract ? Color.orange : palette.cardBackground))
            }
            .help("Subtract next lasso from selection")

            Divider().frame(height: 18)

            // 2. Style (Color & Width)
            Menu {
                Menu("Color") {
                    ForEach(ToolbarToolStyleState.palette24Hex.prefix(12), id: \.self) { hex in
                        Button(hex) { recolorLassoSelection(ColorRGBA(hex: hex)) }
                    }
                }
            } label: {
                Image(systemName: "paintbrush")
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }

            // 3. Duplicate
            Button { duplicateLassoSelection() } label: {
                Image(systemName: "plus.square.on.square")
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // 4. Cut
            Button { cutLassoSelection() } label: {
                Image(systemName: "scissors")
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // 5. Copy
            Button { copyLassoSelection() } label: {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // 6. Paste (if clipboard populated)
            if copiedLassoPayload != nil {
                Button { pasteLassoSelection() } label: {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            // 7. Rotate 90°
            Button { rotateLassoSelection(by: .pi * 0.5) } label: {
                Image(systemName: "rotate.right")
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // 8. More (Convert to Text, Mirror H/V, Rotate 45°)
            Menu {
                if !lassoSelectedStrokeIDs.isEmpty {
                    Button {
                        convertSelectedStrokesToText()
                    } label: {
                        Label("Convert to Text", systemImage: "textformat.abc")
                    }
                    Divider()
                }
                Button("Mirror Horizontal") { mirrorLassoSelection(horizontal: true) }
                Button("Mirror Vertical") { mirrorLassoSelection(horizontal: false) }
                Button("Rotate 45° Clockwise") { rotateLassoSelection(by: .pi * 0.25) }
                Button("Rotate 90° Clockwise") { rotateLassoSelection(by: .pi * 0.5) }
                Divider()
                Button("Delete Selection", role: .destructive) { deleteLassoSelection() }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }

            // 9. Delete
            Button(role: .destructive) { deleteLassoSelection() } label: {
                Image(systemName: "trash")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.red)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // 10. Deselect
            Button { clearLassoSelection() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(palette.pillIcon)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(palette.pillBackground, in: Capsule())
        .overlay(Capsule().stroke(palette.pillBorder, lineWidth: 1))
        .shadow(radius: 10)
        .padding(.bottom, 6)
    }

    private var inNoteSearchPanel: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(palette.secondaryText)
                TextField("Search handwriting, text boxes, or PDFs...", text: $searchQuery)
                    .textFieldStyle(.plain)
                    .foregroundStyle(palette.primaryText)
                    .onChange(of: searchQuery) { _, q in
                        let trimmed = q.trimmingCharacters(in: .whitespacesAndNewlines)
                        searchHits = trimmed.isEmpty ? [] : ocrIndexer.search(query: trimmed, noteID: document.id)
                        selectedSearchHitIndex = 0
                        if let first = searchHits.first {
                            jumpToPage(index: first.pageIndex)
                            highlightedHitRect = (first.pageIndex, first.normalizedRect)
                        } else {
                            highlightedHitRect = nil
                        }
                    }

                if !searchHits.isEmpty {
                    let safeIdx = min(selectedSearchHitIndex, searchHits.count - 1)
                    Text("\(safeIdx + 1) / \(searchHits.count)")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(palette.accentBlue)

                    Button {
                        cycleSearchHit(delta: -1)
                    } label: {
                        Image(systemName: "chevron.up")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)

                    Button {
                        cycleSearchHit(delta: 1)
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                } else if !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("No matches")
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryText)
                }

                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                        searchHits = []
                        selectedSearchHitIndex = 0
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
                        ForEach(Array(searchHits.enumerated()), id: \.element.id) { idx, hit in
                            let isCurrent = idx == selectedSearchHitIndex
                            let iconName = hit.sourceType == "pdf"
                                ? "doc.richtext"
                                : (hit.sourceType == "handwriting" ? "scribble.variable" : "text.alignleft")
                            Button {
                                selectedSearchHitIndex = idx
                                jumpToPage(index: hit.pageIndex)
                                highlightedHitRect = (hit.pageIndex, hit.normalizedRect)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 4) {
                                        Image(systemName: iconName)
                                            .font(.caption2)
                                        Text("Page \(hit.pageIndex + 1)")
                                            .font(.caption2.weight(.bold))
                                    }
                                    .foregroundStyle(palette.accentBlue)
                                    Text(hit.matchedText)
                                        .font(.caption)
                                        .foregroundStyle(palette.primaryText)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 8))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8)
                                        .stroke(isCurrent ? palette.accentBlue : palette.cardBorder, lineWidth: isCurrent ? 2.0 : 1.0)
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    private func cycleSearchHit(delta: Int) {
        guard !searchHits.isEmpty else { return }
        let count = searchHits.count
        selectedSearchHitIndex = ((selectedSearchHitIndex + delta) % count + count) % count
        let hit = searchHits[selectedSearchHitIndex]
        jumpToPage(index: hit.pageIndex)
        highlightedHitRect = (hit.pageIndex, hit.normalizedRect)
    }

    // MARK: - Actions & Business Logic

    private func pushUndoSnapshot() {
        undoStack.append(document)
        if undoStack.count > 40 { undoStack.removeFirst() }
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
        } else if document.layoutMode == .whiteboard {
            centerDocumentInViewport(size: containerSize)
        } else {
            viewport = clampedViewport(viewport, containerWidth: containerSize.width)
        }
    }

    private func clampedViewport(_ vp: CanvasViewportTransform, containerWidth: CGFloat) -> CanvasViewportTransform {
        guard document.layoutMode != .whiteboard, containerWidth > 60 else { return vp }
        let baseW = CGFloat(document.pages.first?.width ?? document.paperSize.pointSize.width)
        let scaledW = max(100, baseW) * vp.zoom
        var out = vp
        if scaledW <= containerWidth - 12.0 {
            out.offset.x = (containerWidth - scaledW) * 0.5
        } else {
            let minX = containerWidth - scaledW - 24.0
            let maxX: CGFloat = 24.0
            out.offset.x = min(max(out.offset.x, minX), maxX)
        }
        return out
    }

    private func centeredOffsetX(for containerWidth: CGFloat, zoom: CGFloat? = nil) -> CGFloat {
        let z = zoom ?? viewport.zoom
        if document.layoutMode == .whiteboard {
            if let firstStroke = document.strokes.first {
                let minX = document.strokes.prefix(200).map(\.bounds.minX).min() ?? firstStroke.bounds.minX
                return max(-CGFloat(minX) * z + 40, (containerWidth - 800 * z) * 0.5)
            }
            return 0
        }
        let pageW = CGFloat(document.pages.first?.width ?? 612.0) * z
        return (containerWidth - pageW) * 0.5
    }

    private func centerDocumentInViewport(size: CGSize) {
        guard size.width > 120, size.height > 120 else { return }
        if document.layoutMode == .whiteboard {
            if let first = document.strokes.first {
                let targetX = CGFloat(first.bounds.minX) * viewport.zoom
                let targetY = CGFloat(first.bounds.minY) * viewport.zoom
                viewport.offset = CGPoint(x: 60 - targetX, y: 84 - targetY)
            } else {
                viewport.offset = CGPoint(x: 0, y: 0)
            }
            return
        }
        let baseW = CGFloat(document.pages.first?.width ?? 612.0)
        if !userHasManuallyNavigated && size.width < baseW + 44 {
            viewport.zoom = max(0.55, (size.width - 40.0) / baseW)
        }
        let cx = centeredOffsetX(for: size.width, zoom: viewport.zoom)
        viewport = clampedViewport(CanvasViewportTransform(offset: CGPoint(x: cx, y: 76), zoom: viewport.zoom), containerWidth: size.width)
    }

    /// Returns exact paper sheet bounds for non-whiteboard documents (`nil` for whiteboard or outside paper).
    private func pageBounds(at canvasPoint: Vec2) -> RectD? {
        guard document.layoutMode != .whiteboard, !document.pages.isEmpty else { return nil }
        var cumulativeY = 0.0
        for page in document.pages {
            let rect = RectD(x: 0, y: cumulativeY, width: page.width, height: page.height)
            if rect.contains(canvasPoint) {
                return rect
            }
            cumulativeY += page.height + 16.0
        }
        return nil
    }

    /// Automatically appends a fresh page when writing/inserting onto the last page of a paged note.
    private func appendPageIfTouchedLastPage(pageIndex: Int) {
        guard document.layoutMode != .whiteboard,
              !document.pages.isEmpty,
              pageIndex >= document.pages.count - 1 else { return }
        let last = document.pages[document.pages.count - 1]
        let sz = document.paperSize.pointSize
        document.pages.append(
            VeritasPage(
                index: document.pages.count,
                width: last.width > 0 ? last.width : sz.width,
                height: last.height > 0 ? last.height : sz.height
            )
        )
    }

    private func handleTapTextCanvas(at canvasPt: Vec2) {
        selectedShapeID = nil
        if let hitBox = document.textBoxes.last(where: { $0.rect.insetBy(dx: -8, dy: -8).contains(canvasPt) }) {
            if selectedTextBoxID == hitBox.id || editingTextBoxID == hitBox.id {
                selectedTextBoxID = hitBox.id
                editingTextBoxID = hitBox.id
            } else {
                selectedTextBoxID = hitBox.id
                editingTextBoxID = nil
            }
            return
        }
        if editingTextBoxID != nil {
            editingTextBoxID = nil
            selectedTextBoxID = nil
            onSaveDocument(document)
            return
        }
        if selectedTextBoxID != nil {
            selectedTextBoxID = nil
            return
        }
        let sheet = pageBounds(at: canvasPt)
        if document.layoutMode != .whiteboard && sheet == nil {
            return
        }
        let targetPage = pageIndex(at: canvasPt)
        let pageWidth = document.layoutMode == .whiteboard
            ? max(780.0, Double(containerSize.width / max(viewport.zoom, 0.25)) - 72.0)
            : (sheet?.width ?? (document.pages.indices.contains(targetPage) ? document.pages[targetPage].width : 612.0))
        let leftMargin = document.narrowMargins ? 24.0 : 48.0
        let rightMargin = document.narrowMargins ? 24.0 : 42.0
        let startX = document.layoutMode == .whiteboard ? max(24.0, canvasPt.x) : max(leftMargin, min(canvasPt.x, pageWidth - 160.0))
        let flowWidth = document.layoutMode == .whiteboard
            ? max(320.0, pageWidth - startX + 360.0)
            : max(120.0, pageWidth - startX - rightMargin)

        let newBox = NoteTextBox(
            rect: RectD(x: startX, y: max(24.0, canvasPt.y - 12.0), width: flowWidth, height: 42.0),
            text: "",
            fontFamily: document.defaultFontFamily,
            fontSize: document.defaultFontSize,
            color: palette.defaultInkColor,
            isRTL: false,
            narrowMargins: document.narrowMargins,
            isDocumentFlow: true,
            pageIndex: targetPage
        )
        pushUndoSnapshot()
        hideNewNoteQuickBar = true
        document.textBoxes.append(newBox)
        appendPageIfTouchedLastPage(pageIndex: targetPage)
        selectedTextBoxID = newBox.id
        editingTextBoxID = newBox.id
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
        let cx = centeredOffsetX(for: containerSize.width)
        withAnimation(.easeOut(duration: 0.22)) {
            viewport.offset = CGPoint(x: cx, y: 76 - CGFloat(yOffset) * viewport.zoom)
        }
    }

    private func scheduleOCRAndSave(pageIndex: Int) {
        onSaveDocument(document)
        ocrIndexer.scheduleIncrementalIndex(document: document, pageIndex: pageIndex)
    }

    // MARK: - Erase Shapes/Tapes & Clear All Tapes

    private func eraseShapesAndTapes(from a: Vec2, to b: Vec2, radius: Double) {
        var erasedAny = false

        // 1. Check Tapes
        let remainingTapes = document.tapes.filter { tape in
            let pts = tape.pathPoints
            let hitR = radius + tape.thickness * 0.45
            for idx in 0..<max(0, pts.count - 1) {
                let d0 = HoldToSnapRecognizer.pointToSegmentDistance(pts[idx], a, b)
                let d1 = HoldToSnapRecognizer.pointToSegmentDistance(pts[idx + 1], a, b)
                let d2 = HoldToSnapRecognizer.pointToSegmentDistance(a, pts[idx], pts[idx + 1])
                let d3 = HoldToSnapRecognizer.pointToSegmentDistance(b, pts[idx], pts[idx + 1])
                if min(min(d0, d1), min(d2, d3)) <= hitR {
                    erasedAny = true
                    return false
                }
            }
            return true
        }
        if erasedAny {
            if !hasPushedUndoInEraseGesture {
                pushUndoSnapshot()
                hasPushedUndoInEraseGesture = true
            }
            document.tapes = remainingTapes
            didEraseMutateDocument = true
        }

        // 2. Check unlocked Shapes
        var shapeHit = false
        let remainingShapes = document.shapes.filter { shape in
            guard !shape.isLocked else { return true }
            let hitR = radius + max(shape.strokeWidth * 0.5, 4.0)
            if shape.kind == .connector {
                let p1 = Vec2(shape.rect.x, shape.rect.y)
                let p2 = Vec2(shape.rect.x + shape.rect.width, shape.rect.y + shape.rect.height)
                let minD = min(
                    HoldToSnapRecognizer.pointToSegmentDistance(a, p1, p2),
                    HoldToSnapRecognizer.pointToSegmentDistance(b, p1, p2)
                )
                if minD <= hitR {
                    shapeHit = true
                    return false
                }
                return true
            }
            let r = shape.rect
            let expanded = r.insetBy(dx: -hitR, dy: -hitR)
            guard expanded.contains(a) || expanded.contains(b) else { return true }
            if shape.fillColor != nil && r.contains(b) {
                shapeHit = true
                return false
            }
            let edges: [(Vec2, Vec2)] = [
                (Vec2(r.minX, r.minY), Vec2(r.maxX, r.minY)),
                (Vec2(r.maxX, r.minY), Vec2(r.maxX, r.maxY)),
                (Vec2(r.maxX, r.maxY), Vec2(r.minX, r.maxY)),
                (Vec2(r.minX, r.maxY), Vec2(r.minX, r.minY))
            ]
            for (e0, e1) in edges {
                if HoldToSnapRecognizer.pointToSegmentDistance(a, e0, e1) <= hitR ||
                   HoldToSnapRecognizer.pointToSegmentDistance(b, e0, e1) <= hitR {
                    shapeHit = true
                    return false
                }
            }
            return true
        }
        if shapeHit {
            if !hasPushedUndoInEraseGesture {
                pushUndoSnapshot()
                hasPushedUndoInEraseGesture = true
            }
            document.shapes = remainingShapes
            if let selID = selectedShapeID, !remainingShapes.contains(where: { $0.id == selID }) {
                selectedShapeID = nil
                editingShapeLabelID = nil
            }
            didEraseMutateDocument = true
        }
    }

    private func clearAllTapes() {
        guard !document.tapes.isEmpty else {
            showToast("No tapes to remove")
            return
        }
        pushUndoSnapshot()
        let count = document.tapes.count
        document.tapes.removeAll()
        document.modifiedAt = Date()
        onSaveDocument(document)
        showToast("Removed all \(count) tape\(count == 1 ? "" : "s")")
    }

    /// Tight actual text bounding box (avoids falsely selecting invisible trailing blank margins of flow textboxes).
    private func effectiveTextHitRect(for box: NoteTextBox) -> RectD {
        let lines = box.text.components(separatedBy: .newlines)
        let longestChars = max(4, lines.map(\.count).max() ?? 4)
        let approxWidth = min(box.rect.width, max(54.0, Double(longestChars) * box.fontSize * 0.56 + 16.0))
        return RectD(x: box.rect.x, y: box.rect.y, width: approxWidth, height: max(24.0, box.rect.height))
    }

    // MARK: - Lasso Completion, Move, Recolor, Duplicate, Cut/Copy/Paste, Mirror, Rotate, Convert

    private func handleLassoCompleted(polygon: [Vec2], strokeIDs: [UUID]) {
        selectedShapeID = nil
        selectedTextBoxID = nil
        editingTextBoxID = nil
        let newShapeIDs = document.shapes.filter { !$0.isLocked && spatialIndex.rectIntersectsPolygon($0.rect, polygon: polygon) }.map(\.id)
        let newBoxIDs = document.textBoxes.filter { !$0.isLocked && spatialIndex.rectIntersectsPolygon(effectiveTextHitRect(for: $0), polygon: polygon) }.map(\.id)
        let newImageIDs = document.images.filter { spatialIndex.rectIntersectsPolygon($0.rect, polygon: polygon) }.map(\.id)

        switch lassoCombineMode {
        case .replace:
            lassoSelectedStrokeIDs = strokeIDs
            lassoSelectedShapeIDs = newShapeIDs
            lassoSelectedTextBoxIDs = newBoxIDs
            lassoSelectedImageIDs = newImageIDs
            lassoSelectionPolygon = styleState.lassoBoxMode ? [] : polygon
        case .add:
            let sMerged = Set(lassoSelectedStrokeIDs).union(strokeIDs)
            let shMerged = Set(lassoSelectedShapeIDs).union(newShapeIDs)
            let tbMerged = Set(lassoSelectedTextBoxIDs).union(newBoxIDs)
            let imMerged = Set(lassoSelectedImageIDs).union(newImageIDs)
            lassoSelectedStrokeIDs = Array(sMerged)
            lassoSelectedShapeIDs = Array(shMerged)
            lassoSelectedTextBoxIDs = Array(tbMerged)
            lassoSelectedImageIDs = Array(imMerged)
            lassoSelectionPolygon = []
        case .subtract:
            let sSub = Set(lassoSelectedStrokeIDs).subtracting(strokeIDs)
            let shSub = Set(lassoSelectedShapeIDs).subtracting(newShapeIDs)
            let tbSub = Set(lassoSelectedTextBoxIDs).subtracting(newBoxIDs)
            let imSub = Set(lassoSelectedImageIDs).subtracting(newImageIDs)
            lassoSelectedStrokeIDs = Array(sSub)
            lassoSelectedShapeIDs = Array(shSub)
            lassoSelectedTextBoxIDs = Array(tbSub)
            lassoSelectedImageIDs = Array(imSub)
            lassoSelectionPolygon = []
        }
        lassoDragTranslationCanvas = .zero

        var rects: [RectD] = []
        let activeStrokeSet = Set(lassoSelectedStrokeIDs)
        let activeShapeSet = Set(lassoSelectedShapeIDs)
        let activeBoxSet = Set(lassoSelectedTextBoxIDs)
        let activeImgSet = Set(lassoSelectedImageIDs)
        rects.append(contentsOf: document.strokes.filter { activeStrokeSet.contains($0.id) }.map(\.bounds))
        rects.append(contentsOf: document.shapes.filter { activeShapeSet.contains($0.id) }.map(\.rect))
        rects.append(contentsOf: document.textBoxes.filter { activeBoxSet.contains($0.id) }.map { effectiveTextHitRect(for: $0) })
        rects.append(contentsOf: document.images.filter { activeImgSet.contains($0.id) }.map(\.rect))

        if let first = rects.first {
            var union = first
            for r in rects.dropFirst() { union = union.union(r) }
            lassoSelectionRect = union
        } else {
            lassoSelectionRect = .zero
            lassoSelectionPolygon.removeAll()
        }
        AppLogManager.shared.log(.info, category: "LASSO", "Selected strokes=\(lassoSelectedStrokeIDs.count), shapes=\(lassoSelectedShapeIDs.count), textBoxes=\(lassoSelectedTextBoxIDs.count), images=\(lassoSelectedImageIDs.count)")
    }

    private func commitLassoTranslation() {
        let d = lassoDragTranslationCanvas
        guard abs(d.x) > 0.5 || abs(d.y) > 0.5 else {
            lassoDragTranslationCanvas = .zero
            return
        }
        pushUndoSnapshot()

        let sSet = Set(lassoSelectedStrokeIDs)
        for i in document.strokes.indices where sSet.contains(document.strokes[i].id) {
            for j in document.strokes[i].segments.indices {
                document.strokes[i].segments[j].p0 = document.strokes[i].segments[j].p0 + d
                document.strokes[i].segments[j].cp1 = document.strokes[i].segments[j].cp1 + d
                document.strokes[i].segments[j].cp2 = document.strokes[i].segments[j].cp2 + d
                document.strokes[i].segments[j].p1 = document.strokes[i].segments[j].p1 + d
            }
            document.strokes[i].recomputeBounds()
        }

        let shSet = Set(lassoSelectedShapeIDs)
        for i in document.shapes.indices where shSet.contains(document.shapes[i].id) && !document.shapes[i].isLocked {
            document.shapes[i].rect.x += d.x
            document.shapes[i].rect.y += d.y
        }

        let tbSet = Set(lassoSelectedTextBoxIDs)
        for i in document.textBoxes.indices where tbSet.contains(document.textBoxes[i].id) && !document.textBoxes[i].isLocked {
            document.textBoxes[i].rect.x += d.x
            document.textBoxes[i].rect.y += d.y
        }

        let imSet = Set(lassoSelectedImageIDs)
        for i in document.images.indices where imSet.contains(document.images[i].id) {
            document.images[i].rect.x += d.x
            document.images[i].rect.y += d.y
        }

        lassoSelectionRect.x += d.x
        lassoSelectionRect.y += d.y
        if !lassoSelectionPolygon.isEmpty {
            lassoSelectionPolygon = lassoSelectionPolygon.map { $0 + d }
        }
        lassoDragTranslationCanvas = .zero
        spatialIndex.rebuild(from: document.strokes)
        document.modifiedAt = Date()
        onSaveDocument(document)
    }

    private func recomputeLassoSelectionBounds() {
        var rects: [RectD] = []
        let sSet = Set(lassoSelectedStrokeIDs)
        let shSet = Set(lassoSelectedShapeIDs)
        let tbSet = Set(lassoSelectedTextBoxIDs)
        let imSet = Set(lassoSelectedImageIDs)
        rects.append(contentsOf: document.strokes.filter { sSet.contains($0.id) }.map(\.bounds))
        rects.append(contentsOf: document.shapes.filter { shSet.contains($0.id) }.map(\.rect))
        rects.append(contentsOf: document.textBoxes.filter { tbSet.contains($0.id) }.map { effectiveTextHitRect(for: $0) })
        rects.append(contentsOf: document.images.filter { imSet.contains($0.id) }.map(\.rect))
        if let first = rects.first {
            var u = first
            for r in rects.dropFirst() { u = u.union(r) }
            lassoSelectionRect = u
        }
    }

    private func mirrorLassoSelection(horizontal: Bool) {
        guard lassoSelectionRect.width > 0 else { return }
        pushUndoSnapshot()
        let cx = lassoSelectionRect.midX
        let cy = lassoSelectionRect.midY
        func reflect(_ p: Vec2) -> Vec2 {
            horizontal ? Vec2(2 * cx - p.x, p.y) : Vec2(p.x, 2 * cy - p.y)
        }
        let sSet = Set(lassoSelectedStrokeIDs)
        for i in document.strokes.indices where sSet.contains(document.strokes[i].id) {
            for j in document.strokes[i].segments.indices {
                document.strokes[i].segments[j].p0 = reflect(document.strokes[i].segments[j].p0)
                document.strokes[i].segments[j].cp1 = reflect(document.strokes[i].segments[j].cp1)
                document.strokes[i].segments[j].cp2 = reflect(document.strokes[i].segments[j].cp2)
                document.strokes[i].segments[j].p1 = reflect(document.strokes[i].segments[j].p1)
            }
            document.strokes[i].recomputeBounds()
        }
        let shSet = Set(lassoSelectedShapeIDs)
        for i in document.shapes.indices where shSet.contains(document.shapes[i].id) {
            let old = document.shapes[i].rect
            if horizontal {
                document.shapes[i].rect.x = 2 * cx - old.maxX
            } else {
                document.shapes[i].rect.y = 2 * cy - old.maxY
            }
            document.shapes[i].rotation = -document.shapes[i].rotation
        }
        if !lassoSelectionPolygon.isEmpty {
            lassoSelectionPolygon = lassoSelectionPolygon.map { reflect($0) }
        }
        recomputeLassoSelectionBounds()
        spatialIndex.rebuild(from: document.strokes)
        document.modifiedAt = Date()
        onSaveDocument(document)
    }

    private func rotateLassoSelection(by radians: Double) {
        guard lassoSelectionRect.width > 0 else { return }
        pushUndoSnapshot()
        let cx = lassoSelectionRect.midX
        let cy = lassoSelectionRect.midY
        let c = cos(radians)
        let s = sin(radians)
        func rotPt(_ p: Vec2) -> Vec2 {
            let dx = p.x - cx, dy = p.y - cy
            return Vec2(cx + dx * c - dy * s, cy + dx * s + dy * c)
        }
        let sSet = Set(lassoSelectedStrokeIDs)
        for i in document.strokes.indices where sSet.contains(document.strokes[i].id) {
            for j in document.strokes[i].segments.indices {
                document.strokes[i].segments[j].p0 = rotPt(document.strokes[i].segments[j].p0)
                document.strokes[i].segments[j].cp1 = rotPt(document.strokes[i].segments[j].cp1)
                document.strokes[i].segments[j].cp2 = rotPt(document.strokes[i].segments[j].cp2)
                document.strokes[i].segments[j].p1 = rotPt(document.strokes[i].segments[j].p1)
            }
            document.strokes[i].recomputeBounds()
        }
        let shSet = Set(lassoSelectedShapeIDs)
        for i in document.shapes.indices where shSet.contains(document.shapes[i].id) {
            let center = Vec2(document.shapes[i].rect.midX, document.shapes[i].rect.midY)
            let movedCenter = rotPt(center)
            document.shapes[i].rect.x = movedCenter.x - document.shapes[i].rect.width * 0.5
            document.shapes[i].rect.y = movedCenter.y - document.shapes[i].rect.height * 0.5
            document.shapes[i].rotation += radians
        }
        if !lassoSelectionPolygon.isEmpty {
            lassoSelectionPolygon = lassoSelectionPolygon.map { rotPt($0) }
        }
        recomputeLassoSelectionBounds()
        spatialIndex.rebuild(from: document.strokes)
        document.modifiedAt = Date()
        onSaveDocument(document)
    }

    private func copyLassoSelection() {
        let sSet = Set(lassoSelectedStrokeIDs)
        let shSet = Set(lassoSelectedShapeIDs)
        let tbSet = Set(lassoSelectedTextBoxIDs)
        let imSet = Set(lassoSelectedImageIDs)
        copiedLassoPayload = (
            strokes: document.strokes.filter { sSet.contains($0.id) },
            shapes: document.shapes.filter { shSet.contains($0.id) },
            textBoxes: document.textBoxes.filter { tbSet.contains($0.id) },
            images: document.images.filter { imSet.contains($0.id) }
        )
        showToast("Copied")
    }

    private func cutLassoSelection() {
        copyLassoSelection()
        deleteLassoSelection()
        showToast("Cut")
    }

    private func pasteLassoSelection() {
        guard let payload = copiedLassoPayload else { return }
        pushUndoSnapshot()
        let off = Vec2(32, 32)
        var newStrokeIDs: [UUID] = []
        var newShapeIDs: [UUID] = []
        var newBoxIDs: [UUID] = []
        var newImageIDs: [UUID] = []

        for var s in payload.strokes {
            s.id = UUID()
            for j in s.segments.indices {
                s.segments[j].p0 = s.segments[j].p0 + off
                s.segments[j].cp1 = s.segments[j].cp1 + off
                s.segments[j].cp2 = s.segments[j].cp2 + off
                s.segments[j].p1 = s.segments[j].p1 + off
            }
            s.recomputeBounds()
            document.strokes.append(s)
            newStrokeIDs.append(s.id)
        }
        for var sh in payload.shapes {
            sh.id = UUID()
            sh.rect.x += off.x; sh.rect.y += off.y
            document.shapes.append(sh)
            newShapeIDs.append(sh.id)
        }
        for var tb in payload.textBoxes {
            tb.id = UUID()
            tb.rect.x += off.x; tb.rect.y += off.y
            document.textBoxes.append(tb)
            newBoxIDs.append(tb.id)
        }
        for var im in payload.images {
            im.id = UUID()
            im.rect.x += off.x; im.rect.y += off.y
            document.images.append(im)
            newImageIDs.append(im.id)
        }
        lassoSelectedStrokeIDs = newStrokeIDs
        lassoSelectedShapeIDs = newShapeIDs
        lassoSelectedTextBoxIDs = newBoxIDs
        lassoSelectedImageIDs = newImageIDs
        lassoSelectionPolygon = []
        recomputeLassoSelectionBounds()
        spatialIndex.rebuild(from: document.strokes)
        document.modifiedAt = Date()
        onSaveDocument(document)
        showToast("Pasted")
    }

    private func recolorLassoSelection(_ newColor: ColorRGBA) {
        pushUndoSnapshot()
        let sSet = Set(lassoSelectedStrokeIDs)
        for i in document.strokes.indices where sSet.contains(document.strokes[i].id) {
            document.strokes[i].color = newColor
        }
        let shSet = Set(lassoSelectedShapeIDs)
        for i in document.shapes.indices where shSet.contains(document.shapes[i].id) {
            document.shapes[i].strokeColor = newColor
        }
        spatialIndex.rebuild(from: document.strokes)
        clearLassoSelection()
        document.modifiedAt = Date()
        onSaveDocument(document)
    }

    private func duplicateLassoSelection() {
        pushUndoSnapshot()
        let offset = Vec2(28, 28)
        let sSet = Set(lassoSelectedStrokeIDs)
        for stroke in document.strokes where sSet.contains(stroke.id) {
            var copy = stroke
            copy.id = UUID()
            for j in copy.segments.indices {
                copy.segments[j].p0 = copy.segments[j].p0 + offset
                copy.segments[j].cp1 = copy.segments[j].cp1 + offset
                copy.segments[j].cp2 = copy.segments[j].cp2 + offset
                copy.segments[j].p1 = copy.segments[j].p1 + offset
            }
            copy.recomputeBounds()
            document.strokes.append(copy)
        }
        spatialIndex.rebuild(from: document.strokes)
        clearLassoSelection()
        onSaveDocument(document)
        showToast("Duplicated")
    }

    private func deleteLassoSelection() {
        pushUndoSnapshot()
        let sSet = Set(lassoSelectedStrokeIDs)
        let shSet = Set(lassoSelectedShapeIDs)
        let tbSet = Set(lassoSelectedTextBoxIDs)
        let imSet = Set(lassoSelectedImageIDs)
        document.strokes.removeAll { sSet.contains($0.id) }
        document.shapes.removeAll { shSet.contains($0.id) }
        document.textBoxes.removeAll { tbSet.contains($0.id) }
        document.images.removeAll { imSet.contains($0.id) }
        spatialIndex.rebuild(from: document.strokes)
        clearLassoSelection()
        document.modifiedAt = Date()
        onSaveDocument(document)
    }

    private func clearLassoSelection() {
        lassoCombineMode = .replace
        lassoSelectedStrokeIDs.removeAll()
        lassoSelectedShapeIDs.removeAll()
        lassoSelectedTextBoxIDs.removeAll()
        lassoSelectedImageIDs.removeAll()
        lassoSelectionPolygon.removeAll()
        lassoSelectionRect = .zero
        lassoDragTranslationCanvas = .zero
    }

    private func handleHoldShapeSnap(rawStroke: InkStroke) {
        if let recognized = HoldToSnapRecognizer.recognize(stroke: rawStroke) {
            pushUndoSnapshot()
            hideNewNoteQuickBar = true
            let shape: ShapeObject?
            switch recognized {
            case .line(let start, let end):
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
                    fillColor: styleState.shapeFillColor,
                    strokeWidth: rawStroke.baseWidth,
                    dashPattern: styleState.dashPattern,
                    pageIndex: rawStroke.pageIndex
                )

            case .ellipse(let rect):
                shape = ShapeObject(
                    kind: .circle,
                    rect: rect,
                    strokeColor: rawStroke.color,
                    fillColor: styleState.shapeFillColor,
                    strokeWidth: rawStroke.baseWidth,
                    dashPattern: styleState.dashPattern,
                    pageIndex: rawStroke.pageIndex
                )

            case .rectangle(let rect):
                shape = ShapeObject(
                    kind: .rectangle,
                    rect: rect,
                    strokeColor: rawStroke.color,
                    fillColor: styleState.shapeFillColor,
                    strokeWidth: rawStroke.baseWidth,
                    dashPattern: styleState.dashPattern,
                    pageIndex: rawStroke.pageIndex
                )

            case .triangle(let vertices):
                let triBounds = RectD.bounding(points: vertices)
                let normVerts: [Vec2]? = (triBounds.width > 1 && triBounds.height > 1)
                    ? vertices.map { Vec2(($0.x - triBounds.x) / triBounds.width, ($0.y - triBounds.y) / triBounds.height) }
                    : nil
                shape = ShapeObject(
                    kind: .triangle,
                    rect: triBounds,
                    strokeColor: rawStroke.color,
                    fillColor: styleState.shapeFillColor,
                    strokeWidth: rawStroke.baseWidth,
                    dashPattern: styleState.dashPattern,
                    pageIndex: rawStroke.pageIndex,
                    customVertices: normVerts
                )
            }
            if let shape {
                document.shapes.append(shape)
            }
            appendPageIfTouchedLastPage(pageIndex: rawStroke.pageIndex)
            document.modifiedAt = Date()
            onSaveDocument(document)
            showToast("Snapped Shape")
        } else {
            pushUndoSnapshot()
            document.strokes.append(rawStroke)
            appendPageIfTouchedLastPage(pageIndex: rawStroke.pageIndex)
            spatialIndex.insert(rawStroke)
            onSaveDocument(document)
        }
    }

    private func fillClosedShapeOrStroke(at point: Vec2) {
        if let idx = document.shapes.lastIndex(where: { $0.rect.contains(point) }) {
            pushUndoSnapshot()
            let fill = ColorRGBA(r: activeStrokeColor.r, g: activeStrokeColor.g, b: activeStrokeColor.b, a: 1.0)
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
            let pad = 36.0
            let scaleFactor = 3.0
            let w = min(2800.0, max(280.0, (box.width + pad * 2) * scaleFactor))
            let h = min(2800.0, max(160.0, (box.height + pad * 2) * scaleFactor))
            let actualScale = min(w / max(box.width + pad * 2, 1), h / max(box.height + pad * 2, 1))
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1.0
            let imgRenderer = UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: format)
            let image = imgRenderer.image { ctx in
                UIColor.white.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
                let cg = ctx.cgContext
                cg.scaleBy(x: actualScale, y: actualScale)
                cg.translateBy(x: -box.x + pad, y: -box.y + pad)
                cg.setStrokeColor(UIColor.black.cgColor)
                cg.setFillColor(UIColor.black.cgColor)
                cg.setLineCap(.round)
                cg.setLineJoin(.round)
                for s in selected {
                    for seg in s.segments {
                        let lineW = CGFloat(max(2.4, (seg.width0 + seg.width1) * 0.65))
                        if seg.p0.distance(to: seg.p1) < 1.2 {
                            let r = lineW * 0.5
                            cg.fillEllipse(in: CGRect(x: seg.p0.x - r, y: seg.p0.y - r, width: lineW, height: lineW))
                        } else {
                            cg.setLineWidth(lineW)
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
            }

            var recognizedLines: [String] = []
            if let cgImg = image.cgImage {
                let req = VNRecognizeTextRequest()
                req.recognitionLevel = .accurate
                req.usesLanguageCorrection = true
                req.automaticallyDetectsLanguage = true
                req.recognitionLanguages = lang == "en-US" ? ["en-US"] : [lang, "en-US"]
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
                        rect: RectD(x: box.x, y: box.y, width: max(220, box.width), height: max(60, box.height)),
                        text: joinedText,
                        fontSize: self.document.defaultFontSize,
                        color: self.palette.defaultInkColor,
                        isRTL: false,
                        narrowMargins: self.document.narrowMargins,
                        pageIndex: targetPage
                    )
                    self.document.textBoxes.append(newBox)
                    self.clearLassoSelection()
                    self.scheduleOCRAndSave(pageIndex: targetPage)
                    self.showToast("Converted to Text")
                } else {
                    self.showToast("No handwriting recognized")
                }
            }
        }
    }

    private func playFirstAudioTrack(seekTo: Double?) {
        guard let track = document.audioTracks.first else { return }
        let url = assetDirectory.appendingPathComponent(track.filename)
        audioManager.playOrPause(url: url, seekTo: seekTo)
    }

    private func imageSelectedActionPill(imageIndex: Int) -> some View {
        HStack(spacing: 12) {
            Text("Image")
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.primaryText)

            Button("Delete", role: .destructive) {
                pushUndoSnapshot()
                document.images.remove(at: imageIndex)
                selectedImageID = nil
                document.modifiedAt = Date()
                onSaveDocument(document)
            }
            .font(.caption.weight(.semibold))

            Button("Done") {
                selectedImageID = nil
                onSaveDocument(document)
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.borderedProminent)
            .controlSize(.mini)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(palette.pillBackground, in: Capsule())
        .overlay(Capsule().stroke(palette.pillBorder, lineWidth: 1))
        .shadow(radius: 8)
        .padding(.bottom, 6)
    }

    private func insertImageIntoCurrentNote(_ uiImage: UIImage) {
        guard let jpegData = uiImage.jpegData(compressionQuality: 0.90) ?? uiImage.pngData() else { return }
        do {
            try FileManager.default.createDirectory(at: assetDirectory, withIntermediateDirectories: true)
            let filename = "Img_\(UUID().uuidString.prefix(8)).jpg"
            let dest = assetDirectory.appendingPathComponent(filename)
            try jpegData.write(to: dest, options: .atomic)

            let targetPage = max(0, min(currentPageIndex, max(0, document.pages.count - 1)))
            var cumulativeY = 0.0
            for i in 0..<targetPage {
                cumulativeY += document.pages[i].height + 16.0
            }
            let pageW = document.pages.indices.contains(targetPage) ? document.pages[targetPage].width : 612.0
            let pageH = document.pages.indices.contains(targetPage) ? document.pages[targetPage].height : 792.0
            let aspect = max(0.2, min(4.0, Double(uiImage.size.height / max(uiImage.size.width, 1))))
            var targetW = min(360.0, pageW * 0.65)
            var targetH = targetW * aspect
            if targetH > pageH * 0.72 {
                targetH = pageH * 0.72
                targetW = targetH / aspect
            }
            let imgX = max(24.0, (pageW - targetW) * 0.5)
            let imgY = cumulativeY + min(96.0, max(24.0, (pageH - targetH) * 0.25))

            pushUndoSnapshot()
            hideNewNoteQuickBar = true
            let obj = VeritasImageObject(
                assetFilename: filename,
                rect: RectD(x: imgX, y: imgY, width: targetW, height: targetH),
                pageIndex: targetPage
            )
            document.images.append(obj)
            appendPageIfTouchedLastPage(pageIndex: targetPage)
            selectedImageID = obj.id
            document.modifiedAt = Date()
            onSaveDocument(document)
            showToast("Inserted Image (Drag or resize corners, then tap Done)")
            AppLogManager.shared.log(.info, category: "MEDIA", "Inserted image \(filename) on page \(targetPage + 1)")
        } catch {
            AppLogManager.shared.log(.error, category: "MEDIA", "Failed saving inserted image: \(error.localizedDescription)")
            showToast("Failed to insert image")
        }
    }

    private func importPDFIntoCurrentNote(url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        pushUndoSnapshot()
        do {
            try PDFAndExportManager.appendPDFPages(pdfURL: url, to: &document, assetDirectory: assetDirectory)
            hideNewNoteQuickBar = true
            document.modifiedAt = Date()
            onSaveDocument(document)
            ocrIndexer.indexEntireDocument(document)
            showToast("Imported \(url.lastPathComponent)")
        } catch {
            AppLogManager.shared.log(.error, category: "PDF", "Failed in-note PDF import: \(error.localizedDescription)")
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

    private func exportVeritasNoteToShareSheet() {
        do {
            let data = try PDFAndExportManager.exportVeritasArchive(document: document)
            let safeTitle = document.title.replacingOccurrences(of: "/", with: "-")
            let outURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(safeTitle).veritas")
            try data.write(to: outURL, options: .atomic)
            sharePDFURL = outURL
        } catch {
            showToast("Veritas export failed")
        }
    }

    private func syncDefaultColorsToThemeIfNeeded() {
        if palette.isDark && styleState.penColor == .black {
            styleState.penColor = .white
        } else if !palette.isDark && styleState.penColor == .white {
            styleState.penColor = .black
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
    let activeShapeKind: GeometricShapeKind
    let activeShapeHasStroke: Bool
    let activeShapeFillColor: ColorRGBA?
    let activeTapeColor: ColorRGBA
    let activeTapeThickness: Double
    let activePointerColor: ColorRGBA
    let activePointerHasTail: Bool
    let lassoBoxMode: Bool
    let lassoCombineModeIsReplace: Bool
    let lassoSelectionRect: RectD?
    let lassoSelectionPolygon: [Vec2]
    let selectedStrokeIDs: Set<UUID>
    let selectedStrokeTranslation: Vec2
    let existingTapes: [TapeStrip]
    let layoutMode: CanvasLayoutMode
    let basePageWidth: Double
    let activeRulerGeometry: ActiveRulerGeometry?
    let calibrationPreset: InkCalibrationPreset
    let settings: VeritasSettings
    let palette: VeritasThemePalette
    let audioPlaybackHighlightTime: Double?
    let activeAudioTimeProvider: () -> Double?
    let pageIndexForPoint: (Vec2) -> Int
    let pageBoundsForPoint: ((Vec2) -> RectD?)?

    let onViewportChange: (CanvasViewportTransform) -> Void
    let onCommitStroke: (InkStroke) -> Void
    let onHoldShapeSnap: (InkStroke) -> Void
    let onCreateInteractiveShape: (GeometricShapeKind, RectD) -> Void
    let onBeginEraseGesture: () -> Void
    let onEraseWhole: ([UUID]) -> Void
    let onPartialErase: ([UUID], [InkStroke]) -> Void
    let onEraseShapesAndTapes: (Vec2, Vec2, Double) -> Void
    let onEndEraseGesture: () -> Void
    let onCompleteLasso: ([Vec2], [UUID]) -> Void
    let onUpdateLassoDrag: (Vec2, Bool) -> Void
    let onClearLassoSelection: () -> Void
    let onTapStrokeAudio: (Double) -> Void
    let onCreateTapeStrip: ([Vec2]) -> Void
    let onTapTapeStrip: (UUID) -> Void
    let onTapTextCanvas: (Vec2) -> Void
    let onTapFillShape: (Vec2) -> Void
    let onTwoFingerUndo: () -> Void
    let onThreeFingerRedo: () -> Void
    let onPencilDoubleTap: () -> Void
    let onMultiNoteSwitcher: () -> Void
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
        canvas.activeShapeKind = activeShapeKind
        canvas.activeShapeHasStroke = activeShapeHasStroke
        canvas.activeShapeFillColor = activeShapeFillColor
        canvas.activeTapeColor = activeTapeColor
        canvas.activeTapeThickness = activeTapeThickness
        canvas.activePointerColor = activePointerColor
        canvas.activePointerHasTail = activePointerHasTail
        canvas.lassoBoxMode = lassoBoxMode
        canvas.lassoCombineModeIsReplace = lassoCombineModeIsReplace
        canvas.currentLassoSelectionRect = lassoSelectionRect
        canvas.currentLassoPolygon = lassoSelectionPolygon
        canvas.existingTapes = existingTapes
        canvas.layoutMode = layoutMode
        canvas.basePageWidth = basePageWidth
        canvas.activeRulerGeometry = activeRulerGeometry
        canvas.calibrationPreset = calibrationPreset
        canvas.settings = settings
        canvas.spatialIndex = spatialIndex
        canvas.activeAudioOffsetProvider = activeAudioTimeProvider
        canvas.pageHeightProvider = pageIndexForPoint
        canvas.pageBoundsForPoint = pageBoundsForPoint
        canvas.setPanOneFingerEnabled(activeTool == .pan || settings.fingerPansOnly)

        if let renderer = canvas.renderer {
            let needsRedraw = (
                coordinator.lastDocModifiedAt != document.modifiedAt ||
                coordinator.lastStrokeCount != document.strokes.count ||
                coordinator.lastDarkPaper != palette.isDark ||
                coordinator.lastContentMatchesTheme != settings.contentMatchesTheme ||
                coordinator.lastHighlighterBehind != document.isHighlighterBehindText ||
                coordinator.lastSelectedIDs != selectedStrokeIDs ||
                coordinator.lastTranslation != selectedStrokeTranslation ||
                coordinator.lastViewport != viewportExternal ||
                coordinator.lastAudioHighlight != audioPlaybackHighlightTime
            )
            coordinator.lastDocModifiedAt = document.modifiedAt
            coordinator.lastStrokeCount = document.strokes.count
            coordinator.lastDarkPaper = palette.isDark
            coordinator.lastContentMatchesTheme = settings.contentMatchesTheme
            coordinator.lastHighlighterBehind = document.isHighlighterBehindText
            coordinator.lastSelectedIDs = selectedStrokeIDs
            coordinator.lastTranslation = selectedStrokeTranslation
            coordinator.lastViewport = viewportExternal
            coordinator.lastAudioHighlight = audioPlaybackHighlightTime

            renderer.isDarkPaper = palette.isDark
            renderer.contentMatchesTheme = settings.contentMatchesTheme
            renderer.isHighlighterBehindText = document.isHighlighterBehindText
            renderer.selectedStrokeIDs = selectedStrokeIDs
            if !canvas.isActivelyDraggingLasso {
                renderer.selectedStrokeTranslation = selectedStrokeTranslation
            }
            renderer.audioPlaybackHighlightTime = audioPlaybackHighlightTime
            if renderer.viewport != viewportExternal {
                renderer.viewport = canvas.clampedViewport(viewportExternal)
            }
            if needsRedraw || audioPlaybackHighlightTime != nil {
                canvas.mtkView.setNeedsDisplay()
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, InkCanvasInteractionDelegate {
        var parent: InkCanvasViewRepresentable
        var lastDocModifiedAt: Date?
        var lastStrokeCount: Int = -1
        var lastDarkPaper: Bool = false
        var lastContentMatchesTheme: Bool = true
        var lastHighlighterBehind: Bool = true
        var lastSelectedIDs: Set<UUID> = []
        var lastTranslation: Vec2 = .zero
        var lastViewport: CanvasViewportTransform = CanvasViewportTransform()
        var lastAudioHighlight: Double? = nil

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

        func canvasDidCreateInteractiveShape(kind: GeometricShapeKind, rect: RectD) {
            parent.onCreateInteractiveShape(kind, rect)
        }

        func canvasDidBeginEraseGesture() {
            parent.onBeginEraseGesture()
        }

        func canvasDidEraseWholeStrokes(_ ids: [UUID]) {
            parent.onEraseWhole(ids)
        }

        func canvasDidPartialErase(removed: [UUID], replacements: [InkStroke]) {
            parent.onPartialErase(removed, replacements)
        }

        func canvasDidEraseShapesAndTapes(from a: Vec2, to b: Vec2, radius: Double) {
            parent.onEraseShapesAndTapes(a, b, radius)
        }

        func canvasDidEndEraseGesture() {
            parent.onEndEraseGesture()
        }

        func canvasDidCompleteLasso(polygon: [Vec2], selectedIDs: [UUID]) {
            parent.onCompleteLasso(polygon, selectedIDs)
        }

        func canvasDidUpdateLassoDrag(translation: Vec2, ended: Bool) {
            parent.onUpdateLassoDrag(translation, ended)
        }

        func canvasDidClearLassoSelection() {
            parent.onClearLassoSelection()
        }

        func canvasDidTapStrokeWithAudio(offsetSeconds: Double) {
            parent.onTapStrokeAudio(offsetSeconds)
        }

        func canvasDidCreateTapeStrip(points: [Vec2]) {
            parent.onCreateTapeStrip(points)
        }

        func canvasDidTapTapeStrip(id: UUID) {
            parent.onTapTapeStrip(id)
        }

        func canvasDidTapTextCanvas(at point: Vec2) {
            parent.onTapTextCanvas(point)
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

        func canvasDidRequestMultiNoteSwitcher() {
            parent.onMultiNoteSwitcher()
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
        v.contentMode = .redraw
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
                        let pdfURL = assetDirectory.appendingPathComponent(filename)
                        let loaded = PDFDocument(url: pdfURL)
                        if loaded == nil {
                            AppLogManager.shared.log(.error, category: "PDF", "Failed loading PDFDocument at \(pdfURL.path)")
                        }
                        cachedPDFDocs[filename] = loaded
                        pdfDoc = loaded
                    }

                    if let pdfPage = pdfDoc?.page(at: pdfIdx) {
                        let crop = pdfPage.bounds(for: .cropBox)
                        cg.saveGState()
                        // Always paint white paper backing beneath PDF content so scanned/transparent PDFs remain crisp
                        cg.setFillColor(UIColor.white.cgColor)
                        cg.fill(pageRect)
                        cg.clip(to: pageRect)
                        cg.translateBy(x: pageRect.minX, y: pageRect.maxY)
                        cg.scaleBy(
                            x: pageRect.width / max(crop.width, 1),
                            y: -(pageRect.height / max(crop.height, 1))
                        )
                        cg.translateBy(x: -crop.minX, y: -crop.minY)
                        pdfPage.draw(with: .cropBox, to: cg)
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
    let contentMatchesTheme: Bool
    let assetDirectory: URL
    let onSwapWithPrimary: () -> Void
    let onClose: () -> Void

    @State private var viewport = CanvasViewportTransform(offset: CGPoint(x: 40, y: 70), zoom: 0.72)
    @State private var spatialIndex = SpatialStrokeIndex()
    @State private var splitTool: ActiveEditorTool = .pen

    var body: some View {
        ZStack(alignment: .topTrailing) {
            PaperBackgroundFillLayer(
                document: document,
                palette: palette,
                viewport: viewport
            )
            PDFBackgroundCanvasLayer(
                document: document,
                viewport: viewport,
                assetDirectory: assetDirectory
            )
            PaperCanvasUnderlayView(
                document: document,
                palette: palette,
                viewport: viewport,
                contentMatchesTheme: contentMatchesTheme,
                highlightedHitRect: nil,
                assetDirectory: assetDirectory
            )

            InkCanvasViewRepresentable(
                document: $document,
                spatialIndex: spatialIndex,
                activeTool: splitTool,
                eraserMode: .partial,
                eraserRadius: 14,
                activeColor: splitTool == .highlighter ? ColorRGBA(hex: "#FFD60A").withAlpha(0.42) : palette.defaultInkColor,
                activeBaseWidth: splitTool == .highlighter ? 18.0 : 3.1875,
                activeDashPattern: .solid,
                activeNibAngle: .pi / 4.0,
                activeShapeKind: .rectangle,
                activeShapeHasStroke: true,
                activeShapeFillColor: nil,
                activeTapeColor: ColorRGBA(hex: "#F6C33D"),
                activeTapeThickness: 24,
                activePointerColor: .notabilityRed,
                activePointerHasTail: true,
                lassoBoxMode: false,
                lassoCombineModeIsReplace: true,
                lassoSelectionRect: nil,
                lassoSelectionPolygon: [],
                selectedStrokeIDs: [],
                selectedStrokeTranslation: .zero,
                existingTapes: document.tapes,
                layoutMode: document.layoutMode,
                basePageWidth: document.pages.first?.width ?? document.paperSize.pointSize.width,
                activeRulerGeometry: nil,
                calibrationPreset: .notabilityDefault,
                settings: VeritasSettings(),
                palette: palette,
                audioPlaybackHighlightTime: nil,
                activeAudioTimeProvider: { nil },
                pageIndexForPoint: { _ in 0 },
                pageBoundsForPoint: nil,
                onViewportChange: { viewport = $0 },
                onCommitStroke: { stroke in
                    document.strokes.append(stroke)
                    document.modifiedAt = Date()
                    spatialIndex.insert(stroke)
                },
                onHoldShapeSnap: { stroke in
                    document.strokes.append(stroke)
                    document.modifiedAt = Date()
                    spatialIndex.insert(stroke)
                },
                onCreateInteractiveShape: { kind, rect in
                    document.shapes.append(ShapeObject(kind: kind, rect: rect, strokeColor: palette.defaultInkColor))
                    document.modifiedAt = Date()
                },
                onBeginEraseGesture: {},
                onEraseWhole: { ids in
                    let s = Set(ids)
                    document.strokes.removeAll { s.contains($0.id) }
                    for id in ids { spatialIndex.remove(id: id) }
                    document.modifiedAt = Date()
                },
                onPartialErase: { removed, reps in
                    let s = Set(removed)
                    document.strokes.removeAll { s.contains($0.id) }
                    for id in removed { spatialIndex.remove(id: id) }
                    for r in reps {
                        document.strokes.append(r)
                        spatialIndex.insert(r)
                    }
                    document.modifiedAt = Date()
                },
                onEraseShapesAndTapes: { _, _, _ in },
                onEndEraseGesture: {},
                onCompleteLasso: { _, _ in },
                onUpdateLassoDrag: { _, _ in },
                onClearLassoSelection: {},
                onTapStrokeAudio: { _ in },
                onCreateTapeStrip: { _ in },
                onTapTapeStrip: { _ in },
                onTapTextCanvas: { _ in },
                onTapFillShape: { _ in },
                onTwoFingerUndo: {},
                onThreeFingerRedo: {},
                onPencilDoubleTap: {},
                onMultiNoteSwitcher: {},
                viewportExternal: viewport
            )

            HStack(spacing: 8) {
                Button { splitTool = .pen } label: {
                    Image(systemName: "pencil.tip")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(splitTool == .pen ? palette.accentBlue : palette.secondaryText)
                }
                Button { splitTool = .highlighter } label: {
                    Image(systemName: "highlighter")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(splitTool == .highlighter ? palette.accentBlue : palette.secondaryText)
                }
                Button { splitTool = .eraser } label: {
                    Image(systemName: "eraser")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(splitTool == .eraser ? palette.accentBlue : palette.secondaryText)
                }
                Divider().frame(height: 14)
                Text(document.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)
                Button { onSwapWithPrimary() } label: {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.accentBlue)
                }
                .help("Swap with main note")
                Button { onClose() } label: {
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
        .onChange(of: document.id) { _, _ in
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
        .preferredColorScheme(palette.isDark ? .dark : .light)
    }
}

private struct AudioRecordingsSheet: View {
    @Binding var document: VeritasDocument
    let assetDirectory: URL
    @ObservedObject var audioManager: AudioSyncManager
    let palette: VeritasThemePalette
    var onSave: () -> Void = {}
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if audioManager.durationSeconds > 0 {
                    Section("Playback & Scrubbing") {
                        VStack(spacing: 8) {
                            Slider(
                                value: Binding(
                                    get: { audioManager.currentTimeSeconds },
                                    set: { audioManager.seek(to: $0) }
                                ),
                                in: 0...max(audioManager.durationSeconds, 0.1)
                            )
                            HStack {
                                Text(formatTime(audioManager.currentTimeSeconds))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(palette.secondaryText)
                                Spacer()
                                Button { audioManager.skip(by: -15) } label: {
                                    Image(systemName: "gobackward.15")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)

                                Button {
                                    if let url = audioManager.activeTrackURL ?? document.audioTracks.first.map({ assetDirectory.appendingPathComponent($0.filename) }) {
                                        audioManager.playOrPause(url: url)
                                    }
                                } label: {
                                    Image(systemName: audioManager.isPlaying ? "pause.fill" : "play.fill")
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)

                                Button { audioManager.skip(by: 15) } label: {
                                    Image(systemName: "goforward.15")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)

                                Spacer()
                                Text(formatTime(audioManager.durationSeconds))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(palette.secondaryText)
                            }
                            HStack(spacing: 6) {
                                Text("Speed:")
                                    .font(.caption)
                                    .foregroundStyle(palette.secondaryText)
                                ForEach([Float(0.5), 1.0, 1.25, 1.5, 2.0], id: \.self) { rate in
                                    Button(String(format: "%.2gx", rate)) {
                                        audioManager.setPlaybackRate(rate)
                                    }
                                    .font(.caption2.weight(.semibold))
                                    .buttonStyle(.bordered)
                                    .tint(abs(audioManager.playbackRate - rate) < 0.05 ? palette.accentBlue : .secondary)
                                    .controlSize(.mini)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                if let err = audioManager.lastError {
                    Section {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }

                Section("Recordings (\(document.audioTracks.count))") {
                    ForEach(document.audioTracks.indices, id: \.self) { idx in
                        let track = document.audioTracks[idx]
                        let fileURL = assetDirectory.appendingPathComponent(track.filename)
                        let isActiveTrack = audioManager.activeTrackURL == fileURL
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Button {
                                    audioManager.playOrPause(url: fileURL)
                                } label: {
                                    Image(systemName: (isActiveTrack && audioManager.isPlaying) ? "pause.circle.fill" : "play.circle.fill")
                                        .font(.title2)
                                        .foregroundStyle(palette.accentBlue)
                                }
                                VStack(alignment: .leading) {
                                    Text(track.filename).font(.subheadline.weight(.semibold))
                                    Text("\(Int(track.durationSeconds))s recorded")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button {
                                    Task {
                                        let segs = await audioManager.transcribeOnDevice(
                                            url: fileURL,
                                            localeIdentifier: document.handwritingLanguage
                                        )
                                        if idx < document.audioTracks.count {
                                            document.audioTracks[idx].transcriptSegments = segs
                                            onSave()
                                        }
                                    }
                                } label: {
                                    if audioManager.isTranscribing {
                                        ProgressView().controlSize(.mini)
                                    } else {
                                        Text("Transcribe Offline")
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                                .disabled(audioManager.isTranscribing)
                            }

                            if !track.transcriptSegments.isEmpty {
                                Divider()
                                ForEach(track.transcriptSegments, id: \.startSeconds) { seg in
                                    let isSpokenNow = isActiveTrack && audioManager.isPlaying
                                        && audioManager.currentTimeSeconds >= seg.startSeconds
                                        && audioManager.currentTimeSeconds <= max(seg.endSeconds, seg.startSeconds + 0.5)
                                    Button {
                                        audioManager.playOrPause(url: fileURL, seekTo: seg.startSeconds)
                                    } label: {
                                        HStack(alignment: .top, spacing: 6) {
                                            Text(formatTime(seg.startSeconds))
                                                .font(.caption2.monospacedDigit())
                                                .foregroundStyle(isSpokenNow ? .white : .blue)
                                            Text(seg.text)
                                                .font(.caption)
                                                .foregroundStyle(isSpokenNow ? .white : .primary)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 3)
                                        .background(isSpokenNow ? palette.accentBlue : .clear, in: RoundedRectangle(cornerRadius: 6))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                if isActiveTrack { audioManager.stopPlayback() }
                                try? FileManager.default.removeItem(at: fileURL)
                                document.audioTracks.remove(at: idx)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                }
            }
            .navigationTitle("Audio & Transcript")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .preferredColorScheme(palette.isDark ? .dark : .light)
    }

    private func formatTime(_ secs: Double) -> String {
        let s = max(0, Int(secs.rounded()))
        return String(format: "%02d:%02d", s / 60, s % 60)
    }
}

private struct PDFImportDocumentPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.pdf], asCopy: true)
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

private struct PhotoLibraryPickerView: UIViewControllerRepresentable {
    let onSelect: ([UIImage]) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.filter = .images
        config.selectionLimit = 4
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        private final class DataCollector: @unchecked Sendable {
            let lock = NSLock()
            var items: [Data] = []
        }

        let parent: PhotoLibraryPickerView
        init(parent: PhotoLibraryPickerView) { self.parent = parent }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            guard !results.isEmpty else {
                DispatchQueue.main.async { self.parent.dismiss() }
                return
            }
            let group = DispatchGroup()
            let collector = DataCollector()
            for r in results {
                let provider = r.itemProvider
                if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    group.enter()
                    provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                        if let data {
                            collector.lock.lock()
                            collector.items.append(data)
                            collector.lock.unlock()
                        }
                        group.leave()
                    }
                }
            }
            group.notify(queue: .main) {
                let images = collector.items.compactMap { UIImage(data: $0) }
                if !images.isEmpty {
                    self.parent.onSelect(images)
                }
                self.parent.dismiss()
            }
        }
    }
}

private struct ImageFileDocumentPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.image], asCopy: true)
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

#if canImport(VisionKit) && !targetEnvironment(macCatalyst)
private struct DocumentCameraScannerView: UIViewControllerRepresentable {
    let onScan: ([UIImage]) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let scanner = VNDocumentCameraViewController()
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ uiViewController: VNDocumentCameraViewController, context: Context) {}

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let parent: DocumentCameraScannerView
        init(parent: DocumentCameraScannerView) { self.parent = parent }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
            parent.dismiss()
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
            AppLogManager.shared.log(.error, category: "SCAN", "Document scan failed: \(error.localizedDescription)")
            parent.dismiss()
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            var imgs: [UIImage] = []
            for idx in 0..<scan.pageCount {
                imgs.append(scan.imageOfPage(at: idx))
            }
            parent.onScan(imgs)
            parent.dismiss()
        }
    }
}
#endif
