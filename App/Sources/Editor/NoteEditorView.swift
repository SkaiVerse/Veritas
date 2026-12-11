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

/// Isolates each editor layer into its own tiny SwiftUI view body so Release `-O`
/// builds never overflow the 1 MB main-thread stack constructing `primaryEditorCanvas`.
private struct IsolatedEditorNode<Content: View>: View {
    let build: () -> Content
    init(@ViewBuilder _ build: @escaping () -> Content) {
        self.build = build
    }
    var body: some View { build() }
}

private struct LazyTypeErasedNode: View {
    let build: () -> AnyView
    init<V: View>(@ViewBuilder _ build: @escaping () -> V) {
        self.build = { AnyView(build()) }
    }
    var body: some View { build() }
}

@MainActor
private enum EditorOpenBreadcrumbs {
    private static var lastDocID: UUID?
    static func recordCanvasEntry(docID: UUID, mode: CanvasLayoutMode) {
        guard lastDocID != docID else { return }
        lastDocID = docID
        AppLogManager.shared.logSync(.info, category: "CANVAS", "Entered primaryEditorCanvas (mode=\(mode.rawValue))")
    }
}

/// Primary Veritas note editor hosting the 240Hz UIKit+Metal vector ink engine,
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

    private struct EditorUndoSnapshot {
        let document: VeritasDocument
        let lassoStrokeIDs: [UUID]
        let lassoShapeIDs: [UUID]
        let lassoTextBoxIDs: [UUID]
        let lassoImageIDs: [UUID]
        let lassoStickerIDs: [UUID]
        let lassoMediaIDs: [UUID]
        let lassoTapeIDs: [UUID]
        let lassoPolygon: [Vec2]
        let lassoRect: RectD
    }

    // History stacks (2-finger Undo / 3-finger Redo — syncs Lasso selection bounds too!)
    @State private var undoStack: [EditorUndoSnapshot] = []
    @State private var redoStack: [EditorUndoSnapshot] = []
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
    @State private var showStickerDrawer = false
    @State private var showEmbedArticleAlert = false
    @State private var showEmbedVideoSheet = false
    @State private var embedArticleTitleInput = ""
    @State private var embedArticleURLInput = ""
    @State private var embedVideoURLInput = ""
    @State private var embedVideoTitleInput = ""
    @State private var showVideoFilePicker = false
    @State private var activeWebArticleEmbed: MediaEmbedObject?
    @State private var activeVideoEmbed: MediaEmbedObject?
    @State private var selectedImageID: UUID?
    @State private var selectedStickerID: UUID?
    @State private var selectedMediaEmbedID: UUID?
    @State private var selectedWhiteboardPDFPageID: UUID?
    @State private var liveWhiteboardPDFRect: (id: UUID, rect: RectD)?
    @State private var committedWhiteboardPDFOverrides: [UUID: RectD] = [:]
    @State private var pdfDragStartRect: RectD?
    @State private var liveStickerTransform: (id: UUID, rect: RectD)?
    @State private var committedStickerOverrides: [UUID: RectD] = [:]
    @State private var committedTextBoxOverrides: [UUID: RectD] = [:]
    @State private var directDraggedStickerID: UUID?
    @State private var directStickerDragDelta: Vec2 = .zero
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
    @State private var shapeDragStartVertices: [Vec2]?
    @State private var shapeRotateStartAngle: Double?
    @State private var liveShapeTransform: (id: UUID, rect: RectD, rotation: Double)?
    @State private var liveArrowTransform: (id: UUID, start: Vec2, end: Vec2, control: Vec2?)?
    @State private var arrowDragStart: (start: Vec2, end: Vec2, control: Vec2?)?

    // Eraser gesture batching (1 undo + 1 async save per swipe -> zero lag)
    @State private var hasPushedUndoInEraseGesture = false
    @State private var didEraseMutateDocument = false
    @State private var activePartialEraseMaskIndexByShape: [UUID: Int] = [:]

    // Lasso selection box & translation (`Tools.mp4` + `23-45-43_1.mp4`)
    enum LassoCombineMode {
        case replace, add, subtract
    }
    @State private var lassoCombineMode: LassoCombineMode = .replace
    @State private var lassoSelectedStrokeIDs: [UUID] = []
    @State private var lassoSelectedShapeIDs: [UUID] = []
    @State private var lassoSelectedTextBoxIDs: [UUID] = []
    @State private var lassoSelectedImageIDs: [UUID] = []
    @State private var lassoSelectedStickerIDs: [UUID] = []
    @State private var lassoSelectedMediaIDs: [UUID] = []
    @State private var lassoSelectedTapeIDs: [UUID] = []
    @State private var lassoSelectedPDFPageIDs: [UUID] = []
    @State private var lassoSelectedMindMapIDs: [UUID] = []
    @State private var lassoSelectedPinIDs: [UUID] = []
    @State private var lassoSelectionPolygon: [Vec2] = []
    @State private var lassoSelectionRect: RectD = .zero
    @State private var lassoDragTranslationCanvas: Vec2 = .zero
    @State private var copiedLassoPayload: (strokes: [InkStroke], shapes: [ShapeObject], textBoxes: [NoteTextBox], images: [VeritasImageObject], stickers: [StickerObject], mediaEmbeds: [MediaEmbedObject], tapes: [TapeStrip], mindMaps: [VeritasMindMapObject], pins: [VeritasPinObject])?
    @State private var pendingPasteCanvasPoint: Vec2? = nil
    @State private var showLassoStylePopover = false
    @State private var lassoStrokeWidthSlider: Double = 3.1875
    @State private var lassoCustomColor: Color = .blue
    @State private var hasPushedLassoStyleUndo = false
    @State private var lassoFillOpacity: Double = 1.0
    @State private var lassoCustomFillColor: Color = .blue
    @State private var hasPushedLassoFillUndo = false
    @State private var lassoTapeWidthSlider: Double = 24.0
    @State private var hasPushedLassoTapeWidthUndo = false
    @State private var lassoCommittedShapeOverrides: [UUID: ShapeObject] = [:]
    @State private var focusedSplitPaneIsSecondary = false
    @State private var splitActionTargetsSecondary = false
    @State private var canSplitUndo = false
    @State private var canSplitRedo = false
    @State private var splitUndoNonce = 0
    @State private var splitRedoNonce = 0
    @State private var showShapeActionFillPopover = false
    @State private var showShapeActionStrokePopover = false
    @State private var hasPushedShapeStrokeUndo = false
    @State private var actionCustomFillColor: Color = .blue
    @State private var actionShapeFillOpacity: Double = 1.0
    @State private var hasPushedShapeFillUndo = false
    @State private var actionCustomStrokeColor: Color = .black
    @State private var showTextActionColorPopover = false
    @State private var actionCustomTextColor: Color = .black
    @State private var isConvertingHandwriting = false
    @State private var hasAppliedInitialCentering = false
    @State private var hasAppliedInitialSearchJump = false
    @State private var userHasManuallyNavigated = false
    @State private var viewportSyncTick: Int = 0
    @ObservedObject private var modifierTracker = VeritasFingerModifierTracker.shared

    private static let allSystemFontFamilies: [String] = {
        var fams = UIFont.familyNames
        if !fams.contains("Inter") { fams.append("Inter") }
        return fams.sorted()
    }()

    // Native UITextView Text Box editor state & clipboard
    @State private var selectedTextBoxID: UUID?
    @State private var editingTextBoxID: UUID?
    @State private var copiedTextBoxPayload: NoteTextBox?
    @State private var showTextFontPopover = false
    @State private var fontSearchQuery = ""
    @State private var textBoxWidthDragStart: (id: UUID, width: Double)?

    // Audio playback / transcript sheet
    @State private var showAudioSheet = false
    @State private var toastMessage: String?
    @State private var toolbarDockDropTarget: ToolbarDockEdge? = nil

    // Apple Pencil Pro Squeeze Arch Menu
    @State private var showSqueezeArchMenu = false
    @State private var squeezeArchAnchorPoint: CGPoint = .zero
    @State private var lastPencilSqueezeAt: Date = .distantPast

    // Floating Calculator, Compass, Tables, Mind Maps & Pins
    @State private var showCalculator = false
    @State private var showCompassOverlay = false
    @State private var compassCenterCanvas: Vec2 = Vec2(306, 360)
    @State private var compassRadiusCanvas: Double = 110
    @State private var showPinsPanel = false
    @State private var editingPinID: UUID?
    @State private var selectedTableID: UUID?
    @State private var editingTableCell: VeritasTableCellSelection?
    @State private var selectedMindMapNodeRef: VeritasMindMapNodeSelection?
    @State private var longPressCanvasMenuPoint: Vec2?

    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.scenePhase) private var scenePhase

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

    private var currentCompassGeometry: ActiveCompassGeometry? {
        guard showCompassOverlay else { return nil }
        return ActiveCompassGeometry(
            center: compassCenterCanvas,
            radius: compassRadiusCanvas,
            snapThresholdCanvas: 24.0 / max(Double(viewport.zoom), 0.25)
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
        let base = GeometryReader { rootGeo in
            ZStack {
                splitPaneContainerView
                    .frame(width: rootGeo.size.width, height: rootGeo.size.height)
                if isDualCanvasSplit {
                    unifiedSplitChromeOverlay(rootSize: rootGeo.size)
                        .frame(width: rootGeo.size.width, height: rootGeo.size.height)
                }
            }
        }
        .ignoresSafeArea(.all, edges: .bottom)
        .background(palette.libraryBackground.ignoresSafeArea())
        .preferredColorScheme(palette.isDark ? .dark : .light)
        .statusBarHidden(!settings.showStatusBarInEditor)
        return attachSecondarySheets(to: attachMediaSheets(to: attachLifecycleHooks(to: base)))
    }

    private var isDualCanvasSplit: Bool {
        guard let sec = secondaryDocument else { return false }
        return document.layoutMode != .textDocument && sec.layoutMode != .textDocument
    }

    @ViewBuilder
    private var splitPaneContainerView: some View {
        HStack(spacing: 2) {
            Group {
                if document.layoutMode == .textDocument {
                    LazyTypeErasedNode {
                        TextDocumentEditorView(
                            document: $document,
                            settings: $settings,
                            store: store,
                            ocrIndexer: ocrIndexer,
                            audioManager: audioManager,
                            palette: palette,
                            assetDirectory: assetDirectory,
                            hasNoteSwitcherTarget: !allSummaries.isEmpty,
                            onBack: { dismissPrimaryEditor() },
                            onToggleSwitcher: {
                                withAnimation(.spring(response: 0.28)) { showNoteSwitcher.toggle() }
                            },
                            onSaveDocument: { updated in onSaveDocument(updated) },
                            onOpenSettings: { onOpenSettings() },
                            onOpenTemplates: {
                                splitActionTargetsSecondary = false
                                showPaperTemplateSheet = true
                            },
                            onOpenAudioSheet: {
                                splitActionTargetsSecondary = false
                                showAudioSheet = true
                            },
                            onInsertPhotoLibrary: {
                                splitActionTargetsSecondary = false
                                showPhotoPicker = true
                            },
                            onInsertImageFile: {
                                splitActionTargetsSecondary = false
                                showImageFilePicker = true
                            },
                            onScanDocument: {
                                #if canImport(VisionKit) && !targetEnvironment(macCatalyst)
                                if VNDocumentCameraViewController.isSupported {
                                    splitActionTargetsSecondary = false
                                    showDocumentScanner = true
                                }
                                #endif
                            },
                            onExportPDF: { exportVectorPDFToShareSheet(fromSecondary: false) },
                            onExportVeritas: { exportVeritasNoteToShareSheet(fromSecondary: false) }
                        )
                        .overlay {
                            if showNoteSwitcher {
                                noteSwitcherDrawerOverlay
                            }
                        }
                    }
                } else {
                    LazyTypeErasedNode {
                        primaryEditorCanvas
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(
                RoundedRectangle(cornerRadius: 2)
                    .stroke(secondaryDocument != nil && !focusedSplitPaneIsSecondary ? palette.accentBlue.opacity(0.45) : Color.clear, lineWidth: 2)
                    .allowsHitTesting(false)
            )
            if let secondaryBinding = secondaryDocumentBinding {
                Divider().overlay(palette.accentBlue)
                LazyTypeErasedNode {
                    SecondarySplitPaneView(
                        document: secondaryBinding,
                        settingsBinding: $settings,
                        store: store,
                        ocrIndexer: ocrIndexer,
                        audioManager: audioManager,
                        palette: palette,
                        contentMatchesTheme: settings.contentMatchesTheme,
                        assetDirectory: store.assetDirectory(for: secondaryBinding.wrappedValue.id),
                        stickersDirectory: store.stickersDirectory,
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
                        calibrationPreset: calibrationPreset,
                        settings: settings,
                        isPrimaryTextDoc: document.layoutMode == .textDocument,
                        isDualCanvasSplit: isDualCanvasSplit,
                        activeToolBinding: $activeTool,
                        isRulerVisibleBinding: $showRulerPersistent,
                        isCompassVisibleBinding: $showCompassOverlay,
                        eraserModeBinding: $eraserMode,
                        eraserRadiusBinding: $eraserRadius,
                        styleStateBinding: $styleState,
                        calibrationPresetBinding: $calibrationPreset,
                        isFocusedPane: focusedSplitPaneIsSecondary,
                        canUndoExternal: $canSplitUndo,
                        canRedoExternal: $canSplitRedo,
                        externalUndoTrigger: splitUndoNonce,
                        externalRedoTrigger: splitRedoNonce,
                        onFocusPane: {
                            focusedSplitPaneIsSecondary = true
                        },
                        onSaveDebounced: { updated in
                            store.scheduleSaveDocument(updated, debounce: 0.35)
                        },
                        onOpenSettings: {
                            onOpenSettings()
                        },
                        onOpenTemplates: {
                            splitActionTargetsSecondary = true
                            showPaperTemplateSheet = true
                        },
                        onOpenAudioSheet: {
                            splitActionTargetsSecondary = true
                            showAudioSheet = true
                        },
                        onInsertPhotoLibrary: {
                            splitActionTargetsSecondary = true
                            showPhotoPicker = true
                        },
                        onInsertImageFile: {
                            splitActionTargetsSecondary = true
                            showImageFilePicker = true
                        },
                        onScanDocument: {
                            #if canImport(VisionKit) && !targetEnvironment(macCatalyst)
                            if VNDocumentCameraViewController.isSupported {
                                splitActionTargetsSecondary = true
                                showDocumentScanner = true
                            }
                            #endif
                        },
                        onExportPDF: {
                            exportVectorPDFToShareSheet(fromSecondary: true)
                        },
                        onExportVeritas: {
                            exportVeritasNoteToShareSheet(fromSecondary: true)
                        },
                        onPencilDoubleTap: {
                            focusedSplitPaneIsSecondary = true
                            togglePencilEraser()
                        },
                        onPencilSqueezePalette: { localPt, paneSize in
                            focusedSplitPaneIsSecondary = true
                            let pt = localPt ?? CGPoint(x: paneSize.width * 0.5, y: paneSize.height * 0.45)
                            togglePencilSqueezeArchMenu(at: CGPoint(x: pt.x + paneSize.width + 2, y: pt.y))
                        },
                        onSwapWithPrimary: {
                            swapPrimaryAndSecondaryDocuments()
                        },
                        onClose: {
                            closeSecondaryDocument()
                        },
                        onTapSyncedAudio: { offsetSeconds in
                            if audioManager.isRecording {
                                showToast("Recording active — stop recording to play synced audio")
                            } else {
                                showToast("Audio at \(Int(offsetSeconds))s")
                            }
                        },
                        onToast: { msg in
                            showToast(msg)
                        }
                    )
                }
                .id(secondaryBinding.wrappedValue.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func attachLifecycleHooks<V: View>(to content: V) -> some View {
        content
            .onAppear { handleEditorAppear() }
            .onDisappear { handleEditorDisappear() }
            .onChange(of: settings.keepScreenAwake) { _, awake in
                UIApplication.shared.isIdleTimerDisabled = awake
            }
            .onChange(of: document.paperColor) { _, _ in
                syncDefaultColorsToThemeIfNeeded()
                document.modifiedAt = Date()
                onSaveDocument(document)
            }
            .onChange(of: settings.contentMatchesTheme) { _, _ in
                syncDefaultColorsToThemeIfNeeded()
            }
            .onChange(of: document.id) { _, _ in
                handleDocumentIDChanged()
            }
            .onChange(of: showRulerPersistent) { _, shown in
                if shown {
                    rulerCenter = CGPoint(x: containerSize.width * 0.5, y: containerSize.height * 0.5)
                }
            }
            .onChange(of: showCompassOverlay) { _, shown in
                if shown && containerSize.width > 120 && containerSize.height > 120 {
                    compassCenterCanvas = viewport.viewToCanvas(CGPoint(x: containerSize.width * 0.5, y: containerSize.height * 0.45))
                }
            }
            .onChange(of: activeTool) { _, newTool in
                handleActiveToolChanged(newTool)
            }
            .onChange(of: selectedShapeID) { _, _ in
                showShapeActionFillPopover = false
                showShapeActionStrokePopover = false
                shapeDragStartRect = nil
                shapeRotateStartAngle = nil
                arrowDragStart = nil
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active {
                    syncLastViewportToDocument(size: containerSize)
                    onSaveDocument(document)
                }
            }
            .task(id: viewportSyncTick) {
                guard viewportSyncTick > 0 else { return }
                try? await Task.sleep(nanoseconds: 850_000_000)
                guard !Task.isCancelled else { return }
                syncLastViewportToDocument(size: containerSize)
                store.scheduleSaveDocument(document, debounce: 0.15)
            }
    }

    private func attachMediaSheets<V: View>(to content: V) -> some View {
        content
            .confirmationDialog("Insert into Note", isPresented: $showInsertActionDialog, titleVisibility: .visible) {
                insertActionButtons
            }
            .sheet(isPresented: $showStickerDrawer) {
                VeritasStickerDrawerSheet(
                    stickersDirectory: store.stickersDirectory,
                    palette: palette,
                    onPickBuiltIn: { insertBuiltInSticker($0) },
                    onPickCustom: { insertCustomSticker($0) }
                )
            }
            .sheet(isPresented: $showEmbedArticleAlert) {
                EmbedWebArticleSheet(palette: palette) { urlStr, title in
                    insertMediaEmbed(kind: .webArticle, title: title, urlString: urlStr, assetFilename: nil, thumbFilename: nil)
                }
            }
            .sheet(isPresented: $showEmbedVideoSheet) {
                EmbedVideoSheet(
                    palette: palette,
                    onEmbedURL: { urlStr, title in
                        insertMediaEmbed(kind: .videoURL, title: title, urlString: urlStr, assetFilename: nil, thumbFilename: nil)
                    },
                    onPickPhotoVideo: { tempURL, title in
                        importLocalVideoIntoCurrentNote(url: tempURL, customTitle: title)
                    },
                    onBrowseFilesVideo: {
                        showVideoFilePicker = true
                    }
                )
            }
            .sheet(isPresented: $showVideoFilePicker) {
                VideoFileDocumentPicker { url in
                    importLocalVideoIntoCurrentNote(url: url, customTitle: url.deletingPathExtension().lastPathComponent)
                }
            }
            .sheet(item: $activeWebArticleEmbed) { embed in
                if let urlStr = embed.urlString, let url = URL(string: urlStr) {
                    EmbeddedWebViewerSheet(title: embed.title, url: url)
                } else {
                    Text("Invalid Article URL")
                }
            }
            .sheet(item: $activeVideoEmbed) { embed in
                if embed.kind == .videoFile, let assetName = embed.assetFilename {
                    EmbeddedAVPlayerSheet(title: embed.title, videoURL: assetDirectory.appendingPathComponent(assetName))
                } else if let urlStr = embed.urlString, let url = URL(string: urlStr) {
                    EmbeddedWebViewerSheet(title: embed.title, url: url)
                } else {
                    Text("Video unavailable")
                }
            }
    }

    private func attachSecondarySheets<V: View>(to content: V) -> some View {
        let useSecondary = splitActionTargetsSecondary && secondaryDocument != nil
        let targetDocBinding = useSecondary ? (secondaryDocumentBinding ?? $document) : $document
        let targetAssetDir = useSecondary ? store.assetDirectory(for: targetDocBinding.wrappedValue.id) : assetDirectory

        return content
            .sheet(isPresented: $showPaperTemplateSheet) {
                PaperTemplateConfigSheet(document: targetDocBinding, palette: palette)
                    .onDisappear {
                        if useSecondary {
                            if var sec = secondaryDocument {
                                sec.modifiedAt = Date()
                                secondaryDocument = sec
                                store.scheduleSaveDocument(sec, debounce: 0.15)
                            }
                            splitActionTargetsSecondary = false
                        } else {
                            document.modifiedAt = Date()
                            onSaveDocument(document)
                        }
                    }
            }
            .sheet(isPresented: $showAudioSheet) {
                AudioRecordingsSheet(
                    document: targetDocBinding,
                    assetDirectory: targetAssetDir,
                    audioManager: audioManager,
                    palette: palette,
                    onSave: {
                        if useSecondary {
                            if var sec = secondaryDocument {
                                sec.modifiedAt = Date()
                                secondaryDocument = sec
                                store.scheduleSaveDocument(sec, debounce: 0.15)
                            }
                        } else {
                            document.modifiedAt = Date()
                            onSaveDocument(document)
                        }
                    }
                )
                .onDisappear { splitActionTargetsSecondary = false }
            }
            .sheet(isPresented: $showPDFImportPicker) {
                PDFImportDocumentPicker { importPDFIntoCurrentNote(url: $0) }
            }
            .sheet(isPresented: $showPhotoPicker) {
                PhotoLibraryPickerView { images in
                    let toSec = splitActionTargetsSecondary && secondaryDocument != nil
                    for img in images { insertImageIntoCurrentNote(img, intoSecondary: toSec) }
                    splitActionTargetsSecondary = false
                }
            }
            .sheet(isPresented: $showImageFilePicker) {
                ImageFileDocumentPicker { url in
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                    let toSec = splitActionTargetsSecondary && secondaryDocument != nil
                    if let data = try? Data(contentsOf: url), let img = UIImage(data: data) {
                        insertImageIntoCurrentNote(img, intoSecondary: toSec)
                    }
                    splitActionTargetsSecondary = false
                    PDFAndExportManager.cleanupInboxDuplicateIfNeeded(url: url)
                }
            }
            #if canImport(VisionKit) && !targetEnvironment(macCatalyst)
            .fullScreenCover(isPresented: $showDocumentScanner) {
                DocumentCameraScannerView { scannedImages in
                    let toSec = splitActionTargetsSecondary && secondaryDocument != nil
                    for img in scannedImages { insertImageIntoCurrentNote(img, intoSecondary: toSec) }
                    splitActionTargetsSecondary = false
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

    private func handleEditorAppear() {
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
        hasAppliedInitialSearchJump = false
        if let jump = initialSearchJump {
            highlightedHitRect = jump
            if containerSize.width > 120 && containerSize.height > 120 {
                applyInitialSearchJumpIfNeeded(size: containerSize)
            }
        }
    }

    private func applyInitialSearchJumpIfNeeded(size: CGSize) {
        guard !hasAppliedInitialSearchJump,
              let jump = initialSearchJump,
              size.width > 120,
              size.height > 120 else { return }
        hasAppliedInitialSearchJump = true
        hasAppliedInitialCentering = true
        userHasManuallyNavigated = true
        highlightedHitRect = jump
        jumpToSearchTarget(
            pageIndex: jump.pageIndex,
            normRect: jump.normRect,
            containerSize: size,
            animated: false
        )
    }

    private func handleEditorDisappear() {
        syncLastViewportToDocument(size: containerSize)
        if !settings.keepScreenAwake {
            UIApplication.shared.isIdleTimerDisabled = false
        }
        if !didExplicitlyDismiss {
            onSaveDocument(document)
            ocrIndexer.indexEntireDocument(document)
        }
    }

    private func syncLastViewportToDocument(size: CGSize) {
        guard size.width > 120, size.height > 120 else { return }
        guard hasAppliedInitialCentering || hasAppliedInitialSearchJump || userHasManuallyNavigated else { return }
        let mid = viewport.viewToCanvas(CGPoint(x: size.width * 0.5, y: size.height * 0.45))
        document.lastViewportX = mid.x
        document.lastViewportY = mid.y
        document.lastViewportZoom = Double(viewport.zoom)
    }

    private func restoreSavedViewportIfAvailable(size: CGSize) -> Bool {
        guard size.width > 120, size.height > 120,
              let cx = document.lastViewportX,
              let cy = document.lastViewportY,
              let savedZoom = document.lastViewportZoom,
              savedZoom > 0.05 else {
            return false
        }
        let z = CGFloat(min(max(savedZoom, 0.10), 10.0))
        let ox = size.width * 0.5 - CGFloat(cx) * z
        let oy = size.height * 0.45 - CGFloat(cy) * z
        viewport = clampedViewport(
            CanvasViewportTransform(offset: CGPoint(x: ox, y: oy), zoom: z),
            containerWidth: size.width
        )
        if document.layoutMode != .whiteboard {
            currentPageIndex = pageIndex(at: Vec2(cx, cy))
        }
        return true
    }

    private func handleDocumentIDChanged() {
        viewportSyncTick = 0
        undoStack.removeAll()
        redoStack.removeAll()
        selectedShapeID = nil
        editingShapeLabelID = nil
        liveShapeTransform = nil
        liveArrowTransform = nil
        arrowDragStart = nil
        selectedTextBoxID = nil
        editingTextBoxID = nil
        clearLassoSelection()
        spatialIndex.rebuild(from: document.strokes)
        hasAppliedInitialCentering = false
        hasAppliedInitialSearchJump = false
        userHasManuallyNavigated = false
        if initialSearchJump != nil, containerSize.width > 120, containerSize.height > 120 {
            applyInitialSearchJumpIfNeeded(size: containerSize)
        } else if restoreSavedViewportIfAvailable(size: containerSize) {
            hasAppliedInitialCentering = true
            userHasManuallyNavigated = true
        } else {
            centerDocumentInViewport(size: containerSize)
            hasAppliedInitialCentering = true
        }
    }

    private func handleActiveToolChanged(_ newTool: ActiveEditorTool) {
        if [.pen, .fountain, .pencil, .calligraphy, .highlighter].contains(newTool) {
            previousInkTool = newTool
        }
        if newTool != .shapes {
            selectedShapeID = nil
            editingShapeLabelID = nil
            liveShapeTransform = nil
            liveArrowTransform = nil
            arrowDragStart = nil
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

    private func triggerInsertAfterDialogDismissal(_ action: @escaping () -> Void) {
        showInsertActionDialog = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
            action()
        }
    }

    @ViewBuilder
    private var insertActionButtons: some View {
        Button("Stickers") { triggerInsertAfterDialogDismissal { showStickerDrawer = true } }
        Button("Embed Web Article") {
            triggerInsertAfterDialogDismissal {
                embedArticleURLInput = ""
                embedArticleTitleInput = ""
                showEmbedArticleAlert = true
            }
        }
        Button("Embed Video") { triggerInsertAfterDialogDismissal { showEmbedVideoSheet = true } }
        Button("Import PDF Document") { triggerInsertAfterDialogDismissal { showPDFImportPicker = true } }
        Button("Choose Photo from Library") { triggerInsertAfterDialogDismissal { showPhotoPicker = true } }
        Button("Insert Image File") { triggerInsertAfterDialogDismissal { showImageFilePicker = true } }
        #if canImport(VisionKit) && !targetEnvironment(macCatalyst)
        if VNDocumentCameraViewController.isSupported {
            Button("Scan Document (Camera)") { triggerInsertAfterDialogDismissal { showDocumentScanner = true } }
        }
        #endif
        Button("Cancel", role: .cancel) {}
    }

    private var secondaryDocumentBinding: Binding<VeritasDocument>? {
        guard secondaryDocument != nil else { return nil }
        return Binding(
            get: { secondaryDocument ?? document },
            set: { updated in
                secondaryDocument = updated
                store.scheduleSaveDocument(updated, debounce: 0.35)
            }
        )
    }

    // MARK: - Primary Editor Canvas & Chrome

    private var primaryEditorCanvas: some View {
        let _ = EditorOpenBreadcrumbs.recordCanvasEntry(docID: document.id, mode: document.layoutMode)
        return GeometryReader { geo in
            ZStack {
                // 1. Opaque Paper Sheet Backing (BELOW PDFs so PDF pages are NEVER buried!)
                LazyTypeErasedNode {
                    PaperBackgroundFillLayer(
                        document: document,
                        palette: palette,
                        viewport: viewport
                    )
                }

                // 2. Imported PDF Vector Pages (VISIBLE above Paper Backing, below Ink & Annotations)
                LazyTypeErasedNode {
                    PDFBackgroundCanvasLayer(
                        document: document,
                        viewport: viewport,
                        assetDirectory: assetDirectory,
                        liveWhiteboardPDFTransform: liveWhiteboardPDFRect,
                        committedWhiteboardPDFOverrides: committedWhiteboardPDFOverrides,
                        lassoShiftedPDFPageIDs: Set(lassoSelectedPDFPageIDs),
                        lassoDragTranslation: lassoDragTranslationCanvas
                    )
                }

                // 3a. Pattern dots/lines/grid + Search Highlights
                LazyTypeErasedNode {
                    PaperCanvasUnderlayView(
                        document: document,
                        palette: palette,
                        viewport: viewport,
                        contentMatchesTheme: settings.contentMatchesTheme,
                        highlightedHitRect: highlightedHitRect,
                        assetDirectory: assetDirectory,
                        stickersDirectory: store.stickersDirectory,
                        liveShapeOverride: liveShapeTransform,
                        liveArrowOverride: liveArrowTransform,
                        lassoShiftedShapeIDs: Set(lassoSelectedShapeIDs),
                        lassoShiftedStickerIDs: Set(lassoSelectedStickerIDs),
                        lassoShiftedTapeIDs: Set(lassoSelectedTapeIDs),
                        lassoDragTranslation: lassoDragTranslationCanvas,
                        committedShapeOverrides: lassoCommittedShapeOverrides,
                        filterElementsAboveInk: false,
                        includePattern: true,
                        includeElements: false
                    )
                }

                // 3b. Elements ordered BELOW Ink (custom zOrder < inkZOrder + batched zOrder == inkZOrder shapes/images/stickers)
                LazyTypeErasedNode {
                    belowInkElementsLayer
                }

                // 4. 240Hz Raw UIKit Touch + Metal Vector Ink Layer (concrete IsolatedEditorNode keeps UIViewRepresentable identity)
                IsolatedEditorNode {
                    inkCanvasLayerView(containerWidth: geo.size.width)
                }

                // Floating 1-finger Tap-to-Paste menu pill at canvas tap location
                if let pastePt = pendingPasteCanvasPoint,
                   (copiedLassoPayload != nil || copiedTextBoxPayload != nil) {
                    LazyTypeErasedNode {
                        floatingPastePillView(pastePt: pastePt, containerSize: geo.size)
                    }
                }

                // 5. Above-Ink Elements (Shapes/Images/Stickers with zOrder > inkZOrder, TextBoxes/Media >= inkZOrder) + Selection Handles
                LazyTypeErasedNode {
                    interactiveOverlaysLayer
                }

                // 5a. Tables, Mind Maps & Pins
                LazyTypeErasedNode {
                    CanvasRichObjectsOverlayLayer(
                        document: $document,
                        viewport: viewport,
                        palette: palette,
                        isDarkPaper: document.paperColor.isDarkPaper,
                        contentMatchesTheme: settings.contentMatchesTheme,
                        selectedTableID: $selectedTableID,
                        editingCell: $editingTableCell,
                        selectedNodeRef: $selectedMindMapNodeRef,
                        editingPinID: $editingPinID,
                        containerSize: geo.size,
                        lassoShiftedMindMapIDs: Set(lassoSelectedMindMapIDs),
                        lassoShiftedPinIDs: Set(lassoSelectedPinIDs),
                        lassoDragTranslation: lassoDragTranslationCanvas,
                        clampTableRect: { rect in clampedEmbedRect(rect).rect },
                        onDuplicatePin: { pinID in
                            guard let src = document.pins.first(where: { $0.id == pinID }) else { return }
                            pushUndoSnapshot()
                            var copy = src
                            copy.id = UUID()
                            copy.title = src.title.isEmpty ? "Pin" : "\(src.title) Copy"
                            copy.position = Vec2(src.position.x + 28, src.position.y + 28)
                            document.pins.append(copy)
                            editingPinID = copy.id
                            document.modifiedAt = Date()
                            onSaveDocument(document)
                        },
                        onPushUndo: { pushUndoSnapshot() },
                        onSave: {
                            document.modifiedAt = Date()
                            onSaveDocument(document)
                        }
                    )
                }

                // 5b. Masking Tape ALWAYS stays at the very front above Text, Shapes, Images, Stickers, Ink, and Media
                LazyTypeErasedNode {
                    TapeCanvasOverlayView(
                        document: document,
                        viewport: viewport,
                        lassoShiftedTapeIDs: Set(lassoSelectedTapeIDs),
                        lassoDragTranslation: lassoDragTranslationCanvas
                    )
                    .allowsHitTesting(false)
                }

                // 6. Full-Viewport Compass Ruler Overlay (`Tools.mp4` 0:29–1:05)
                if showRulerAlongsideTools {
                    LazyTypeErasedNode {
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
                }

                // 6b. Interactive Drafting Compass, Long-Press Action Pill, Pins & Calculator Overlays
                if showCompassOverlay {
                    LazyTypeErasedNode {
                        compassOverlayLayer
                    }
                    .zIndex(39)
                }
                if showPinsPanel || showCalculator || longPressCanvasMenuPoint != nil {
                    LazyTypeErasedNode {
                        ZStack {
                            auxiliaryOverlaysLayer(containerSize: geo.size)
                        }
                    }
                    .zIndex(48)
                }

                // 7. Dockable 4-Edge Toolbar, Top Controls, Zoom Pill, Search, Text Bar & Drawers
                LazyTypeErasedNode {
                    editorChromeLayer(containerSize: geo.size)
                }
                .zIndex(42)

                // 7b. Apple Pencil Pro Squeeze Arch Menu anchored near hover pose (single / mixed mode)
                if !isDualCanvasSplit && showSqueezeArchMenu {
                    squeezeArchMenuOverlay(containerSize: geo.size)
                }

                // 8. Live Ink Calibration HUD overlay for Split View tuning
                if !isDualCanvasSplit && showCalibrationHUD {
                    InkCalibrationHUD(preset: $calibrationPreset, isPresented: $showCalibrationHUD)
                        .zIndex(50)
                }

                // 9. One-Finger Shift Constrain indicator pill + Transient Toast Notification
                if !isDualCanvasSplit && modifierTracker.isShiftHeldPublished && (activeTool == .shapes || selectedShapeID != nil) {
                    VStack {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 11, weight: .bold))
                            Text("1:1 Shift Lock")
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(palette.accentBlue.opacity(0.90), in: Capsule())
                        .shadow(color: .black.opacity(0.20), radius: 4, y: 2)
                        .padding(.top, 64)
                        Spacer()
                    }
                    .allowsHitTesting(false)
                    .zIndex(51)
                }

                if !isDualCanvasSplit, let toastMessage {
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
                if initialSearchJump != nil && !hasAppliedInitialSearchJump && geo.size.width > 120 && geo.size.height > 120 {
                    applyInitialSearchJumpIfNeeded(size: geo.size)
                } else if !hasAppliedInitialCentering && geo.size.width > 120 && geo.size.height > 120 {
                    if restoreSavedViewportIfAvailable(size: geo.size) {
                        hasAppliedInitialCentering = true
                        userHasManuallyNavigated = true
                    } else {
                        centerDocumentInViewport(size: geo.size)
                        hasAppliedInitialCentering = true
                    }
                }
            }
            .onChange(of: document.shapes) { _, latestShapes in
                guard !lassoCommittedShapeOverrides.isEmpty else { return }
                let shapeByID = Dictionary(uniqueKeysWithValues: latestShapes.map { ($0.id, $0) })
                for (id, ov) in lassoCommittedShapeOverrides {
                    if let cur = shapeByID[id] {
                        if abs(cur.rect.x - ov.rect.x) < 1e-4 && abs(cur.rect.y - ov.rect.y) < 1e-4 {
                            lassoCommittedShapeOverrides.removeValue(forKey: id)
                        }
                    } else {
                        lassoCommittedShapeOverrides.removeValue(forKey: id)
                    }
                }
            }
            .onChange(of: document.stickers) { _, latestStickers in
                guard !committedStickerOverrides.isEmpty else { return }
                let byID = Dictionary(uniqueKeysWithValues: latestStickers.map { ($0.id, $0) })
                for (id, ov) in committedStickerOverrides {
                    if let cur = byID[id] {
                        if abs(cur.rect.x - ov.x) < 1e-4 && abs(cur.rect.y - ov.y) < 1e-4 && abs(cur.rect.width - ov.width) < 1e-4 {
                            committedStickerOverrides.removeValue(forKey: id)
                        }
                    } else {
                        committedStickerOverrides.removeValue(forKey: id)
                    }
                }
            }
            .onChange(of: document.textBoxes) { _, latestBoxes in
                guard !committedTextBoxOverrides.isEmpty else { return }
                let byID = Dictionary(uniqueKeysWithValues: latestBoxes.map { ($0.id, $0) })
                for (id, ov) in committedTextBoxOverrides {
                    if let cur = byID[id] {
                        if abs(cur.rect.x - ov.x) < 1e-4 && abs(cur.rect.y - ov.y) < 1e-4 {
                            committedTextBoxOverrides.removeValue(forKey: id)
                        }
                    } else {
                        committedTextBoxOverrides.removeValue(forKey: id)
                    }
                }
            }
            .onChange(of: document.pages) { _, latestPages in
                guard !committedWhiteboardPDFOverrides.isEmpty else { return }
                let byID = Dictionary(uniqueKeysWithValues: latestPages.map { ($0.id, $0) })
                for (id, ov) in committedWhiteboardPDFOverrides {
                    if let cur = byID[id] {
                        if abs((cur.originX ?? 0.0) - ov.x) < 1e-4 && abs((cur.originY ?? 0.0) - ov.y) < 1e-4 && abs(cur.width - ov.width) < 1e-4 {
                            committedWhiteboardPDFOverrides.removeValue(forKey: id)
                        }
                    } else {
                        committedWhiteboardPDFOverrides.removeValue(forKey: id)
                    }
                }
            }
            .onChange(of: geo.size) { _, newSize in
                containerSize = newSize
                if newSize.width > 120 && newSize.height > 120 {
                    if initialSearchJump != nil && !hasAppliedInitialSearchJump {
                        applyInitialSearchJumpIfNeeded(size: newSize)
                    } else if !hasAppliedInitialCentering {
                        if restoreSavedViewportIfAvailable(size: newSize) {
                            hasAppliedInitialCentering = true
                            userHasManuallyNavigated = true
                        } else {
                            centerDocumentInViewport(size: newSize)
                            hasAppliedInitialCentering = true
                        }
                    } else if !userHasManuallyNavigated {
                        centerDocumentInViewport(size: newSize)
                        hasAppliedInitialCentering = true
                    } else {
                        viewport = clampedViewport(viewport, containerWidth: newSize.width)
                    }
                }
            }
        }
        .ignoresSafeArea(.keyboard, edges: .bottom)
    }

    // MARK: - Split Canvas Subviews for Fast Swift Type-Checking

    private func inkCanvasLayerView(containerWidth: CGFloat) -> some View {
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
            selectedStrokeIDs: {
                var ids = Set(lassoSelectedStrokeIDs)
                if let dragStID = directDraggedStickerID {
                    ids.formUnion(attachedStrokeIDs(for: [dragStID]))
                }
                return ids
            }(),
            selectedStrokeTranslation: directDraggedStickerID != nil ? directStickerDragDelta : lassoDragTranslationCanvas,
            existingTapes: document.tapes,
            layoutMode: document.layoutMode,
            basePageWidth: document.pages.first?.width ?? document.paperSize.pointSize.width,
            activeRulerGeometry: currentRulerGeometry,
            activeCompassGeometry: currentCompassGeometry,
            calibrationPreset: calibrationPreset,
            settings: settings,
            palette: palette,
            audioPlaybackHighlightTime: audioManager.isPlaying ? audioManager.currentTimeSeconds : nil,
            activeAudioTimeProvider: { audioManager.activeSyncTimestamp },
            pageIndexForPoint: { pageIndex(at: $0) },
            pageBoundsForPoint: document.layoutMode == .whiteboard ? nil : { pageBounds(at: $0) },
            isActiveSplitPane: secondaryDocument == nil || !focusedSplitPaneIsSecondary,
            shouldResignFirstResponderOnTouch: (
                editingTextBoxID != nil ||
                editingShapeLabelID != nil ||
                showInNoteSearch ||
                editingPinID != nil ||
                editingTableCell != nil
            ),
            onViewportChange: { newViewport in
                pendingPasteCanvasPoint = nil
                userHasManuallyNavigated = true
                viewport = clampedViewport(newViewport, containerWidth: containerWidth)
                if document.layoutMode != .whiteboard {
                    let midCanvas = viewport.viewToCanvas(CGPoint(x: containerSize.width * 0.5, y: containerSize.height * 0.45))
                    let visibleIdx = pageIndex(at: midCanvas)
                    if visibleIdx != currentPageIndex {
                        currentPageIndex = visibleIdx
                    }
                }
                viewportSyncTick &+= 1
            },
            onCommitStroke: { stroke in
                var committedStroke = stroke
                StickerMiniCanvasAttachmentHelper.attachStrokeIfEligible(
                    &committedStroke,
                    in: document.stickers,
                    layoutMode: document.layoutMode
                )
                pendingPasteCanvasPoint = nil
                selectedShapeID = nil
                liveArrowTransform = nil
                pushUndoSnapshot()
                hideNewNoteQuickBar = true
                document.strokes.append(committedStroke)
                appendPageIfTouchedLastPage(pageIndex: committedStroke.pageIndex)
                document.modifiedAt = Date()
                spatialIndex.insert(committedStroke)
                scheduleOCRAndSave(pageIndex: committedStroke.pageIndex)
            },
            onHoldShapeSnap: { rawStroke in
                pendingPasteCanvasPoint = nil
                handleHoldShapeSnap(rawStroke: rawStroke)
            },
            onCommitHoldSnappedLine: { start, end, color, width, dashPattern, pageIdx in
                commitHoldSnappedLine(
                    start: start,
                    end: end,
                    color: color,
                    width: width,
                    dashPattern: dashPattern,
                    pageIndex: pageIdx
                )
            },
            onStartDrawingInteraction: {
                focusedSplitPaneIsSecondary = false
                pendingPasteCanvasPoint = nil
                selectedShapeID = nil
                selectedWhiteboardPDFPageID = nil
                editingShapeLabelID = nil
                liveShapeTransform = nil
                liveArrowTransform = nil
                arrowDragStart = nil
                if showSqueezeArchMenu {
                    showSqueezeArchMenu = false
                }
            },
            onCreateInteractiveShape: { kind, rect, lineStart, lineEnd in
                pendingPasteCanvasPoint = nil
                pushUndoSnapshot()
                hideNewNoteQuickBar = true
                let pIdx = pageIndex(at: Vec2(rect.x, rect.y))
                var shape = ShapeObject(
                    kind: kind,
                    rect: rect,
                    strokeColor: canonicalColorForStorage(styleState.penColor),
                    fillColor: styleState.shapeFillColor,
                    strokeWidth: styleState.shapeHasStroke ? styleState.shapeStrokeWidth : 0.0,
                    dashPattern: styleState.dashPattern,
                    pageIndex: pIdx,
                    polygonSides: kind == .hexagon ? 6 : nil,
                    lineStart: lineStart,
                    lineEnd: lineEnd,
                    toolKind: .pen,
                    zOrder: -10.0
                )
                StickerMiniCanvasAttachmentHelper.attachShapeIfEligible(
                    &shape,
                    in: document.stickers,
                    layoutMode: document.layoutMode
                )
                document.shapes.append(shape)
                appendPageIfTouchedLastPage(pageIndex: pIdx)
                document.modifiedAt = Date()
                selectedTextBoxID = nil
                selectedImageID = nil
                selectedStickerID = nil
                selectedMediaEmbedID = nil
                clearLassoSelection()
                showShapeActionFillPopover = false
                showShapeActionStrokePopover = false
                shapeDragStartRect = nil
                shapeRotateStartAngle = nil
                arrowDragStart = nil
                selectedShapeID = shape.id
                AppLogManager.shared.logSync(.info, category: "SHAPE", "Created interactive shape \(kind.rawValue) on page \(shape.pageIndex + 1)")
                onSaveDocument(document)
            },
            onBeginEraseGesture: {
                focusedSplitPaneIsSecondary = false
                pendingPasteCanvasPoint = nil
                selectedShapeID = nil
                liveArrowTransform = nil
                hasPushedUndoInEraseGesture = false
                didEraseMutateDocument = false
                activePartialEraseMaskIndexByShape.removeAll()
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
            onFlushEraseBatch: { removedIDs, addedStrokes in
                guard !removedIDs.isEmpty || !addedStrokes.isEmpty else { return }
                if !hasPushedUndoInEraseGesture {
                    pushUndoSnapshot()
                    hasPushedUndoInEraseGesture = true
                }
                let removedSet = Set(removedIDs)
                document.strokes.removeAll { removedSet.contains($0.id) }
                document.strokes.append(contentsOf: addedStrokes)
                didEraseMutateDocument = true
            },
            onEraseShapesAndTapes: { a, b, radius, mode in
                eraseShapesAndTapes(from: a, to: b, radius: radius, mode: mode)
            },
            onEndEraseGesture: {
                activePartialEraseMaskIndexByShape.removeAll()
                if didEraseMutateDocument {
                    document.modifiedAt = Date()
                    let activePage = document.layoutMode == .whiteboard
                        ? 0
                        : pageIndex(at: viewport.viewToCanvas(CGPoint(x: containerSize.width * 0.5, y: containerSize.height * 0.45)))
                    scheduleOCRAndSave(pageIndex: activePage)
                    if activePage + 1 < document.pages.count {
                        ocrIndexer.scheduleIncrementalIndex(document: document, pageIndex: activePage + 1)
                    }
                    didEraseMutateDocument = false
                }
                hasPushedUndoInEraseGesture = false
            },
            onCompleteLasso: { polygon, selectedStrokeIDs in
                focusedSplitPaneIsSecondary = false
                pendingPasteCanvasPoint = nil
                handleLassoCompleted(polygon: polygon, strokeIDs: selectedStrokeIDs)
            },
            onUpdateLassoDrag: { translation, ended in
                pendingPasteCanvasPoint = nil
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
                focusedSplitPaneIsSecondary = false
                playFirstAudioTrack(seekTo: offsetSeconds)
            },
            onCreateTapeStrip: { points in
                focusedSplitPaneIsSecondary = false
                pendingPasteCanvasPoint = nil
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
                focusedSplitPaneIsSecondary = false
                if let idx = document.tapes.firstIndex(where: { $0.id == tapeID }) {
                    document.tapes[idx].isRevealed.toggle()
                    document.modifiedAt = Date()
                    onSaveDocument(document)
                }
            },
            onTapTextCanvas: { canvasPt in
                focusedSplitPaneIsSecondary = false
                pendingPasteCanvasPoint = nil
                handleTapTextCanvas(at: canvasPt)
            },
            onSingleFingerTapCanvas: { canvasPt in
                focusedSplitPaneIsSecondary = false
                handleFingerSingleTapOnCanvas(at: canvasPt)
            },
            onTapFillShape: { canvasPoint in
                focusedSplitPaneIsSecondary = false
                fillClosedShapeOrStroke(at: canvasPoint)
            },
            onTwoFingerUndo: {
                focusedSplitPaneIsSecondary = false
                performUndo()
            },
            onThreeFingerRedo: {
                focusedSplitPaneIsSecondary = false
                performRedo()
            },
            onPencilDoubleTap: {
                focusedSplitPaneIsSecondary = false
                togglePencilEraser()
            },
            onPencilSqueezePalette: { viewPt in
                focusedSplitPaneIsSecondary = false
                togglePencilSqueezeArchMenu(at: viewPt)
            },
            onMultiNoteSwitcher: {
                withAnimation(.spring(response: 0.28)) { showNoteSwitcher = true }
            },
            onLongPressBlankCanvas: { canvasPt in
                pendingPasteCanvasPoint = nil
                withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                    longPressCanvasMenuPoint = canvasPt
                }
            },
            viewportExternal: viewport
        )
    }

    private func floatingPastePillView(pastePt: Vec2, containerSize: CGSize) -> some View {
        let screenPt = viewport.canvasToView(pastePt)
        return HStack(spacing: 8) {
            Button {
                pasteClipboardAtCanvasPoint(pastePt)
            } label: {
                Label("Paste", systemImage: "doc.on.clipboard")
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
            }
            .buttonStyle(.plain)

            Button {
                pendingPasteCanvasPoint = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.bold())
                    .padding(6)
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(.white)
        .background(palette.accentBlue, in: Capsule())
        .shadow(radius: 8)
        .position(
            x: min(max(70, screenPt.x), max(70, containerSize.width - 70)),
            y: max(54, screenPt.y - 24)
        )
        .zIndex(45)
    }

    // MARK: - Interactive Overlays: Shapes (No-Vibration), Lasso Move, Word-Style Type Tool

    private var belowInkElementsLayer: some View {
        let inkZ = document.inkZOrder
        let directChildShapes = directDraggedStickerID.map { attachedShapeIDs(for: [$0]) } ?? []
        let lassoShiftedShapes = directDraggedStickerID != nil ? directChildShapes : Set(lassoSelectedShapeIDs)
        let lassoShiftedBoxes = Set(lassoSelectedTextBoxIDs)
        let shiftedStickers = Set(lassoSelectedStickerIDs)
        let shiftedTapes = Set(lassoSelectedTapeIDs)
        let activeElementDelta = directDraggedStickerID != nil ? directStickerDragDelta : lassoDragTranslationCanvas
        return ZStack(alignment: .topLeading) {
            ForEach(document.shapes.filter { $0.zOrder < inkZ }, id: \.id) { sh in
                PaperCanvasUnderlayView(
                    document: document,
                    palette: palette,
                    viewport: viewport,
                    contentMatchesTheme: settings.contentMatchesTheme,
                    highlightedHitRect: nil,
                    assetDirectory: assetDirectory,
                    stickersDirectory: store.stickersDirectory,
                    liveShapeOverride: liveShapeTransform,
                    liveArrowOverride: liveArrowTransform,
                    lassoShiftedShapeIDs: lassoShiftedShapes,
                    lassoShiftedStickerIDs: shiftedStickers,
                    lassoShiftedTapeIDs: shiftedTapes,
                    lassoDragTranslation: activeElementDelta,
                    committedShapeOverrides: lassoCommittedShapeOverrides,
                    filterElementsAboveInk: nil,
                    includePattern: false,
                    includeElements: true,
                    onlyItemID: sh.id,
                    editingShapeLabelID: editingShapeLabelID
                )
                .zIndex(sh.zOrder)
            }

            ForEach(document.images.filter { $0.zOrder < inkZ }, id: \.id) { img in
                PaperCanvasUnderlayView(
                    document: document,
                    palette: palette,
                    viewport: viewport,
                    contentMatchesTheme: settings.contentMatchesTheme,
                    highlightedHitRect: nil,
                    assetDirectory: assetDirectory,
                    stickersDirectory: store.stickersDirectory,
                    lassoShiftedShapeIDs: lassoShiftedShapes,
                    lassoShiftedStickerIDs: shiftedStickers,
                    lassoShiftedTapeIDs: shiftedTapes,
                    lassoDragTranslation: activeElementDelta,
                    filterElementsAboveInk: nil,
                    includePattern: false,
                    includeElements: true,
                    onlyItemID: img.id
                )
                .zIndex(img.zOrder)
            }

            ForEach(document.stickers.filter { $0.zOrder < inkZ }, id: \.id) { st in
                PaperCanvasUnderlayView(
                    document: document,
                    palette: palette,
                    viewport: viewport,
                    contentMatchesTheme: settings.contentMatchesTheme,
                    highlightedHitRect: nil,
                    assetDirectory: assetDirectory,
                    stickersDirectory: store.stickersDirectory,
                    liveStickerOverride: liveStickerTransform,
                    lassoShiftedShapeIDs: lassoShiftedShapes,
                    lassoShiftedStickerIDs: shiftedStickers,
                    lassoShiftedTapeIDs: shiftedTapes,
                    lassoDragTranslation: activeElementDelta,
                    committedStickerOverrides: committedStickerOverrides,
                    filterElementsAboveInk: nil,
                    includePattern: false,
                    includeElements: true,
                    onlyItemID: st.id
                )
                .zIndex(st.zOrder)
            }

            PaperCanvasUnderlayView(
                document: document,
                palette: palette,
                viewport: viewport,
                contentMatchesTheme: settings.contentMatchesTheme,
                highlightedHitRect: nil,
                assetDirectory: assetDirectory,
                stickersDirectory: store.stickersDirectory,
                liveShapeOverride: liveShapeTransform,
                liveArrowOverride: liveArrowTransform,
                liveStickerOverride: liveStickerTransform,
                lassoShiftedShapeIDs: lassoShiftedShapes,
                lassoShiftedStickerIDs: shiftedStickers,
                lassoShiftedTapeIDs: shiftedTapes,
                lassoDragTranslation: activeElementDelta,
                committedShapeOverrides: lassoCommittedShapeOverrides,
                committedStickerOverrides: committedStickerOverrides,
                filterElementsAboveInk: false,
                includePattern: false,
                includeElements: true,
                filterExactZOrder: inkZ,
                editingShapeLabelID: editingShapeLabelID
            )
            .zIndex(inkZ)

            textBoxOverlaysLayer(lassoShiftedBoxes: lassoShiftedBoxes, zFilterBelowInk: true)
            mediaEmbedOverlaysLayer(zFilterBelowInk: true)
        }
        .transaction { $0.animation = nil }
    }

    private var interactiveOverlaysLayer: some View {
        let inkZ = document.inkZOrder
        let directChildShapes = directDraggedStickerID.map { attachedShapeIDs(for: [$0]) } ?? []
        let lassoShiftedShapes = directDraggedStickerID != nil ? directChildShapes : Set(lassoSelectedShapeIDs)
        let lassoShiftedBoxes = Set(lassoSelectedTextBoxIDs)
        let shiftedStickers = Set(lassoSelectedStickerIDs)
        let shiftedTapes = Set(lassoSelectedTapeIDs)
        let activeElementDelta = directDraggedStickerID != nil ? directStickerDragDelta : lassoDragTranslationCanvas

        return ZStack(alignment: .topLeading) {
            ForEach(document.shapes.filter { $0.zOrder > inkZ }, id: \.id) { sh in
                PaperCanvasUnderlayView(
                    document: document,
                    palette: palette,
                    viewport: viewport,
                    contentMatchesTheme: settings.contentMatchesTheme,
                    highlightedHitRect: nil,
                    assetDirectory: assetDirectory,
                    stickersDirectory: store.stickersDirectory,
                    liveShapeOverride: liveShapeTransform,
                    liveArrowOverride: liveArrowTransform,
                    lassoShiftedShapeIDs: lassoShiftedShapes,
                    lassoShiftedStickerIDs: shiftedStickers,
                    lassoShiftedTapeIDs: shiftedTapes,
                    lassoDragTranslation: activeElementDelta,
                    committedShapeOverrides: lassoCommittedShapeOverrides,
                    filterElementsAboveInk: true,
                    includePattern: false,
                    includeElements: true,
                    onlyItemID: sh.id,
                    editingShapeLabelID: editingShapeLabelID
                )
                .zIndex(sh.zOrder)
            }

            ForEach(document.images.filter { $0.zOrder > inkZ }, id: \.id) { img in
                PaperCanvasUnderlayView(
                    document: document,
                    palette: palette,
                    viewport: viewport,
                    contentMatchesTheme: settings.contentMatchesTheme,
                    highlightedHitRect: nil,
                    assetDirectory: assetDirectory,
                    stickersDirectory: store.stickersDirectory,
                    lassoShiftedShapeIDs: lassoShiftedShapes,
                    lassoShiftedStickerIDs: shiftedStickers,
                    lassoShiftedTapeIDs: shiftedTapes,
                    lassoDragTranslation: activeElementDelta,
                    filterElementsAboveInk: true,
                    includePattern: false,
                    includeElements: true,
                    onlyItemID: img.id
                )
                .zIndex(img.zOrder)
            }

            ForEach(document.stickers.filter { $0.zOrder > inkZ }, id: \.id) { st in
                PaperCanvasUnderlayView(
                    document: document,
                    palette: palette,
                    viewport: viewport,
                    contentMatchesTheme: settings.contentMatchesTheme,
                    highlightedHitRect: nil,
                    assetDirectory: assetDirectory,
                    stickersDirectory: store.stickersDirectory,
                    liveStickerOverride: liveStickerTransform,
                    lassoShiftedShapeIDs: lassoShiftedShapes,
                    lassoShiftedStickerIDs: shiftedStickers,
                    lassoShiftedTapeIDs: shiftedTapes,
                    lassoDragTranslation: activeElementDelta,
                    committedStickerOverrides: committedStickerOverrides,
                    filterElementsAboveInk: true,
                    includePattern: false,
                    includeElements: true,
                    onlyItemID: st.id
                )
                .zIndex(st.zOrder)
            }

            mediaEmbedOverlaysLayer(zFilterBelowInk: false)
            textBoxOverlaysLayer(lassoShiftedBoxes: lassoShiftedBoxes, zFilterBelowInk: false)
            whiteboardPDFOverlaysLayer.zIndex(99_999)
            stickerOverlaysLayer.zIndex(100_000)
            shapeOverlaysLayer(lassoShiftedShapes: lassoShiftedShapes).zIndex(100_001)
            lassoSelectionOverlay.zIndex(100_002)
            embeddedImageOverlaysLayer.zIndex(100_003)
        }
        .transaction { $0.animation = nil }
    }

    @ViewBuilder
    private var stickerOverlaysLayer: some View {
        ForEach(document.stickers, id: \.id) { st in
            let committed = committedStickerOverrides[st.id]
            let baseRect = (liveStickerTransform?.id == st.id) ? liveStickerTransform!.rect : (committed ?? st.rect)
            let isLassoMoving = committed == nil && Set(lassoSelectedStickerIDs).contains(st.id) && !st.isLocked
            let dxCanvas = isLassoMoving ? lassoDragTranslationCanvas.x : 0
            let dyCanvas = isLassoMoving ? lassoDragTranslationCanvas.y : 0
            let tl = viewport.canvasToView(Vec2(baseRect.x + dxCanvas, baseRect.y + dyCanvas))
            let w = max(28, CGFloat(baseRect.width) * viewport.zoom)
            let h = max(28, CGFloat(baseRect.height) * viewport.zoom)
            let isSel = (selectedStickerID == st.id)

            if isSel {
                ZStack {
                    Color.white.opacity(0.001)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 4, coordinateSpace: .named("EditorCanvasSpace"))
                                .onChanged { val in
                                    guard !st.isLocked else { return }
                                    selectedStickerID = st.id
                                    selectedMediaEmbedID = nil
                                    selectedImageID = nil
                                    if imageDragStartRect == nil {
                                        pushUndoSnapshot()
                                        imageDragStartRect = st.rect
                                    }
                                    if let base = imageDragStartRect {
                                        let delta = Vec2(
                                            Double(val.translation.width / viewport.zoom),
                                            Double(val.translation.height / viewport.zoom)
                                        )
                                        let candidate = RectD(x: base.x + delta.x, y: base.y + delta.y, width: base.width, height: base.height)
                                        let clamped = clampedEmbedRect(candidate).rect
                                        let effectiveDelta = Vec2(clamped.x - base.x, clamped.y - base.y)
                                        liveStickerTransform = (id: st.id, rect: clamped)
                                        if isPaperCanvasSticker(st) {
                                            directDraggedStickerID = st.id
                                            directStickerDragDelta = effectiveDelta
                                        }
                                    }
                                }
                                .onEnded { _ in
                                    var tx = Transaction()
                                    tx.disablesAnimations = true
                                    withTransaction(tx) {
                                        if let fin = liveStickerTransform, fin.id == st.id,
                                           let idx = document.stickers.firstIndex(where: { $0.id == st.id }) {
                                            let finClamped = clampedEmbedRect(fin.rect)
                                            committedStickerOverrides[st.id] = finClamped.rect
                                            document.stickers[idx].rect = finClamped.rect
                                            document.stickers[idx].pageIndex = finClamped.pageIndex
                                        }
                                        if let draggedID = directDraggedStickerID {
                                            commitDirectStickerChildDrag(stickerID: draggedID, delta: directStickerDragDelta)
                                        }
                                        directDraggedStickerID = nil
                                        directStickerDragDelta = .zero
                                        imageDragStartRect = nil
                                        liveStickerTransform = nil
                                        document.modifiedAt = Date()
                                    }
                                    onSaveDocument(document)
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                        committedStickerOverrides.removeValue(forKey: st.id)
                                    }
                                }
                        )
                        .onTapGesture {
                            selectedImageID = nil
                            selectedMediaEmbedID = nil
                            selectedShapeID = nil
                            selectedStickerID = isSel ? nil : st.id
                        }

                    if isSel {
                        Rectangle()
                            .stroke(palette.accentBlue, style: StrokeStyle(lineWidth: 2, dash: [5, 3]))
                            .allowsHitTesting(false)
                        stickerResizeHandles(sticker: st, width: w, height: h)
                    }
                }
                .frame(width: w, height: h)
                .position(x: tl.x + w * 0.5, y: tl.y + h * 0.5)
            }
        }
    }

    @ViewBuilder
    private func stickerResizeHandles(sticker: StickerObject, width: CGFloat, height: CGFloat) -> some View {
        let corners: [(CGFloat, CGFloat)] = [(0, 0), (1, 0), (0, 1), (1, 1)]
        ForEach(0..<corners.count, id: \.self) { i in
            let corner = corners[i]
            ZStack {
                Color.clear
                    .frame(width: 48, height: 48)
                    .contentShape(Rectangle())
                Circle()
                    .fill(Color.white)
                    .overlay(Circle().stroke(palette.accentBlue, lineWidth: 2.2))
                    .frame(width: 18, height: 18)
                    .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
            }
            .highPriorityGesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named("EditorCanvasSpace"))
                    .onChanged { val in
                        if imageDragStartRect == nil {
                            pushUndoSnapshot()
                            imageDragStartRect = sticker.rect
                        }
                        guard let base = imageDragStartRect else { return }
                        let dx = Double(val.translation.width / viewport.zoom)
                        let aspect = base.height / max(base.width, 1.0)
                        let signedDx = corner.0 == 0 ? -dx : dx
                        let newW = max(28.0, base.width + signedDx)
                        let newH = max(28.0, newW * aspect)
                        let newX = corner.0 == 0 ? (base.maxX - newW) : base.x
                        let newY = corner.1 == 0 ? (base.maxY - newH) : base.y
                        let candidate = RectD(x: newX, y: newY, width: newW, height: newH)
                        let bounded = clampedEmbedResizeRect(candidate, pageIndex: pageIndex(at: Vec2(base.midX, base.midY)))
                        liveStickerTransform = (id: sticker.id, rect: bounded)
                    }
                    .onEnded { _ in
                        var tx = Transaction()
                        tx.disablesAnimations = true
                        withTransaction(tx) {
                            if let fin = liveStickerTransform, fin.id == sticker.id,
                               let idx = document.stickers.firstIndex(where: { $0.id == sticker.id }) {
                                committedStickerOverrides[sticker.id] = fin.rect
                                document.stickers[idx].rect = fin.rect
                            }
                            imageDragStartRect = nil
                            liveStickerTransform = nil
                            document.modifiedAt = Date()
                        }
                        onSaveDocument(document)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                            committedStickerOverrides.removeValue(forKey: sticker.id)
                        }
                    }
            )
            .position(x: corner.0 * width, y: corner.1 * height)
        }
    }

    @ViewBuilder
    private func mediaEmbedOverlaysLayer(zFilterBelowInk: Bool) -> some View {
        let inkZ = document.inkZOrder
        ForEach(document.mediaEmbeds.filter { zFilterBelowInk ? ($0.zOrder < inkZ) : ($0.zOrder >= inkZ) }, id: \.id) { embed in
            let isLassoMoving = Set(lassoSelectedMediaIDs).contains(embed.id)
            let dxCanvas = isLassoMoving ? lassoDragTranslationCanvas.x : 0
            let dyCanvas = isLassoMoving ? lassoDragTranslationCanvas.y : 0
            let tl = viewport.canvasToView(Vec2(embed.rect.x + dxCanvas, embed.rect.y + dyCanvas))
            let w = max(140, CGFloat(embed.rect.width) * viewport.zoom)
            let h = max(92, CGFloat(embed.rect.height) * viewport.zoom)
            let isSel = (selectedMediaEmbedID == embed.id)
            let handlePad: CGFloat = 18

            ZStack(alignment: .topLeading) {
                VStack(spacing: 0) {
                    // Dedicated header drag bar — padded clear of corner resize handles so dragging never conflicts
                    HStack(spacing: 6) {
                        Image(systemName: embed.kind == .webArticle ? "globe" : "play.rectangle.fill")
                            .font(.system(size: max(11, 13 * min(1.2, viewport.zoom))))
                            .foregroundStyle(palette.accentBlue)
                        Text(embed.title)
                            .font(.system(size: max(10, 12 * min(1.2, viewport.zoom)), weight: .semibold))
                            .foregroundStyle(palette.primaryText)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if !embed.isLocked {
                            Capsule()
                                .fill(palette.secondaryText.opacity(0.35))
                                .frame(width: 26, height: 4)
                        }
                        if isSel {
                            Button {
                                openMediaEmbed(embed)
                            } label: {
                                Image(systemName: "arrow.up.left.and.arrow.down.right")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(palette.accentBlue)
                                    .frame(width: 26, height: 24)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.leading, isSel ? 20 : 10)
                    .padding(.trailing, isSel ? 20 : 10)
                    .padding(.vertical, 9)
                    .frame(minHeight: 34)
                    .background(palette.cardBackground)
                    .contentShape(Rectangle())
                    .highPriorityGesture(
                        DragGesture(minimumDistance: 2, coordinateSpace: .named("EditorCanvasSpace"))
                            .onChanged { val in
                                guard isSel, !embed.isLocked else { return }
                                if imageDragStartRect == nil {
                                    pushUndoSnapshot()
                                    imageDragStartRect = embed.rect
                                }
                                if let base = imageDragStartRect,
                                   let idx = document.mediaEmbeds.firstIndex(where: { $0.id == embed.id }) {
                                    let candidate = RectD(
                                        x: base.x + Double(val.translation.width / viewport.zoom),
                                        y: base.y + Double(val.translation.height / viewport.zoom),
                                        width: base.width,
                                        height: base.height
                                    )
                                    let bounded = clampedEmbedRect(candidate)
                                    document.mediaEmbeds[idx].rect = bounded.rect
                                    document.mediaEmbeds[idx].pageIndex = bounded.pageIndex
                                }
                            }
                            .onEnded { _ in
                                imageDragStartRect = nil
                                document.modifiedAt = Date()
                                onSaveDocument(document)
                            }
                    )

                    Divider().overlay(palette.cardBorder)

                    // Inline Web Reader OR Inline Video Player with auto-hiding media controls
                    Group {
                        if embed.kind == .webArticle {
                            if let urlStr = embed.urlString, let url = URL(string: urlStr), h >= 120 {
                                VeritasInlineWebView(
                                    url: url,
                                    embedID: embed.id,
                                    pageZoom: max(0.35, min(3.0, viewport.zoom))
                                )
                            } else {
                                HStack {
                                    Text(embed.urlString ?? "Web Article")
                                        .font(.caption)
                                        .foregroundStyle(palette.secondaryText)
                                        .lineLimit(2)
                                    Spacer()
                                }
                                .padding(10)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                                .background(palette.cardBackground)
                            }
                        } else if embed.kind == .videoFile, let assetName = embed.assetFilename {
                            let vURL = assetDirectory.appendingPathComponent(assetName)
                            VeritasInlineVideoView(videoURL: vURL, embedID: embed.id, onRequestFullscreen: { openMediaEmbed(embed) })
                        } else if let urlStr = embed.urlString, let url = URL(string: urlStr) {
                            VeritasInlineWebView(
                                url: url,
                                embedID: embed.id,
                                enableInlineVideoControls: true,
                                onRequestFullscreen: { openMediaEmbed(embed) }
                            )
                        } else {
                            Color.black.opacity(0.85)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                }
                .frame(width: w, height: h)
                .clipShape(RoundedRectangle(cornerRadius: 12 * min(1.3, viewport.zoom), style: .continuous))
                .background(
                    RoundedRectangle(cornerRadius: 12 * min(1.3, viewport.zoom), style: .continuous)
                        .fill(palette.cardBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12 * min(1.3, viewport.zoom), style: .continuous)
                        .stroke(
                            isSel ? (embed.isLocked ? Color.orange : palette.accentBlue) : palette.cardBorder,
                            lineWidth: isSel ? 2.2 : 1
                        )
                )
                .shadow(color: .black.opacity(0.14), radius: 5, y: 2)
                .position(x: handlePad + w * 0.5, y: handlePad + h * 0.5)

                if isSel && !embed.isLocked {
                    mediaEmbedResizeHandles(embedID: embed.id, width: w, height: h, insetPad: handlePad)
                        .zIndex(30)
                }
            }
            .frame(width: w + handlePad * 2, height: h + handlePad * 2)
            .allowsHitTesting(isSel)
            .position(x: tl.x + w * 0.5, y: tl.y + h * 0.5)
            .zIndex(embed.zOrder)
        }
    }

    @ViewBuilder
    private func mediaEmbedResizeHandles(embedID: UUID, width: CGFloat, height: CGFloat, insetPad: CGFloat) -> some View {
        let corners: [(CGFloat, CGFloat, Bool, Bool)] = [
            (0, 0, true, true),
            (1, 0, false, true),
            (0, 1, true, false),
            (1, 1, false, false)
        ]
        ForEach(0..<corners.count, id: \.self) { i in
            let spec = corners[i]
            ZStack {
                Color.clear
                    .frame(width: 48, height: 48)
                    .contentShape(Rectangle())
                Circle()
                    .fill(Color.white)
                    .overlay(Circle().stroke(palette.accentBlue, lineWidth: 2.5))
                    .frame(width: 22, height: 22)
                    .shadow(color: .black.opacity(0.22), radius: 3, y: 1)
            }
            .highPriorityGesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named("EditorCanvasSpace"))
                    .onChanged { val in
                        guard let idx = document.mediaEmbeds.firstIndex(where: { $0.id == embedID }) else { return }
                        if imageDragStartRect == nil {
                            pushUndoSnapshot()
                            imageDragStartRect = document.mediaEmbeds[idx].rect
                        }
                        guard let base = imageDragStartRect else { return }
                        let dx = Double(val.translation.width / viewport.zoom)
                        let dy = Double(val.translation.height / viewport.zoom)
                        var nx = base.x
                        var ny = base.y
                        var nw = base.width
                        var nh = base.height
                        if spec.2 {
                            let shift = min(dx, base.width - 140)
                            nx += shift
                            nw -= shift
                        } else {
                            nw = max(140, base.width + dx)
                        }
                        if spec.3 {
                            let shift = min(dy, base.height - 96)
                            ny += shift
                            nh -= shift
                        } else {
                            nh = max(96, base.height + dy)
                        }
                        if VeritasFingerModifierTracker.shared.isShiftHeldForCommit(graceSeconds: 0.14) {
                            let aspect = base.height / max(base.width, 1.0)
                            let drivenW = max(140.0, max(nw, nh / max(aspect, 0.1)))
                            let drivenH = max(96.0, drivenW * aspect)
                            nx = spec.2 ? (base.maxX - drivenW) : base.x
                            ny = spec.3 ? (base.maxY - drivenH) : base.y
                            nw = drivenW
                            nh = drivenH
                        }
                        let candidate = RectD(x: nx, y: ny, width: nw, height: nh)
                        let pIdx = pageIndex(at: Vec2(base.midX, base.midY))
                        document.mediaEmbeds[idx].rect = clampedEmbedResizeRect(
                            candidate,
                            pageIndex: pIdx,
                            minWidth: 140,
                            minHeight: 96
                        )
                    }
                    .onEnded { _ in
                        imageDragStartRect = nil
                        document.modifiedAt = Date()
                        onSaveDocument(document)
                    }
            )
            .position(x: insetPad + spec.0 * width, y: insetPad + spec.1 * height)
        }
    }

    @ViewBuilder
    private func shapeOverlaysLayer(lassoShiftedShapes: Set<UUID>) -> some View {
        // A. Interactive Shapes (UUID-safe single-shape lookup: avoids ForEach($document.shapes) index bindings!)
        let activeIDs: [UUID] = {
            var ids: [UUID] = []
            if let selID = selectedShapeID { ids.append(selID) }
            if let editID = editingShapeLabelID, editID != selectedShapeID { ids.append(editID) }
            return ids
        }()
        if !activeIDs.isEmpty {
            ForEach(activeIDs, id: \.self) { shapeID in
                if let shape = document.shapes.first(where: { $0.id == shapeID }) {
                    let isLassoMoving = lassoShiftedShapes.contains(shape.id) && !shape.isLocked
                    let isSel = (selectedShapeID == shape.id)
                    let isEditingLabel = (editingShapeLabelID == shape.id)
                    if shape.kind != .connector && shape.kind != .arrow {
                        let dxCanvas = isLassoMoving ? lassoDragTranslationCanvas.x : 0
                        let dyCanvas = isLassoMoving ? lassoDragTranslationCanvas.y : 0
                        let liveOv = (liveShapeTransform?.id == shape.id) ? liveShapeTransform : nil
                        let activeRect = liveOv?.rect ?? shape.rect
                        let activeRot = liveOv?.rotation ?? shape.rotation
                        let tl = viewport.canvasToView(Vec2(activeRect.x + dxCanvas, activeRect.y + dyCanvas))
                        let w = max(24, CGFloat(activeRect.width) * viewport.zoom)
                        let h = max(24, CGFloat(activeRect.height) * viewport.zoom)

                        ZStack {
                            Color.white.opacity(0.001)
                                .contentShape(Rectangle())
                                .gesture(
                                    DragGesture(minimumDistance: 4, coordinateSpace: .named("EditorCanvasSpace"))
                                        .onChanged { value in
                                            guard let latest = document.shapes.first(where: { $0.id == shapeID }),
                                                  (activeTool == .shapes || selectedShapeID == shapeID),
                                                  !latest.isLocked else { return }
                                            selectedShapeID = shapeID
                                            selectedTextBoxID = nil
                                            if shapeDragStartRect == nil {
                                                pushUndoSnapshot()
                                                shapeDragStartRect = latest.rect
                                            }
                                            if let base = shapeDragStartRect {
                                                let moved = RectD(
                                                    x: base.x + Double(value.translation.width / viewport.zoom),
                                                    y: base.y + Double(value.translation.height / viewport.zoom),
                                                    width: base.width,
                                                    height: base.height
                                                )
                                                liveShapeTransform = (shapeID, moved, latest.rotation)
                                            }
                                        }
                                        .onEnded { _ in
                                            commitDirectShapeTransform(shapeID: shapeID)
                                        }
                                )
                                .onTapGesture(count: 2) {
                                    selectedShapeID = shapeID
                                    selectedTextBoxID = nil
                                    editingShapeLabelID = shapeID
                                }
                                .onTapGesture {
                                    if editingShapeLabelID != nil && editingShapeLabelID != shapeID {
                                        editingShapeLabelID = nil
                                        onSaveDocument(document)
                                    }
                                    selectedTextBoxID = nil
                                    selectedShapeID = shapeID
                                }

                            if isEditingLabel {
                                let fillContrast: ColorRGBA = {
                                    if let fill = shape.fillColor {
                                        let lum = 0.2126 * fill.r + 0.7152 * fill.g + 0.0722 * fill.b
                                        return lum > 0.52 ? .black : .white
                                    }
                                    return (isPageBackgroundDark(atPageIndex: shape.pageIndex) && settings.contentMatchesTheme) ? .white : .black
                                }()
                                RichTextBoxHostView(
                                    text: Binding(
                                        get: { document.shapes.first(where: { $0.id == shapeID })?.labelText ?? "" },
                                        set: { newVal in
                                            if let idx = document.shapes.firstIndex(where: { $0.id == shapeID }) {
                                                document.shapes[idx].labelText = newVal
                                            }
                                        }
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
                                        if editingShapeLabelID == shapeID {
                                            editingShapeLabelID = nil
                                        }
                                        document.modifiedAt = Date()
                                        onSaveDocument(document)
                                    }
                                )
                                .frame(width: max(36, w - 16))
                                .clipped()
                            } else if isSel && (shape.labelText ?? "").isEmpty {
                                Text("Add text")
                                    .font(.system(size: max(10, 13 * viewport.zoom)))
                                    .foregroundStyle(palette.secondaryText)
                                    .onTapGesture {
                                        editingShapeLabelID = shapeID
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
                                    shapeResizeHandles(shape: shape, width: w, height: h)
                                    if editingShapeLabelID != shapeID {
                                        shapeChainDirectionalHandles(shape: shape, width: w, height: h)
                                    }
                                    shapeRotateKnob(shape: shape, width: w, height: h, centerScreen: CGPoint(x: tl.x + w * 0.5, y: tl.y + h * 0.5))
                                }
                            }
                        }
                        .rotationEffect(.radians(activeRot))
                        .frame(width: w, height: h)
                        .position(x: tl.x + w * 0.5, y: tl.y + h * 0.5)
                    } else {
                        arrowShapeOverlay(shape: shape, lassoShifted: isLassoMoving)
                    }
                }
            }
        }
    }

    private func textBoxBinding<Value>(id: UUID, keyPath: WritableKeyPath<NoteTextBox, Value>, fallback: Value) -> Binding<Value> {
        Binding(
            get: {
                document.textBoxes.first(where: { $0.id == id })?[keyPath: keyPath] ?? fallback
            },
            set: { newValue in
                guard let idx = document.textBoxes.firstIndex(where: { $0.id == id }) else { return }
                document.textBoxes[idx][keyPath: keyPath] = newValue
            }
        )
    }

    @ViewBuilder
    private func textBoxOverlaysLayer(lassoShiftedBoxes: Set<UUID>, zFilterBelowInk: Bool) -> some View {
        let inkZ = document.inkZOrder
        let attachedDragBoxes = directDraggedStickerID.map { attachedTextBoxIDs(for: [$0]) } ?? []
        let boxes = document.textBoxes.filter { zFilterBelowInk ? ($0.zOrder < inkZ) : ($0.zOrder >= inkZ) }
        ForEach(boxes, id: \.id) { box in
            textBoxOverlayItem(
                box: box,
                attachedDragBoxes: attachedDragBoxes,
                lassoShiftedBoxes: lassoShiftedBoxes
            )
        }
    }

    @ViewBuilder
    private func textBoxOverlayItem(
        box: NoteTextBox,
        attachedDragBoxes: Set<UUID>,
        lassoShiftedBoxes: Set<UUID>
    ) -> some View {
        let committedBoxRect = committedTextBoxOverrides[box.id]
        let baseBoxRect = committedBoxRect ?? box.rect
        let isDirectStickerChildMoving = committedBoxRect == nil && attachedDragBoxes.contains(box.id)
        let isLassoMoving = committedBoxRect == nil && lassoShiftedBoxes.contains(box.id) && !box.isLocked
        let dxCanvas = isDirectStickerChildMoving ? directStickerDragDelta.x : (isLassoMoving ? lassoDragTranslationCanvas.x : 0)
        let dyCanvas = isDirectStickerChildMoving ? directStickerDragDelta.y : (isLassoMoving ? lassoDragTranslationCanvas.y : 0)
        let tl = viewport.canvasToView(Vec2(baseBoxRect.x + dxCanvas, baseBoxRect.y + dyCanvas))
        let w = max(48, CGFloat(baseBoxRect.width) * viewport.zoom)
        let h = max(32, CGFloat(baseBoxRect.height) * viewport.zoom)
        let isEditing = (editingTextBoxID == box.id)
        let isSelectedBox = (selectedTextBoxID == box.id)
        let displayCol = displayTextColor(for: box)

        ZStack(alignment: .topLeading) {
            if box.cornerRadius > 0.5 {
                RoundedRectangle(cornerRadius: CGFloat(box.cornerRadius) * viewport.zoom, style: .continuous)
                    .fill(isPageBackgroundDark(atPageIndex: box.pageIndex) ? Color.white.opacity(0.06) : Color.black.opacity(0.035))
                    .overlay(
                        RoundedRectangle(cornerRadius: CGFloat(box.cornerRadius) * viewport.zoom, style: .continuous)
                            .stroke(palette.cardBorder, lineWidth: 1)
                    )
                    .allowsHitTesting(false)
            }

            RichTextBoxHostView(
                text: textBoxBinding(id: box.id, keyPath: \.text, fallback: ""),
                fontFamily: textBoxBinding(id: box.id, keyPath: \.fontFamily, fallback: "Inter"),
                fontSize: textBoxBinding(id: box.id, keyPath: \.fontSize, fallback: 14.0),
                isBold: textBoxBinding(id: box.id, keyPath: \.isBold, fallback: false),
                isItalic: textBoxBinding(id: box.id, keyPath: \.isItalic, fallback: false),
                isUnderline: textBoxBinding(id: box.id, keyPath: \.isUnderline, fallback: false),
                textAlignmentRaw: textBoxBinding(id: box.id, keyPath: \.textAlignmentRaw, fallback: 0),
                isRTL: textBoxBinding(id: box.id, keyPath: \.isRTL, fallback: false),
                narrowMargins: textBoxBinding(id: box.id, keyPath: \.narrowMargins, fallback: true),
                color: textBoxBinding(id: box.id, keyPath: \.color, fallback: .black),
                isEditing: isEditing,
                isCentered: false,
                zoom: viewport.zoom,
                canvasWidth: box.rect.width,
                displayTextColor: displayCol,
                onMeasuredCanvasHeight: { measuredH in
                    guard editingTextBoxID == box.id,
                          let idx = document.textBoxes.firstIndex(where: { $0.id == box.id }),
                          abs(document.textBoxes[idx].rect.height - measuredH) > 4.0 else { return }
                    document.textBoxes[idx].rect.height = measuredH
                },
                onCommit: {
                    guard document.textBoxes.contains(where: { $0.id == box.id }) else { return }
                    document.modifiedAt = Date()
                    onSaveDocument(document)
                },
                onEndEditing: {
                    let closedID = box.id
                    DispatchQueue.main.async {
                        if editingTextBoxID == closedID {
                            editingTextBoxID = nil
                        }
                        let latestText = document.textBoxes.first(where: { $0.id == closedID })?.text ?? ""
                        let isEmptyText = latestText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        if isEmptyText {
                            document.textBoxes.removeAll { $0.id == closedID }
                            if selectedTextBoxID == closedID { selectedTextBoxID = nil }
                        } else if let idx = document.textBoxes.firstIndex(where: { $0.id == closedID }) {
                            scheduleOCRAndSave(pageIndex: document.textBoxes[idx].pageIndex)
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
                } else {
                    Circle()
                        .fill(Color.white)
                        .overlay(Circle().stroke(palette.accentBlue, lineWidth: 2))
                        .frame(width: 14, height: 14)
                        .contentShape(Circle().inset(by: -12))
                        .gesture(
                            DragGesture(minimumDistance: 2, coordinateSpace: .named("EditorCanvasSpace"))
                                .onChanged { val in
                                    handleTextBoxWidthDragChanged(box: box, translationWidth: val.translation.width)
                                }
                                .onEnded { _ in
                                    textBoxWidthDragStart = nil
                                    document.modifiedAt = Date()
                                    onSaveDocument(document)
                                }
                        )
                        .position(x: w, y: h * 0.5)
                }
            }
        }
        .frame(width: w, height: h)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 5, coordinateSpace: .named("EditorCanvasSpace"))
                .onChanged { val in
                    handleTextBoxDragChanged(
                        box: box,
                        isSelectedBox: isSelectedBox,
                        isEditing: isEditing,
                        translation: val.translation
                    )
                }
                .onEnded { _ in
                    handleTextBoxDragEnded(boxID: box.id)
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
        .allowsHitTesting(isEditing || isSelectedBox)
        .position(x: tl.x + w * 0.5, y: tl.y + h * 0.5)
        .zIndex(box.zOrder)
    }

    private func handleTextBoxWidthDragChanged(box: NoteTextBox, translationWidth: CGFloat) {
        if textBoxWidthDragStart == nil {
            pushUndoSnapshot()
            textBoxWidthDragStart = (box.id, box.rect.width)
        }
        guard let start = textBoxWidthDragStart,
              start.id == box.id,
              let idx = document.textBoxes.firstIndex(where: { $0.id == box.id }) else { return }
        let dx = Double(translationWidth) / Double(viewport.zoom)
        document.textBoxes[idx].rect.width = max(90.0, start.width + dx)
    }

    private func handleTextBoxDragChanged(
        box: NoteTextBox,
        isSelectedBox: Bool,
        isEditing: Bool,
        translation: CGSize
    ) {
        guard isSelectedBox, !isEditing, !box.isLocked else { return }
        if imageDragStartRect == nil {
            pushUndoSnapshot()
            imageDragStartRect = box.rect
        }
        guard let base = imageDragStartRect,
              let idx = document.textBoxes.firstIndex(where: { $0.id == box.id }) else { return }
        let zoom = Double(viewport.zoom)
        let dx = Double(translation.width) / zoom
        let dy = Double(translation.height) / zoom
        document.textBoxes[idx].rect.x = base.x + dx
        document.textBoxes[idx].rect.y = base.y + dy
    }

    private func handleTextBoxDragEnded(boxID: UUID) {
        guard imageDragStartRect != nil else { return }
        if let idx = document.textBoxes.firstIndex(where: { $0.id == boxID }) {
            StickerMiniCanvasAttachmentHelper.attachTextBoxIfEligible(
                &document.textBoxes[idx],
                in: document.stickers,
                inkZOrder: document.inkZOrder,
                layoutMode: document.layoutMode
            )
        }
        imageDragStartRect = nil
        document.modifiedAt = Date()
        onSaveDocument(document)
    }

    @ViewBuilder
    private var lassoSelectionOverlay: some View {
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
    }

    @ViewBuilder
    private var embeddedImageOverlaysLayer: some View {
        // D. Embedded Photos & Scanned Document Images (UUID-safe direct lookup: avoids ForEach($document.images) index bindings!)
        if let imgID = selectedImageID,
           let imgObj = document.images.first(where: { $0.id == imgID }) {
            let isLassoMoving = Set(lassoSelectedImageIDs).contains(imgObj.id)
            let dxCanvas = isLassoMoving ? lassoDragTranslationCanvas.x : 0
            let dyCanvas = isLassoMoving ? lassoDragTranslationCanvas.y : 0
            let tl = viewport.canvasToView(Vec2(imgObj.rect.x + dxCanvas, imgObj.rect.y + dyCanvas))
            let w = max(32, CGFloat(imgObj.rect.width) * viewport.zoom)
            let h = max(32, CGFloat(imgObj.rect.height) * viewport.zoom)

            ZStack {
                Color.white.opacity(0.001)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 4, coordinateSpace: .named("EditorCanvasSpace"))
                            .onChanged { val in
                                selectedImageID = imgID
                                if imageDragStartRect == nil {
                                    pushUndoSnapshot()
                                    imageDragStartRect = document.images.first(where: { $0.id == imgID })?.rect
                                }
                                if let base = imageDragStartRect,
                                   let idx = document.images.firstIndex(where: { $0.id == imgID }) {
                                    let candidate = RectD(
                                        x: base.x + Double(val.translation.width / viewport.zoom),
                                        y: base.y + Double(val.translation.height / viewport.zoom),
                                        width: base.width,
                                        height: base.height
                                    )
                                    let bounded = clampedEmbedRect(candidate)
                                    document.images[idx].rect = bounded.rect
                                    document.images[idx].pageIndex = bounded.pageIndex
                                }
                            }
                            .onEnded { _ in
                                imageDragStartRect = nil
                                document.modifiedAt = Date()
                                onSaveDocument(document)
                            }
                    )
                    .onTapGesture {
                        selectedImageID = nil
                    }

                Rectangle()
                    .stroke(palette.accentBlue, style: StrokeStyle(lineWidth: 2, dash: [5, 3]))
                    .allowsHitTesting(false)
                imageResizeHandles(imageID: imgID, width: w, height: h)
            }
            .frame(width: w, height: h)
            .position(x: tl.x + w * 0.5, y: tl.y + h * 0.5)
        }
    }

    @ViewBuilder
    private func imageResizeHandles(imageID: UUID, width: CGFloat, height: CGFloat) -> some View {
        let corners: [(CGFloat, CGFloat, Bool, Bool)] = [
            (0, 0, true, true),
            (1, 0, false, true),
            (0, 1, true, false),
            (1, 1, false, false)
        ]
        ForEach(0..<corners.count, id: \.self) { i in
            let spec = corners[i]
            ZStack {
                Color.clear
                    .frame(width: 48, height: 48)
                    .contentShape(Rectangle())
                Circle()
                    .fill(Color.white)
                    .overlay(Circle().stroke(palette.accentBlue, lineWidth: 2.2))
                    .frame(width: 18, height: 18)
                    .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
            }
            .highPriorityGesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named("EditorCanvasSpace"))
                    .onChanged { val in
                        if imageDragStartRect == nil {
                            pushUndoSnapshot()
                            imageDragStartRect = document.images.first(where: { $0.id == imageID })?.rect
                        }
                        guard let base = imageDragStartRect,
                              let idx = document.images.firstIndex(where: { $0.id == imageID }) else { return }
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
                        let candidate = RectD(x: nx, y: ny, width: nw, height: nh)
                        let pIdx = pageIndex(at: Vec2(base.midX, base.midY))
                        document.images[idx].rect = clampedEmbedResizeRect(
                            candidate,
                            pageIndex: pIdx,
                            minWidth: 36,
                            minHeight: 36
                        )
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

    private static func constrainedShapeAspectAndVertices(
        for shape: ShapeObject,
        base: RectD
    ) -> (aspect: Double, snappedVertices: [Vec2]?) {
        guard shape.kind == .triangle else {
            return (1.0, nil)
        }
        let eqAspect = sqrt(3.0) * 0.5
        guard let verts = shape.customVertices, verts.count == 3 else {
            return (eqAspect, nil)
        }
        let pts = verts.map { Vec2($0.x * max(base.width, 1.0), $0.y * max(base.height, 1.0)) }
        var bestIdx = 0
        var bestAngle = 0.0
        for i in 0..<3 {
            let prev = pts[(i + 2) % 3]
            let cur = pts[i]
            let next = pts[(i + 1) % 3]
            let u = prev - cur
            let v = next - cur
            let lu = hypot(u.x, u.y)
            let lv = hypot(v.x, v.y)
            if lu > 1e-4 && lv > 1e-4 {
                let cosA = min(max((u.x * v.x + u.y * v.y) / (lu * lv), -1.0), 1.0)
                let ang = acos(cosA)
                if ang > bestAngle {
                    bestAngle = ang
                    bestIdx = i
                }
            }
        }
        // >= 75 deg -> snap to perfect 45-45-90 right-angled triangle
        if bestAngle >= (75.0 * .pi / 180.0) {
            let rx = verts[bestIdx].x < 0.5 ? 0.0 : 1.0
            let ry = verts[bestIdx].y < 0.5 ? 0.0 : 1.0
            let iA = (bestIdx + 1) % 3
            let iB = (bestIdx + 2) % 3
            var out = verts
            out[bestIdx] = Vec2(rx, ry)
            let dAx = abs(verts[iA].x - rx)
            let dBx = abs(verts[iB].x - rx)
            if dAx >= dBx {
                out[iA] = Vec2(1.0 - rx, ry)
                out[iB] = Vec2(rx, 1.0 - ry)
            } else {
                out[iA] = Vec2(rx, 1.0 - ry)
                out[iB] = Vec2(1.0 - rx, ry)
            }
            return (1.0, out)
        }
        // Otherwise snap to upright or inverted equilateral triangle
        let sortedY = verts.sorted { $0.y < $1.y }
        let pointsUp = (sortedY[1].y - sortedY[0].y) >= (sortedY[2].y - sortedY[1].y)
        let eqVerts = pointsUp
            ? [Vec2(0.5, 0.0), Vec2(1.0, 1.0), Vec2(0.0, 1.0)]
            : [Vec2(0.0, 0.0), Vec2(1.0, 0.0), Vec2(0.5, 1.0)]
        return (eqAspect, eqVerts)
    }

    @ViewBuilder
    private func shapeResizeHandles(shape: ShapeObject, width: CGFloat, height: CGFloat) -> some View {
        let shapeID = shape.id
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
            ZStack {
                Color.clear
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
                Circle()
                    .fill(Color.white)
                    .overlay(Circle().stroke(palette.accentBlue, lineWidth: 2))
                    .frame(width: 14, height: 14)
                    .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
            }
            .highPriorityGesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named("EditorCanvasSpace"))
                        .onChanged { val in
                            let currentShape = document.shapes.first(where: { $0.id == shapeID }) ?? shape
                            if shapeDragStartRect == nil {
                                pushUndoSnapshot()
                                shapeDragStartRect = currentShape.rect
                                shapeDragStartVertices = currentShape.customVertices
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

                            if VeritasFingerModifierTracker.shared.isShiftHeldForCommit(graceSeconds: 0.14) {
                                let specResult = Self.constrainedShapeAspectAndVertices(for: currentShape, base: base)
                                let aspect = specResult.aspect
                                let movesX = spec.2 || spec.4
                                let movesY = spec.3 || spec.5
                                if movesX && movesY {
                                    let drivenW = max(20.0, max(newW, newH / aspect))
                                    let drivenH = drivenW * aspect
                                    newX = spec.2 ? (base.maxX - drivenW) : base.x
                                    newY = spec.3 ? (base.maxY - drivenH) : base.y
                                    newW = drivenW
                                    newH = drivenH
                                } else if movesY {
                                    let drivenH = max(20.0, newH)
                                    let drivenW = max(20.0, drivenH / aspect)
                                    newX = base.midX - drivenW * 0.5
                                    newY = spec.3 ? (base.maxY - drivenH) : base.y
                                    newW = drivenW
                                    newH = drivenH
                                } else {
                                    let drivenW = max(20.0, newW)
                                    let drivenH = max(20.0, drivenW * aspect)
                                    newX = spec.2 ? (base.maxX - drivenW) : base.x
                                    newY = base.midY - drivenH * 0.5
                                    newW = drivenW
                                    newH = drivenH
                                }
                                if let snappedVerts = specResult.snappedVertices,
                                   let idx = document.shapes.firstIndex(where: { $0.id == shapeID }) {
                                    document.shapes[idx].customVertices = snappedVerts
                                }
                            } else if let idx = document.shapes.firstIndex(where: { $0.id == shapeID }),
                                      document.shapes[idx].customVertices != shapeDragStartVertices {
                                document.shapes[idx].customVertices = shapeDragStartVertices
                            }

                            let nextRect = RectD(x: newX, y: newY, width: newW, height: newH)
                            liveShapeTransform = (shapeID, nextRect, currentShape.rotation)
                        }
                        .onEnded { _ in
                            commitDirectShapeTransform(shapeID: shapeID)
                        }
                )
                .position(x: spec.0 * width, y: spec.1 * height)
        }
    }

    @ViewBuilder
    private func shapeChainDirectionalHandles(shape: ShapeObject, width: CGFloat, height: CGFloat) -> some View {
        let shapeID = shape.id
        let isRotatableClosed = shape.kind != .arrow && shape.kind != .connector
        if isRotatableClosed {
            let specs: [(ShapeChainDirection, String, CGFloat, CGFloat)] = [
                (.up, "arrow.up", width * 0.5, -20),
                (.right, "arrow.right", width + 20, height * 0.5),
                (.down, "arrow.down", width * 0.5, height + 20),
                (.left, "arrow.left", -20, height * 0.5)
            ]
            ForEach(Array(specs.enumerated()), id: \.offset) { _, spec in
                Button {
                    chainNewShapeFrom(shapeID: shapeID, direction: spec.0)
                } label: {
                    Image(systemName: spec.1)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 24, height: 24)
                        .background(palette.accentBlue, in: Circle())
                        .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
                        .shadow(color: .black.opacity(0.24), radius: 3, y: 1)
                }
                .buttonStyle(.plain)
                .contentShape(Circle().inset(by: -8))
                .position(x: spec.2, y: spec.3)
            }
        }
    }

    @ViewBuilder
    private func shapeRotateKnob(shape: ShapeObject, width: CGFloat, height: CGFloat, centerScreen: CGPoint) -> some View {
        let shapeID = shape.id
        ZStack {
            Rectangle()
                .fill(palette.accentBlue.opacity(0.65))
                .frame(width: 1.5, height: 14)
                .position(x: width * 0.5, y: height + 36)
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
                            let currentShape = document.shapes.first(where: { $0.id == shapeID }) ?? shape
                            if shapeRotateStartAngle == nil {
                                pushUndoSnapshot()
                                shapeRotateStartAngle = currentShape.rotation
                            }
                            let dx = Double(val.location.x - centerScreen.x)
                            let dy = Double(val.location.y - centerScreen.y)
                            var rawAngle = atan2(dy, dx) - (.pi * 0.5)
                            // Snap strictly to 45 deg when Shift finger held, or lightly near 45 deg otherwise
                            let step = Double.pi / 4.0
                            let snapped = (rawAngle / step).rounded() * step
                            if VeritasFingerModifierTracker.shared.isShiftHeldForCommit(graceSeconds: 0.14) || abs(rawAngle - snapped) < 0.055 {
                                rawAngle = snapped
                            }
                            let baseRect = (liveShapeTransform?.id == shapeID) ? liveShapeTransform!.rect : currentShape.rect
                            liveShapeTransform = (shapeID, baseRect, rawAngle)
                        }
                        .onEnded { _ in
                            commitDirectShapeTransform(shapeID: shapeID)
                        }
                )
                .position(x: width * 0.5, y: height + 49)
        }
    }

    private enum ShapeChainDirection {
        case up, right, down, left
    }

    private func chainNewShapeFrom(shapeID: UUID, direction: ShapeChainDirection) {
        guard let source = document.shapes.first(where: { $0.id == shapeID }),
              source.kind != .arrow && source.kind != .connector else { return }
        pushUndoSnapshot()

        let localDir: Vec2
        let halfExtent: Double
        switch direction {
        case .up:
            localDir = Vec2(0, -1)
            halfExtent = source.rect.height * 0.5
        case .right:
            localDir = Vec2(1, 0)
            halfExtent = source.rect.width * 0.5
        case .down:
            localDir = Vec2(0, 1)
            halfExtent = source.rect.height * 0.5
        case .left:
            localDir = Vec2(-1, 0)
            halfExtent = source.rect.width * 0.5
        }

        let cosR = cos(source.rotation)
        let sinR = sin(source.rotation)
        let dir = Vec2(
            localDir.x * cosR - localDir.y * sinR,
            localDir.x * sinR + localDir.y * cosR
        )
        let gap = 64.0
        let sourceCenter = Vec2(
            source.rect.x + source.rect.width * 0.5,
            source.rect.y + source.rect.height * 0.5
        )
        let arrowStart = sourceCenter + Vec2(dir.x * halfExtent, dir.y * halfExtent)
        let arrowEnd = arrowStart + Vec2(dir.x * gap, dir.y * gap)
        let newCenter = arrowEnd + Vec2(dir.x * halfExtent, dir.y * halfExtent)

        let connector = ShapeObject(
            kind: .arrow,
            rect: arrowBoundingRect(start: arrowStart, end: arrowEnd, control: nil),
            strokeColor: source.strokeColor,
            fillColor: nil,
            strokeWidth: max(2.0, source.strokeWidth),
            dashPattern: source.dashPattern,
            pageIndex: source.pageIndex,
            lineStart: arrowStart,
            lineEnd: arrowEnd,
            toolKind: source.toolKind,
            zOrder: source.zOrder - 0.1
        )
        let newRect = RectD(
            x: newCenter.x - source.rect.width * 0.5,
            y: newCenter.y - source.rect.height * 0.5,
            width: source.rect.width,
            height: source.rect.height
        )
        var nextShape = ShapeObject(
            kind: source.kind,
            rect: newRect,
            rotation: source.rotation,
            strokeColor: source.strokeColor,
            fillColor: source.fillColor,
            strokeWidth: source.strokeWidth,
            dashPattern: source.dashPattern,
            pageIndex: source.pageIndex,
            labelText: nil,
            customVertices: source.customVertices,
            polygonSides: source.polygonSides,
            cornerRadius: source.cornerRadius,
            isLocked: false,
            toolKind: source.toolKind,
            zOrder: source.zOrder,
            parentStickerID: source.parentStickerID
        )
        StickerMiniCanvasAttachmentHelper.attachShapeIfEligible(
            &nextShape,
            in: document.stickers,
            layoutMode: document.layoutMode
        )

        document.shapes.append(connector)
        document.shapes.append(nextShape)
        selectedShapeID = nextShape.id
        editingShapeLabelID = nil
        document.modifiedAt = Date()
        onSaveDocument(document)
    }

    private func arrowBoundingRect(start: Vec2, end: Vec2, control: Vec2?) -> RectD {
        let pts = control.map { [start, end, $0] } ?? [start, end]
        let b = RectD.bounding(points: pts, padding: 6.0)
        return RectD(x: b.x, y: b.y, width: max(16.0, b.width), height: max(16.0, b.height))
    }

    private func arrowCurveHitPath(p1: CGPoint, p2: CGPoint, pCtrl: CGPoint?) -> Path {
        var path = Path()
        path.move(to: p1)
        if let cp = pCtrl {
            path.addQuadCurve(to: p2, control: cp)
        } else {
            path.addLine(to: p2)
        }
        return path
    }

    @ViewBuilder
    private func arrowShapeOverlay(shape: ShapeObject, lassoShifted: Bool) -> some View {
        let shapeID = shape.id
        let shift = (lassoShifted && !shape.isLocked) ? lassoDragTranslationCanvas : .zero
        let liveOv = (liveArrowTransform?.id == shapeID) ? liveArrowTransform : nil
        let baseStart = liveOv?.start ?? shape.lineStart ?? Vec2(shape.rect.x, shape.rect.y)
        let baseEnd = liveOv?.end ?? shape.lineEnd ?? Vec2(shape.rect.maxX, shape.rect.maxY)
        let baseCtrl = (liveOv != nil) ? liveOv?.control : shape.controlPoint
        let sPt = baseStart + shift
        let ePt = baseEnd + shift
        let cPt = baseCtrl.map { $0 + shift }
        let midCanvas = cPt.map { ($0 * 2.0 + sPt + ePt) * 0.25 } ?? (sPt + ePt) * 0.5

        let p1 = viewport.canvasToView(sPt)
        let p2 = viewport.canvasToView(ePt)
        let pCtrl = cPt.map { viewport.canvasToView($0) }
        let pMid = viewport.canvasToView(midCanvas)
        let isSel = (selectedShapeID == shapeID)
        let hitEnabled = isSel
        let hitPath = arrowCurveHitPath(p1: p1, p2: p2, pCtrl: pCtrl)
            .strokedPath(StrokeStyle(lineWidth: 28, lineCap: .round, lineJoin: .round))

        ZStack(alignment: .topLeading) {
            hitPath
                .fill(Color.white.opacity(0.001))
                .contentShape(hitPath)
                .allowsHitTesting(hitEnabled)
                .onTapGesture {
                    selectedTextBoxID = nil
                    editingShapeLabelID = nil
                    selectedShapeID = shapeID
                }
                .gesture(
                    DragGesture(minimumDistance: 4, coordinateSpace: .named("EditorCanvasSpace"))
                        .onChanged { value in
                            let currentShape = document.shapes.first(where: { $0.id == shapeID }) ?? shape
                            guard (activeTool == .shapes || isSel), !currentShape.isLocked else { return }
                            selectedShapeID = shapeID
                            selectedTextBoxID = nil
                            if arrowDragStart == nil {
                                pushUndoSnapshot()
                                arrowDragStart = (baseStart, baseEnd, baseCtrl)
                            }
                            if let base = arrowDragStart {
                                let delta = Vec2(Double(value.translation.width / viewport.zoom), Double(value.translation.height / viewport.zoom))
                                liveArrowTransform = (shapeID, base.start + delta, base.end + delta, base.control.map { $0 + delta })
                            }
                        }
                        .onEnded { _ in
                            commitDirectArrowTransform(shapeID: shapeID)
                        }
                )

            if isSel {
                if shape.isLocked {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(5)
                        .background(Color.orange, in: Circle())
                        .position(x: pMid.x, y: pMid.y)
                        .allowsHitTesting(false)
                } else {
                    Path { guide in
                        guide.move(to: p1)
                        guide.addLine(to: pMid)
                        guide.addLine(to: p2)
                    }
                    .stroke(palette.accentBlue.opacity(0.45), style: StrokeStyle(lineWidth: 1.2, dash: [4, 4]))
                    .allowsHitTesting(false)

                    arrowEndpointKnob(shapeID: shapeID, isStart: true, position: p1, curStart: baseStart, curEnd: baseEnd, curCtrl: baseCtrl)
                    arrowEndpointKnob(shapeID: shapeID, isStart: false, position: p2, curStart: baseStart, curEnd: baseEnd, curCtrl: baseCtrl)
                    arrowBendKnob(shapeID: shapeID, position: pMid, curStart: baseStart, curEnd: baseEnd, curCtrl: baseCtrl)
                }
            }
        }
    }

    @ViewBuilder
    private func arrowEndpointKnob(
        shapeID: UUID,
        isStart: Bool,
        position: CGPoint,
        curStart: Vec2,
        curEnd: Vec2,
        curCtrl: Vec2?
    ) -> some View {
        Circle()
            .fill(Color.white)
            .overlay(Circle().stroke(palette.accentBlue, lineWidth: 2.2))
            .shadow(radius: 2)
            .frame(width: 14, height: 14)
            .contentShape(Circle().inset(by: -12))
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .named("EditorCanvasSpace"))
                    .onChanged { val in
                        if arrowDragStart == nil {
                            pushUndoSnapshot()
                            arrowDragStart = (curStart, curEnd, curCtrl)
                        }
                        guard let base = arrowDragStart else { return }
                        let delta = Vec2(Double(val.translation.width / viewport.zoom), Double(val.translation.height / viewport.zoom))
                        var nextS = isStart ? (base.start + delta) : base.start
                        var nextE = isStart ? base.end : (base.end + delta)
                        if VeritasFingerModifierTracker.shared.isShiftHeldForCommit(graceSeconds: 0.14) {
                            if isStart {
                                nextS = VeritasShapeConstraintHelper.snapEndpoint45(from: nextE, to: nextS)
                            } else {
                                nextE = VeritasShapeConstraintHelper.snapEndpoint45(from: nextS, to: nextE)
                            }
                        }
                        liveArrowTransform = (shapeID, nextS, nextE, base.control)
                    }
                    .onEnded { _ in
                        commitDirectArrowTransform(shapeID: shapeID)
                    }
            )
            .position(x: position.x, y: position.y)
    }

    @ViewBuilder
    private func arrowBendKnob(
        shapeID: UUID,
        position: CGPoint,
        curStart: Vec2,
        curEnd: Vec2,
        curCtrl: Vec2?
    ) -> some View {
        ZStack {
            Circle()
                .fill(palette.accentBlue)
                .frame(width: 16, height: 16)
            Circle()
                .fill(Color.white)
                .frame(width: 6, height: 6)
        }
        .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
        .shadow(color: Color.black.opacity(0.22), radius: 3, y: 1)
        .contentShape(Circle().inset(by: -14))
        .onTapGesture(count: 2) {
            guard let idx = document.shapes.firstIndex(where: { $0.id == shapeID }) else { return }
            pushUndoSnapshot()
            document.shapes[idx].controlPoint = nil
            let s = document.shapes[idx].lineStart ?? curStart
            let e = document.shapes[idx].lineEnd ?? curEnd
            document.shapes[idx].rect = arrowBoundingRect(start: s, end: e, control: nil)
            document.modifiedAt = Date()
            onSaveDocument(document)
        }
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .named("EditorCanvasSpace"))
                .onChanged { val in
                    if arrowDragStart == nil {
                        pushUndoSnapshot()
                        arrowDragStart = (curStart, curEnd, curCtrl)
                    }
                    guard let base = arrowDragStart else { return }
                    let delta = Vec2(Double(val.translation.width / viewport.zoom), Double(val.translation.height / viewport.zoom))
                    let chordMid = (base.start + base.end) * 0.5
                    let baseMid = base.control.map { ($0 * 2.0 + base.start + base.end) * 0.25 } ?? chordMid
                    let targetMid = baseMid + delta
                    let snapTol = 6.0 / max(Double(viewport.zoom), 0.25)
                    let nextCtrl: Vec2? = targetMid.distance(to: chordMid) <= snapTol
                        ? nil
                        : Vec2(targetMid.x * 2.0 - chordMid.x, targetMid.y * 2.0 - chordMid.y)
                    liveArrowTransform = (shapeID, base.start, base.end, nextCtrl)
                }
                .onEnded { _ in
                    commitDirectArrowTransform(shapeID: shapeID)
                }
        )
        .position(x: position.x, y: position.y)
    }

    // MARK: - Top / Bottom / Left / Right Floating Toolbar & Chrome

    private var hasActiveToolbarSubTray: Bool {
        switch activeTool {
        case .pen, .fountain, .calligraphy, .pencil, .highlighter, .eraser, .shapes, .lasso, .tape, .pointer:
            return true
        default:
            return false
        }
    }

    @ViewBuilder
    private var topNavLeftCluster: some View {
        HStack(spacing: 6) {
            Button(action: dismissPrimaryEditor) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.pillIcon)
                    .frame(width: 44, height: 44)
                    .background(palette.pillBackground, in: Circle())
                    .overlay(Circle().stroke(palette.pillBorder, lineWidth: 1))
                    .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)

            Button {
                withAnimation(.spring(response: 0.28)) { showNoteSwitcher.toggle() }
            } label: {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(palette.pillIcon)
                    .frame(width: 40, height: 40)
                    .background(palette.pillBackground, in: Circle())
                    .overlay(Circle().stroke(palette.pillBorder, lineWidth: 1))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
        }
        .fixedSize()
    }

    @ViewBuilder
    private var topNavRightCluster: some View {
        let targetsSecondary = (isDualCanvasSplit && focusedSplitPaneIsSecondary && secondaryDocument != nil)
        let activeCanUndo = (focusedSplitPaneIsSecondary && secondaryDocument != nil) ? canSplitUndo : !undoStack.isEmpty
        let activeCanRedo = (focusedSplitPaneIsSecondary && secondaryDocument != nil) ? canSplitRedo : !redoStack.isEmpty

        HStack(spacing: 4) {
            Button {
                if focusedSplitPaneIsSecondary && secondaryDocument != nil {
                    splitUndoNonce += 1
                } else {
                    performUndo()
                }
            } label: {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(!activeCanUndo ? palette.secondaryText.opacity(0.45) : palette.pillIcon)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!activeCanUndo)

            Button {
                if focusedSplitPaneIsSecondary && secondaryDocument != nil {
                    splitRedoNonce += 1
                } else {
                    performRedo()
                }
            } label: {
                Image(systemName: "arrow.uturn.forward")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(!activeCanRedo ? palette.secondaryText.opacity(0.45) : palette.pillIcon)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!activeCanRedo)

            Divider().frame(height: 18).overlay(palette.pillBorder)

            Menu {
                Button { exportVectorPDFToShareSheet(fromSecondary: targetsSecondary) } label: {
                    Label("Export Vector PDF", systemImage: "doc.richtext")
                }
                Button { exportVeritasNoteToShareSheet(fromSecondary: targetsSecondary) } label: {
                    Label("Export Veritas Note (.veritas)", systemImage: "archivebox")
                }
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(palette.pillIcon)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }

            Menu {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { showInNoteSearch.toggle() }
                } label: {
                    Label("Search in Note", systemImage: "magnifyingglass")
                }
                Button {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                        showCalculator.toggle()
                    }
                } label: {
                    Label(showCalculator ? "Hide Calculator" : "Calculator", systemImage: "plus.forwardslash.minus")
                }
                Divider()
                Button { insertTableAtViewportCenter() } label: {
                    Label("Insert Table", systemImage: "tablecells")
                }
                Button { insertMindMapAtViewportCenter() } label: {
                    Label("Insert Mind Map", systemImage: "point.3.connected.trianglepath.dotted")
                }
                Button {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                        showPinsPanel.toggle()
                    }
                } label: {
                    Label("Pins (\(document.pins.count))", systemImage: "pin")
                }
                Divider()
                Button {
                    splitActionTargetsSecondary = targetsSecondary
                    showPaperTemplateSheet = true
                } label: {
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
                    if document.layoutMode == .whiteboard {
                        Label("Infinite Whiteboard (Locked)", systemImage: "lock.fill")
                    } else {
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
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }

            if isDualCanvasSplit {
                Divider().frame(height: 18).overlay(palette.pillBorder)

                Button { swapPrimaryAndSecondaryDocuments() } label: {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.accentBlue)
                        .frame(width: 34, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Swap split panes")

                Button { closeSecondaryDocument() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: 34, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Close split pane")
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 40)
        .background(palette.pillBackground, in: Capsule())
        .overlay(Capsule().stroke(palette.pillBorder, lineWidth: 1))
        .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
        .fixedSize()
    }

    private func swapPrimaryAndSecondaryDocuments() {
        guard let currentSec = secondaryDocument else { return }
        let currentPri = document
        onSaveDocument(currentPri)
        try? store.saveDocument(currentSec)
        undoStack.removeAll()
        redoStack.removeAll()
        canSplitUndo = false
        canSplitRedo = false
        clearLassoSelection()
        selectedShapeID = nil
        selectedTextBoxID = nil
        selectedImageID = nil
        selectedStickerID = nil
        selectedMediaEmbedID = nil
        selectedWhiteboardPDFPageID = nil
        document = currentSec
        secondaryDocument = currentPri
        focusedSplitPaneIsSecondary = false
        spatialIndex.rebuild(from: document.strokes)
        ocrIndexer.indexEntireDocument(document)
        showToast("Swapped split panes")
    }

    private func closeSecondaryDocument() {
        if let sec = secondaryDocument {
            try? store.saveDocument(sec)
        }
        focusedSplitPaneIsSecondary = false
        canSplitUndo = false
        canSplitRedo = false
        secondaryDocument = nil
    }

    @ViewBuilder
    private func squeezeArchMenuOverlay(containerSize: CGSize) -> some View {
        let activeDoc = (isDualCanvasSplit && focusedSplitPaneIsSecondary ? secondaryDocument : nil) ?? document
        let activeCanUndo = (isDualCanvasSplit && focusedSplitPaneIsSecondary && secondaryDocument != nil) ? canSplitUndo : !undoStack.isEmpty
        LazyTypeErasedNode {
            PencilSqueezeArchMenu(
                activeTool: $activeTool,
                styleState: $styleState,
                eraserMode: $eraserMode,
                eraserRadius: $eraserRadius,
                palette: palette,
                isDarkPaper: activeDoc.paperColor.isDarkPaper,
                contentMatchesTheme: settings.contentMatchesTheme,
                anchorPoint: squeezeArchAnchorPoint,
                containerSize: containerSize,
                canUndo: activeCanUndo,
                onUndo: {
                    if isDualCanvasSplit && focusedSplitPaneIsSecondary && secondaryDocument != nil {
                        splitUndoNonce += 1
                    } else {
                        performUndo()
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
                },
                onSqueezeToggle: {
                    togglePencilSqueezeArchMenu(at: nil)
                },
                onDismiss: {
                    withAnimation(.spring(response: 0.20, dampingFraction: 0.86)) {
                        showSqueezeArchMenu = false
                    }
                }
            )
        }
        .zIndex(46)
        .transition(.scale(scale: 0.90).combined(with: .opacity))
    }

    private func unifiedSplitChromeOverlay(rootSize: CGSize) -> some View {
        let topDockNeedsSecondRow = (settings.toolbarDock == .top && rootSize.width < 680)
        return ZStack {
            if let dropTarget = toolbarDockDropTarget {
                toolbarDockDropZonesOverlay(highlighted: dropTarget)
                    .allowsHitTesting(false)
                    .zIndex(5)
            }

            VStack(spacing: 8) {
                HStack(alignment: .top, spacing: 12) {
                    topNavLeftCluster
                    Spacer(minLength: 4)
                    if settings.toolbarDock == .top && !topDockNeedsSecondRow {
                        floatingToolbar(containerSize: rootSize)
                    }
                    Spacer(minLength: 4)
                    topNavRightCluster
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)

                if topDockNeedsSecondRow {
                    floatingToolbar(containerSize: rootSize)
                        .padding(.horizontal, 12)
                }

                Spacer()

                if settings.toolbarDock == .bottom {
                    floatingToolbar(containerSize: rootSize)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 8)
                }
            }

            if settings.toolbarDock == .left {
                HStack {
                    floatingToolbar(containerSize: rootSize)
                        .padding(.leading, 12)
                        .padding(.top, 64)
                        .padding(.bottom, 58)
                    Spacer()
                }
            } else if settings.toolbarDock == .right {
                HStack {
                    Spacer()
                    floatingToolbar(containerSize: rootSize)
                        .padding(.trailing, 12)
                        .padding(.top, 64)
                        .padding(.bottom, 58)
                }
            }

            if showNoteSwitcher {
                noteSwitcherDrawerOverlay
            }

            if showSqueezeArchMenu {
                squeezeArchMenuOverlay(containerSize: rootSize)
            }

            if showCalibrationHUD {
                InkCalibrationHUD(preset: $calibrationPreset, isPresented: $showCalibrationHUD)
                    .zIndex(50)
            }

            if modifierTracker.isShiftHeldPublished && (activeTool == .shapes || selectedShapeID != nil) {
                VStack {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 11, weight: .bold))
                        Text("1:1 Shift Lock")
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(palette.accentBlue.opacity(0.90), in: Capsule())
                    .shadow(color: .black.opacity(0.20), radius: 4, y: 2)
                    .padding(.top, 64)
                    Spacer()
                }
                .allowsHitTesting(false)
                .zIndex(51)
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
                        .padding(.bottom, 76)
                }
                .transition(.opacity)
                .allowsHitTesting(false)
            }
        }
        .zIndex(60)
    }

    private func editorChromeLayer(containerSize: CGSize) -> some View {
        let isEditingRichText = (editingTextBoxID != nil || editingShapeLabelID != nil)
        let topDockNeedsSecondRow = (settings.toolbarDock == .top && containerSize.width < 680)
        let isBottomDockOverlapZoom = (
            settings.toolbarDock == .bottom &&
            (isDualCanvasSplit || containerSize.width < 1040 || (document.layoutMode == .singlePage && containerSize.width < 1120))
        )
        let verticalDockClearance: CGFloat = hasActiveToolbarSubTray ? 132 : 76
        let pillLeadingClearance: CGFloat = settings.toolbarDock == .left ? verticalDockClearance : 16
        let pillTrailingClearance: CGFloat = (!isDualCanvasSplit && settings.toolbarDock == .right) ? verticalDockClearance : 16

        return ZStack {
            // 4 Translucent Edge Drop Zones shown while dragging the dockable toolbar (single / mixed mode)
            if !isDualCanvasSplit, let dropTarget = toolbarDockDropTarget {
                toolbarDockDropZonesOverlay(highlighted: dropTarget)
                    .allowsHitTesting(false)
                    .zIndex(5)
            }

            VStack(spacing: 8) {
                if isDualCanvasSplit {
                    Color.clear
                        .frame(height: settings.toolbarDock == .top ? 64 : 52)
                        .allowsHitTesting(false)
                } else {
                    // Top Row: Back + Switcher | Optional Top Toolbar | Undo/Redo/Share/More
                    HStack(alignment: .top, spacing: 12) {
                        topNavLeftCluster
                        Spacer(minLength: 4)
                        if settings.toolbarDock == .top && !topDockNeedsSecondRow {
                            floatingToolbar(containerSize: containerSize)
                        }
                        Spacer(minLength: 4)
                        topNavRightCluster
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)

                    if topDockNeedsSecondRow {
                        floatingToolbar(containerSize: containerSize)
                            .padding(.horizontal, 12)
                    }
                }

                if showInNoteSearch {
                    inNoteSearchPanel
                        .padding(.leading, pillLeadingClearance)
                        .padding(.trailing, pillTrailingClearance)
                }

                if audioManager.isRecording || !document.audioTracks.isEmpty {
                    audioBarPill
                        .padding(.leading, pillLeadingClearance)
                        .padding(.trailing, pillTrailingClearance)
                }

                Spacer()

                // Contextual action bars (Image / Shape / Text Box / Lasso / Empty Note Quick Setup) — direct VStack children
                if let imgSelID = selectedImageID, document.images.contains(where: { $0.id == imgSelID }) {
                    imageSelectedActionPill(imageID: imgSelID)
                } else if let stSelID = selectedStickerID, document.stickers.contains(where: { $0.id == stSelID }) {
                    stickerSelectedActionPill(stickerID: stSelID)
                } else if let embSelID = selectedMediaEmbedID, document.mediaEmbeds.contains(where: { $0.id == embSelID }) {
                    mediaEmbedSelectedActionPill(embedID: embSelID)
                } else if let pdfSelID = selectedWhiteboardPDFPageID,
                          document.layoutMode == .whiteboard,
                          document.pages.contains(where: { $0.id == pdfSelID && $0.pdfAssetFilename != nil }) {
                    whiteboardPDFSelectedActionPill(pageID: pdfSelID)
                } else if let selID = selectedShapeID, document.shapes.contains(where: { $0.id == selID }), editingShapeLabelID == nil {
                    shapeSelectedActionPill(shapeID: selID)
                } else if let boxSelID = selectedTextBoxID, document.textBoxes.contains(where: { $0.id == boxSelID }), editingTextBoxID == nil {
                    textBoxSelectedActionPill(boxID: boxSelID)
                } else if hasLassoSelection {
                    lassoActionPill
                } else if shouldShowNewNoteQuickBar {
                    newNoteQuickBar
                }

                // Single-row flush bottom baseline (`floatingToolbar` sits right at the bottom edge with zero dead space; `zoomPillControl` shifts cleanly when overlapped)
                ZStack(alignment: .bottom) {
                    let bottomOverlapOffset: CGFloat = isBottomDockOverlapZoom ? (hasActiveToolbarSubTray ? 108 : 60) : 0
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
                            .padding(.bottom, bottomOverlapOffset)
                        }

                        Spacer()
                        zoomPillControl
                            .padding(.bottom, bottomOverlapOffset)
                    }
                    .padding(.horizontal, 16)

                    if !isDualCanvasSplit && settings.toolbarDock == .bottom {
                        floatingToolbar(containerSize: containerSize)
                    }
                }
                .padding(.bottom, isEditingRichText ? 6 : 8)

                // Full-width Bottom Text Formatting Bar (strictly UUID-safe -> zero index crashes!)
                if let editID = editingTextBoxID, document.textBoxes.contains(where: { $0.id == editID }) {
                    fullWidthTextFormattingBar(boxID: editID)
                } else if let shapeEditID = editingShapeLabelID, document.shapes.contains(where: { $0.id == shapeEditID }) {
                    shapeTextFormattingBar(shapeID: shapeEditID)
                }
            }

            // Left / Right Docked Toolbars constrained cleanly between top navigation controls and bottom zoom pill (single / mixed mode)
            if !isDualCanvasSplit {
                if settings.toolbarDock == .left {
                    HStack {
                        floatingToolbar(containerSize: containerSize)
                            .padding(.leading, 12)
                            .padding(.top, 64)
                            .padding(.bottom, 58)
                        Spacer()
                    }
                } else if settings.toolbarDock == .right {
                    HStack {
                        Spacer()
                        floatingToolbar(containerSize: containerSize)
                            .padding(.trailing, 12)
                            .padding(.top, 64)
                            .padding(.bottom, 58)
                    }
                }

                // Left-edge Multi-Note Switcher Drawer (always reads latest library summaries sorted newest-first!)
                if showNoteSwitcher {
                    noteSwitcherDrawerOverlay
                }
            }

            // Right-edge Slide-out Page & Media Manager Drawer
            if showPageManager {
                HStack {
                    Spacer()
                    PageManagerDrawer(
                        document: $document,
                        currentPageIndex: $currentPageIndex,
                        isPresented: $showPageManager,
                        palette: palette,
                        assetDirectory: assetDirectory,
                        stickersDirectory: store.stickersDirectory,
                        onSelectPage: { idx in jumpToPage(index: idx) },
                        onJumpToCanvasRect: { rect in
                            jumpToCanvasRect(rect)
                        },
                        onSelectItemID: { itemID, kind in
                            selectedShapeID = nil
                            selectedTextBoxID = nil
                            selectedImageID = nil
                            selectedStickerID = nil
                            selectedMediaEmbedID = nil
                            selectedWhiteboardPDFPageID = nil
                            switch kind {
                            case "image": selectedImageID = itemID
                            case "sticker": selectedStickerID = itemID
                            case "media": selectedMediaEmbedID = itemID
                            case "pdf": selectedWhiteboardPDFPageID = itemID
                            default: break
                            }
                        },
                        onSaveDocument: {
                            onSaveDocument(document)
                        }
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
        let targetDoc = (isDualCanvasSplit && focusedSplitPaneIsSecondary ? secondaryDocument : nil) ?? document
        return FloatingToolbarView(
            activeTool: $activeTool,
            isRulerVisible: $showRulerPersistent,
            isCompassVisible: $showCompassOverlay,
            eraserMode: $eraserMode,
            eraserRadius: $eraserRadius,
            styleState: $styleState,
            calibrationPreset: $calibrationPreset,
            dockEdge: $settings.toolbarDock,
            palette: palette,
            isDarkPaper: targetDoc.paperColor.isDarkPaper,
            contentMatchesTheme: settings.contentMatchesTheme,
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
                if isDualCanvasSplit && focusedSplitPaneIsSecondary, var sec = secondaryDocument {
                    guard !sec.tapes.isEmpty else { return }
                    sec.tapes.removeAll()
                    sec.modifiedAt = Date()
                    secondaryDocument = sec
                    store.scheduleSaveDocument(sec, debounce: 0.15)
                    showToast("Cleared all tapes")
                } else {
                    clearAllTapes()
                }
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
        document.layoutMode != .whiteboard &&
        document.layoutMode != .textDocument &&
        document.strokes.isEmpty &&
        document.shapes.isEmpty &&
        document.textBoxes.isEmpty &&
        document.tables.isEmpty &&
        document.mindMaps.isEmpty &&
        document.tapes.isEmpty &&
        document.pages.allSatisfy { $0.pdfAssetFilename == nil }
    }

    /// Matching `New Note.mp4`: generously sized bottom quick setup bar inside freshly opened blank notes.
    private var newNoteQuickBar: some View {
        HStack(spacing: 16) {
            quickSetupChip("Text", icon: "doc.text") {
                document.layoutMode = .textDocument
                document.paperPattern = .blank
                onSaveDocument(document)
            }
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

    /// Floating Shape Capsule Menu
    private func shapeSelectedActionPill(shapeID: UUID) -> some View {
        let currentIdx = document.shapes.firstIndex(where: { $0.id == shapeID })
        let shape = currentIdx.map { document.shapes[$0] }
        let kindSymbol: String = {
            switch shape?.kind ?? .rectangle {
            case .circle: return "circle"
            case .triangle: return "triangle"
            case .star: return "star"
            case .diamond: return "diamond"
            case .hexagon: return "hexagon"
            case .connector: return "line.diagonal"
            case .arrow: return "arrow.up.right"
            case .rectangle: return "square"
            }
        }()
        return HStack(spacing: 10) {
            // 1. Shape Switcher + Polygon Sides (5 / 6 / 7 / 8)
            Menu {
                Button("Circle") { if let i = document.shapes.firstIndex(where: { $0.id == shapeID }) { updateShapeKind(at: i, kind: .circle, sides: nil, cornerRadius: 0) } }
                Button("Rectangle") { if let i = document.shapes.firstIndex(where: { $0.id == shapeID }) { updateShapeKind(at: i, kind: .rectangle, sides: nil, cornerRadius: 0) } }
                Button("Rounded Rectangle") { if let i = document.shapes.firstIndex(where: { $0.id == shapeID }) { updateShapeKind(at: i, kind: .rectangle, sides: nil, cornerRadius: 16) } }
                Button("Triangle") { if let i = document.shapes.firstIndex(where: { $0.id == shapeID }) { updateShapeKind(at: i, kind: .triangle, sides: nil, cornerRadius: 0) } }
                Button("Diamond") { if let i = document.shapes.firstIndex(where: { $0.id == shapeID }) { updateShapeKind(at: i, kind: .diamond, sides: nil, cornerRadius: 0) } }
                Button("Star") { if let i = document.shapes.firstIndex(where: { $0.id == shapeID }) { updateShapeKind(at: i, kind: .star, sides: nil, cornerRadius: 0) } }
                Divider()
                Menu("Polygon Sides") {
                    ForEach([5, 6, 7, 8], id: \.self) { sides in
                        Button("\(sides) Sides") { if let i = document.shapes.firstIndex(where: { $0.id == shapeID }) { updateShapeKind(at: i, kind: .hexagon, sides: sides, cornerRadius: 0) } }
                    }
                }
            } label: {
                Image(systemName: kindSymbol)
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }

            // 2. Fill Color Swatch Grid + Custom + No Fill (visual swatches instead of hex strings!)
            Button {
                showShapeActionFillPopover.toggle()
            } label: {
                ZStack {
                    Circle()
                        .fill(shape?.fillColor.map { Color(rgba: $0) } ?? Color.clear)
                        .frame(width: 20, height: 20)
                        .overlay(Circle().stroke(palette.pillBorder, lineWidth: 1.5))
                    if shape?.fillColor == nil {
                        Rectangle()
                            .fill(Color.red)
                            .frame(width: 18, height: 1.6)
                            .rotationEffect(.degrees(-45))
                    }
                }
                .frame(width: 34, height: 34)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showShapeActionFillPopover) {
                shapeFillPopoverEditor(shapeID: shapeID)
            }

            // 3. Stroke Width Slider + Dash + Color Swatches Popover (slider instead of pt dropdown!)
            Button {
                showShapeActionStrokePopover.toggle()
            } label: {
                let sw = shape?.strokeWidth ?? 0
                let sc = shape?.strokeColor ?? .black
                let dispCol = (isPageBackgroundDark(atPageIndex: shape?.pageIndex ?? currentPageIndex) && settings.contentMatchesTheme) ? sc.invertedForDarkPaper() : sc
                Circle()
                    .stroke(sw > 0 ? Color(rgba: dispCol) : Color.red, lineWidth: 2.4)
                    .frame(width: 20, height: 20)
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showShapeActionStrokePopover) {
                shapeStrokePopoverEditor(shapeID: shapeID)
            }

            // 4. Edit Text inside Shape
            Button {
                if let shape { editingShapeLabelID = shape.id }
            } label: {
                Image(systemName: "textformat.abc")
                    .font(.system(size: 16, weight: .medium))
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // 5. Duplicate Shape
            Button {
                if let i = document.shapes.firstIndex(where: { $0.id == shapeID }) {
                    duplicateShape(at: i)
                }
            } label: {
                Image(systemName: "plus.square.on.square")
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let shape, shape.kind != .arrow && shape.kind != .connector {
                Button {
                    convertShapesToMindMap(rootShapeID: shapeID, explicitShapeIDs: nil)
                } label: {
                    Image(systemName: "point.3.connected.trianglepath.dotted")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(palette.accentBlue)
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Turn connected shapes into Mind Map")
            }

            // 6. More (To Mind Map, Mirror H/V, Lock, Layer Order)
            Menu {
                if let shape, shape.kind != .arrow && shape.kind != .connector {
                    Button {
                        convertShapesToMindMap(rootShapeID: shapeID, explicitShapeIDs: nil)
                    } label: {
                        Label("Turn into Mind Map", systemImage: "point.3.connected.trianglepath.dotted")
                    }
                    Divider()
                }
                Button("Mirror Horizontal") {
                    guard let i = document.shapes.firstIndex(where: { $0.id == shapeID }) else { return }
                    pushUndoSnapshot()
                    if let verts = document.shapes[i].customVertices {
                        document.shapes[i].customVertices = verts.map { Vec2(1.0 - $0.x, $0.y) }
                    }
                    document.shapes[i].rotation = -document.shapes[i].rotation
                    document.modifiedAt = Date()
                    onSaveDocument(document)
                }
                Button("Mirror Vertical") {
                    guard let i = document.shapes.firstIndex(where: { $0.id == shapeID }) else { return }
                    pushUndoSnapshot()
                    if let verts = document.shapes[i].customVertices {
                        document.shapes[i].customVertices = verts.map { Vec2($0.x, 1.0 - $0.y) }
                    }
                    document.shapes[i].rotation = .pi - document.shapes[i].rotation
                    document.modifiedAt = Date()
                    onSaveDocument(document)
                }
                Divider()
                if shape?.controlPoint != nil {
                    Button("Straighten Curve") {
                        guard let i = document.shapes.firstIndex(where: { $0.id == shapeID }) else { return }
                        pushUndoSnapshot()
                        document.shapes[i].controlPoint = nil
                        liveArrowTransform = nil
                        document.modifiedAt = Date()
                        onSaveDocument(document)
                    }
                    Divider()
                }
                if shape?.parentStickerID != nil {
                    Button("Detach from Sticker") {
                        guard let i = document.shapes.firstIndex(where: { $0.id == shapeID }) else { return }
                        pushUndoSnapshot()
                        document.shapes[i].parentStickerID = nil
                        document.modifiedAt = Date()
                        onSaveDocument(document)
                        showToast("Detached shape from sticker")
                    }
                }
                Button((shape?.isLocked ?? false) ? "Unlock Shape" : "Lock Shape") {
                    guard let i = document.shapes.firstIndex(where: { $0.id == shapeID }) else { return }
                    pushUndoSnapshot()
                    document.shapes[i].isLocked.toggle()
                    document.modifiedAt = Date()
                    onSaveDocument(document)
                }
                layerOrderingMenuContent { action in
                    pushUndoSnapshot()
                    applyUnifiedLayerOrder(selectedShapeIDs: [shapeID], action: action)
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
                document.shapes.removeAll { $0.id == shapeID }
                selectedShapeID = nil
                editingShapeLabelID = nil
                liveShapeTransform = nil
                liveArrowTransform = nil
                arrowDragStart = nil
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
                liveArrowTransform = nil
                arrowDragStart = nil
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

    private func shapeFillPopoverEditor(shapeID: UUID) -> some View {
        let currentFill = document.shapes.first(where: { $0.id == shapeID })?.fillColor
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Shape Fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Done") { showShapeActionFillPopover = false }
                    .font(.caption.weight(.semibold))
            }

            LazyVGrid(columns: Array(repeating: GridItem(.fixed(26), spacing: 8), count: 6), spacing: 8) {
                ForEach(ToolbarToolStyleState.palette24Hex, id: \.self) { hex in
                    let col = ColorRGBA(hex: hex)
                    let isSel = currentFill.map {
                        abs($0.r - col.r) < 0.04 && abs($0.g - col.g) < 0.04 && abs($0.b - col.b) < 0.04
                    } ?? false
                    Button {
                        if let i = document.shapes.firstIndex(where: { $0.id == shapeID }) {
                            pushUndoSnapshot()
                            document.shapes[i].fillColor = ColorRGBA(r: col.r, g: col.g, b: col.b, a: actionShapeFillOpacity)
                            document.modifiedAt = Date()
                            onSaveDocument(document)
                        }
                    } label: {
                        Circle()
                            .fill(Color(rgba: col))
                            .frame(width: 22, height: 22)
                            .overlay(Circle().stroke(isSel ? palette.accentBlue : Color.primary.opacity(0.25), lineWidth: isSel ? 2.2 : 1))
                    }
                    .buttonStyle(.plain)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Fill Opacity")
                        .font(.caption.weight(.medium))
                    Spacer()
                    Text("\(Int(round((currentFill?.a ?? actionShapeFillOpacity) * 100)))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(
                    value: Binding(
                        get: { currentFill?.a ?? actionShapeFillOpacity },
                        set: { newAlpha in
                            let clamped = max(0.05, min(1.0, newAlpha))
                            actionShapeFillOpacity = clamped
                            guard let i = document.shapes.firstIndex(where: { $0.id == shapeID }) else { return }
                            let base = document.shapes[i].fillColor ?? document.shapes[i].strokeColor
                            document.shapes[i].fillColor = ColorRGBA(r: base.r, g: base.g, b: base.b, a: clamped)
                            document.modifiedAt = Date()
                        }
                    ),
                    in: 0.05...1.0,
                    onEditingChanged: { editing in
                        if editing {
                            if !hasPushedShapeFillUndo {
                                pushUndoSnapshot()
                                hasPushedShapeFillUndo = true
                            }
                        } else {
                            hasPushedShapeFillUndo = false
                            onSaveDocument(document)
                        }
                    }
                )
            }

            ColorPicker("Custom Fill", selection: $actionCustomFillColor, supportsOpacity: false)
                .font(.caption)
                .onChange(of: actionCustomFillColor) { _, picked in
                    guard let i = document.shapes.firstIndex(where: { $0.id == shapeID }) else { return }
                    let ui = UIColor(picked)
                    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
                    ui.getRed(&r, green: &g, blue: &b, alpha: &a)
                    pushUndoSnapshot()
                    document.shapes[i].fillColor = ColorRGBA(r: Double(r), g: Double(g), b: Double(b), a: actionShapeFillOpacity)
                    document.modifiedAt = Date()
                    onSaveDocument(document)
                }

            Button {
                if let i = document.shapes.firstIndex(where: { $0.id == shapeID }) {
                    pushUndoSnapshot()
                    document.shapes[i].fillColor = nil
                    document.modifiedAt = Date()
                    onSaveDocument(document)
                }
                showShapeActionFillPopover = false
            } label: {
                Text("No Fill")
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.15)))
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .frame(width: 248)
        .onAppear {
            hasPushedShapeFillUndo = false
            if let fill = document.shapes.first(where: { $0.id == shapeID })?.fillColor {
                actionShapeFillOpacity = max(0.05, min(1.0, fill.a))
                actionCustomFillColor = Color(rgba: ColorRGBA(r: fill.r, g: fill.g, b: fill.b, a: 1.0))
            } else {
                actionShapeFillOpacity = 1.0
            }
        }
    }

    private func shapeStrokePopoverEditor(shapeID: UUID) -> some View {
        let idx = document.shapes.firstIndex(where: { $0.id == shapeID })
        let currentDash = idx.map { document.shapes[$0].dashPattern } ?? .solid
        let currentWidth = idx.map { document.shapes[$0].strokeWidth } ?? 0.0
        let currentStrokeColor = idx.map { document.shapes[$0].strokeColor } ?? .black
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Stroke Width")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Slider(
                    value: Binding(
                        get: {
                            guard let i = document.shapes.firstIndex(where: { $0.id == shapeID }) else { return 3.1875 }
                            return document.shapes[i].strokeWidth
                        },
                        set: { newW in
                            if let i = document.shapes.firstIndex(where: { $0.id == shapeID }) {
                                if !hasPushedShapeStrokeUndo {
                                    pushUndoSnapshot()
                                    hasPushedShapeStrokeUndo = true
                                }
                                document.shapes[i].strokeWidth = newW
                            }
                        }
                    ),
                    in: 1.0...20.0,
                    onEditingChanged: { editing in
                        if !editing {
                            hasPushedShapeStrokeUndo = false
                            document.modifiedAt = Date()
                            onSaveDocument(document)
                        }
                    }
                )
                Text("\(Int((idx.map { document.shapes[$0].strokeWidth } ?? 3.1875).rounded()))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                Button("Solid") { if let i = document.shapes.firstIndex(where: { $0.id == shapeID }) { updateShapeStroke(at: i, dash: .solid) } }
                    .font(.caption.weight(currentDash == .solid ? .bold : .medium))
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                Button("Dashed") { if let i = document.shapes.firstIndex(where: { $0.id == shapeID }) { updateShapeStroke(at: i, dash: .dashed) } }
                    .font(.caption.weight(currentDash == .dashed ? .bold : .medium))
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                Button("Dotted") { if let i = document.shapes.firstIndex(where: { $0.id == shapeID }) { updateShapeStroke(at: i, dash: .dotted) } }
                    .font(.caption.weight(currentDash == .dotted ? .bold : .medium))
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
            }

            LazyVGrid(columns: Array(repeating: GridItem(.fixed(26), spacing: 8), count: 6), spacing: 8) {
                ForEach(ToolbarToolStyleState.palette24Hex, id: \.self) { hex in
                    let col = ColorRGBA(hex: hex)
                    let isSel = currentWidth > 0 && abs(currentStrokeColor.r - col.r) < 0.04 && abs(currentStrokeColor.g - col.g) < 0.04 && abs(currentStrokeColor.b - col.b) < 0.04
                    Button {
                        if let i = document.shapes.firstIndex(where: { $0.id == shapeID }) {
                            updateShapeStroke(at: i, color: col)
                        }
                    } label: {
                        Circle()
                            .fill(Color(rgba: col))
                            .frame(width: 22, height: 22)
                            .overlay(Circle().stroke(isSel ? palette.accentBlue : Color.primary.opacity(0.25), lineWidth: isSel ? 2.2 : 1))
                    }
                    .buttonStyle(.plain)
                }
            }

            ColorPicker("Custom Stroke", selection: $actionCustomStrokeColor, supportsOpacity: false)
                .font(.caption)
                .onChange(of: actionCustomStrokeColor) { _, picked in
                    guard let i = document.shapes.firstIndex(where: { $0.id == shapeID }) else { return }
                    let ui = UIColor(picked)
                    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
                    ui.getRed(&r, green: &g, blue: &b, alpha: &a)
                    updateShapeStroke(at: i, color: ColorRGBA(r: Double(r), g: Double(g), b: Double(b), a: 1.0))
                }

            Button {
                if let i = document.shapes.firstIndex(where: { $0.id == shapeID }) {
                    updateShapeStroke(at: i, width: 0)
                }
                showShapeActionStrokePopover = false
            } label: {
                Text("No Stroke")
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.15)))
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .frame(width: 248)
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
        if let ls = copy.lineStart, let le = copy.lineEnd {
            let off = Vec2(28, 28)
            copy.lineStart = ls + off
            copy.lineEnd = le + off
        }
        if let cp = copy.controlPoint {
            copy.controlPoint = cp + Vec2(28, 28)
        }
        copy.isLocked = false
        document.shapes.append(copy)
        selectedShapeID = copy.id
        document.modifiedAt = Date()
        onSaveDocument(document)
    }

    /// Floating Text Box Capsule Menu — strictly UUID-safe (zero index-out-of-range crashes!)
    private func textBoxSelectedActionPill(boxID: UUID) -> some View {
        let currentBox = document.textBoxes.first(where: { $0.id == boxID })
        let hasWideFlow = (currentBox?.rect.width ?? 0) > 340
        return HStack(spacing: 10) {
            // 1. Style / Edit Formatting
            Button {
                if let currentBox { editingTextBoxID = currentBox.id }
            } label: {
                Image(systemName: "textformat")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // 2. Duplicate
            Button {
                guard let currentBox else { return }
                pushUndoSnapshot()
                var copy = currentBox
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
                guard let currentBox else { return }
                copiedTextBoxPayload = currentBox
                UIPasteboard.general.string = currentBox.text
                pushUndoSnapshot()
                document.textBoxes.removeAll { $0.id == boxID }
                selectedTextBoxID = nil
                editingTextBoxID = nil
                document.modifiedAt = Date()
                onSaveDocument(document)
                showToast("Cut text box (1-finger tap anywhere to Paste)")
            } label: {
                Image(systemName: "scissors")
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // 4. Copy
            Button {
                guard let currentBox else { return }
                copiedTextBoxPayload = currentBox
                UIPasteboard.general.string = currentBox.text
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
                    pasted.rect.x = (currentBox?.rect.x ?? 80) + 28
                    pasted.rect.y = (currentBox?.rect.maxY ?? 100) + 14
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
                    editingTextBoxID = boxID
                }
                Button(hasWideFlow ? "Disable Text Wrap (Compact Card)" : "Enable Text Wrap (Full Width)") {
                    guard let i = document.textBoxes.firstIndex(where: { $0.id == boxID }) else { return }
                    pushUndoSnapshot()
                    if hasWideFlow {
                        document.textBoxes[i].rect.width = max(180, min(260, document.textBoxes[i].rect.width * 0.52))
                    } else {
                        let pageW = document.layoutMode == .whiteboard
                            ? 760.0
                            : (document.pages.indices.contains(document.textBoxes[i].pageIndex) ? document.pages[document.textBoxes[i].pageIndex].width : 612.0)
                        let margin = document.narrowMargins ? 24.0 : 42.0
                        document.textBoxes[i].rect.width = document.layoutMode == .whiteboard ? 640.0 : max(240, pageW - document.textBoxes[i].rect.x - margin)
                    }
                    document.modifiedAt = Date()
                    onSaveDocument(document)
                }
                Button((currentBox?.cornerRadius ?? 0) > 0.5 ? "Square Corners" : "Round Corners") {
                    guard let i = document.textBoxes.firstIndex(where: { $0.id == boxID }) else { return }
                    pushUndoSnapshot()
                    document.textBoxes[i].cornerRadius = document.textBoxes[i].cornerRadius > 0.5 ? 0 : 12
                    document.modifiedAt = Date()
                    onSaveDocument(document)
                }
                Divider()
                if currentBox?.parentStickerID != nil {
                    Button("Detach from Sticker") {
                        guard let i = document.textBoxes.firstIndex(where: { $0.id == boxID }) else { return }
                        pushUndoSnapshot()
                        document.textBoxes[i].parentStickerID = nil
                        document.modifiedAt = Date()
                        onSaveDocument(document)
                        showToast("Detached text from sticker")
                    }
                }
                Button((currentBox?.isLocked ?? false) ? "Unlock Text Box" : "Lock Text Box") {
                    guard let i = document.textBoxes.firstIndex(where: { $0.id == boxID }) else { return }
                    pushUndoSnapshot()
                    document.textBoxes[i].isLocked.toggle()
                    document.modifiedAt = Date()
                    onSaveDocument(document)
                }
                layerOrderingMenuContent { action in
                    pushUndoSnapshot()
                    applyUnifiedLayerOrder(selectedTextBoxIDs: [boxID], action: action)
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
                document.textBoxes.removeAll { $0.id == boxID }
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

    private func fullWidthTextFormattingBar(boxID: UUID) -> some View {
        let current = document.textBoxes.first(where: { $0.id == boxID })
        let currentFontSize = current?.fontSize ?? 14.0
        let currentFontFamily = current?.fontFamily ?? "Inter"
        let currentBold = current?.isBold ?? false
        let currentItalic = current?.isItalic ?? false
        let currentUnderline = current?.isUnderline ?? false
        let currentAlign = current?.textAlignmentRaw ?? 0
        let currentRTL = current?.isRTL ?? false
        let currentColor = current?.color ?? canonicalDefaultInkForCurrentTheme()
        let pageForBox = current?.pageIndex ?? currentPageIndex
        let displayCol = (isPageBackgroundDark(atPageIndex: pageForBox) && settings.contentMatchesTheme) ? currentColor.invertedForDarkPaper() : currentColor

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                Menu {
                    Button("Title (24pt Bold)") {
                        guard let i = document.textBoxes.firstIndex(where: { $0.id == boxID }) else { return }
                        document.textBoxes[i].fontSize = 24
                        document.textBoxes[i].isBold = true
                        onSaveDocument(document)
                    }
                    Button("Heading (18pt Bold)") {
                        guard let i = document.textBoxes.firstIndex(where: { $0.id == boxID }) else { return }
                        document.textBoxes[i].fontSize = 18
                        document.textBoxes[i].isBold = true
                        onSaveDocument(document)
                    }
                    Button("Body (14pt)") {
                        guard let i = document.textBoxes.firstIndex(where: { $0.id == boxID }) else { return }
                        document.textBoxes[i].fontSize = 14
                        document.textBoxes[i].isBold = false
                        onSaveDocument(document)
                    }
                } label: {
                    Text(currentFontSize >= 22 ? "Title" : (currentFontSize >= 17 ? "Heading" : "Body"))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(palette.primaryText)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 8))
                }

                // Searchable System Font Family Picker (all installed iPadOS fonts!)
                Button {
                    fontSearchQuery = ""
                    showTextFontPopover.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Text(currentFontFamily)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(palette.primaryText)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showTextFontPopover) {
                    fontPickerPopover(boxID: boxID, currentFontFamily: currentFontFamily)
                }

                HStack(spacing: 8) {
                    Button {
                        guard let i = document.textBoxes.firstIndex(where: { $0.id == boxID }) else { return }
                        document.textBoxes[i].fontSize = max(9, document.textBoxes[i].fontSize - 2)
                        onSaveDocument(document)
                    } label: {
                        Image(systemName: "minus.circle").font(.body)
                    }
                    Text("\(Int(currentFontSize.rounded()))")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(palette.primaryText)
                    Button {
                        guard let i = document.textBoxes.firstIndex(where: { $0.id == boxID }) else { return }
                        document.textBoxes[i].fontSize = min(72, document.textBoxes[i].fontSize + 2)
                        onSaveDocument(document)
                    } label: {
                        Image(systemName: "plus.circle").font(.body)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 8))

                // Visual 24-color swatch popover (replaces raw hex dropdown!)
                Button {
                    showTextActionColorPopover.toggle()
                } label: {
                    Circle()
                        .fill(Color(rgba: displayCol))
                        .frame(width: 22, height: 22)
                        .overlay(Circle().stroke(palette.pillBorder, lineWidth: 1.5))
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showTextActionColorPopover) {
                    textColorPopoverEditor(boxID: boxID)
                }

                Divider().frame(height: 20)

                Group {
                    Button {
                        guard let i = document.textBoxes.firstIndex(where: { $0.id == boxID }) else { return }
                        document.textBoxes[i].isBold.toggle()
                        onSaveDocument(document)
                    } label: {
                        Text("B").font(.headline.bold())
                            .foregroundStyle(currentBold ? palette.accentBlue : palette.primaryText)
                            .frame(width: 28, height: 28)
                    }
                    Button {
                        guard let i = document.textBoxes.firstIndex(where: { $0.id == boxID }) else { return }
                        document.textBoxes[i].isItalic.toggle()
                        onSaveDocument(document)
                    } label: {
                        Text("I").font(.headline.italic())
                            .foregroundStyle(currentItalic ? palette.accentBlue : palette.primaryText)
                            .frame(width: 28, height: 28)
                    }
                    Button {
                        guard let i = document.textBoxes.firstIndex(where: { $0.id == boxID }) else { return }
                        document.textBoxes[i].isUnderline.toggle()
                        onSaveDocument(document)
                    } label: {
                        Text("U").font(.headline).underline()
                            .foregroundStyle(currentUnderline ? palette.accentBlue : palette.primaryText)
                            .frame(width: 28, height: 28)
                    }
                }

                Divider().frame(height: 20)

                Group {
                    Button {
                        guard let i = document.textBoxes.firstIndex(where: { $0.id == boxID }) else { return }
                        let sep = document.textBoxes[i].text.isEmpty || document.textBoxes[i].text.hasSuffix("\n") ? "" : "\n"
                        document.textBoxes[i].text += "\(sep)☐ "
                        onSaveDocument(document)
                    } label: {
                        Image(systemName: "checkmark.circle").frame(width: 28, height: 28)
                    }
                    Button {
                        guard let i = document.textBoxes.firstIndex(where: { $0.id == boxID }) else { return }
                        let sep = document.textBoxes[i].text.isEmpty || document.textBoxes[i].text.hasSuffix("\n") ? "" : "\n"
                        document.textBoxes[i].text += "\(sep)• "
                        onSaveDocument(document)
                    } label: {
                        Image(systemName: "list.bullet").frame(width: 28, height: 28)
                    }
                    Button {
                        guard let i = document.textBoxes.firstIndex(where: { $0.id == boxID }) else { return }
                        let sep = document.textBoxes[i].text.isEmpty || document.textBoxes[i].text.hasSuffix("\n") ? "" : "\n"
                        document.textBoxes[i].text += "\(sep)1. "
                        onSaveDocument(document)
                    } label: {
                        Image(systemName: "list.number").frame(width: 28, height: 28)
                    }
                    Button {
                        guard let i = document.textBoxes.firstIndex(where: { $0.id == boxID }) else { return }
                        document.textBoxes[i].textAlignmentRaw = (document.textBoxes[i].textAlignmentRaw + 1) % 3
                        onSaveDocument(document)
                    } label: {
                        Image(systemName: currentAlign == 1 ? "text.aligncenter" : (currentAlign == 2 ? "text.alignright" : "text.alignleft"))
                            .frame(width: 28, height: 28)
                    }
                    Button(currentRTL ? "RTL" : "LTR") {
                        guard let i = document.textBoxes.firstIndex(where: { $0.id == boxID }) else { return }
                        document.textBoxes[i].isRTL.toggle()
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

    private func textColorPopoverEditor(boxID: UUID) -> some View {
        let curColor = document.textBoxes.first(where: { $0.id == boxID })?.color
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Text Color")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Done") { showTextActionColorPopover = false }
                    .font(.caption.weight(.semibold))
            }
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(26), spacing: 8), count: 6), spacing: 8) {
                ForEach(ToolbarToolStyleState.palette24Hex, id: \.self) { hex in
                    let col = ColorRGBA(hex: hex)
                    let isSel = curColor.map {
                        abs($0.r - col.r) < 0.04 && abs($0.g - col.g) < 0.04 && abs($0.b - col.b) < 0.04
                    } ?? false
                    Button {
                        if let i = document.textBoxes.firstIndex(where: { $0.id == boxID }) {
                            pushUndoSnapshot()
                            document.textBoxes[i].color = col
                            document.modifiedAt = Date()
                            onSaveDocument(document)
                        }
                    } label: {
                        Circle()
                            .fill(Color(rgba: col))
                            .frame(width: 22, height: 22)
                            .overlay(Circle().stroke(isSel ? palette.accentBlue : Color.primary.opacity(0.25), lineWidth: isSel ? 2.2 : 1))
                    }
                    .buttonStyle(.plain)
                }
            }
            ColorPicker("Custom Color", selection: $actionCustomTextColor, supportsOpacity: false)
                .font(.caption)
                .onChange(of: actionCustomTextColor) { _, picked in
                    guard let i = document.textBoxes.firstIndex(where: { $0.id == boxID }) else { return }
                    let ui = UIColor(picked)
                    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
                    ui.getRed(&r, green: &g, blue: &b, alpha: &a)
                    pushUndoSnapshot()
                    document.textBoxes[i].color = ColorRGBA(r: Double(r), g: Double(g), b: Double(b), a: 1.0)
                    document.modifiedAt = Date()
                    onSaveDocument(document)
                }
        }
        .padding(14)
        .frame(width: 248)
    }

    private func shapeTextFormattingBar(shapeID: UUID) -> some View {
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
                if document.layoutMode == .whiteboard {
                    Button {
                        jumpToWhiteboardOrigin()
                    } label: {
                        Label("Origin (Start)", systemImage: "scope")
                    }
                    Divider()
                }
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
        !lassoSelectedStrokeIDs.isEmpty ||
        !lassoSelectedShapeIDs.isEmpty ||
        !lassoSelectedTextBoxIDs.isEmpty ||
        !lassoSelectedImageIDs.isEmpty ||
        !lassoSelectedStickerIDs.isEmpty ||
        !lassoSelectedMediaIDs.isEmpty ||
        !lassoSelectedTapeIDs.isEmpty ||
        !lassoSelectedPDFPageIDs.isEmpty ||
        !lassoSelectedMindMapIDs.isEmpty ||
        !lassoSelectedPinIDs.isEmpty
    }

    /// Floating Lasso Capsule Menu with `+` / `−` selection modes
    private var lassoActionPill: some View {
        HStack(spacing: 8) {
            // 1. Add (+) / Subtract (−) selection modes (works INSIDE or OUTSIDE current selection!)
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

            // 2. Style Popover (24 Color Swatches + Stroke Width + Shape Fill + Tape Design)
            Button {
                if let firstStroke = document.strokes.first(where: { lassoSelectedStrokeIDs.contains($0.id) }) {
                    lassoStrokeWidthSlider = firstStroke.baseWidth
                } else if let firstShape = document.shapes.first(where: { lassoSelectedShapeIDs.contains($0.id) }) {
                    lassoStrokeWidthSlider = max(1.0, firstShape.strokeWidth)
                }
                if let firstShape = document.shapes.first(where: { lassoSelectedShapeIDs.contains($0.id) }) {
                    if let fill = firstShape.fillColor {
                        lassoFillOpacity = max(0.05, fill.a)
                        lassoCustomFillColor = Color(rgba: ColorRGBA(r: fill.r, g: fill.g, b: fill.b, a: 1.0))
                    } else {
                        lassoFillOpacity = 1.0
                    }
                }
                if let firstTape = document.tapes.first(where: { lassoSelectedTapeIDs.contains($0.id) }) {
                    lassoTapeWidthSlider = firstTape.thickness
                }
                showLassoStylePopover.toggle()
            } label: {
                Image(systemName: "paintbrush")
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showLassoStylePopover) {
                lassoStylePopoverEditor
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

            if lassoHasDetachableMiniCanvasItems {
                Button { detachLassoMiniCanvasItems() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "rectangle.on.rectangle.slash")
                            .font(.system(size: 13, weight: .semibold))
                        Text("Detach")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.orange.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Ungroup / detach attached text and drawings from sticker")
            }

            let lassoConvertibleShapes = document.shapes.contains {
                lassoSelectedShapeIDs.contains($0.id) && $0.kind != .arrow && $0.kind != .connector
            }
            if lassoConvertibleShapes {
                Button {
                    convertShapesToMindMap(rootShapeID: nil, explicitShapeIDs: Set(lassoSelectedShapeIDs))
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "point.3.connected.trianglepath.dotted")
                            .font(.system(size: 13, weight: .semibold))
                        Text("Mind Map")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(palette.accentBlue)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(palette.accentBlue.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Convert selected shapes into an editable Mind Map")
            }

            // 7. Rotate 90°
            Button { rotateLassoSelection(by: .pi * 0.5) } label: {
                Image(systemName: "rotate.right")
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // 8. More (Convert to Text, Mind Map, Mirror H/V, Rotate 45°)
            Menu {
                if !lassoSelectedStrokeIDs.isEmpty {
                    Button {
                        convertSelectedStrokesToText()
                    } label: {
                        Label("Convert to Text", systemImage: "textformat.abc")
                    }
                }
                if lassoConvertibleShapes {
                    Button {
                        convertShapesToMindMap(rootShapeID: nil, explicitShapeIDs: Set(lassoSelectedShapeIDs))
                    } label: {
                        Label("Convert Shapes to Mind Map", systemImage: "point.3.connected.trianglepath.dotted")
                    }
                }
                if !lassoSelectedStrokeIDs.isEmpty || lassoConvertibleShapes {
                    Divider()
                }
                Button("Mirror Horizontal") { mirrorLassoSelection(horizontal: true) }
                Button("Mirror Vertical") { mirrorLassoSelection(horizontal: false) }
                Button("Rotate 45° Clockwise") { rotateLassoSelection(by: .pi * 0.25) }
                Button("Rotate 90° Clockwise") { rotateLassoSelection(by: .pi * 0.5) }
                Divider()
                Menu("Arrange Layer") {
                    layerOrderingMenuContent { action in
                        pushUndoSnapshot()
                        applyUnifiedLayerOrder(
                            selectedStrokeIDs: Set(lassoSelectedStrokeIDs),
                            selectedShapeIDs: Set(lassoSelectedShapeIDs),
                            selectedTextBoxIDs: Set(lassoSelectedTextBoxIDs),
                            selectedImageIDs: Set(lassoSelectedImageIDs),
                            selectedStickerIDs: Set(lassoSelectedStickerIDs),
                            selectedMediaIDs: Set(lassoSelectedMediaIDs),
                            action: action
                        )
                        document.modifiedAt = Date()
                        onSaveDocument(document)
                    }
                }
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

    private var lassoStylePopoverEditor: some View {
        let hasStrokesOrShapes = !lassoSelectedStrokeIDs.isEmpty || !lassoSelectedShapeIDs.isEmpty
        let hasShapes = !lassoSelectedShapeIDs.isEmpty
        let hasTapes = !lassoSelectedTapeIDs.isEmpty
        let activeStrokeColor = document.strokes.first(where: { lassoSelectedStrokeIDs.contains($0.id) })?.color
            ?? document.shapes.first(where: { lassoSelectedShapeIDs.contains($0.id) })?.strokeColor
            ?? document.tapes.first(where: { lassoSelectedTapeIDs.contains($0.id) })?.color
        let activeFill = document.shapes.first(where: { lassoSelectedShapeIDs.contains($0.id) })?.fillColor
        let activeTape = document.tapes.first(where: { lassoSelectedTapeIDs.contains($0.id) })

        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Style Selection")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Done") { showLassoStylePopover = false }
                        .font(.caption.weight(.semibold))
                }

                if hasStrokesOrShapes {
                    HStack {
                        Text(hasShapes && lassoSelectedStrokeIDs.isEmpty ? "Stroke Width" : "Width")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Slider(
                            value: $lassoStrokeWidthSlider,
                            in: 1.0...22.0,
                            onEditingChanged: { editing in
                                if editing {
                                    if !hasPushedLassoStyleUndo {
                                        pushUndoSnapshot()
                                        hasPushedLassoStyleUndo = true
                                    }
                                } else {
                                    hasPushedLassoStyleUndo = false
                                    resizeLassoSelectionWidth(lassoStrokeWidthSlider, commitSave: true)
                                }
                            }
                        )
                        .onChange(of: lassoStrokeWidthSlider) { _, newWidth in
                            if !hasPushedLassoStyleUndo {
                                pushUndoSnapshot()
                                hasPushedLassoStyleUndo = true
                            }
                            resizeLassoSelectionWidth(newWidth, commitSave: false)
                        }
                        Text("\(Int(lassoStrokeWidthSlider.rounded()))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                Text(hasTapes && !hasStrokesOrShapes ? "Tape Color" : (hasShapes ? "Stroke / Ink Color" : "Color"))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)

                LazyVGrid(columns: Array(repeating: GridItem(.fixed(26), spacing: 8), count: 6), spacing: 8) {
                    ForEach(ToolbarToolStyleState.palette24Hex, id: \.self) { hex in
                        let col = ColorRGBA(hex: hex)
                        let isSel = activeStrokeColor.map {
                            abs($0.r - col.r) < 0.04 && abs($0.g - col.g) < 0.04 && abs($0.b - col.b) < 0.04
                        } ?? false
                        Button {
                            recolorLassoSelection(col)
                        } label: {
                            Circle()
                                .fill(Color(rgba: col))
                                .frame(width: 22, height: 22)
                                .overlay(Circle().stroke(isSel ? palette.accentBlue : Color.primary.opacity(0.25), lineWidth: isSel ? 2.2 : 1))
                        }
                        .buttonStyle(.plain)
                    }
                }

                ColorPicker("Custom Color", selection: $lassoCustomColor, supportsOpacity: false)
                    .font(.caption)
                    .onChange(of: lassoCustomColor) { _, picked in
                        let ui = UIColor(picked)
                        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
                        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
                        recolorLassoSelection(ColorRGBA(r: Double(r), g: Double(g), b: Double(b), a: 1.0))
                    }

                if hasShapes {
                    Divider()

                    HStack {
                        Text("Shape Fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("No Fill") {
                            recolorLassoShapeFill(nil)
                        }
                        .font(.caption.weight(.semibold))
                    }

                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(26), spacing: 8), count: 6), spacing: 8) {
                        ForEach(ToolbarToolStyleState.palette24Hex, id: \.self) { hex in
                            let col = ColorRGBA(hex: hex)
                            let isSel = activeFill.map {
                                abs($0.r - col.r) < 0.04 && abs($0.g - col.g) < 0.04 && abs($0.b - col.b) < 0.04
                            } ?? false
                            Button {
                                recolorLassoShapeFill(ColorRGBA(r: col.r, g: col.g, b: col.b, a: lassoFillOpacity))
                            } label: {
                                Circle()
                                    .fill(Color(rgba: col))
                                    .frame(width: 22, height: 22)
                                    .overlay(Circle().stroke(isSel ? palette.accentBlue : Color.primary.opacity(0.25), lineWidth: isSel ? 2.2 : 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Fill Opacity")
                                .font(.caption.weight(.medium))
                            Spacer()
                            Text("\(Int(round((activeFill?.a ?? lassoFillOpacity) * 100)))%")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Slider(
                            value: $lassoFillOpacity,
                            in: 0.05...1.0,
                            onEditingChanged: { editing in
                                if editing {
                                    if !hasPushedLassoFillUndo {
                                        pushUndoSnapshot()
                                        hasPushedLassoFillUndo = true
                                    }
                                } else {
                                    hasPushedLassoFillUndo = false
                                    updateLassoShapeFillOpacity(lassoFillOpacity, commitSave: true)
                                }
                            }
                        )
                        .onChange(of: lassoFillOpacity) { _, newAlpha in
                            if !hasPushedLassoFillUndo {
                                pushUndoSnapshot()
                                hasPushedLassoFillUndo = true
                            }
                            updateLassoShapeFillOpacity(newAlpha, commitSave: false)
                        }
                    }

                    ColorPicker("Custom Fill", selection: $lassoCustomFillColor, supportsOpacity: false)
                        .font(.caption)
                        .onChange(of: lassoCustomFillColor) { _, picked in
                            let ui = UIColor(picked)
                            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
                            ui.getRed(&r, green: &g, blue: &b, alpha: &a)
                            recolorLassoShapeFill(ColorRGBA(r: Double(r), g: Double(g), b: Double(b), a: lassoFillOpacity))
                        }
                }

                if hasTapes {
                    Divider()

                    Text("Tape Design")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    let previewColor = activeTape?.color ?? styleState.tapeColor
                    VStack(spacing: 6) {
                        ForEach(TapePatternStyle.allCases, id: \.self) { pat in
                            let isActivePat = activeTape?.pattern == pat
                            let tileImg = PaperCanvasUnderlayView.makeTapeTileImage(pattern: pat, baseColor: previewColor)
                            Button {
                                setLassoTapePattern(pat)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(uiImage: tileImg)
                                        .resizable(resizingMode: .tile)
                                        .frame(width: 58, height: 18)
                                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                                        .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).stroke(Color.primary.opacity(0.25), lineWidth: 1))
                                    Text(tapePatternTitle(pat))
                                        .font(.caption.weight(isActivePat ? .bold : .medium))
                                        .foregroundStyle(palette.primaryText)
                                    Spacer()
                                    if isActivePat {
                                        Image(systemName: "checkmark")
                                            .font(.caption.weight(.bold))
                                            .foregroundStyle(palette.accentBlue)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(RoundedRectangle(cornerRadius: 8).fill(isActivePat ? palette.accentBlue.opacity(0.14) : Color.clear))
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    HStack {
                        Text("Tape Width")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Slider(
                            value: $lassoTapeWidthSlider,
                            in: 4.0...60.0,
                            onEditingChanged: { editing in
                                if editing {
                                    if !hasPushedLassoTapeWidthUndo {
                                        pushUndoSnapshot()
                                        hasPushedLassoTapeWidthUndo = true
                                    }
                                } else {
                                    hasPushedLassoTapeWidthUndo = false
                                    resizeLassoTapeWidth(lassoTapeWidthSlider, commitSave: true)
                                }
                            }
                        )
                        .onChange(of: lassoTapeWidthSlider) { _, newThick in
                            if !hasPushedLassoTapeWidthUndo {
                                pushUndoSnapshot()
                                hasPushedLassoTapeWidthUndo = true
                            }
                            resizeLassoTapeWidth(newThick, commitSave: false)
                        }
                        Text("\(Int(lassoTapeWidthSlider.rounded()))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(14)
        }
        .frame(width: 264)
        .frame(maxHeight: hasShapes || hasTapes ? 460 : 320)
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
                            jumpToSearchHit(first)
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
                                jumpToSearchHit(hit)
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
        jumpToSearchHit(hit)
    }

    private func jumpToSearchHit(_ hit: HandwritingSearchHit) {
        jumpToSearchTarget(pageIndex: hit.pageIndex, normRect: hit.normalizedRect, animated: true)
    }

    private func jumpToSearchTarget(
        pageIndex: Int,
        normRect: RectD,
        containerSize overrideSize: CGSize? = nil,
        animated: Bool = true
    ) {
        highlightedHitRect = (pageIndex, normRect)
        let targetSize = overrideSize ?? containerSize
        if document.layoutMode == .whiteboard {
            if document.pages.indices.contains(pageIndex),
               document.pages[pageIndex].pdfAssetFilename != nil,
               let ox = document.pages[pageIndex].originX,
               let oy = document.pages[pageIndex].originY {
                let p = document.pages[pageIndex]
                let rect = RectD(
                    x: ox + normRect.x * p.width,
                    y: oy + normRect.y * p.height,
                    width: max(24.0, normRect.width * p.width),
                    height: max(16.0, normRect.height * p.height)
                )
                jumpToCanvasRect(rect, containerSize: targetSize, minimumZoom: 1.25, animated: animated)
                return
            }
            let wbW = max(1.0, document.pages.first?.width ?? 4096.0)
            let wbH = max(1.0, document.pages.first?.height ?? 4096.0)
            let rect = RectD(
                x: normRect.x * wbW,
                y: normRect.y * wbH,
                width: max(20.0, normRect.width * wbW),
                height: max(14.0, normRect.height * wbH)
            )
            jumpToCanvasRect(rect, containerSize: targetSize, minimumZoom: 1.25, animated: animated)
            return
        }
        guard document.pages.indices.contains(pageIndex) else { return }
        currentPageIndex = pageIndex
        var yOffset = 0.0
        for i in 0..<pageIndex {
            yOffset += document.pages[i].height + 16.0
        }
        let p = document.pages[pageIndex]
        let hitRect = RectD(
            x: normRect.x * p.width,
            y: yOffset + normRect.y * p.height,
            width: max(24.0, normRect.width * p.width),
            height: max(16.0, normRect.height * p.height)
        )
        jumpToCanvasRect(hitRect, containerSize: targetSize, minimumZoom: 1.05, animated: animated)
    }

    // MARK: - Actions & Business Logic

    private func makeCurrentUndoSnapshot() -> EditorUndoSnapshot {
        EditorUndoSnapshot(
            document: document,
            lassoStrokeIDs: lassoSelectedStrokeIDs,
            lassoShapeIDs: lassoSelectedShapeIDs,
            lassoTextBoxIDs: lassoSelectedTextBoxIDs,
            lassoImageIDs: lassoSelectedImageIDs,
            lassoStickerIDs: lassoSelectedStickerIDs,
            lassoMediaIDs: lassoSelectedMediaIDs,
            lassoTapeIDs: lassoSelectedTapeIDs,
            lassoPolygon: lassoSelectionPolygon,
            lassoRect: lassoSelectionRect
        )
    }

    private func applyUndoSnapshot(_ snap: EditorUndoSnapshot) {
        document = snap.document
        lassoSelectedStrokeIDs = snap.lassoStrokeIDs
        lassoSelectedShapeIDs = snap.lassoShapeIDs
        lassoSelectedTextBoxIDs = snap.lassoTextBoxIDs
        lassoSelectedImageIDs = snap.lassoImageIDs
        lassoSelectedStickerIDs = snap.lassoStickerIDs
        lassoSelectedMediaIDs = snap.lassoMediaIDs
        lassoSelectedTapeIDs = snap.lassoTapeIDs
        lassoSelectionPolygon = snap.lassoPolygon
        lassoSelectionRect = snap.lassoRect
        lassoDragTranslationCanvas = .zero
        recomputeLassoSelectionBounds()
        spatialIndex.rebuild(from: document.strokes)
        onSaveDocument(document)
    }

    private func pushUndoSnapshot() {
        undoStack.append(makeCurrentUndoSnapshot())
        if undoStack.count > 40 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    private func performUndo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(makeCurrentUndoSnapshot())
        lassoCommittedShapeOverrides.removeAll()
        committedStickerOverrides.removeAll()
        committedTextBoxOverrides.removeAll()
        committedWhiteboardPDFOverrides.removeAll()
        liveStickerTransform = nil
        liveWhiteboardPDFRect = nil
        directDraggedStickerID = nil
        directStickerDragDelta = .zero
        applyUndoSnapshot(previous)
        showToast("Undo")
    }

    private func performRedo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(makeCurrentUndoSnapshot())
        lassoCommittedShapeOverrides.removeAll()
        committedStickerOverrides.removeAll()
        committedTextBoxOverrides.removeAll()
        committedWhiteboardPDFOverrides.removeAll()
        liveStickerTransform = nil
        liveWhiteboardPDFRect = nil
        directDraggedStickerID = nil
        directStickerDragDelta = .zero
        applyUndoSnapshot(next)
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
        let clampedZ = max(0.10, min(10.0, z))
        let screenAnchor = CGPoint(
            x: max(120, containerSize.width) * 0.5,
            y: max(120, containerSize.height) * 0.45
        )
        let canvasFocus = viewport.viewToCanvas(screenAnchor)
        var next = CanvasViewportTransform(
            offset: CGPoint(
                x: screenAnchor.x - CGFloat(canvasFocus.x) * clampedZ,
                y: screenAnchor.y - CGFloat(canvasFocus.y) * clampedZ
            ),
            zoom: clampedZ
        )
        if document.layoutMode != .whiteboard {
            next = clampedViewport(next, containerWidth: containerSize.width)
        }
        userHasManuallyNavigated = true
        viewport = next
    }

    private func jumpToWhiteboardOrigin() {
        userHasManuallyNavigated = true
        withAnimation(.easeOut(duration: 0.25)) {
            if let first = document.strokes.first {
                let targetX = CGFloat(first.bounds.minX) * viewport.zoom
                let targetY = CGFloat(first.bounds.minY) * viewport.zoom
                viewport.offset = CGPoint(x: 60 - targetX, y: 84 - targetY)
            } else {
                viewport.offset = CGPoint(x: 0, y: 0)
            }
        }
        showToast("Returned to Origin")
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
            if !document.audioTracks.isEmpty, let offsetSec = hitBox.audioOffsetSeconds,
               selectedTextBoxID != hitBox.id && editingTextBoxID != hitBox.id {
                playFirstAudioTrack(seekTo: offsetSec)
            }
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
        let targetPage = pageIndex(at: canvasPt)
        let ownerSticker = owningPaperSticker(for: canvasPt, pageIndex: targetPage)
        if document.layoutMode != .whiteboard && sheet == nil && ownerSticker == nil {
            return
        }
        let leftMargin = document.narrowMargins ? 24.0 : 48.0
        let rightMargin = document.narrowMargins ? 24.0 : 42.0
        let startX: Double
        let flowWidth: Double
        let startY: Double
        let resolvedTextColor: ColorRGBA
        let resolvedZOrder: Double
        if let ownerSticker {
            startX = max(ownerSticker.rect.x + 12.0, min(canvasPt.x, ownerSticker.rect.maxX - 80.0))
            flowWidth = max(72.0, ownerSticker.rect.maxX - startX - 10.0)
            startY = max(ownerSticker.rect.y + 8.0, min(canvasPt.y - 12.0, ownerSticker.rect.maxY - 30.0))
            resolvedTextColor = .black
            resolvedZOrder = max(10.0, ownerSticker.zOrder + 0.5)
        } else if document.layoutMode == .whiteboard {
            // Infinite canvas: fixed wide readable column unaffected by current screen zoom
            startX = canvasPt.x
            flowWidth = 720.0
            startY = max(24.0, canvasPt.y - 12.0)
            resolvedTextColor = contrastingTextColorForStorage(atPageIndex: targetPage)
            resolvedZOrder = 10.0
        } else {
            let pageWidth = sheet?.width ?? (document.pages.indices.contains(targetPage) ? document.pages[targetPage].width : 612.0)
            startX = max(leftMargin, min(canvasPt.x, pageWidth - 160.0))
            flowWidth = max(120.0, pageWidth - startX - rightMargin)
            startY = max(24.0, canvasPt.y - 12.0)
            resolvedTextColor = contrastingTextColorForStorage(atPageIndex: targetPage)
            resolvedZOrder = 10.0
        }

        let newBox = NoteTextBox(
            rect: RectD(x: startX, y: startY, width: flowWidth, height: 42.0),
            text: "",
            fontFamily: document.defaultFontFamily,
            fontSize: document.defaultFontSize,
            color: resolvedTextColor,
            isRTL: false,
            narrowMargins: document.narrowMargins,
            isDocumentFlow: true,
            pageIndex: targetPage,
            audioOffsetSeconds: audioManager.isRecording ? audioManager.currentTimeSeconds : nil,
            zOrder: resolvedZOrder,
            parentStickerID: ownerSticker?.id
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

    private func pageBoundsRect(forPageIndex idx: Int) -> RectD {
        guard !document.pages.isEmpty else { return RectD(x: 0, y: 0, width: 612, height: 792) }
        let safeIdx = max(0, min(idx, document.pages.count - 1))
        var cumulativeY = 0.0
        for i in 0..<safeIdx {
            cumulativeY += document.pages[i].height + 16.0
        }
        let page = document.pages[safeIdx]
        return RectD(x: 0, y: cumulativeY, width: page.width, height: page.height)
    }

    private func clampedEmbedRect(
        _ rect: RectD,
        preferredPageIndex: Int? = nil,
        margin: Double = 8.0
    ) -> (rect: RectD, pageIndex: Int) {
        guard document.layoutMode != .whiteboard, !document.pages.isEmpty else {
            return (rect, 0)
        }
        let pIdx: Int
        if let preferredPageIndex, document.pages.indices.contains(preferredPageIndex) {
            pIdx = preferredPageIndex
        } else {
            pIdx = pageIndex(at: Vec2(rect.midX, rect.midY))
        }
        let bounds = pageBoundsRect(forPageIndex: pIdx)
        let maxW = max(36.0, bounds.width - margin * 2.0)
        let maxH = max(36.0, bounds.height - margin * 2.0)
        var w = min(rect.width, maxW)
        var h = min(rect.height, maxH)
        if rect.width > maxW || rect.height > maxH {
            let aspect = rect.height / max(rect.width, 1.0)
            if w * aspect <= maxH {
                h = max(36.0, w * aspect)
            } else {
                w = max(36.0, h / max(aspect, 0.01))
            }
        }
        let minX = bounds.x + margin
        let maxX = max(minX, bounds.maxX - margin - w)
        let minY = bounds.y + margin
        let maxY = max(minY, bounds.maxY - margin - h)
        let cx = min(max(minX, rect.x), maxX)
        let cy = min(max(minY, rect.y), maxY)
        return (RectD(x: cx, y: cy, width: w, height: h), pIdx)
    }

    private func clampedEmbedResizeRect(
        _ rect: RectD,
        pageIndex pIdx: Int,
        minWidth: Double = 28.0,
        minHeight: Double = 28.0,
        margin: Double = 8.0
    ) -> RectD {
        guard document.layoutMode != .whiteboard, !document.pages.isEmpty else { return rect }
        let bounds = pageBoundsRect(forPageIndex: pIdx)
        let left = max(bounds.x + margin, rect.x)
        let top = max(bounds.y + margin, rect.y)
        let right = min(bounds.maxX - margin, rect.maxX)
        let bottom = min(bounds.maxY - margin, rect.maxY)
        let clampedW = max(minWidth, right - left)
        let clampedH = max(minHeight, bottom - top)
        let finalX = min(left, max(bounds.x + margin, bounds.maxX - margin - clampedW))
        let finalY = min(top, max(bounds.y + margin, bounds.maxY - margin - clampedH))
        return RectD(x: finalX, y: finalY, width: clampedW, height: clampedH)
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

    private func eraseShapesAndTapes(from a: Vec2, to b: Vec2, radius: Double, mode: EraserMode) {
        var didTouch = false
        let mutated = CanvasShapeEraserHelper.eraseShapesAndTapes(
            in: &document,
            from: a,
            to: b,
            radius: radius,
            mode: mode,
            activeMasks: &activePartialEraseMaskIndexByShape,
            beforeFirstMutation: {
                if !hasPushedUndoInEraseGesture {
                    pushUndoSnapshot()
                    hasPushedUndoInEraseGesture = true
                }
                didTouch = true
            }
        )
        if mutated || didTouch {
            if let selID = selectedShapeID, !document.shapes.contains(where: { $0.id == selID }) {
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

    // MARK: - Finger-Only Hit Selection, Release Anti-Flicker & Tape Bounds Helpers

    private func handleFingerSingleTapOnCanvas(at canvasPt: Vec2) {
        let hadSelection =
            selectedShapeID != nil ||
            editingShapeLabelID != nil ||
            selectedTextBoxID != nil ||
            editingTextBoxID != nil ||
            selectedImageID != nil ||
            selectedStickerID != nil ||
            selectedMediaEmbedID != nil ||
            selectedWhiteboardPDFPageID != nil ||
            hasLassoSelection ||
            pendingPasteCanvasPoint != nil

        if editingShapeLabelID != nil || editingTextBoxID != nil {
            editingShapeLabelID = nil
            editingTextBoxID = nil
            onSaveDocument(document)
        }

        // Priority: Images -> TextBoxes -> Shapes (outline/label/filled) -> Stickers -> Media Embeds
        if let hitImgID = document.images.last(where: { $0.rect.insetBy(dx: -4, dy: -4).contains(canvasPt) })?.id {
            clearLassoSelection()
            selectedShapeID = nil
            selectedTextBoxID = nil
            selectedStickerID = nil
            selectedMediaEmbedID = nil
            selectedWhiteboardPDFPageID = nil
            selectedImageID = hitImgID
            pendingPasteCanvasPoint = nil
            return
        }

        if let hitBoxID = document.textBoxes.last(where: { effectiveTextHitRect(for: $0).insetBy(dx: -6, dy: -6).contains(canvasPt) })?.id {
            if !document.audioTracks.isEmpty,
               let ts = document.textBoxes.first(where: { $0.id == hitBoxID })?.audioOffsetSeconds {
                playFirstAudioTrack(seekTo: ts)
                return
            }
            clearLassoSelection()
            selectedShapeID = nil
            selectedImageID = nil
            selectedStickerID = nil
            selectedMediaEmbedID = nil
            selectedWhiteboardPDFPageID = nil
            selectedTextBoxID = hitBoxID
            pendingPasteCanvasPoint = nil
            return
        }

        if let hitShapeID = hitTestShape(at: canvasPt) {
            clearLassoSelection()
            selectedTextBoxID = nil
            selectedImageID = nil
            selectedStickerID = nil
            selectedMediaEmbedID = nil
            selectedWhiteboardPDFPageID = nil
            selectedShapeID = hitShapeID
            pendingPasteCanvasPoint = nil
            return
        }

        if let hitStickerID = document.stickers.last(where: { $0.rect.insetBy(dx: -6, dy: -6).contains(canvasPt) })?.id {
            clearLassoSelection()
            selectedShapeID = nil
            selectedTextBoxID = nil
            selectedImageID = nil
            selectedMediaEmbedID = nil
            selectedWhiteboardPDFPageID = nil
            selectedStickerID = hitStickerID
            pendingPasteCanvasPoint = nil
            return
        }

        if let hitMediaID = document.mediaEmbeds.last(where: { $0.rect.insetBy(dx: -4, dy: -4).contains(canvasPt) })?.id {
            clearLassoSelection()
            selectedShapeID = nil
            selectedTextBoxID = nil
            selectedImageID = nil
            selectedStickerID = nil
            selectedWhiteboardPDFPageID = nil
            selectedMediaEmbedID = hitMediaID
            pendingPasteCanvasPoint = nil
            return
        }

        if handlePDFAnnotationTapIfNeeded(at: canvasPt) {
            pendingPasteCanvasPoint = nil
            return
        }

        if document.layoutMode == .whiteboard,
           let hitPDF = document.pages.last(where: { page in
               guard page.pdfAssetFilename != nil else { return false }
               let pad = 12.0 / max(Double(viewport.zoom), 0.25)
               return whiteboardPDFRect(for: page).insetBy(dx: -pad, dy: -pad).contains(canvasPt)
           }) {
            let r = whiteboardPDFRect(for: hitPDF)
            let borderTol = 32.0 / max(Double(viewport.zoom), 0.25)
            let nearBorder = abs(canvasPt.x - r.minX) <= borderTol ||
                             abs(canvasPt.x - r.maxX) <= borderTol ||
                             abs(canvasPt.y - r.minY) <= borderTol ||
                             abs(canvasPt.y - r.maxY) <= borderTol
            let clipboardEmpty = (copiedLassoPayload == nil && copiedTextBoxPayload == nil)
            if selectedWhiteboardPDFPageID != hitPDF.id && (nearBorder || clipboardEmpty) {
                clearLassoSelection()
                selectedShapeID = nil
                selectedTextBoxID = nil
                selectedImageID = nil
                selectedStickerID = nil
                selectedMediaEmbedID = nil
                selectedWhiteboardPDFPageID = hitPDF.id
                pendingPasteCanvasPoint = nil
                return
            }
        }

        // Blank canvas tap: deselect everything, and ONLY toggle Paste pill when nothing was selected
        selectedShapeID = nil
        editingShapeLabelID = nil
        selectedTextBoxID = nil
        editingTextBoxID = nil
        selectedImageID = nil
        selectedStickerID = nil
        selectedMediaEmbedID = nil
        selectedWhiteboardPDFPageID = nil
        selectedTableID = nil
        editingTableCell = nil
        selectedMindMapNodeRef = nil
        longPressCanvasMenuPoint = nil
        liveWhiteboardPDFRect = nil
        liveShapeTransform = nil
        liveArrowTransform = nil
        clearLassoSelection()

        if !hadSelection && (copiedLassoPayload != nil || copiedTextBoxPayload != nil) {
            pendingPasteCanvasPoint = canvasPt
        } else {
            pendingPasteCanvasPoint = nil
        }
    }

    /// Hit-tests all shape kinds (including circles, ovals, polygons, stars, connectors, and curved/straight arrows) in reverse z-order.
    private func hitTestShape(at pt: Vec2) -> UUID? {
        CanvasShapeEraserHelper.hitTestShape(in: document, at: pt, zoom: viewport.zoom)
    }

    private func commitDirectShapeTransform(shapeID: UUID) {
        if let fin = liveShapeTransform, fin.id == shapeID,
           let idx = document.shapes.firstIndex(where: { $0.id == shapeID }) {
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                let oldRect = document.shapes[idx].rect
                let oldRot = document.shapes[idx].rotation
                if !document.shapes[idx].erasedPaths.isEmpty {
                    document.shapes[idx].erasedPaths = PaperCanvasUnderlayView.transformErasedPaths(
                        document.shapes[idx].erasedPaths,
                        fromRect: oldRect,
                        fromRotation: oldRot,
                        toRect: fin.rect,
                        toRotation: fin.rotation
                    )
                }
                document.shapes[idx].rect = fin.rect
                document.shapes[idx].rotation = fin.rotation
                StickerMiniCanvasAttachmentHelper.attachShapeIfEligible(
                    &document.shapes[idx],
                    in: document.stickers,
                    layoutMode: document.layoutMode
                )
                document.modifiedAt = Date()
            }
            onSaveDocument(document)
        }
        shapeDragStartRect = nil
        shapeDragStartVertices = nil
        shapeRotateStartAngle = nil
        DispatchQueue.main.async {
            if shapeDragStartRect == nil && shapeRotateStartAngle == nil && liveShapeTransform?.id == shapeID {
                liveShapeTransform = nil
            }
        }
    }

    private func commitDirectArrowTransform(shapeID: UUID) {
        if let fin = liveArrowTransform, fin.id == shapeID,
           let idx = document.shapes.firstIndex(where: { $0.id == shapeID }) {
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                let oldStart = document.shapes[idx].lineStart ?? Vec2(document.shapes[idx].rect.x, document.shapes[idx].rect.y)
                let oldEnd = document.shapes[idx].lineEnd ?? Vec2(document.shapes[idx].rect.maxX, document.shapes[idx].rect.maxY)
                let delta = fin.start - oldStart
                if !document.shapes[idx].erasedPaths.isEmpty && (fin.end - oldEnd).distance(to: delta) < 1e-3 {
                    for eIdx in document.shapes[idx].erasedPaths.indices {
                        document.shapes[idx].erasedPaths[eIdx].points = document.shapes[idx].erasedPaths[eIdx].points.map { $0 + delta }
                    }
                }
                document.shapes[idx].lineStart = fin.start
                document.shapes[idx].lineEnd = fin.end
                document.shapes[idx].controlPoint = fin.control
                document.shapes[idx].rect = arrowBoundingRect(start: fin.start, end: fin.end, control: fin.control)
                StickerMiniCanvasAttachmentHelper.attachShapeIfEligible(
                    &document.shapes[idx],
                    in: document.stickers,
                    layoutMode: document.layoutMode
                )
                document.modifiedAt = Date()
            }
            onSaveDocument(document)
        }
        arrowDragStart = nil
        DispatchQueue.main.async {
            if arrowDragStart == nil && liveArrowTransform?.id == shapeID {
                liveArrowTransform = nil
            }
        }
    }

    private func tapeBoundingRect(_ tape: TapeStrip) -> RectD {
        CanvasShapeEraserHelper.tapeBoundingRect(tape)
    }

    private func tapeIntersectsPolygon(_ tape: TapeStrip, polygon: [Vec2]) -> Bool {
        CanvasShapeEraserHelper.tapeIntersectsPolygon(tape, polygon: polygon, spatialIndex: spatialIndex)
    }

    private func mindMapBoundingRect(_ map: VeritasMindMapObject) -> RectD {
        guard !map.nodes.isEmpty else { return .zero }
        var rects = map.nodes.map { RectD(x: $0.position.x - 62, y: $0.position.y - 22, width: 124, height: 44) }
        var u = rects.removeFirst()
        for r in rects { u = u.union(r) }
        return u
    }

    private func pinBoundingRect(_ pin: VeritasPinObject) -> RectD {
        RectD(x: pin.position.x - 20, y: pin.position.y - 20, width: 40, height: 40)
    }

    private func handleLassoCompleted(polygon: [Vec2], strokeIDs: [UUID]) {
        selectedShapeID = nil
        selectedTextBoxID = nil
        editingTextBoxID = nil
        let newShapeIDs = document.shapes.filter { !$0.isLocked && spatialIndex.rectIntersectsPolygon($0.rect, polygon: polygon) }.map(\.id)
        let newBoxIDs = document.textBoxes.filter { !$0.isLocked && spatialIndex.rectIntersectsPolygon(effectiveTextHitRect(for: $0), polygon: polygon) }.map(\.id)
        let newImageIDs = document.images.filter { spatialIndex.rectIntersectsPolygon($0.rect, polygon: polygon) }.map(\.id)
        let newStickerIDs = document.stickers.filter { !$0.isLocked && spatialIndex.rectIntersectsPolygon($0.rect, polygon: polygon) }.map(\.id)
        let paperStickerIDs = Set(newStickerIDs.filter { sid in
            document.stickers.first(where: { $0.id == sid }).map { isPaperCanvasSticker($0) } ?? false
        })
        let mergedStrokeIDs: [UUID] = paperStickerIDs.isEmpty
            ? strokeIDs
            : Array(Set(strokeIDs).union(attachedStrokeIDs(for: paperStickerIDs)))
        let mergedShapeIDs: [UUID] = paperStickerIDs.isEmpty
            ? newShapeIDs
            : Array(Set(newShapeIDs).union(attachedShapeIDs(for: paperStickerIDs)))
        let mergedBoxIDs: [UUID] = paperStickerIDs.isEmpty
            ? newBoxIDs
            : Array(Set(newBoxIDs).union(attachedTextBoxIDs(for: paperStickerIDs)))
        let newMediaIDs = document.mediaEmbeds.filter { !$0.isLocked && spatialIndex.rectIntersectsPolygon($0.rect, polygon: polygon) }.map(\.id)
        let newTapeIDs = document.tapes.filter { tapeIntersectsPolygon($0, polygon: polygon) }.map(\.id)
        let newMindMapIDs = document.mindMaps.filter { map in
            guard !map.isLocked else { return false }
            return map.nodes.contains { node in
                let nodeRect = RectD(x: node.position.x - 62, y: node.position.y - 22, width: 124, height: 44)
                return spatialIndex.rectIntersectsPolygon(nodeRect, polygon: polygon)
            }
        }.map(\.id)
        let newPinIDs = document.pins.filter { pin in
            spatialIndex.rectIntersectsPolygon(pinBoundingRect(pin), polygon: polygon)
        }.map(\.id)
        let polyBounds = RectD.bounding(points: polygon)
        let newPDFIDs: [UUID] = document.layoutMode == .whiteboard
            ? document.pages.filter { page in
                guard page.pdfAssetFilename != nil else { return false }
                let r = whiteboardPDFRect(for: page)
                let band = 28.0
                let edges = [
                    RectD(x: r.minX - band * 0.5, y: r.minY - band * 0.5, width: r.width + band, height: band),
                    RectD(x: r.minX - band * 0.5, y: r.maxY - band * 0.5, width: r.width + band, height: band),
                    RectD(x: r.minX - band * 0.5, y: r.minY, width: band, height: r.height),
                    RectD(x: r.maxX - band * 0.5, y: r.minY, width: band, height: r.height)
                ]
                let crossesBorder = edges.contains { spatialIndex.rectIntersectsPolygon($0, polygon: polygon) }
                let coversMajor = polyBounds.intersects(r) && (polyBounds.width >= r.width * 0.55 || polyBounds.height >= r.height * 0.55)
                return crossesBorder || coversMajor
            }.map(\.id)
            : []

        switch lassoCombineMode {
        case .replace:
            lassoSelectedStrokeIDs = mergedStrokeIDs
            lassoSelectedShapeIDs = mergedShapeIDs
            lassoSelectedTextBoxIDs = mergedBoxIDs
            lassoSelectedImageIDs = newImageIDs
            lassoSelectedStickerIDs = newStickerIDs
            lassoSelectedMediaIDs = newMediaIDs
            lassoSelectedTapeIDs = newTapeIDs
            lassoSelectedPDFPageIDs = newPDFIDs
            lassoSelectedMindMapIDs = newMindMapIDs
            lassoSelectedPinIDs = newPinIDs
            lassoSelectionPolygon = styleState.lassoBoxMode ? [] : polygon
        case .add:
            let sMerged = Set(lassoSelectedStrokeIDs).union(mergedStrokeIDs)
            let shMerged = Set(lassoSelectedShapeIDs).union(mergedShapeIDs)
            let tbMerged = Set(lassoSelectedTextBoxIDs).union(mergedBoxIDs)
            let imMerged = Set(lassoSelectedImageIDs).union(newImageIDs)
            let stMerged = Set(lassoSelectedStickerIDs).union(newStickerIDs)
            let mMerged = Set(lassoSelectedMediaIDs).union(newMediaIDs)
            let tpMerged = Set(lassoSelectedTapeIDs).union(newTapeIDs)
            let pdfMerged = Set(lassoSelectedPDFPageIDs).union(newPDFIDs)
            let mmMerged = Set(lassoSelectedMindMapIDs).union(newMindMapIDs)
            let pinMerged = Set(lassoSelectedPinIDs).union(newPinIDs)
            lassoSelectedStrokeIDs = Array(sMerged)
            lassoSelectedShapeIDs = Array(shMerged)
            lassoSelectedTextBoxIDs = Array(tbMerged)
            lassoSelectedImageIDs = Array(imMerged)
            lassoSelectedStickerIDs = Array(stMerged)
            lassoSelectedMediaIDs = Array(mMerged)
            lassoSelectedTapeIDs = Array(tpMerged)
            lassoSelectedPDFPageIDs = Array(pdfMerged)
            lassoSelectedMindMapIDs = Array(mmMerged)
            lassoSelectedPinIDs = Array(pinMerged)
            lassoSelectionPolygon = []
        case .subtract:
            let sSub = Set(lassoSelectedStrokeIDs).subtracting(strokeIDs)
            let shSub = Set(lassoSelectedShapeIDs).subtracting(newShapeIDs)
            let tbSub = Set(lassoSelectedTextBoxIDs).subtracting(newBoxIDs)
            let imSub = Set(lassoSelectedImageIDs).subtracting(newImageIDs)
            let stSub = Set(lassoSelectedStickerIDs).subtracting(newStickerIDs)
            let mSub = Set(lassoSelectedMediaIDs).subtracting(newMediaIDs)
            let tpSub = Set(lassoSelectedTapeIDs).subtracting(newTapeIDs)
            let pdfSub = Set(lassoSelectedPDFPageIDs).subtracting(newPDFIDs)
            let mmSub = Set(lassoSelectedMindMapIDs).subtracting(newMindMapIDs)
            let pinSub = Set(lassoSelectedPinIDs).subtracting(newPinIDs)
            lassoSelectedStrokeIDs = Array(sSub)
            lassoSelectedShapeIDs = Array(shSub)
            lassoSelectedTextBoxIDs = Array(tbSub)
            lassoSelectedImageIDs = Array(imSub)
            lassoSelectedStickerIDs = Array(stSub)
            lassoSelectedMediaIDs = Array(mSub)
            lassoSelectedTapeIDs = Array(tpSub)
            lassoSelectedPDFPageIDs = Array(pdfSub)
            lassoSelectedMindMapIDs = Array(mmSub)
            lassoSelectedPinIDs = Array(pinSub)
            lassoSelectionPolygon = []
        }
        lassoDragTranslationCanvas = .zero

        var rects: [RectD] = []
        let activeStrokeSet = Set(lassoSelectedStrokeIDs)
        let activeShapeSet = Set(lassoSelectedShapeIDs)
        let activeBoxSet = Set(lassoSelectedTextBoxIDs)
        let activeImgSet = Set(lassoSelectedImageIDs)
        let activeStickerSet = Set(lassoSelectedStickerIDs)
        let activeMediaSet = Set(lassoSelectedMediaIDs)
        let activeTapeSet = Set(lassoSelectedTapeIDs)
        let activePDFSet = Set(lassoSelectedPDFPageIDs)
        let activeMMSet = Set(lassoSelectedMindMapIDs)
        let activePinSet = Set(lassoSelectedPinIDs)
        rects.append(contentsOf: document.strokes.filter { activeStrokeSet.contains($0.id) }.map(\.bounds))
        rects.append(contentsOf: document.shapes.filter { activeShapeSet.contains($0.id) }.map(\.rect))
        rects.append(contentsOf: document.textBoxes.filter { activeBoxSet.contains($0.id) }.map { effectiveTextHitRect(for: $0) })
        rects.append(contentsOf: document.images.filter { activeImgSet.contains($0.id) }.map(\.rect))
        rects.append(contentsOf: document.stickers.filter { activeStickerSet.contains($0.id) }.map(\.rect))
        rects.append(contentsOf: document.mediaEmbeds.filter { activeMediaSet.contains($0.id) }.map(\.rect))
        rects.append(contentsOf: document.tapes.filter { activeTapeSet.contains($0.id) }.map { tapeBoundingRect($0) })
        rects.append(contentsOf: document.mindMaps.filter { activeMMSet.contains($0.id) }.map { mindMapBoundingRect($0) })
        rects.append(contentsOf: document.pins.filter { activePinSet.contains($0.id) }.map { pinBoundingRect($0) })
        if document.layoutMode == .whiteboard {
            rects.append(contentsOf: document.pages.filter { activePDFSet.contains($0.id) }.map { whiteboardPDFRect(for: $0) })
        }

        if let first = rects.first {
            var union = first
            for r in rects.dropFirst() { union = union.union(r) }
            lassoSelectionRect = union
        } else {
            lassoSelectionRect = .zero
            lassoSelectionPolygon.removeAll()
        }
        AppLogManager.shared.logSync(.info, category: "LASSO", "Selected strokes=\(lassoSelectedStrokeIDs.count), shapes=\(lassoSelectedShapeIDs.count), textBoxes=\(lassoSelectedTextBoxIDs.count), images=\(lassoSelectedImageIDs.count), tapes=\(lassoSelectedTapeIDs.count)")
    }

    private func commitLassoTranslation() {
        let d = lassoDragTranslationCanvas
        guard abs(d.x) > 0.5 || abs(d.y) > 0.5 else {
            lassoDragTranslationCanvas = .zero
            return
        }
        pushUndoSnapshot()

        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            var updatedDoc = document
            let movedStickerIDs = Set(lassoSelectedStickerIDs)
            let sSet = Set(lassoSelectedStrokeIDs)
            for i in updatedDoc.strokes.indices where sSet.contains(updatedDoc.strokes[i].id) {
                for j in updatedDoc.strokes[i].segments.indices {
                    updatedDoc.strokes[i].segments[j].p0 = updatedDoc.strokes[i].segments[j].p0 + d
                    updatedDoc.strokes[i].segments[j].cp1 = updatedDoc.strokes[i].segments[j].cp1 + d
                    updatedDoc.strokes[i].segments[j].cp2 = updatedDoc.strokes[i].segments[j].cp2 + d
                    updatedDoc.strokes[i].segments[j].p1 = updatedDoc.strokes[i].segments[j].p1 + d
                }
                updatedDoc.strokes[i].recomputeBounds()
                StickerMiniCanvasAttachmentHelper.attachStrokeIfEligible(
                    &updatedDoc.strokes[i],
                    in: updatedDoc.stickers,
                    layoutMode: updatedDoc.layoutMode,
                    excluding: movedStickerIDs
                )
            }

            var committedOverrides: [UUID: ShapeObject] = [:]
            let shSet = Set(lassoSelectedShapeIDs)
            for i in updatedDoc.shapes.indices where shSet.contains(updatedDoc.shapes[i].id) && !updatedDoc.shapes[i].isLocked {
                updatedDoc.shapes[i].rect.x += d.x
                updatedDoc.shapes[i].rect.y += d.y
                if let ls = updatedDoc.shapes[i].lineStart, let le = updatedDoc.shapes[i].lineEnd {
                    updatedDoc.shapes[i].lineStart = ls + d
                    updatedDoc.shapes[i].lineEnd = le + d
                }
                if let cp = updatedDoc.shapes[i].controlPoint {
                    updatedDoc.shapes[i].controlPoint = cp + d
                }
                for eIdx in updatedDoc.shapes[i].erasedPaths.indices {
                    updatedDoc.shapes[i].erasedPaths[eIdx].points = updatedDoc.shapes[i].erasedPaths[eIdx].points.map { $0 + d }
                }
                StickerMiniCanvasAttachmentHelper.attachShapeIfEligible(
                    &updatedDoc.shapes[i],
                    in: updatedDoc.stickers,
                    layoutMode: updatedDoc.layoutMode,
                    excluding: movedStickerIDs
                )
                committedOverrides[updatedDoc.shapes[i].id] = updatedDoc.shapes[i]
            }

            var committedBoxes: [UUID: RectD] = [:]
            let tbSet = Set(lassoSelectedTextBoxIDs)
            for i in updatedDoc.textBoxes.indices where tbSet.contains(updatedDoc.textBoxes[i].id) && !updatedDoc.textBoxes[i].isLocked {
                updatedDoc.textBoxes[i].rect.x += d.x
                updatedDoc.textBoxes[i].rect.y += d.y
                StickerMiniCanvasAttachmentHelper.attachTextBoxIfEligible(
                    &updatedDoc.textBoxes[i],
                    in: updatedDoc.stickers,
                    inkZOrder: updatedDoc.inkZOrder,
                    layoutMode: updatedDoc.layoutMode,
                    excluding: movedStickerIDs
                )
                committedBoxes[updatedDoc.textBoxes[i].id] = updatedDoc.textBoxes[i].rect
            }

            let imSet = Set(lassoSelectedImageIDs)
            for i in updatedDoc.images.indices where imSet.contains(updatedDoc.images[i].id) {
                var moved = updatedDoc.images[i].rect
                moved.x += d.x
                moved.y += d.y
                let bounded = clampedEmbedRect(moved)
                updatedDoc.images[i].rect = bounded.rect
                updatedDoc.images[i].pageIndex = bounded.pageIndex
            }

            var committedStickers: [UUID: RectD] = [:]
            let stSet = Set(lassoSelectedStickerIDs)
            for i in updatedDoc.stickers.indices where stSet.contains(updatedDoc.stickers[i].id) && !updatedDoc.stickers[i].isLocked {
                var moved = updatedDoc.stickers[i].rect
                moved.x += d.x
                moved.y += d.y
                let bounded = clampedEmbedRect(moved)
                updatedDoc.stickers[i].rect = bounded.rect
                updatedDoc.stickers[i].pageIndex = bounded.pageIndex
                committedStickers[updatedDoc.stickers[i].id] = bounded.rect
            }

            let mSet = Set(lassoSelectedMediaIDs)
            for i in updatedDoc.mediaEmbeds.indices where mSet.contains(updatedDoc.mediaEmbeds[i].id) && !updatedDoc.mediaEmbeds[i].isLocked {
                var moved = updatedDoc.mediaEmbeds[i].rect
                moved.x += d.x
                moved.y += d.y
                let bounded = clampedEmbedRect(moved)
                updatedDoc.mediaEmbeds[i].rect = bounded.rect
                updatedDoc.mediaEmbeds[i].pageIndex = bounded.pageIndex
            }

            let tpSet = Set(lassoSelectedTapeIDs)
            for i in updatedDoc.tapes.indices where tpSet.contains(updatedDoc.tapes[i].id) {
                updatedDoc.tapes[i].start = updatedDoc.tapes[i].start + d
                updatedDoc.tapes[i].end = updatedDoc.tapes[i].end + d
                updatedDoc.tapes[i].points = updatedDoc.tapes[i].points.map { $0 + d }
            }

            let mmSet = Set(lassoSelectedMindMapIDs)
            for i in updatedDoc.mindMaps.indices where mmSet.contains(updatedDoc.mindMaps[i].id) && !updatedDoc.mindMaps[i].isLocked {
                for nIdx in updatedDoc.mindMaps[i].nodes.indices {
                    updatedDoc.mindMaps[i].nodes[nIdx].position = updatedDoc.mindMaps[i].nodes[nIdx].position + d
                }
            }

            let pinSet = Set(lassoSelectedPinIDs)
            for i in updatedDoc.pins.indices where pinSet.contains(updatedDoc.pins[i].id) {
                let nextPos = updatedDoc.pins[i].position + d
                updatedDoc.pins[i].position = nextPos
                updatedDoc.pins[i].pageIndex = pageIndex(at: nextPos)
            }

            var committedPDFs: [UUID: RectD] = [:]
            if updatedDoc.layoutMode == .whiteboard, !lassoSelectedPDFPageIDs.isEmpty {
                let pdfSet = Set(lassoSelectedPDFPageIDs)
                for i in updatedDoc.pages.indices where pdfSet.contains(updatedDoc.pages[i].id) {
                    updatedDoc.pages[i].originX = (updatedDoc.pages[i].originX ?? 0.0) + d.x
                    updatedDoc.pages[i].originY = (updatedDoc.pages[i].originY ?? 0.0) + d.y
                    committedPDFs[updatedDoc.pages[i].id] = whiteboardPDFRect(for: updatedDoc.pages[i])
                }
            }

            lassoCommittedShapeOverrides = committedOverrides
            committedStickerOverrides = committedStickers
            committedTextBoxOverrides = committedBoxes
            committedWhiteboardPDFOverrides = committedPDFs
            updatedDoc.modifiedAt = Date()
            document = updatedDoc
            lassoSelectionRect.x += d.x
            lassoSelectionRect.y += d.y
            if !lassoSelectionPolygon.isEmpty {
                lassoSelectionPolygon = lassoSelectionPolygon.map { $0 + d }
            }
            lassoDragTranslationCanvas = .zero
        }
        spatialIndex.rebuild(from: document.strokes)
        onSaveDocument(document)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            if !lassoCommittedShapeOverrides.isEmpty {
                let shapeByID = Dictionary(uniqueKeysWithValues: document.shapes.map { ($0.id, $0) })
                for (id, ov) in lassoCommittedShapeOverrides {
                    if let cur = shapeByID[id], abs(cur.rect.x - ov.rect.x) < 1e-4 && abs(cur.rect.y - ov.rect.y) < 1e-4 {
                        lassoCommittedShapeOverrides.removeValue(forKey: id)
                    }
                }
            }
            if !committedStickerOverrides.isEmpty {
                let byID = Dictionary(uniqueKeysWithValues: document.stickers.map { ($0.id, $0) })
                for (id, ov) in committedStickerOverrides {
                    if let cur = byID[id], abs(cur.rect.x - ov.x) < 1e-4 && abs(cur.rect.y - ov.y) < 1e-4 {
                        committedStickerOverrides.removeValue(forKey: id)
                    }
                }
            }
            if !committedTextBoxOverrides.isEmpty {
                let byID = Dictionary(uniqueKeysWithValues: document.textBoxes.map { ($0.id, $0) })
                for (id, ov) in committedTextBoxOverrides {
                    if let cur = byID[id], abs(cur.rect.x - ov.x) < 1e-4 && abs(cur.rect.y - ov.y) < 1e-4 {
                        committedTextBoxOverrides.removeValue(forKey: id)
                    }
                }
            }
            if !committedWhiteboardPDFOverrides.isEmpty {
                let byID = Dictionary(uniqueKeysWithValues: document.pages.map { ($0.id, $0) })
                for (id, ov) in committedWhiteboardPDFOverrides {
                    if let cur = byID[id], abs((cur.originX ?? 0.0) - ov.x) < 1e-4 && abs((cur.originY ?? 0.0) - ov.y) < 1e-4 {
                        committedWhiteboardPDFOverrides.removeValue(forKey: id)
                    }
                }
            }
        }
    }

    private func recomputeLassoSelectionBounds() {
        var rects: [RectD] = []
        let sSet = Set(lassoSelectedStrokeIDs)
        let shSet = Set(lassoSelectedShapeIDs)
        let tbSet = Set(lassoSelectedTextBoxIDs)
        let imSet = Set(lassoSelectedImageIDs)
        let tpSet = Set(lassoSelectedTapeIDs)
        rects.append(contentsOf: document.strokes.filter { sSet.contains($0.id) }.map(\.bounds))
        rects.append(contentsOf: document.shapes.filter { shSet.contains($0.id) }.map(\.rect))
        rects.append(contentsOf: document.textBoxes.filter { tbSet.contains($0.id) }.map { effectiveTextHitRect(for: $0) })
        rects.append(contentsOf: document.images.filter { imSet.contains($0.id) }.map(\.rect))
        let stSet = Set(lassoSelectedStickerIDs)
        let mSet = Set(lassoSelectedMediaIDs)
        let pdfSet = Set(lassoSelectedPDFPageIDs)
        let mmSet = Set(lassoSelectedMindMapIDs)
        let pinSet = Set(lassoSelectedPinIDs)
        rects.append(contentsOf: document.stickers.filter { stSet.contains($0.id) }.map(\.rect))
        rects.append(contentsOf: document.mediaEmbeds.filter { mSet.contains($0.id) }.map(\.rect))
        rects.append(contentsOf: document.tapes.filter { tpSet.contains($0.id) }.map { tapeBoundingRect($0) })
        rects.append(contentsOf: document.mindMaps.filter { mmSet.contains($0.id) }.map { mindMapBoundingRect($0) })
        rects.append(contentsOf: document.pins.filter { pinSet.contains($0.id) }.map { pinBoundingRect($0) })
        if document.layoutMode == .whiteboard {
            rects.append(contentsOf: document.pages.filter { pdfSet.contains($0.id) }.map { whiteboardPDFRect(for: $0) })
        }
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
            if let ls = document.shapes[i].lineStart, let le = document.shapes[i].lineEnd {
                document.shapes[i].lineStart = reflect(ls)
                document.shapes[i].lineEnd = reflect(le)
            }
            if let cp = document.shapes[i].controlPoint {
                document.shapes[i].controlPoint = reflect(cp)
            }
            for eIdx in document.shapes[i].erasedPaths.indices {
                document.shapes[i].erasedPaths[eIdx].points = document.shapes[i].erasedPaths[eIdx].points.map { reflect($0) }
            }
            document.shapes[i].rotation = -document.shapes[i].rotation
        }
        let tpSet = Set(lassoSelectedTapeIDs)
        for i in document.tapes.indices where tpSet.contains(document.tapes[i].id) {
            document.tapes[i].start = reflect(document.tapes[i].start)
            document.tapes[i].end = reflect(document.tapes[i].end)
            document.tapes[i].points = document.tapes[i].points.map { reflect($0) }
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
            if let ls = document.shapes[i].lineStart, let le = document.shapes[i].lineEnd {
                document.shapes[i].lineStart = rotPt(ls)
                document.shapes[i].lineEnd = rotPt(le)
            }
            if let cp = document.shapes[i].controlPoint {
                document.shapes[i].controlPoint = rotPt(cp)
            }
            for eIdx in document.shapes[i].erasedPaths.indices {
                document.shapes[i].erasedPaths[eIdx].points = document.shapes[i].erasedPaths[eIdx].points.map { rotPt($0) }
            }
            document.shapes[i].rotation += radians
        }
        let tpSet = Set(lassoSelectedTapeIDs)
        for i in document.tapes.indices where tpSet.contains(document.tapes[i].id) {
            document.tapes[i].start = rotPt(document.tapes[i].start)
            document.tapes[i].end = rotPt(document.tapes[i].end)
            document.tapes[i].points = document.tapes[i].points.map { rotPt($0) }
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
        let stSet = Set(lassoSelectedStickerIDs)
        let mSet = Set(lassoSelectedMediaIDs)
        let tpSet = Set(lassoSelectedTapeIDs)
        let mmSet = Set(lassoSelectedMindMapIDs)
        let pinSet = Set(lassoSelectedPinIDs)
        copiedLassoPayload = (
            strokes: document.strokes.filter { sSet.contains($0.id) },
            shapes: document.shapes.filter { shSet.contains($0.id) },
            textBoxes: document.textBoxes.filter { tbSet.contains($0.id) },
            images: document.images.filter { imSet.contains($0.id) },
            stickers: document.stickers.filter { stSet.contains($0.id) },
            mediaEmbeds: document.mediaEmbeds.filter { mSet.contains($0.id) },
            tapes: document.tapes.filter { tpSet.contains($0.id) },
            mindMaps: document.mindMaps.filter { mmSet.contains($0.id) },
            pins: document.pins.filter { pinSet.contains($0.id) }
        )
        showToast("Copied")
    }

    private func cutLassoSelection() {
        copyLassoSelection()
        deleteLassoSelection()
        showToast("Cut (1-finger tap anywhere to Paste)")
    }

    private func pasteLassoSelection() {
        pasteLassoPayload(offset: Vec2(32, 32))
    }

    private func pasteClipboardAtCanvasPoint(_ targetPt: Vec2) {
        pendingPasteCanvasPoint = nil
        if let payload = copiedLassoPayload {
            var rects: [RectD] = payload.strokes.map(\.bounds)
            rects.append(contentsOf: payload.shapes.map(\.rect))
            rects.append(contentsOf: payload.textBoxes.map(\.rect))
            rects.append(contentsOf: payload.images.map(\.rect))
            rects.append(contentsOf: payload.stickers.map(\.rect))
            rects.append(contentsOf: payload.mediaEmbeds.map(\.rect))
            rects.append(contentsOf: payload.tapes.map { tapeBoundingRect($0) })
            rects.append(contentsOf: payload.mindMaps.map { mindMapBoundingRect($0) })
            rects.append(contentsOf: payload.pins.map { pinBoundingRect($0) })
            if let first = rects.first {
                let u = rects.dropFirst().reduce(first) { $0.union($1) }
                let delta = Vec2(targetPt.x - u.midX, targetPt.y - u.midY)
                pasteLassoPayload(offset: delta)
                return
            }
        }
        if var pastedBox = copiedTextBoxPayload {
            pushUndoSnapshot()
            pastedBox.id = UUID()
            pastedBox.rect.x = max(16.0, targetPt.x - pastedBox.rect.width * 0.25)
            pastedBox.rect.y = max(16.0, targetPt.y - pastedBox.rect.height * 0.5)
            pastedBox.pageIndex = pageIndex(at: targetPt)
            pastedBox.isLocked = false
            pastedBox.parentStickerID = nil
            StickerMiniCanvasAttachmentHelper.attachTextBoxIfEligible(
                &pastedBox,
                in: document.stickers,
                inkZOrder: document.inkZOrder,
                layoutMode: document.layoutMode
            )
            document.textBoxes.append(pastedBox)
            selectedTextBoxID = pastedBox.id
            document.modifiedAt = Date()
            onSaveDocument(document)
            showToast("Pasted text box")
        }
    }

    private func pasteLassoPayload(offset off: Vec2) {
        guard let payload = copiedLassoPayload else { return }
        pushUndoSnapshot()
        var newStrokeIDs: [UUID] = []
        var newShapeIDs: [UUID] = []
        var newBoxIDs: [UUID] = []
        var newImageIDs: [UUID] = []
        var newStickerIDs: [UUID] = []
        var newMediaIDs: [UUID] = []
        var newTapeIDs: [UUID] = []

        var stickerIDMap: [UUID: UUID] = [:]
        for var st in payload.stickers {
            let oldID = st.id
            st.id = UUID()
            stickerIDMap[oldID] = st.id
            st.rect.x += off.x; st.rect.y += off.y
            document.stickers.append(st)
            newStickerIDs.append(st.id)
        }
        for var s in payload.strokes {
            s.id = UUID()
            s.parentStickerID = s.parentStickerID.flatMap { stickerIDMap[$0] }
            for j in s.segments.indices {
                s.segments[j].p0 = s.segments[j].p0 + off
                s.segments[j].cp1 = s.segments[j].cp1 + off
                s.segments[j].cp2 = s.segments[j].cp2 + off
                s.segments[j].p1 = s.segments[j].p1 + off
            }
            s.recomputeBounds()
            StickerMiniCanvasAttachmentHelper.attachStrokeIfEligible(
                &s,
                in: document.stickers,
                layoutMode: document.layoutMode,
                excluding: Set(newStickerIDs)
            )
            document.strokes.append(s)
            newStrokeIDs.append(s.id)
        }
        for var sh in payload.shapes {
            sh.id = UUID()
            sh.parentStickerID = sh.parentStickerID.flatMap { stickerIDMap[$0] }
            sh.rect.x += off.x; sh.rect.y += off.y
            if let ls = sh.lineStart, let le = sh.lineEnd {
                sh.lineStart = ls + off; sh.lineEnd = le + off
            }
            if let cp = sh.controlPoint {
                sh.controlPoint = cp + off
            }
            for idx in sh.erasedPaths.indices {
                sh.erasedPaths[idx].points = sh.erasedPaths[idx].points.map { $0 + off }
            }
            StickerMiniCanvasAttachmentHelper.attachShapeIfEligible(
                &sh,
                in: document.stickers,
                layoutMode: document.layoutMode,
                excluding: Set(newStickerIDs)
            )
            document.shapes.append(sh)
            newShapeIDs.append(sh.id)
        }
        for var tb in payload.textBoxes {
            tb.id = UUID()
            tb.parentStickerID = tb.parentStickerID.flatMap { stickerIDMap[$0] }
            tb.rect.x += off.x; tb.rect.y += off.y
            StickerMiniCanvasAttachmentHelper.attachTextBoxIfEligible(
                &tb,
                in: document.stickers,
                inkZOrder: document.inkZOrder,
                layoutMode: document.layoutMode,
                excluding: Set(newStickerIDs)
            )
            document.textBoxes.append(tb)
            newBoxIDs.append(tb.id)
        }
        for var im in payload.images {
            im.id = UUID()
            im.rect.x += off.x; im.rect.y += off.y
            document.images.append(im)
            newImageIDs.append(im.id)
        }
        for var m in payload.mediaEmbeds {
            m.id = UUID()
            m.rect.x += off.x; m.rect.y += off.y
            document.mediaEmbeds.append(m)
            newMediaIDs.append(m.id)
        }
        for var tp in payload.tapes {
            tp.id = UUID()
            tp.start = tp.start + off
            tp.end = tp.end + off
            tp.points = tp.points.map { $0 + off }
            document.tapes.append(tp)
            newTapeIDs.append(tp.id)
        }
        var newMindMapIDs: [UUID] = []
        for var mm in payload.mindMaps {
            mm.id = UUID()
            var nodeIDMap: [UUID: UUID] = [:]
            for n in mm.nodes { nodeIDMap[n.id] = UUID() }
            for i in mm.nodes.indices {
                mm.nodes[i].id = nodeIDMap[mm.nodes[i].id] ?? UUID()
                mm.nodes[i].parentId = mm.nodes[i].parentId.flatMap { nodeIDMap[$0] }
                mm.nodes[i].position = mm.nodes[i].position + off
            }
            mm.isLocked = false
            document.mindMaps.append(mm)
            newMindMapIDs.append(mm.id)
        }
        var newPinIDs: [UUID] = []
        for var pin in payload.pins {
            pin.id = UUID()
            pin.position = pin.position + off
            pin.pageIndex = pageIndex(at: pin.position)
            document.pins.append(pin)
            newPinIDs.append(pin.id)
        }
        lassoSelectedStrokeIDs = newStrokeIDs
        lassoSelectedShapeIDs = newShapeIDs
        lassoSelectedTextBoxIDs = newBoxIDs
        lassoSelectedImageIDs = newImageIDs
        lassoSelectedStickerIDs = newStickerIDs
        lassoSelectedMediaIDs = newMediaIDs
        lassoSelectedTapeIDs = newTapeIDs
        lassoSelectedMindMapIDs = newMindMapIDs
        lassoSelectedPinIDs = newPinIDs
        lassoSelectionPolygon = []
        recomputeLassoSelectionBounds()
        spatialIndex.rebuild(from: document.strokes)
        document.modifiedAt = Date()
        onSaveDocument(document)
        showToast("Pasted")
    }

    private func recolorLassoSelection(_ newColor: ColorRGBA) {
        pushUndoSnapshot()
        let canonical = canonicalColorForStorage(newColor)
        let sSet = Set(lassoSelectedStrokeIDs)
        for i in document.strokes.indices where sSet.contains(document.strokes[i].id) {
            document.strokes[i].color = canonical
        }
        let shSet = Set(lassoSelectedShapeIDs)
        for i in document.shapes.indices where shSet.contains(document.shapes[i].id) {
            document.shapes[i].strokeColor = canonical
        }
        let tpSet = Set(lassoSelectedTapeIDs)
        for i in document.tapes.indices where tpSet.contains(document.tapes[i].id) {
            document.tapes[i].color = newColor
        }
        spatialIndex.rebuild(from: document.strokes)
        document.modifiedAt = Date()
        onSaveDocument(document)
    }

    private func resizeLassoSelectionWidth(_ newWidth: Double, commitSave: Bool = true) {
        let clampedW = max(0.75, min(40.0, newWidth))
        let sSet = Set(lassoSelectedStrokeIDs)
        for i in document.strokes.indices where sSet.contains(document.strokes[i].id) {
            let oldBase = max(document.strokes[i].baseWidth, 0.5)
            let ratio = clampedW / oldBase
            document.strokes[i].baseWidth = clampedW
            for j in document.strokes[i].segments.indices {
                document.strokes[i].segments[j].width0 *= ratio
                document.strokes[i].segments[j].width1 *= ratio
            }
            document.strokes[i].recomputeBounds()
        }
        let shSet = Set(lassoSelectedShapeIDs)
        for i in document.shapes.indices where shSet.contains(document.shapes[i].id) {
            document.shapes[i].strokeWidth = clampedW
        }
        document.modifiedAt = Date()
        if commitSave {
            spatialIndex.rebuild(from: document.strokes)
            onSaveDocument(document)
        }
    }

    private func recolorLassoShapeFill(_ fillColor: ColorRGBA?) {
        guard !lassoSelectedShapeIDs.isEmpty else { return }
        pushUndoSnapshot()
        let shSet = Set(lassoSelectedShapeIDs)
        for i in document.shapes.indices where shSet.contains(document.shapes[i].id) {
            document.shapes[i].fillColor = fillColor
        }
        document.modifiedAt = Date()
        onSaveDocument(document)
    }

    private func updateLassoShapeFillOpacity(_ opacity: Double, commitSave: Bool) {
        guard !lassoSelectedShapeIDs.isEmpty else { return }
        let clamped = max(0.05, min(1.0, opacity))
        let shSet = Set(lassoSelectedShapeIDs)
        for i in document.shapes.indices where shSet.contains(document.shapes[i].id) {
            let base = document.shapes[i].fillColor ?? document.shapes[i].strokeColor
            document.shapes[i].fillColor = ColorRGBA(r: base.r, g: base.g, b: base.b, a: clamped)
        }
        document.modifiedAt = Date()
        if commitSave {
            onSaveDocument(document)
        }
    }

    private func tapePatternTitle(_ pattern: TapePatternStyle) -> String {
        switch pattern {
        case .solid: return "Solid"
        case .diagonalStripes: return "Diagonal Stripes"
        case .checkerboard: return "Checkerboard"
        case .dots: return "Dots"
        case .crosshatch: return "Crosshatch"
        }
    }

    private func setLassoTapePattern(_ pattern: TapePatternStyle) {
        guard !lassoSelectedTapeIDs.isEmpty else { return }
        pushUndoSnapshot()
        let tpSet = Set(lassoSelectedTapeIDs)
        for i in document.tapes.indices where tpSet.contains(document.tapes[i].id) {
            document.tapes[i].pattern = pattern
        }
        document.modifiedAt = Date()
        onSaveDocument(document)
    }

    private func resizeLassoTapeWidth(_ thickness: Double, commitSave: Bool) {
        guard !lassoSelectedTapeIDs.isEmpty else { return }
        let clamped = max(4.0, min(64.0, thickness))
        let tpSet = Set(lassoSelectedTapeIDs)
        for i in document.tapes.indices where tpSet.contains(document.tapes[i].id) {
            document.tapes[i].thickness = clamped
        }
        document.modifiedAt = Date()
        if commitSave {
            onSaveDocument(document)
        }
    }

    private func duplicateLassoSelection() {
        pushUndoSnapshot()
        let offset = Vec2(28, 28)
        var newStrokes: [UUID] = []
        var newShapes: [UUID] = []
        var newBoxes: [UUID] = []
        var newImages: [UUID] = []
        var newStickers: [UUID] = []
        var newMedia: [UUID] = []
        var newTapes: [UUID] = []
        var newMindMaps: [UUID] = []
        var newPins: [UUID] = []

        var stickerIDMap: [UUID: UUID] = [:]
        let stSet = Set(lassoSelectedStickerIDs)
        for st in document.stickers where stSet.contains(st.id) {
            var copy = st
            copy.id = UUID()
            stickerIDMap[st.id] = copy.id
            copy.rect.x += offset.x; copy.rect.y += offset.y
            copy.isLocked = false
            document.stickers.append(copy)
            newStickers.append(copy.id)
        }

        let sSet = Set(lassoSelectedStrokeIDs)
        for stroke in document.strokes where sSet.contains(stroke.id) {
            var copy = stroke
            copy.id = UUID()
            copy.parentStickerID = stroke.parentStickerID.flatMap { stickerIDMap[$0] }
            for j in copy.segments.indices {
                copy.segments[j].p0 = copy.segments[j].p0 + offset
                copy.segments[j].cp1 = copy.segments[j].cp1 + offset
                copy.segments[j].cp2 = copy.segments[j].cp2 + offset
                copy.segments[j].p1 = copy.segments[j].p1 + offset
            }
            copy.recomputeBounds()
            document.strokes.append(copy)
            newStrokes.append(copy.id)
        }
        let shSet = Set(lassoSelectedShapeIDs)
        for shape in document.shapes where shSet.contains(shape.id) {
            var copy = shape
            copy.id = UUID()
            copy.parentStickerID = shape.parentStickerID.flatMap { stickerIDMap[$0] }
            copy.rect.x += offset.x; copy.rect.y += offset.y
            copy.isLocked = false
            if let ls = copy.lineStart, let le = copy.lineEnd {
                copy.lineStart = ls + offset; copy.lineEnd = le + offset
            }
            if let cp = copy.controlPoint {
                copy.controlPoint = cp + offset
            }
            for eIdx in copy.erasedPaths.indices {
                copy.erasedPaths[eIdx].points = copy.erasedPaths[eIdx].points.map { $0 + offset }
            }
            document.shapes.append(copy)
            newShapes.append(copy.id)
        }
        let tbSet = Set(lassoSelectedTextBoxIDs)
        for box in document.textBoxes where tbSet.contains(box.id) {
            var copy = box
            copy.id = UUID()
            copy.parentStickerID = box.parentStickerID.flatMap { stickerIDMap[$0] }
            copy.rect.x += offset.x; copy.rect.y += offset.y
            copy.isLocked = false
            document.textBoxes.append(copy)
            newBoxes.append(copy.id)
        }
        let imSet = Set(lassoSelectedImageIDs)
        for im in document.images where imSet.contains(im.id) {
            var copy = im
            copy.id = UUID()
            copy.rect.x += offset.x; copy.rect.y += offset.y
            document.images.append(copy)
            newImages.append(copy.id)
        }
        let mSet = Set(lassoSelectedMediaIDs)
        for m in document.mediaEmbeds where mSet.contains(m.id) {
            var copy = m
            copy.id = UUID()
            copy.rect.x += offset.x; copy.rect.y += offset.y
            copy.isLocked = false
            document.mediaEmbeds.append(copy)
            newMedia.append(copy.id)
        }
        let tpSet = Set(lassoSelectedTapeIDs)
        for tp in document.tapes where tpSet.contains(tp.id) {
            var copy = tp
            copy.id = UUID()
            copy.start = copy.start + offset
            copy.end = copy.end + offset
            copy.points = copy.points.map { $0 + offset }
            document.tapes.append(copy)
            newTapes.append(copy.id)
        }
        let mmSet = Set(lassoSelectedMindMapIDs)
        for mm in document.mindMaps where mmSet.contains(mm.id) {
            var copy = mm
            copy.id = UUID()
            var nodeMap: [UUID: UUID] = [:]
            for n in copy.nodes { nodeMap[n.id] = UUID() }
            for i in copy.nodes.indices {
                copy.nodes[i].id = nodeMap[copy.nodes[i].id] ?? UUID()
                copy.nodes[i].parentId = copy.nodes[i].parentId.flatMap { nodeMap[$0] }
                copy.nodes[i].position = copy.nodes[i].position + offset
            }
            copy.isLocked = false
            document.mindMaps.append(copy)
            newMindMaps.append(copy.id)
        }
        let pinSet = Set(lassoSelectedPinIDs)
        for p in document.pins where pinSet.contains(p.id) {
            var copy = p
            copy.id = UUID()
            copy.position = copy.position + offset
            copy.pageIndex = pageIndex(at: copy.position)
            document.pins.append(copy)
            newPins.append(copy.id)
        }

        lassoSelectedStrokeIDs = newStrokes
        lassoSelectedShapeIDs = newShapes
        lassoSelectedTextBoxIDs = newBoxes
        lassoSelectedImageIDs = newImages
        lassoSelectedStickerIDs = newStickers
        lassoSelectedMediaIDs = newMedia
        lassoSelectedTapeIDs = newTapes
        lassoSelectedMindMapIDs = newMindMaps
        lassoSelectedPinIDs = newPins
        if !lassoSelectionPolygon.isEmpty {
            lassoSelectionPolygon = lassoSelectionPolygon.map { $0 + offset }
        }
        recomputeLassoSelectionBounds()
        spatialIndex.rebuild(from: document.strokes)
        document.modifiedAt = Date()
        onSaveDocument(document)
        showToast("Duplicated")
    }

    private func deleteLassoSelection() {
        pushUndoSnapshot()
        let sSet = Set(lassoSelectedStrokeIDs)
        let shSet = Set(lassoSelectedShapeIDs)
        let tbSet = Set(lassoSelectedTextBoxIDs)
        let imSet = Set(lassoSelectedImageIDs)
        let stSet = Set(lassoSelectedStickerIDs)
        let mSet = Set(lassoSelectedMediaIDs)
        let tpSet = Set(lassoSelectedTapeIDs)
        let pdfSet = Set(lassoSelectedPDFPageIDs)
        let mmSet = Set(lassoSelectedMindMapIDs)
        let pinSet = Set(lassoSelectedPinIDs)
        document.strokes.removeAll { sSet.contains($0.id) }
        document.shapes.removeAll { shSet.contains($0.id) }
        document.textBoxes.removeAll { tbSet.contains($0.id) }
        document.images.removeAll { imSet.contains($0.id) }
        document.stickers.removeAll { stSet.contains($0.id) }
        if !mSet.isEmpty {
            NotificationCenter.default.post(name: .veritasStopMediaEmbed, object: mSet)
        }
        document.mediaEmbeds.removeAll { mSet.contains($0.id) }
        document.tapes.removeAll { tpSet.contains($0.id) }
        document.mindMaps.removeAll { mmSet.contains($0.id) }
        document.pins.removeAll { pinSet.contains($0.id) }
        if !pinSet.isEmpty, let eid = editingPinID, pinSet.contains(eid) {
            editingPinID = nil
        }
        if document.layoutMode == .whiteboard && !pdfSet.isEmpty {
            document.pages.removeAll { pdfSet.contains($0.id) && $0.pdfAssetFilename != nil }
            for i in document.pages.indices { document.pages[i].index = i }
        }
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
        lassoSelectedStickerIDs.removeAll()
        lassoSelectedMediaIDs.removeAll()
        lassoSelectedTapeIDs.removeAll()
        lassoSelectedPDFPageIDs.removeAll()
        lassoSelectedMindMapIDs.removeAll()
        lassoSelectedPinIDs.removeAll()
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
                let rect = arrowBoundingRect(start: start, end: end, control: nil)
                shape = ShapeObject(
                    kind: .connector,
                    rect: rect,
                    strokeColor: rawStroke.color,
                    fillColor: nil,
                    strokeWidth: rawStroke.baseWidth,
                    dashPattern: rawStroke.dashPattern,
                    pageIndex: rawStroke.pageIndex,
                    lineStart: start,
                    lineEnd: end,
                    toolKind: rawStroke.tool
                )

            case .arrow(let start, let end, let controlPoint):
                let rect = arrowBoundingRect(start: start, end: end, control: controlPoint)
                shape = ShapeObject(
                    kind: .arrow,
                    rect: rect,
                    strokeColor: rawStroke.color,
                    fillColor: nil,
                    strokeWidth: rawStroke.baseWidth,
                    dashPattern: rawStroke.dashPattern,
                    pageIndex: rawStroke.pageIndex,
                    lineStart: start,
                    lineEnd: end,
                    controlPoint: controlPoint,
                    toolKind: rawStroke.tool
                )

            case .circle(let center, let radius):
                shape = ShapeObject(
                    kind: .circle,
                    rect: RectD(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2),
                    strokeColor: rawStroke.color,
                    fillColor: styleState.shapeFillColor,
                    strokeWidth: rawStroke.baseWidth,
                    dashPattern: rawStroke.dashPattern,
                    pageIndex: rawStroke.pageIndex,
                    toolKind: rawStroke.tool
                )

            case .ellipse(let rect, let rotation):
                shape = ShapeObject(
                    kind: .circle,
                    rect: rect,
                    rotation: rotation,
                    strokeColor: rawStroke.color,
                    fillColor: styleState.shapeFillColor,
                    strokeWidth: rawStroke.baseWidth,
                    dashPattern: rawStroke.dashPattern,
                    pageIndex: rawStroke.pageIndex,
                    toolKind: rawStroke.tool
                )

            case .rectangle(let rect):
                shape = ShapeObject(
                    kind: .rectangle,
                    rect: rect,
                    strokeColor: rawStroke.color,
                    fillColor: styleState.shapeFillColor,
                    strokeWidth: rawStroke.baseWidth,
                    dashPattern: rawStroke.dashPattern,
                    pageIndex: rawStroke.pageIndex,
                    toolKind: rawStroke.tool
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
                    dashPattern: rawStroke.dashPattern,
                    pageIndex: rawStroke.pageIndex,
                    customVertices: normVerts,
                    toolKind: rawStroke.tool
                )
            }
            if var shape {
                StickerMiniCanvasAttachmentHelper.attachShapeIfEligible(
                    &shape,
                    in: document.stickers,
                    layoutMode: document.layoutMode
                )
                document.shapes.append(shape)
                selectedTextBoxID = nil
                selectedImageID = nil
                selectedStickerID = nil
                selectedMediaEmbedID = nil
                clearLassoSelection()
                showShapeActionFillPopover = false
                showShapeActionStrokePopover = false
                shapeDragStartRect = nil
                shapeRotateStartAngle = nil
                arrowDragStart = nil
                selectedShapeID = shape.id
                AppLogManager.shared.logSync(.info, category: "SHAPE", "Hold-to-Snap created \(shape.kind.rawValue) on page \(shape.pageIndex + 1)")
            }
            appendPageIfTouchedLastPage(pageIndex: rawStroke.pageIndex)
            document.modifiedAt = Date()
            onSaveDocument(document)
            showToast("Snapped Shape")
        } else {
            var keptStroke = rawStroke
            StickerMiniCanvasAttachmentHelper.attachStrokeIfEligible(
                &keptStroke,
                in: document.stickers,
                layoutMode: document.layoutMode
            )
            pushUndoSnapshot()
            document.strokes.append(keptStroke)
            appendPageIfTouchedLastPage(pageIndex: keptStroke.pageIndex)
            spatialIndex.insert(keptStroke)
            onSaveDocument(document)
        }
    }

    private func commitHoldSnappedLine(
        start: Vec2,
        end: Vec2,
        color: ColorRGBA,
        width: Double,
        dashPattern: InkDashPattern,
        pageIndex: Int
    ) {
        pendingPasteCanvasPoint = nil
        pushUndoSnapshot()
        hideNewNoteQuickBar = true
        let rect = arrowBoundingRect(start: start, end: end, control: nil)
        let currentToolKind: InkToolKind = {
            switch activeTool {
            case .pencil: return .pencil
            case .highlighter: return .highlighter
            case .calligraphy: return .calligraphy
            case .pen: return .pen
            default: return .fountain
            }
        }()
        let ownerSticker = owningPaperSticker(for: (start + end) * 0.5, pageIndex: pageIndex)
            ?? owningPaperSticker(for: start, pageIndex: pageIndex)
        let shape = ShapeObject(
            kind: .connector,
            rect: rect,
            strokeColor: color,
            fillColor: nil,
            strokeWidth: width,
            dashPattern: dashPattern,
            pageIndex: pageIndex,
            lineStart: start,
            lineEnd: end,
            toolKind: currentToolKind,
            zOrder: ownerSticker.map { max(-10.0, $0.zOrder + 0.25) } ?? -10.0,
            parentStickerID: ownerSticker?.id
        )
        document.shapes.append(shape)
        selectedTextBoxID = nil
        selectedImageID = nil
        selectedStickerID = nil
        selectedMediaEmbedID = nil
        clearLassoSelection()
        showShapeActionFillPopover = false
        showShapeActionStrokePopover = false
        shapeDragStartRect = nil
        shapeDragStartVertices = nil
        shapeRotateStartAngle = nil
        arrowDragStart = nil
        selectedShapeID = shape.id
        AppLogManager.shared.logSync(.info, category: "SHAPE", "Hold-to-Snap committed line on page \(pageIndex + 1)")
        appendPageIfTouchedLastPage(pageIndex: pageIndex)
        document.modifiedAt = Date()
        onSaveDocument(document)
        showToast("Snapped Line")
    }

    private func togglePencilSqueezeArchMenu(at viewPoint: CGPoint?) {
        let now = Date()
        guard now.timeIntervalSince(lastPencilSqueezeAt) > 0.18 else { return }
        lastPencilSqueezeAt = now
        pendingPasteCanvasPoint = nil
        if showSqueezeArchMenu {
            withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
                showSqueezeArchMenu = false
            }
        } else {
            squeezeArchAnchorPoint = viewPoint ?? CGPoint(x: containerSize.width * 0.5, y: containerSize.height * 0.45)
            withAnimation(.spring(response: 0.22, dampingFraction: 0.80)) {
                showSqueezeArchMenu = true
            }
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
                    var newBox = NoteTextBox(
                        rect: RectD(
                            x: box.x,
                            y: box.y,
                            width: self.document.layoutMode == .whiteboard ? max(360, box.width) : max(220, box.width),
                            height: max(60, box.height)
                        ),
                        text: joinedText,
                        fontSize: self.document.defaultFontSize,
                        color: self.contrastingTextColorForStorage(atPageIndex: targetPage),
                        isRTL: false,
                        narrowMargins: self.document.narrowMargins,
                        pageIndex: targetPage,
                        audioOffsetSeconds: selected.compactMap(\.audioOffsetSeconds).first,
                        parentStickerID: selected.compactMap(\.parentStickerID).first
                    )
                    if let pid = newBox.parentStickerID,
                       let st = self.document.stickers.first(where: { $0.id == pid }) {
                        newBox.zOrder = max(newBox.zOrder, max(self.document.inkZOrder + 0.5, st.zOrder + 0.5))
                    } else {
                        StickerMiniCanvasAttachmentHelper.attachTextBoxIfEligible(
                            &newBox,
                            in: self.document.stickers,
                            inkZOrder: self.document.inkZOrder,
                            layoutMode: self.document.layoutMode
                        )
                    }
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

    private func convertShapesToMindMap(rootShapeID: UUID?, explicitShapeIDs: Set<UUID>?) {
        let closedShapes = document.shapes.filter { $0.kind != .arrow && $0.kind != .connector }
        let connectors = document.shapes.filter { $0.kind == .arrow || $0.kind == .connector }
        guard !closedShapes.isEmpty else { return }

        func pointToRectDistance(_ p: Vec2, _ r: RectD) -> Double {
            let cx = min(max(p.x, r.x), r.x + r.width)
            let cy = min(max(p.y, r.y), r.y + r.height)
            return hypot(p.x - cx, p.y - cy)
        }

        func nearestShape(to p: Vec2, within maxDist: Double, from candidates: [ShapeObject]) -> ShapeObject? {
            var best: ShapeObject?
            var bestD = maxDist
            for s in candidates {
                let d = pointToRectDistance(p, s.rect)
                if d <= bestD {
                    bestD = d
                    best = s
                }
            }
            return best
        }

        // Build adjacency across connectors/arrows
        var directedEdges: [(from: UUID, to: UUID, connectorID: UUID)] = []
        var undirectedAdj: [UUID: [UUID]] = [:]
        let connectThreshold = 52.0
        for conn in connectors {
            guard let ls = conn.lineStart, let le = conn.lineEnd else { continue }
            guard let src = nearestShape(to: ls, within: connectThreshold, from: closedShapes),
                  let dst = nearestShape(to: le, within: connectThreshold, from: closedShapes),
                  src.id != dst.id else { continue }
            directedEdges.append((src.id, dst.id, conn.id))
            undirectedAdj[src.id, default: []].append(dst.id)
            undirectedAdj[dst.id, default: []].append(src.id)
        }

        var targetShapeIDs: Set<UUID> = []
        if let explicit = explicitShapeIDs, !explicit.isEmpty {
            targetShapeIDs = Set(closedShapes.filter { explicit.contains($0.id) }.map(\.id))
        } else if let rid = rootShapeID {
            var queue: [UUID] = [rid]
            var seen: Set<UUID> = [rid]
            while !queue.isEmpty {
                let cur = queue.removeFirst()
                for nxt in undirectedAdj[cur, default: []] where !seen.contains(nxt) {
                    seen.insert(nxt)
                    queue.append(nxt)
                }
            }
            targetShapeIDs = seen
        }

        let chosenShapes = closedShapes.filter { targetShapeIDs.contains($0.id) }
        guard !chosenShapes.isEmpty else { return }

        // Choose root shape
        let chosenByID = Dictionary(uniqueKeysWithValues: chosenShapes.map { ($0.id, $0) })
        let incomingCounts: [UUID: Int] = directedEdges.reduce(into: [:]) { counts, edge in
            if targetShapeIDs.contains(edge.from) && targetShapeIDs.contains(edge.to) {
                counts[edge.to, default: 0] += 1
            }
        }
        let chosenRootShape: ShapeObject = {
            if let rid = rootShapeID, let direct = chosenByID[rid] {
                return direct
            }
            let rootsWithNoIncoming = chosenShapes.filter { incomingCounts[$0.id, default: 0] == 0 }
            let pool = rootsWithNoIncoming.isEmpty ? chosenShapes : rootsWithNoIncoming
            return pool.min {
                let ay = $0.rect.y + $0.rect.height * 0.5
                let by = $1.rect.y + $1.rect.height * 0.5
                if abs(ay - by) > 24 { return ay < by }
                return $0.rect.x < $1.rect.x
            } ?? chosenShapes[0]
        }()

        // Traverse BFS from chosenRootShape outward to assign parent-child links
        var parentByShapeID: [UUID: UUID?] = [chosenRootShape.id: nil]
        var order: [UUID] = [chosenRootShape.id]
        var bfsQueue: [UUID] = [chosenRootShape.id]
        while !bfsQueue.isEmpty {
            let cur = bfsQueue.removeFirst()
            var neighbors: [UUID] = directedEdges
                .filter { $0.from == cur && targetShapeIDs.contains($0.to) }
                .map(\.to)
            for nb in undirectedAdj[cur, default: []] where targetShapeIDs.contains(nb) && !neighbors.contains(nb) {
                neighbors.append(nb)
            }
            for nb in neighbors where parentByShapeID[nb] == nil && nb != chosenRootShape.id {
                parentByShapeID[nb] = cur
                order.append(nb)
                bfsQueue.append(nb)
            }
        }
        // Attach any disconnected selected shapes directly to root
        for sh in chosenShapes where parentByShapeID[sh.id] == nil && sh.id != chosenRootShape.id {
            parentByShapeID[sh.id] = chosenRootShape.id
            order.append(sh.id)
        }

        // Collect all connector IDs linking chosen shapes + explicitly selected connectors
        var removeIDs = targetShapeIDs
        for edge in directedEdges where targetShapeIDs.contains(edge.from) && targetShapeIDs.contains(edge.to) {
            removeIDs.insert(edge.connectorID)
        }
        if let explicit = explicitShapeIDs {
            for c in connectors where explicit.contains(c.id) {
                removeIDs.insert(c.id)
            }
        }

        var consumedTextBoxIDs: Set<UUID> = []
        var nodeIDByShapeID: [UUID: UUID] = [:]
        for sid in order { nodeIDByShapeID[sid] = UUID() }

        var nodes: [VeritasMindMapNode] = []
        for (idx, sid) in order.enumerated() {
            guard let sh = chosenByID[sid], let nodeID = nodeIDByShapeID[sid] else { continue }
            let trimmedLabel = (sh.labelText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            var title = trimmedLabel
            if title.isEmpty {
                if let tb = document.textBoxes.first(where: { tb in
                    !consumedTextBoxIDs.contains(tb.id) &&
                    sh.rect.contains(Vec2(tb.rect.x + tb.rect.width * 0.5, tb.rect.y + tb.rect.height * 0.5))
                }) {
                    let tbText = tb.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !tbText.isEmpty {
                        title = tbText
                        consumedTextBoxIDs.insert(tb.id)
                    }
                }
            }
            if title.isEmpty {
                title = (sid == chosenRootShape.id) ? "Central Idea" : "Topic \(idx)"
            }
            let style: Int = {
                switch sh.kind {
                case .circle: return 2
                case .rectangle where sh.cornerRadius > 8: return 0
                default: return 1
                }
            }()
            let baseColor: ColorRGBA = {
                if let fill = sh.fillColor, fill.a > 0.08 {
                    return ColorRGBA(r: fill.r, g: fill.g, b: fill.b, a: 1.0)
                }
                if sh.strokeWidth > 0 && sh.strokeColor.a > 0.08 {
                    return ColorRGBA(r: sh.strokeColor.r, g: sh.strokeColor.g, b: sh.strokeColor.b, a: 1.0)
                }
                return ColorRGBA(hex: "#006FFF")
            }()
            let parentShapeID = parentByShapeID[sid] ?? nil
            let parentNodeID = parentShapeID.flatMap { nodeIDByShapeID[$0] }
            nodes.append(
                VeritasMindMapNode(
                    id: nodeID,
                    parentId: parentNodeID,
                    text: title,
                    position: Vec2(sh.rect.x + sh.rect.width * 0.5, sh.rect.y + sh.rect.height * 0.5),
                    color: baseColor,
                    shapeStyle: style,
                    isCollapsed: false
                )
            )
        }

        guard !nodes.isEmpty, let rootNodeID = nodeIDByShapeID[chosenRootShape.id] else { return }

        pushUndoSnapshot()
        document.shapes.removeAll { removeIDs.contains($0.id) }
        if !consumedTextBoxIDs.isEmpty {
            document.textBoxes.removeAll { consumedTextBoxIDs.contains($0.id) }
        }
        let newMap = VeritasMindMapObject(
            nodes: nodes,
            pageIndex: chosenRootShape.pageIndex,
            zOrder: max(document.inkZOrder + 2.0, 14.0)
        )
        document.mindMaps.append(newMap)
        selectedShapeID = nil
        editingShapeLabelID = nil
        clearLassoSelection()
        selectedMindMapNodeRef = VeritasMindMapNodeSelection(mapID: newMap.id, nodeID: rootNodeID)
        document.modifiedAt = Date()
        onSaveDocument(document)
        showToast("Converted \(nodes.count) shapes into Mind Map")
    }

    private func playFirstAudioTrack(seekTo: Double?) {
        if audioManager.isRecording, let track = audioManager.stopRecording() {
            document.audioTracks.append(track)
            document.modifiedAt = Date()
            onSaveDocument(document)
        }
        guard let track = document.audioTracks.first else { return }
        let url = assetDirectory.appendingPathComponent(track.filename)
        audioManager.playOrPause(url: url, seekTo: seekTo)
        if let seekTo {
            showToast("Audio synced -> \(formatSeconds(seekTo))")
        }
    }

    private func imageSelectedActionPill(imageID: UUID) -> some View {
        HStack(spacing: 12) {
            Text("Image")
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.primaryText)

            Menu {
                layerOrderingMenuContent { action in
                    pushUndoSnapshot()
                    applyUnifiedLayerOrder(selectedImageIDs: [imageID], action: action)
                    document.modifiedAt = Date()
                    onSaveDocument(document)
                }
            } label: {
                Image(systemName: "square.3.layers.3d")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.pillIcon)
            }

            Button("Delete", role: .destructive) {
                pushUndoSnapshot()
                document.images.removeAll { $0.id == imageID }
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

    private func insertImageIntoCurrentNote(_ uiImage: UIImage, intoSecondary: Bool = false) {
        guard let jpegData = uiImage.jpegData(compressionQuality: 0.90) ?? uiImage.pngData() else { return }
        if intoSecondary, var secDoc = secondaryDocument {
            let secAssetDir = store.assetDirectory(for: secDoc.id)
            do {
                try FileManager.default.createDirectory(at: secAssetDir, withIntermediateDirectories: true)
                let filename = "Img_\(UUID().uuidString.prefix(8)).jpg"
                let dest = secAssetDir.appendingPathComponent(filename)
                try jpegData.write(to: dest, options: .atomic)
                let aspect = max(0.2, min(4.0, Double(uiImage.size.height / max(uiImage.size.width, 1))))
                let targetW = secDoc.layoutMode == .textDocument ? 280.0 : 320.0
                let targetH = min(360.0, targetW * aspect)
                let imgX = secDoc.layoutMode == .textDocument ? 0.0 : 40.0
                let imgY = secDoc.layoutMode == .textDocument ? (60.0 + Double(secDoc.images.count) * 44.0) : 60.0
                let obj = VeritasImageObject(
                    assetFilename: filename,
                    rect: RectD(x: imgX, y: imgY, width: targetW, height: targetH),
                    pageIndex: 0,
                    textWrapMode: .wrapSquare
                )
                secDoc.images.append(obj)
                secDoc.modifiedAt = Date()
                secondaryDocument = secDoc
                store.scheduleSaveDocument(secDoc, debounce: 0.15)
                showToast("Inserted Image")
            } catch {
                showToast("Failed to insert image")
            }
            return
        }
        do {
            try FileManager.default.createDirectory(at: assetDirectory, withIntermediateDirectories: true)
            let filename = "Img_\(UUID().uuidString.prefix(8)).jpg"
            let dest = assetDirectory.appendingPathComponent(filename)
            try jpegData.write(to: dest, options: .atomic)

            let aspect = max(0.2, min(4.0, Double(uiImage.size.height / max(uiImage.size.width, 1))))
            let visibleCenter = viewport.viewToCanvas(
                CGPoint(x: max(120, containerSize.width) * 0.5, y: max(120, containerSize.height) * 0.45)
            )
            let targetPage: Int
            let targetW: Double
            let targetH: Double
            let imgX: Double
            let imgY: Double

            if document.layoutMode == .textDocument {
                targetPage = 0
                targetW = 280.0
                targetH = min(360.0, targetW * aspect)
                imgX = 0.0
                imgY = 60.0 + Double(document.images.count) * 44.0
            } else if document.layoutMode == .whiteboard {
                targetPage = 0
                targetW = 360.0
                targetH = targetW * aspect
                imgX = visibleCenter.x - targetW * 0.5
                imgY = visibleCenter.y - targetH * 0.5
            } else {
                targetPage = max(0, min(currentPageIndex, max(0, document.pages.count - 1)))
                var cumulativeY = 0.0
                for i in 0..<targetPage {
                    cumulativeY += document.pages[i].height + 16.0
                }
                let pageW = document.pages.indices.contains(targetPage) ? document.pages[targetPage].width : 612.0
                let pageH = document.pages.indices.contains(targetPage) ? document.pages[targetPage].height : 792.0
                var cw = min(360.0, pageW * 0.65)
                var ch = cw * aspect
                if ch > pageH * 0.72 {
                    ch = pageH * 0.72
                    cw = ch / aspect
                }
                targetW = cw
                targetH = ch
                imgX = min(max(16.0, visibleCenter.x - targetW * 0.5), max(16.0, pageW - targetW - 16.0))
                let rawY = visibleCenter.y - targetH * 0.5
                let minPageY = cumulativeY + 16.0
                let maxPageY = cumulativeY + max(16.0, pageH - targetH - 16.0)
                imgY = min(max(minPageY, rawY), maxPageY)
            }

            pushUndoSnapshot()
            hideNewNoteQuickBar = true
            let obj = VeritasImageObject(
                assetFilename: filename,
                rect: RectD(x: imgX, y: imgY, width: targetW, height: targetH),
                pageIndex: targetPage,
                textWrapMode: .wrapSquare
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
        let visibleCenter = viewport.viewToCanvas(
            CGPoint(x: max(120, containerSize.width) * 0.5, y: max(120, containerSize.height) * 0.45)
        )
        do {
            let insertedIdx = try PDFAndExportManager.appendPDFPages(
                pdfURL: url,
                to: &document,
                assetDirectory: assetDirectory,
                preferredInsertionPage: currentPageIndex,
                whiteboardVisibleCenter: visibleCenter
            )
            PDFAndExportManager.cleanupInboxDuplicateIfNeeded(url: url)
            hideNewNoteQuickBar = true
            document.modifiedAt = Date()
            if document.layoutMode != .whiteboard, document.pages.indices.contains(insertedIdx) {
                currentPageIndex = insertedIdx
                jumpToPage(index: insertedIdx)
            } else if document.layoutMode == .whiteboard,
                      document.pages.indices.contains(insertedIdx) {
                let p = document.pages[insertedIdx]
                let ox = p.originX ?? 0
                let oy = p.originY ?? 0
                jumpToCanvasRect(RectD(x: ox, y: oy, width: p.width, height: p.height))
            }
            onSaveDocument(document)
            ocrIndexer.indexEntireDocument(document)
            showToast("Imported \(url.lastPathComponent)")
        } catch {
            AppLogManager.shared.log(.error, category: "PDF", "Failed in-note PDF import: \(error.localizedDescription)")
            showToast("PDF import failed: \(error.localizedDescription)")
        }
    }

    private func insertBuiltInSticker(_ sticker: VeritasBuiltInSticker) {
        let sz = sticker.defaultSize
        let pt = defaultCenterInsertionPoint(width: Double(sz.width), height: Double(sz.height))
        let bounded = clampedEmbedRect(
            RectD(x: pt.x, y: pt.y, width: Double(sz.width), height: Double(sz.height)),
            preferredPageIndex: pageIndex(at: Vec2(pt.x + Double(sz.width) * 0.5, pt.y + Double(sz.height) * 0.5))
        )
        pushUndoSnapshot()
        hideNewNoteQuickBar = true
        let obj = StickerObject(
            stickerKind: sticker.rawValue,
            customAssetFilename: nil,
            rect: bounded.rect,
            pageIndex: bounded.pageIndex
        )
        document.stickers.append(obj)
        appendPageIfTouchedLastPage(pageIndex: obj.pageIndex)
        selectedStickerID = obj.id
        document.modifiedAt = Date()
        onSaveDocument(document)
        showToast("Inserted Sticker")
    }

    private func insertCustomSticker(_ custom: VeritasCustomSticker) {
        guard let pngData = try? Data(contentsOf: custom.url),
              let uiImg = UIImage(data: pngData) else { return }
        do {
            try FileManager.default.createDirectory(at: assetDirectory, withIntermediateDirectories: true)
            let assetName = "Sticker_\(UUID().uuidString.prefix(8)).png"
            try pngData.write(to: assetDirectory.appendingPathComponent(assetName), options: .atomic)
            let aspect = Double(uiImg.size.height / max(uiImg.size.width, 1))
            let w = 140.0
            let h = max(48.0, w * aspect)
            let pt = defaultCenterInsertionPoint(width: w, height: h)
            let bounded = clampedEmbedRect(
                RectD(x: pt.x, y: pt.y, width: w, height: h),
                preferredPageIndex: pageIndex(at: Vec2(pt.x + w * 0.5, pt.y + h * 0.5))
            )
            pushUndoSnapshot()
            hideNewNoteQuickBar = true
            let obj = StickerObject(
                stickerKind: "custom",
                customAssetFilename: assetName,
                rect: bounded.rect,
                pageIndex: bounded.pageIndex
            )
            document.stickers.append(obj)
            appendPageIfTouchedLastPage(pageIndex: obj.pageIndex)
            selectedStickerID = obj.id
            document.modifiedAt = Date()
            onSaveDocument(document)
            showToast("Inserted Custom Sticker")
        } catch {
            showToast("Failed adding custom sticker")
        }
    }

    private func insertMediaEmbed(
        kind: MediaEmbedKind,
        title: String,
        urlString: String?,
        assetFilename: String?,
        thumbFilename: String?
    ) {
        let w = kind == .webArticle ? 360.0 : 360.0
        let h = kind == .webArticle ? 270.0 : 220.0
        let pt = defaultCenterInsertionPoint(width: w, height: h)
        let targetPage = document.layoutMode == .whiteboard
            ? 0
            : pageIndex(at: Vec2(pt.x + w * 0.5, pt.y + h * 0.5))
        let bounded = clampedEmbedRect(
            RectD(x: pt.x, y: pt.y, width: w, height: h),
            preferredPageIndex: targetPage
        )
        pushUndoSnapshot()
        hideNewNoteQuickBar = true
        let emb = MediaEmbedObject(
            kind: kind,
            title: title,
            urlString: urlString,
            assetFilename: assetFilename,
            thumbnailFilename: thumbFilename,
            rect: bounded.rect,
            pageIndex: bounded.pageIndex
        )
        document.mediaEmbeds.append(emb)
        appendPageIfTouchedLastPage(pageIndex: emb.pageIndex)
        selectedMediaEmbedID = emb.id
        document.modifiedAt = Date()
        onSaveDocument(document)
        showToast(kind == .webArticle ? "Embedded Article" : "Embedded Video")
    }

    private func importLocalVideoIntoCurrentNote(url: URL, customTitle: String) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            try FileManager.default.createDirectory(at: assetDirectory, withIntermediateDirectories: true)
            let ext = url.pathExtension.isEmpty ? "mp4" : url.pathExtension
            let filename = "Video_\(UUID().uuidString.prefix(8)).\(ext)"
            let dest = assetDirectory.appendingPathComponent(filename)
            if FileManager.default.fileExists(atPath: dest.path) {
                try? FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: url, to: dest)
            PDFAndExportManager.cleanupInboxDuplicateIfNeeded(url: url)

            var thumbName: String? = nil
            if let jpg = VeritasVideoThumbnailHelper.generateThumbnailJPEG(for: dest) {
                let tName = "VThumb_\(UUID().uuidString.prefix(8)).jpg"
                try? jpg.write(to: assetDirectory.appendingPathComponent(tName), options: .atomic)
                thumbName = tName
            }
            insertMediaEmbed(
                kind: .videoFile,
                title: customTitle.isEmpty ? filename : customTitle,
                urlString: nil,
                assetFilename: filename,
                thumbFilename: thumbName
            )
        } catch {
            showToast("Video import failed")
        }
    }

    private func openMediaEmbed(_ embed: MediaEmbedObject) {
        if embed.kind == .webArticle {
            activeWebArticleEmbed = embed
        } else {
            activeVideoEmbed = embed
        }
    }

    private func defaultCenterInsertionPoint(width: Double, height: Double) -> Vec2 {
        let visibleCenter = viewport.viewToCanvas(
            CGPoint(x: max(120, containerSize.width) * 0.5, y: max(120, containerSize.height) * 0.45)
        )
        if document.layoutMode == .whiteboard {
            return Vec2(visibleCenter.x - width * 0.5, visibleCenter.y - height * 0.5)
        }
        let targetPage = max(0, min(currentPageIndex, max(0, document.pages.count - 1)))
        let bounds = pageBoundsRect(forPageIndex: targetPage)
        let raw = RectD(
            x: visibleCenter.x - width * 0.5,
            y: visibleCenter.y - height * 0.5,
            width: width,
            height: height
        )
        let bounded = clampedEmbedRect(raw, preferredPageIndex: targetPage, margin: 16.0).rect
        return Vec2(
            min(max(bounds.x + 16.0, bounded.x), max(bounds.x + 16.0, bounds.maxX - 16.0 - bounded.width)),
            min(max(bounds.y + 16.0, bounded.y), max(bounds.y + 16.0, bounds.maxY - 16.0 - bounded.height))
        )
    }

    private func jumpToCanvasRect(
        _ rect: RectD,
        containerSize overrideSize: CGSize? = nil,
        minimumZoom: CGFloat? = nil,
        animated: Bool = true
    ) {
        let size = overrideSize ?? containerSize
        let targetZoom = minimumZoom.map { min(10.0, max(viewport.zoom, $0)) } ?? viewport.zoom
        let cx = size.width * 0.5 - CGFloat(rect.midX) * targetZoom
        let cy = size.height * 0.45 - CGFloat(rect.midY) * targetZoom
        let targetVP = clampedViewport(
            CanvasViewportTransform(offset: CGPoint(x: cx, y: cy), zoom: targetZoom),
            containerWidth: size.width
        )
        if animated {
            withAnimation(.easeOut(duration: 0.25)) {
                viewport = targetVP
            }
        } else {
            viewport = targetVP
        }
    }

    private func whiteboardPDFRect(for page: VeritasPage) -> RectD {
        RectD(x: page.originX ?? 0.0, y: page.originY ?? 0.0, width: page.width, height: page.height)
    }

    private func canvasRect(forPageAt index: Int) -> RectD {
        guard document.pages.indices.contains(index) else { return .zero }
        let page = document.pages[index]
        if document.layoutMode == .whiteboard {
            return whiteboardPDFRect(for: page)
        }
        var cumY = 0.0
        for i in 0..<index {
            cumY += document.pages[i].height + 16.0
        }
        return RectD(x: 0.0, y: cumY, width: page.width, height: page.height)
    }

    private func handlePDFAnnotationTapIfNeeded(at canvasPt: Vec2) -> Bool {
        for index in document.pages.indices.reversed() {
            let page = document.pages[index]
            guard let filename = page.pdfAssetFilename,
                  let pdfPageIdx = page.pdfPageIndex else { continue }
            let pageRect = canvasRect(forPageAt: index)
            guard pageRect.width > 1, pageRect.height > 1, pageRect.contains(canvasPt) else { continue }

            let pdfURL = assetDirectory.appendingPathComponent(filename)
            guard let pdfDoc = PDFDocument(url: pdfURL),
                  let pdfPage = pdfDoc.page(at: pdfPageIdx) else { continue }

            let crop = pdfPage.bounds(for: .cropBox)
            let isRotated = (pdfPage.rotation % 180 != 0)
            let uprightW = max(1.0, Double(isRotated ? crop.height : crop.width))
            let uprightH = max(1.0, Double(isRotated ? crop.width : crop.height))

            let relX = (canvasPt.x - pageRect.x) / pageRect.width
            let relY = (canvasPt.y - pageRect.y) / pageRect.height
            let uprightPt = CGPoint(x: relX * uprightW, y: (1.0 - relY) * uprightH)
            let displayTransform = pdfPage.transform(for: .cropBox)
            let pdfPt = uprightPt.applying(displayTransform.inverted())

            let annotations = pdfPage.annotations
            for ann in annotations.reversed() {
                let annType = (ann.type ?? "").lowercased()
                let isLink = (annType == "link") || (ann.action != nil) || (ann.url != nil) || (ann.destination != nil)
                guard isLink else { continue }
                guard ann.bounds.insetBy(dx: -8, dy: -8).contains(pdfPt) else { continue }

                if let dest = (ann.action as? PDFActionGoTo)?.destination ?? ann.destination,
                   let targetPDFPage = dest.page {
                    let targetPDFIdx = pdfDoc.index(for: targetPDFPage)
                    if targetPDFIdx != NSNotFound,
                       let targetVeritasIdx = document.pages.firstIndex(where: {
                           $0.pdfAssetFilename == filename && $0.pdfPageIndex == targetPDFIdx
                       }) {
                        let destRect = canvasRect(forPageAt: targetVeritasIdx)
                        var targetY = destRect.y
                        let destPt = dest.point
                        if destPt.x.isFinite && destPt.y.isFinite && abs(destPt.y) < 50_000 {
                            let dCrop = targetPDFPage.bounds(for: .cropBox)
                            let dRot = (targetPDFPage.rotation % 180 != 0)
                            let dUprightH = max(1.0, Double(dRot ? dCrop.width : dCrop.height))
                            let dTransformed = destPt.applying(targetPDFPage.transform(for: .cropBox))
                            let relDestY = min(0.92, max(0.0, 1.0 - Double(dTransformed.y) / dUprightH))
                            targetY = destRect.y + relDestY * destRect.height
                        }

                        if document.layoutMode == .whiteboard {
                            let targetFocusRect = RectD(x: destRect.x, y: targetY, width: destRect.width, height: min(destRect.height, 260))
                            jumpToCanvasRect(targetFocusRect)
                        } else {
                            currentPageIndex = targetVeritasIdx
                            let cx = centeredOffsetX(for: containerSize.width)
                            let targetOffsetY = max(76.0, containerSize.height * 0.16) - CGFloat(targetY) * viewport.zoom
                            let targetVP = clampedViewport(
                                CanvasViewportTransform(offset: CGPoint(x: cx, y: targetOffsetY), zoom: viewport.zoom),
                                containerWidth: containerSize.width
                            )
                            withAnimation(.easeOut(duration: 0.26)) {
                                viewport = targetVP
                            }
                        }
                        showToast("Jumped to Page \(targetVeritasIdx + 1)")
                        return true
                    }
                }

                if let url = (ann.action as? PDFActionURL)?.url ?? ann.url {
                    UIApplication.shared.open(url)
                    return true
                }
            }
        }
        return false
    }

    @ViewBuilder
    private var whiteboardPDFOverlaysLayer: some View {
        if document.layoutMode == .whiteboard {
            ForEach(document.pages.filter { $0.pdfAssetFilename != nil }, id: \.id) { page in
                let isSel = (selectedWhiteboardPDFPageID == page.id)
                let committed = committedWhiteboardPDFOverrides[page.id]
                let isLassoMoving = committed == nil && Set(lassoSelectedPDFPageIDs).contains(page.id)
                if isSel || isLassoMoving {
                    let baseRect = (liveWhiteboardPDFRect?.id == page.id)
                        ? liveWhiteboardPDFRect!.rect
                        : (committed ?? whiteboardPDFRect(for: page))
                    let dxCanvas = isLassoMoving ? lassoDragTranslationCanvas.x : 0
                    let dyCanvas = isLassoMoving ? lassoDragTranslationCanvas.y : 0
                    let tl = viewport.canvasToView(Vec2(baseRect.x + dxCanvas, baseRect.y + dyCanvas))
                    let w = max(60, CGFloat(baseRect.width) * viewport.zoom)
                    let h = max(60, CGFloat(baseRect.height) * viewport.zoom)

                    ZStack {
                        if isSel {
                            Color.white.opacity(0.001)
                                .contentShape(Rectangle())
                                .gesture(
                                    DragGesture(minimumDistance: 2, coordinateSpace: .named("EditorCanvasSpace"))
                                        .onChanged { val in
                                            if pdfDragStartRect == nil {
                                                pushUndoSnapshot()
                                                pdfDragStartRect = whiteboardPDFRect(for: page)
                                            }
                                            guard let startR = pdfDragStartRect else { return }
                                            liveWhiteboardPDFRect = (
                                                id: page.id,
                                                rect: RectD(
                                                    x: startR.x + Double(val.translation.width / viewport.zoom),
                                                    y: startR.y + Double(val.translation.height / viewport.zoom),
                                                    width: startR.width,
                                                    height: startR.height
                                                )
                                            )
                                        }
                                        .onEnded { _ in
                                            var tx = Transaction()
                                            tx.disablesAnimations = true
                                            withTransaction(tx) {
                                                if let fin = liveWhiteboardPDFRect, fin.id == page.id,
                                                   let idx = document.pages.firstIndex(where: { $0.id == page.id }) {
                                                    committedWhiteboardPDFOverrides[page.id] = fin.rect
                                                    document.pages[idx].originX = fin.rect.x
                                                    document.pages[idx].originY = fin.rect.y
                                                    document.modifiedAt = Date()
                                                }
                                                pdfDragStartRect = nil
                                                liveWhiteboardPDFRect = nil
                                            }
                                            onSaveDocument(document)
                                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                                committedWhiteboardPDFOverrides.removeValue(forKey: page.id)
                                            }
                                        }
                                )
                                .onTapGesture {
                                    selectedWhiteboardPDFPageID = nil
                                }
                        }

                        Rectangle()
                            .stroke(palette.accentBlue, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                            .allowsHitTesting(false)

                        if isSel {
                            whiteboardPDFResizeHandles(page: page, width: w, height: h)
                        }
                    }
                    .frame(width: w, height: h)
                    .allowsHitTesting(isSel)
                    .position(x: tl.x + w * 0.5, y: tl.y + h * 0.5)
                }
            }
        }
    }

    @ViewBuilder
    private func whiteboardPDFResizeHandles(page: VeritasPage, width: CGFloat, height: CGFloat) -> some View {
        let corners: [(CGFloat, CGFloat)] = [(0, 0), (1, 0), (0, 1), (1, 1)]
        ForEach(0..<corners.count, id: \.self) { i in
            let corner = corners[i]
            ZStack {
                Color.clear
                    .frame(width: 48, height: 48)
                    .contentShape(Rectangle())
                Circle()
                    .fill(Color.white)
                    .overlay(Circle().stroke(palette.accentBlue, lineWidth: 2.2))
                    .frame(width: 18, height: 18)
                    .shadow(color: .black.opacity(0.20), radius: 2, y: 1)
            }
            .highPriorityGesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named("EditorCanvasSpace"))
                    .onChanged { val in
                        if pdfDragStartRect == nil {
                            pushUndoSnapshot()
                            pdfDragStartRect = whiteboardPDFRect(for: page)
                        }
                        guard let base = pdfDragStartRect else { return }
                        let dx = Double(val.translation.width / viewport.zoom)
                        let aspect = base.height / max(base.width, 1.0)
                        let signedDx = corner.0 == 0 ? -dx : dx
                        let newW = max(120.0, base.width + signedDx)
                        let newH = max(120.0, newW * aspect)
                        let newX = corner.0 == 0 ? (base.maxX - newW) : base.x
                        let newY = corner.1 == 0 ? (base.maxY - newH) : base.y
                        liveWhiteboardPDFRect = (id: page.id, rect: RectD(x: newX, y: newY, width: newW, height: newH))
                    }
                    .onEnded { _ in
                        var tx = Transaction()
                        tx.disablesAnimations = true
                        withTransaction(tx) {
                            if let fin = liveWhiteboardPDFRect, fin.id == page.id,
                               let idx = document.pages.firstIndex(where: { $0.id == page.id }) {
                                committedWhiteboardPDFOverrides[page.id] = fin.rect
                                document.pages[idx].originX = fin.rect.x
                                document.pages[idx].originY = fin.rect.y
                                document.pages[idx].width = fin.rect.width
                                document.pages[idx].height = fin.rect.height
                                document.modifiedAt = Date()
                            }
                            pdfDragStartRect = nil
                            liveWhiteboardPDFRect = nil
                        }
                        onSaveDocument(document)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                            committedWhiteboardPDFOverrides.removeValue(forKey: page.id)
                        }
                    }
            )
            .position(x: corner.0 * width, y: corner.1 * height)
        }
    }

    private func whiteboardPDFSelectedActionPill(pageID: UUID) -> some View {
        let current = document.pages.first(where: { $0.id == pageID })
        return HStack(spacing: 12) {
            Text("PDF Page \((current?.pdfPageIndex ?? 0) + 1)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.primaryText)

            Button {
                guard let current else { return }
                pushUndoSnapshot()
                var copy = current
                copy.id = UUID()
                copy.index = document.pages.count
                copy.originX = (current.originX ?? 0.0) + 28.0
                copy.originY = (current.originY ?? 0.0) + 28.0
                document.pages.append(copy)
                selectedWhiteboardPDFPageID = copy.id
                document.modifiedAt = Date()
                onSaveDocument(document)
            } label: {
                Label("Duplicate", systemImage: "plus.square.on.square")
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.plain)

            Button("Delete", role: .destructive) {
                pushUndoSnapshot()
                document.pages.removeAll { $0.id == pageID }
                for i in document.pages.indices { document.pages[i].index = i }
                selectedWhiteboardPDFPageID = nil
                document.modifiedAt = Date()
                onSaveDocument(document)
            }
            .font(.caption.weight(.semibold))

            Button("Done") {
                selectedWhiteboardPDFPageID = nil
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

    private func isPaperCanvasSticker(_ sticker: StickerObject) -> Bool {
        StickerMiniCanvasAttachmentHelper.isPaperCanvasSticker(sticker)
    }

    private func owningPaperSticker(for point: Vec2, pageIndex: Int) -> StickerObject? {
        StickerMiniCanvasAttachmentHelper.owningPaperSticker(
            for: point,
            pageIndex: pageIndex,
            in: document.stickers,
            layoutMode: document.layoutMode
        )
    }

    private func attachedStrokeIDs(for stickerIDs: Set<UUID>) -> Set<UUID> {
        guard !stickerIDs.isEmpty else { return [] }
        return Set(document.strokes.compactMap { st in
            guard let pid = st.parentStickerID, stickerIDs.contains(pid) else { return nil }
            return st.id
        })
    }

    private func attachedShapeIDs(for stickerIDs: Set<UUID>) -> Set<UUID> {
        guard !stickerIDs.isEmpty else { return [] }
        return Set(document.shapes.compactMap { sh in
            guard let pid = sh.parentStickerID, stickerIDs.contains(pid) else { return nil }
            return sh.id
        })
    }

    private func attachedTextBoxIDs(for stickerIDs: Set<UUID>) -> Set<UUID> {
        guard !stickerIDs.isEmpty else { return [] }
        return Set(document.textBoxes.compactMap { tb in
            guard let pid = tb.parentStickerID, stickerIDs.contains(pid) else { return nil }
            return tb.id
        })
    }

    private func hasAttachedMiniCanvasItems(stickerID: UUID) -> Bool {
        document.strokes.contains { $0.parentStickerID == stickerID } ||
        document.shapes.contains { $0.parentStickerID == stickerID } ||
        document.textBoxes.contains { $0.parentStickerID == stickerID }
    }

    private var lassoHasDetachableMiniCanvasItems: Bool {
        let sSet = Set(lassoSelectedStrokeIDs)
        let shSet = Set(lassoSelectedShapeIDs)
        let tbSet = Set(lassoSelectedTextBoxIDs)
        let stSet = Set(lassoSelectedStickerIDs)
        return document.strokes.contains { $0.parentStickerID != nil && (sSet.contains($0.id) || $0.parentStickerID.map { stSet.contains($0) } == true) } ||
               document.shapes.contains { $0.parentStickerID != nil && (shSet.contains($0.id) || $0.parentStickerID.map { stSet.contains($0) } == true) } ||
               document.textBoxes.contains { $0.parentStickerID != nil && (tbSet.contains($0.id) || $0.parentStickerID.map { stSet.contains($0) } == true) }
    }

    private func detachMiniCanvasItems(fromStickerID stickerID: UUID) {
        pushUndoSnapshot()
        for i in document.strokes.indices where document.strokes[i].parentStickerID == stickerID {
            document.strokes[i].parentStickerID = nil
        }
        for i in document.shapes.indices where document.shapes[i].parentStickerID == stickerID {
            document.shapes[i].parentStickerID = nil
        }
        for i in document.textBoxes.indices where document.textBoxes[i].parentStickerID == stickerID {
            document.textBoxes[i].parentStickerID = nil
        }
        document.modifiedAt = Date()
        onSaveDocument(document)
        showToast("Detached items from sticker — now independent")
    }

    private func detachLassoMiniCanvasItems() {
        pushUndoSnapshot()
        let sSet = Set(lassoSelectedStrokeIDs)
        let shSet = Set(lassoSelectedShapeIDs)
        let tbSet = Set(lassoSelectedTextBoxIDs)
        let stSet = Set(lassoSelectedStickerIDs)
        for i in document.strokes.indices {
            guard let pid = document.strokes[i].parentStickerID else { continue }
            if sSet.contains(document.strokes[i].id) || stSet.contains(pid) {
                document.strokes[i].parentStickerID = nil
            }
        }
        for i in document.shapes.indices {
            guard let pid = document.shapes[i].parentStickerID else { continue }
            if shSet.contains(document.shapes[i].id) || stSet.contains(pid) {
                document.shapes[i].parentStickerID = nil
            }
        }
        for i in document.textBoxes.indices {
            guard let pid = document.textBoxes[i].parentStickerID else { continue }
            if tbSet.contains(document.textBoxes[i].id) || stSet.contains(pid) {
                document.textBoxes[i].parentStickerID = nil
            }
        }
        document.modifiedAt = Date()
        onSaveDocument(document)
        showToast("Detached from sticker")
    }

    private func commitDirectStickerChildDrag(stickerID: UUID, delta d: Vec2) {
        guard abs(d.x) > 0.05 || abs(d.y) > 0.05 else { return }
        var strokesChanged = false
        for i in document.strokes.indices where document.strokes[i].parentStickerID == stickerID {
            strokesChanged = true
            for j in document.strokes[i].segments.indices {
                document.strokes[i].segments[j].p0 = document.strokes[i].segments[j].p0 + d
                document.strokes[i].segments[j].cp1 = document.strokes[i].segments[j].cp1 + d
                document.strokes[i].segments[j].cp2 = document.strokes[i].segments[j].cp2 + d
                document.strokes[i].segments[j].p1 = document.strokes[i].segments[j].p1 + d
            }
            document.strokes[i].recomputeBounds()
        }
        var shapeOv: [UUID: ShapeObject] = lassoCommittedShapeOverrides
        for i in document.shapes.indices where document.shapes[i].parentStickerID == stickerID && !document.shapes[i].isLocked {
            document.shapes[i].rect.x += d.x
            document.shapes[i].rect.y += d.y
            if let ls = document.shapes[i].lineStart, let le = document.shapes[i].lineEnd {
                document.shapes[i].lineStart = ls + d
                document.shapes[i].lineEnd = le + d
            }
            if let cp = document.shapes[i].controlPoint {
                document.shapes[i].controlPoint = cp + d
            }
            for eIdx in document.shapes[i].erasedPaths.indices {
                document.shapes[i].erasedPaths[eIdx].points = document.shapes[i].erasedPaths[eIdx].points.map { $0 + d }
            }
            shapeOv[document.shapes[i].id] = document.shapes[i]
        }
        lassoCommittedShapeOverrides = shapeOv

        var boxOv: [UUID: RectD] = committedTextBoxOverrides
        for i in document.textBoxes.indices where document.textBoxes[i].parentStickerID == stickerID && !document.textBoxes[i].isLocked {
            document.textBoxes[i].rect.x += d.x
            document.textBoxes[i].rect.y += d.y
            boxOv[document.textBoxes[i].id] = document.textBoxes[i].rect
        }
        committedTextBoxOverrides = boxOv
        if strokesChanged {
            spatialIndex.rebuild(from: document.strokes)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            for id in shapeOv.keys { lassoCommittedShapeOverrides.removeValue(forKey: id) }
            for id in boxOv.keys { committedTextBoxOverrides.removeValue(forKey: id) }
        }
    }

    private func stickerSelectedActionPill(stickerID: UUID) -> some View {
        let currentSticker = document.stickers.first(where: { $0.id == stickerID })
        let hasAttached = hasAttachedMiniCanvasItems(stickerID: stickerID)
        return HStack(spacing: 12) {
            Text(currentSticker.map { isPaperCanvasSticker($0) } == true ? "Paper Sticker" : "Sticker")
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.primaryText)

            if hasAttached {
                Button {
                    detachMiniCanvasItems(fromStickerID: stickerID)
                } label: {
                    Label("Detach Text", systemImage: "rectangle.on.rectangle.slash")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.orange.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            Menu {
                if hasAttached {
                    Button("Ungroup / Detach Text") {
                        detachMiniCanvasItems(fromStickerID: stickerID)
                    }
                    Divider()
                }
                Button((currentSticker?.isLocked ?? false) ? "Unlock Sticker" : "Lock Sticker") {
                    guard let i = document.stickers.firstIndex(where: { $0.id == stickerID }) else { return }
                    pushUndoSnapshot()
                    document.stickers[i].isLocked.toggle()
                    document.modifiedAt = Date()
                    onSaveDocument(document)
                }
                Divider()
                layerOrderingMenuContent { action in
                    pushUndoSnapshot()
                    applyUnifiedLayerOrder(selectedStickerIDs: [stickerID], action: action)
                    document.modifiedAt = Date()
                    onSaveDocument(document)
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.pillIcon)
            }
            Button("Delete", role: .destructive) {
                pushUndoSnapshot()
                document.stickers.removeAll { $0.id == stickerID }
                document.strokes.removeAll { $0.parentStickerID == stickerID }
                document.shapes.removeAll { $0.parentStickerID == stickerID }
                document.textBoxes.removeAll { $0.parentStickerID == stickerID }
                spatialIndex.rebuild(from: document.strokes)
                selectedStickerID = nil
                document.modifiedAt = Date()
                onSaveDocument(document)
            }
            .font(.caption.weight(.semibold))
            Button("Done") {
                selectedStickerID = nil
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

    private func mediaEmbedSelectedActionPill(embedID: UUID) -> some View {
        let current = document.mediaEmbeds.first(where: { $0.id == embedID })
        return HStack(spacing: 12) {
            Text(current?.kind == .webArticle ? "Web Article" : "Video")
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.primaryText)
            if let current {
                Button("Open") {
                    openMediaEmbed(current)
                }
                .font(.caption.weight(.semibold))
            }
            Menu {
                Button((current?.isLocked ?? false) ? "Unlock Card" : "Lock Card") {
                    guard let i = document.mediaEmbeds.firstIndex(where: { $0.id == embedID }) else { return }
                    pushUndoSnapshot()
                    document.mediaEmbeds[i].isLocked.toggle()
                    document.modifiedAt = Date()
                    onSaveDocument(document)
                }
                Divider()
                layerOrderingMenuContent { action in
                    pushUndoSnapshot()
                    applyUnifiedLayerOrder(selectedMediaIDs: [embedID], action: action)
                    document.modifiedAt = Date()
                    onSaveDocument(document)
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.pillIcon)
            }
            Button("Delete", role: .destructive) {
                pushUndoSnapshot()
                NotificationCenter.default.post(name: .veritasStopMediaEmbed, object: Set([embedID]))
                document.mediaEmbeds.removeAll { $0.id == embedID }
                selectedMediaEmbedID = nil
                document.modifiedAt = Date()
                onSaveDocument(document)
            }
            .font(.caption.weight(.semibold))
            Button("Done") {
                selectedMediaEmbedID = nil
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

    private func dismissPrimaryEditor() {
        if audioManager.isRecording, let track = audioManager.stopRecording() {
            document.audioTracks.append(track)
            document.modifiedAt = Date()
        }
        syncLastViewportToDocument(size: containerSize)
        didExplicitlyDismiss = true
        onSaveDocument(document)
        onDismissWithDocument(document)
    }

    private var noteSwitcherDrawerOverlay: some View {
        let liveSummaries = (store.loadManifestOrBootstrap().summaries.isEmpty ? allSummaries : store.loadManifestOrBootstrap().summaries)
            .sorted { $0.modifiedAt > $1.modifiedAt }
        return HStack {
            MultiNoteSwitcherDrawer(
                summaries: liveSummaries,
                currentPrimaryID: document.id,
                secondaryNoteID: secondaryDocument?.id,
                palette: palette,
                onOpenPrimary: { chosenID in
                    if chosenID == document.id {
                        showNoteSwitcher = false
                        return
                    }
                    if let sec = secondaryDocument, sec.id == chosenID {
                        let oldPri = document
                        onSaveDocument(oldPri)
                        try? store.saveDocument(sec)
                        undoStack.removeAll()
                        redoStack.removeAll()
                        canSplitUndo = false
                        canSplitRedo = false
                        clearLassoSelection()
                        document = sec
                        secondaryDocument = oldPri
                        focusedSplitPaneIsSecondary = false
                        spatialIndex.rebuild(from: document.strokes)
                        ocrIndexer.indexEntireDocument(document)
                        showNoteSwitcher = false
                        return
                    }
                    if let loaded = try? store.loadDocument(id: chosenID) {
                        onSaveDocument(document)
                        undoStack.removeAll()
                        redoStack.removeAll()
                        clearLassoSelection()
                        selectedShapeID = nil
                        selectedTextBoxID = nil
                        selectedImageID = nil
                        selectedStickerID = nil
                        selectedMediaEmbedID = nil
                        selectedWhiteboardPDFPageID = nil
                        document = loaded
                        focusedSplitPaneIsSecondary = false
                        spatialIndex.rebuild(from: document.strokes)
                        ocrIndexer.indexEntireDocument(document)
                        showNoteSwitcher = false
                    }
                },
                onOpenSecondary: { chosenID in
                    if chosenID == document.id {
                        showToast("Note is already open on the left side")
                        return
                    }
                    if let loaded = try? store.loadDocument(id: chosenID) {
                        canSplitUndo = false
                        canSplitRedo = false
                        secondaryDocument = loaded
                        focusedSplitPaneIsSecondary = true
                        showNoteSwitcher = false
                    }
                },
                onCloseSecondary: {
                    if let sec = secondaryDocument {
                        try? store.saveDocument(sec)
                    }
                    secondaryDocument = nil
                },
                onDismiss: { showNoteSwitcher = false }
            )
            Spacer()
        }
        .background(Color.black.opacity(0.24).ignoresSafeArea().onTapGesture { showNoteSwitcher = false })
        .transition(.move(edge: .leading))
        .zIndex(40)
    }

    private func insertTableAtViewportCenter(at optionalCanvasPoint: Vec2? = nil) {
        let center = optionalCanvasPoint ?? viewport.viewToCanvas(CGPoint(x: containerSize.width * 0.5, y: containerSize.height * 0.45))
        let rawRect = RectD(x: center.x - 160, y: center.y - 60, width: 320, height: 120)
        let clamped = clampedEmbedRect(rawRect)
        pushUndoSnapshot()
        hideNewNoteQuickBar = true
        let tbl = VeritasTableObject(
            rect: clamped.rect,
            rows: 3,
            columns: 3,
            pageIndex: clamped.pageIndex
        )
        document.tables.append(tbl)
        selectedTableID = tbl.id
        editingTableCell = VeritasTableCellSelection(tableID: tbl.id, row: 0, col: 0)
        document.modifiedAt = Date()
        onSaveDocument(document)
    }

    private var activeCompassStrokeTool: InkToolKind {
        switch activeTool {
        case .pencil: return .pencil
        case .highlighter: return .highlighter
        case .fountain: return .fountain
        case .calligraphy: return .calligraphy
        default: return .pen
        }
    }

    private var compassOverlayLayer: some View {
        CompassOverlayView(
            isPresented: $showCompassOverlay,
            centerCanvas: $compassCenterCanvas,
            radiusCanvas: $compassRadiusCanvas,
            viewport: viewport,
            strokeTool: activeCompassStrokeTool,
            strokeColor: activeStrokeColor,
            strokeWidth: activeStrokeWidth,
            dashPattern: styleState.dashPattern,
            isDarkPaper: document.paperColor.isDarkPaper,
            contentMatchesTheme: settings.contentMatchesTheme,
            pageIndex: pageIndex(at: compassCenterCanvas),
            palette: palette,
            onCommitArcStroke: { stroke in
                pushUndoSnapshot()
                hideNewNoteQuickBar = true
                document.strokes.append(stroke)
                spatialIndex.insert(stroke)
                document.modifiedAt = Date()
                scheduleOCRAndSave(pageIndex: stroke.pageIndex)
            }
        )
    }

    @ViewBuilder
    private func auxiliaryOverlaysLayer(containerSize: CGSize) -> some View {
        if let lpPt = longPressCanvasMenuPoint {
            longPressCanvasActionBar(at: lpPt, containerSize: containerSize)
        }

        if showPinsPanel {
            VStack {
                HStack {
                    Spacer()
                    PinsFloatingPanel(
                        isPresented: $showPinsPanel,
                        pins: document.pins,
                        palette: palette,
                        onAddPinAtCenter: {
                            let center = viewport.viewToCanvas(CGPoint(x: containerSize.width * 0.5, y: containerSize.height * 0.45))
                            createAndEditPin(at: center)
                        },
                        onJumpToPin: { pin in
                            jumpToCanvasPin(pin, containerSize: containerSize)
                        },
                        onEditPin: { id in
                            if let pin = document.pins.first(where: { $0.id == id }) {
                                jumpToCanvasPin(pin, containerSize: containerSize)
                            }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                                editingPinID = id
                            }
                        }
                    )
                    .padding(.top, 58)
                    .padding(.trailing, 18)
                }
                Spacer()
            }
            .zIndex(47)
        }

        if showCalculator {
            FloatingCalculatorView(
                isPresented: $showCalculator,
                palette: palette
            )
            .zIndex(48)
        }
    }

    private func insertMindMapAtViewportCenter(at optionalCanvasPoint: Vec2? = nil) {
        let center = optionalCanvasPoint ?? viewport.viewToCanvas(CGPoint(x: containerSize.width * 0.5, y: containerSize.height * 0.45))
        let pIdx = pageIndex(at: center)
        pushUndoSnapshot()
        hideNewNoteQuickBar = true
        let map = VeritasMindMapObject.starterMap(centeredAt: center, pageIndex: pIdx)
        document.mindMaps.append(map)
        if let root = map.nodes.first(where: { $0.parentId == nil }) {
            selectedMindMapNodeRef = VeritasMindMapNodeSelection(mapID: map.id, nodeID: root.id)
        }
        document.modifiedAt = Date()
        onSaveDocument(document)
    }

    private func createAndEditPin(at canvasPoint: Vec2) {
        let pIdx = pageIndex(at: canvasPoint)
        pushUndoSnapshot()
        let nextNum = document.pins.count + 1
        let pin = VeritasPinObject(
            title: "Pin \(nextNum)",
            showTitle: false,
            iconName: "pin.fill",
            color: ColorRGBA(hex: "#F59E0B"),
            position: canvasPoint,
            zoomLock: false,
            savedZoom: Double(viewport.zoom),
            pageIndex: pIdx
        )
        document.pins.append(pin)
        editingPinID = pin.id
        document.modifiedAt = Date()
        onSaveDocument(document)
    }

    private func jumpToCanvasPin(_ pin: VeritasPinObject, containerSize: CGSize) {
        let targetZoom = pin.zoomLock ? CGFloat(min(max(pin.savedZoom, 0.25), 5.0)) : viewport.zoom
        let anchorXFrac: CGFloat
        let anchorYFrac: CGFloat
        switch pin.jumpAnchorRaw {
        case 0: // Top Left
            anchorXFrac = 0.20
            anchorYFrac = 0.22
        case 2: // Top Center
            anchorXFrac = 0.50
            anchorYFrac = 0.22
        default: // Center
            anchorXFrac = 0.50
            anchorYFrac = 0.45
        }
        let ox = containerSize.width * anchorXFrac - CGFloat(pin.position.x) * targetZoom
        let oy = containerSize.height * anchorYFrac - CGFloat(pin.position.y) * targetZoom
        withAnimation(.easeInOut(duration: 0.28)) {
            viewport = clampedViewport(
                CanvasViewportTransform(offset: CGPoint(x: ox, y: oy), zoom: targetZoom),
                containerWidth: containerSize.width
            )
        }
        if document.layoutMode != .whiteboard {
            currentPageIndex = pageIndex(at: pin.position)
        }
    }

    private func longPressCanvasActionBar(at canvasPt: Vec2, containerSize: CGSize) -> some View {
        let pt = viewport.canvasToView(canvasPt)
        let clampedX = min(max(130, pt.x), max(130, containerSize.width - 130))
        let clampedY = max(72, pt.y - 46)
        return HStack(spacing: 12) {
            if copiedLassoPayload != nil || copiedTextBoxPayload != nil {
                Button {
                    longPressCanvasMenuPoint = nil
                    pasteClipboardAtCanvasPoint(canvasPt)
                } label: {
                    VStack(spacing: 2) {
                        Image(systemName: "doc.on.clipboard")
                        Text("Paste").font(.system(size: 10, weight: .semibold))
                    }
                }
                .buttonStyle(.plain)
            }

            Button {
                longPressCanvasMenuPoint = nil
                createAndEditPin(at: canvasPt)
            } label: {
                VStack(spacing: 2) {
                    Image(systemName: "pin.fill")
                    Text("Pin").font(.system(size: 10, weight: .semibold))
                }
            }
            .buttonStyle(.plain)

            Button {
                longPressCanvasMenuPoint = nil
                insertTableAtViewportCenter(at: canvasPt)
            } label: {
                VStack(spacing: 2) {
                    Image(systemName: "tablecells")
                    Text("Table").font(.system(size: 10, weight: .semibold))
                }
            }
            .buttonStyle(.plain)

            Button {
                longPressCanvasMenuPoint = nil
                insertMindMapAtViewportCenter(at: canvasPt)
            } label: {
                VStack(spacing: 2) {
                    Image(systemName: "point.3.connected.trianglepath.dotted")
                    Text("Mind Map").font(.system(size: 10, weight: .semibold))
                }
            }
            .buttonStyle(.plain)

            Button {
                longPressCanvasMenuPoint = nil
                handleTapTextCanvas(at: canvasPt)
            } label: {
                VStack(spacing: 2) {
                    Image(systemName: "textformat")
                    Text("Text").font(.system(size: 10, weight: .semibold))
                }
            }
            .buttonStyle(.plain)

            Button {
                longPressCanvasMenuPoint = nil
                showInsertActionDialog = true
            } label: {
                VStack(spacing: 2) {
                    Image(systemName: "photo.on.rectangle")
                    Text("Media").font(.system(size: 10, weight: .semibold))
                }
            }
            .buttonStyle(.plain)

            Button {
                longPressCanvasMenuPoint = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.secondary)
                    .padding(4)
            }
            .buttonStyle(.plain)
        }
        .font(.system(size: 14, weight: .semibold))
        .foregroundStyle(palette.primaryText)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(palette.pillBackground, in: Capsule())
        .overlay(Capsule().stroke(palette.pillBorder, lineWidth: 1))
        .shadow(color: .black.opacity(0.24), radius: 10, y: 4)
        .position(x: clampedX, y: clampedY)
    }

    private func exportVectorPDFToShareSheet(fromSecondary: Bool = false) {
        let targetDoc = (fromSecondary ? secondaryDocument : nil) ?? document
        let targetDir = (fromSecondary && secondaryDocument != nil) ? store.assetDirectory(for: targetDoc.id) : assetDirectory
        let data = PDFAndExportManager.exportVectorPDF(document: targetDoc, assetDirectory: targetDir)
        let safeTitle = targetDoc.title.replacingOccurrences(of: "/", with: "-")
        let outURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(safeTitle).pdf")
        do {
            try data.write(to: outURL, options: .atomic)
            sharePDFURL = outURL
        } catch {
            showToast("Export failed")
        }
    }

    private func exportVeritasNoteToShareSheet(fromSecondary: Bool = false) {
        let targetDoc = (fromSecondary ? secondaryDocument : nil) ?? document
        let targetDir = (fromSecondary && secondaryDocument != nil) ? store.assetDirectory(for: targetDoc.id) : assetDirectory
        do {
            let data = try PDFAndExportManager.exportVeritasArchive(document: targetDoc, assetDirectory: targetDir)
            let safeTitle = targetDoc.title.replacingOccurrences(of: "/", with: "-")
            let outURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(safeTitle).veritas")
            try data.write(to: outURL, options: .atomic)
            sharePDFURL = outURL
        } catch {
            showToast("Veritas export failed")
        }
    }

    private enum LayerOrderAction {
        case bringForward, bringToFront, sendBackward, sendToBack
    }

    private enum UnifiedLayerSlotKind {
        case shape(Int)
        case image(Int)
        case sticker(Int)
        case ink
        case media(Int)
        case textBox(Int)
    }

    private func applyUnifiedLayerOrder(
        selectedStrokeIDs: Set<UUID> = [],
        selectedShapeIDs: Set<UUID> = [],
        selectedTextBoxIDs: Set<UUID> = [],
        selectedImageIDs: Set<UUID> = [],
        selectedStickerIDs: Set<UUID> = [],
        selectedMediaIDs: Set<UUID> = [],
        action: LayerOrderAction
    ) {
        if !selectedStrokeIDs.isEmpty {
            reorderItems(&document.strokes, selectedIDs: selectedStrokeIDs, action: action)
        }
        if !selectedShapeIDs.isEmpty {
            reorderItems(&document.shapes, selectedIDs: selectedShapeIDs, action: action)
        }
        if !selectedTextBoxIDs.isEmpty {
            reorderItems(&document.textBoxes, selectedIDs: selectedTextBoxIDs, action: action)
        }
        if !selectedImageIDs.isEmpty {
            reorderItems(&document.images, selectedIDs: selectedImageIDs, action: action)
        }
        if !selectedStickerIDs.isEmpty {
            reorderItems(&document.stickers, selectedIDs: selectedStickerIDs, action: action)
        }
        if !selectedMediaIDs.isEmpty {
            reorderItems(&document.mediaEmbeds, selectedIDs: selectedMediaIDs, action: action)
        }

        struct LayerNode {
            let kind: UnifiedLayerSlotKind
            let zOrder: Double
            let tieGroup: Int
            let arrayIndex: Int
            let isSelected: Bool
        }

        var nodes: [LayerNode] = []
        nodes.reserveCapacity(
            document.shapes.count + document.images.count + document.stickers.count +
            document.mediaEmbeds.count + document.textBoxes.count + 1
        )
        for i in document.images.indices {
            nodes.append(LayerNode(
                kind: .image(i),
                zOrder: document.images[i].zOrder,
                tieGroup: 0,
                arrayIndex: i,
                isSelected: selectedImageIDs.contains(document.images[i].id)
            ))
        }
        for i in document.stickers.indices {
            nodes.append(LayerNode(
                kind: .sticker(i),
                zOrder: document.stickers[i].zOrder,
                tieGroup: 1,
                arrayIndex: i,
                isSelected: selectedStickerIDs.contains(document.stickers[i].id)
            ))
        }
        for i in document.shapes.indices {
            nodes.append(LayerNode(
                kind: .shape(i),
                zOrder: document.shapes[i].zOrder,
                tieGroup: 2,
                arrayIndex: i,
                isSelected: selectedShapeIDs.contains(document.shapes[i].id)
            ))
        }
        nodes.append(LayerNode(
            kind: .ink,
            zOrder: document.inkZOrder,
            tieGroup: 3,
            arrayIndex: 0,
            isSelected: !selectedStrokeIDs.isEmpty
        ))
        for i in document.mediaEmbeds.indices {
            nodes.append(LayerNode(
                kind: .media(i),
                zOrder: document.mediaEmbeds[i].zOrder,
                tieGroup: 4,
                arrayIndex: i,
                isSelected: selectedMediaIDs.contains(document.mediaEmbeds[i].id)
            ))
        }
        for i in document.textBoxes.indices {
            nodes.append(LayerNode(
                kind: .textBox(i),
                zOrder: document.textBoxes[i].zOrder,
                tieGroup: 5,
                arrayIndex: i,
                isSelected: selectedTextBoxIDs.contains(document.textBoxes[i].id)
            ))
        }

        guard nodes.contains(where: { $0.isSelected }), nodes.count > 1 else { return }

        nodes.sort { lhs, rhs in
            if abs(lhs.zOrder - rhs.zOrder) > 0.0001 { return lhs.zOrder < rhs.zOrder }
            if lhs.tieGroup != rhs.tieGroup { return lhs.tieGroup < rhs.tieGroup }
            return lhs.arrayIndex < rhs.arrayIndex
        }

        switch action {
        case .bringToFront:
            let nonSel = nodes.filter { !$0.isSelected }
            let sel = nodes.filter { $0.isSelected }
            nodes = nonSel + sel
        case .sendToBack:
            let sel = nodes.filter { $0.isSelected }
            let nonSel = nodes.filter { !$0.isSelected }
            nodes = sel + nonSel
        case .bringForward:
            for i in stride(from: nodes.count - 2, through: 0, by: -1) {
                if nodes[i].isSelected && !nodes[i + 1].isSelected {
                    nodes.swapAt(i, i + 1)
                }
            }
        case .sendBackward:
            for i in 1..<nodes.count {
                if nodes[i].isSelected && !nodes[i - 1].isSelected {
                    nodes.swapAt(i, i - 1)
                }
            }
        }

        for (idx, node) in nodes.enumerated() {
            let z = Double(idx)
            switch node.kind {
            case .shape(let i): document.shapes[i].zOrder = z
            case .image(let i): document.images[i].zOrder = z
            case .sticker(let i): document.stickers[i].zOrder = z
            case .ink: document.inkZOrder = z
            case .media(let i): document.mediaEmbeds[i].zOrder = z
            case .textBox(let i): document.textBoxes[i].zOrder = z
            }
        }
    }

    private func reorderItems<T: Identifiable>(_ array: inout [T], selectedIDs: Set<UUID>, action: LayerOrderAction) where T.ID == UUID {
        guard !selectedIDs.isEmpty, array.count > 1 else { return }
        switch action {
        case .bringToFront:
            let nonSel = array.filter { !selectedIDs.contains($0.id) }
            let sel = array.filter { selectedIDs.contains($0.id) }
            array = nonSel + sel
        case .sendToBack:
            let sel = array.filter { selectedIDs.contains($0.id) }
            let nonSel = array.filter { !selectedIDs.contains($0.id) }
            array = sel + nonSel
        case .bringForward:
            for i in stride(from: array.count - 2, through: 0, by: -1) {
                if selectedIDs.contains(array[i].id) && !selectedIDs.contains(array[i + 1].id) {
                    array.swapAt(i, i + 1)
                }
            }
        case .sendBackward:
            for i in 1..<array.count {
                if selectedIDs.contains(array[i].id) && !selectedIDs.contains(array[i - 1].id) {
                    array.swapAt(i, i - 1)
                }
            }
        }
    }

    @ViewBuilder
    private func layerOrderingMenuContent(onOrder: @escaping (LayerOrderAction) -> Void) -> some View {
        Button {
            onOrder(.bringForward)
        } label: {
            Label("Bring Forward", systemImage: "square.2.layers.3d.top.filled")
        }
        Button {
            onOrder(.bringToFront)
        } label: {
            Label("Bring to Front", systemImage: "square.3.layers.3d.top.filled")
        }
        Button {
            onOrder(.sendBackward)
        } label: {
            Label("Send Backward", systemImage: "square.2.layers.3d.bottom.filled")
        }
        Button {
            onOrder(.sendToBack)
        } label: {
            Label("Send to Back", systemImage: "square.3.layers.3d.bottom.filled")
        }
    }

    private func fontPickerPopover(boxID: UUID, currentFontFamily: String) -> some View {
        let trimmed = fontSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = trimmed.isEmpty
            ? Self.allSystemFontFamilies
            : Self.allSystemFontFamilies.filter { $0.localizedCaseInsensitiveContains(trimmed) }
        return NavigationStack {
            List(filtered, id: \.self) { fam in
                Button {
                    if let i = document.textBoxes.firstIndex(where: { $0.id == boxID }) {
                        document.textBoxes[i].fontFamily = fam
                        onSaveDocument(document)
                    }
                    showTextFontPopover = false
                } label: {
                    HStack {
                        Text(fam)
                            .font(fam == "Inter" ? .body : .custom(fam, size: 15))
                            .foregroundStyle(.primary)
                        Spacer()
                        if fam == currentFontFamily {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.tint)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .searchable(text: $fontSearchQuery, prompt: "Search fonts (\(Self.allSystemFontFamilies.count))")
            .navigationTitle("Fonts")
            .navigationBarTitleDisplayMode(.inline)
        }
        .frame(width: 280, height: 380)
    }

    private func isPageBackgroundDark(atPageIndex pageIndex: Int) -> Bool {
        let isPDFPage = document.pages.indices.contains(pageIndex) && document.pages[pageIndex].pdfAssetFilename != nil
        if isPDFPage { return false }
        return document.paperColor.isDarkPaper
    }

    private func displayTextColor(for box: NoteTextBox) -> ColorRGBA {
        let isPDFPage = document.pages.indices.contains(box.pageIndex) && document.pages[box.pageIndex].pdfAssetFilename != nil
        if isPDFPage {
            // PDF paper is always bright white even on dark paper notes
            return box.color
        }
        if document.paperColor.isDarkPaper && settings.contentMatchesTheme {
            return box.color.invertedForDarkPaper()
        }
        return box.color
    }

    private func contrastingTextColorForStorage(atPageIndex pageIndex: Int) -> ColorRGBA {
        let isDarkBG = isPageBackgroundDark(atPageIndex: pageIndex)
        if isDarkBG && settings.contentMatchesTheme {
            // Inverted storage renders `.black` as bright crisp white on dark paper
            return .black
        }
        return isDarkBG ? .white : .black
    }

    private func canonicalDefaultInkForCurrentTheme() -> ColorRGBA {
        contrastingTextColorForStorage(atPageIndex: currentPageIndex)
    }

    private func canonicalColorForStorage(_ rawColor: ColorRGBA) -> ColorRGBA {
        // Keep colors stored in canonical light-paper coordinates when contentMatchesTheme is enabled
        rawColor
    }

    private func syncDefaultColorsToThemeIfNeeded() {
        let isDarkPage = document.paperColor.isDarkPaper
        if isDarkPage && settings.contentMatchesTheme {
            if styleState.penColor == .white {
                styleState.penColor = .black
            }
        } else if isDarkPage && !settings.contentMatchesTheme {
            if styleState.penColor == .black {
                styleState.penColor = .white
            }
        } else {
            if styleState.penColor == .white {
                styleState.penColor = .black
            }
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
    let activeCompassGeometry: ActiveCompassGeometry?
    let calibrationPreset: InkCalibrationPreset
    let settings: VeritasSettings
    let palette: VeritasThemePalette
    let audioPlaybackHighlightTime: Double?
    let activeAudioTimeProvider: () -> Double?
    let pageIndexForPoint: (Vec2) -> Int
    let pageBoundsForPoint: ((Vec2) -> RectD?)?
    var isActiveSplitPane: Bool = true
    var shouldResignFirstResponderOnTouch: Bool = false

    let onViewportChange: (CanvasViewportTransform) -> Void
    let onCommitStroke: (InkStroke) -> Void
    let onHoldShapeSnap: (InkStroke) -> Void
    let onCommitHoldSnappedLine: (Vec2, Vec2, ColorRGBA, Double, InkDashPattern, Int) -> Void
    let onStartDrawingInteraction: () -> Void
    let onCreateInteractiveShape: (GeometricShapeKind, RectD, Vec2?, Vec2?) -> Void
    let onBeginEraseGesture: () -> Void
    let onEraseWhole: ([UUID]) -> Void
    let onPartialErase: ([UUID], [InkStroke]) -> Void
    let onFlushEraseBatch: ([UUID], [InkStroke]) -> Void
    let onEraseShapesAndTapes: (Vec2, Vec2, Double, EraserMode) -> Void
    let onEndEraseGesture: () -> Void
    let onCompleteLasso: ([Vec2], [UUID]) -> Void
    let onUpdateLassoDrag: (Vec2, Bool) -> Void
    let onClearLassoSelection: () -> Void
    let onTapStrokeAudio: (Double) -> Void
    let onCreateTapeStrip: ([Vec2]) -> Void
    let onTapTapeStrip: (UUID) -> Void
    let onTapTextCanvas: (Vec2) -> Void
    let onSingleFingerTapCanvas: (Vec2) -> Void
    let onTapFillShape: (Vec2) -> Void
    let onTwoFingerUndo: () -> Void
    let onThreeFingerRedo: () -> Void
    let onPencilDoubleTap: () -> Void
    let onPencilSqueezePalette: (CGPoint?) -> Void
    let onMultiNoteSwitcher: () -> Void
    let onLongPressBlankCanvas: (Vec2) -> Void
    let viewportExternal: CanvasViewportTransform

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> InkCanvasView {
        AppLogManager.shared.logSync(.info, category: "CANVAS", "Creating InkCanvasView")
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
        canvas.activeCompassGeometry = activeCompassGeometry
        canvas.calibrationPreset = calibrationPreset
        canvas.settings = settings
        canvas.spatialIndex = spatialIndex
        canvas.activeAudioOffsetProvider = activeAudioTimeProvider
        canvas.pageHeightProvider = pageIndexForPoint
        canvas.pageBoundsForPoint = pageBoundsForPoint
        canvas.isActiveSplitPane = isActiveSplitPane
        canvas.shouldResignFirstResponderOnTouch = shouldResignFirstResponderOnTouch
        canvas.hasErasableShapesOrTapes = !document.shapes.isEmpty || !document.tapes.isEmpty
        canvas.setPanOneFingerEnabled(activeTool == .pan || settings.fingerPansOnly)

        if let renderer = canvas.renderer {
            let isPaperDark = document.paperColor.isDarkPaper
            let needsRedraw = (
                coordinator.lastDocID != document.id ||
                coordinator.lastDocModifiedAt != document.modifiedAt ||
                coordinator.lastStrokeCount != document.strokes.count ||
                coordinator.lastDarkPaper != isPaperDark ||
                coordinator.lastContentMatchesTheme != settings.contentMatchesTheme ||
                coordinator.lastHighlighterBehind != document.isHighlighterBehindText ||
                coordinator.lastSelectedIDs != selectedStrokeIDs ||
                coordinator.lastTranslation != selectedStrokeTranslation ||
                coordinator.lastViewport != viewportExternal ||
                coordinator.lastAudioHighlight != audioPlaybackHighlightTime
            )
            coordinator.lastDocID = document.id
            coordinator.lastDocModifiedAt = document.modifiedAt
            let strokeCountChanged = (coordinator.lastStrokeCount != document.strokes.count)
            coordinator.lastStrokeCount = document.strokes.count
            coordinator.lastDarkPaper = isPaperDark
            coordinator.lastContentMatchesTheme = settings.contentMatchesTheme
            coordinator.lastHighlighterBehind = document.isHighlighterBehindText
            coordinator.lastSelectedIDs = selectedStrokeIDs
            coordinator.lastTranslation = selectedStrokeTranslation
            coordinator.lastViewport = viewportExternal
            coordinator.lastAudioHighlight = audioPlaybackHighlightTime

            renderer.isDarkPaper = isPaperDark
            renderer.contentMatchesTheme = settings.contentMatchesTheme
            renderer.isHighlighterBehindText = document.isHighlighterBehindText
            renderer.selectedStrokeIDs = selectedStrokeIDs
            if !canvas.isActivelyDraggingLasso {
                renderer.selectedStrokeTranslation = selectedStrokeTranslation
            }
            renderer.audioPlaybackHighlightTime = audioPlaybackHighlightTime
            if !canvas.isActivelyNavigating {
                if renderer.viewport != viewportExternal {
                    renderer.viewport = canvas.clampedViewport(viewportExternal)
                }
                if needsRedraw || audioPlaybackHighlightTime != nil {
                    canvas.mtkView.setNeedsDisplay()
                }
            } else if needsRedraw && strokeCountChanged {
                canvas.mtkView.setNeedsDisplay()
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, InkCanvasInteractionDelegate {
        var parent: InkCanvasViewRepresentable
        var lastDocID: UUID?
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

        func canvasDidCommitHoldSnappedLine(
            start: Vec2,
            end: Vec2,
            color: ColorRGBA,
            width: Double,
            dashPattern: InkDashPattern,
            pageIndex: Int
        ) {
            parent.onCommitHoldSnappedLine(start, end, color, width, dashPattern, pageIndex)
        }

        func canvasDidStartDrawingInteraction() {
            parent.onStartDrawingInteraction()
        }

        func canvasDidCreateInteractiveShape(kind: GeometricShapeKind, rect: RectD, lineStart: Vec2?, lineEnd: Vec2?) {
            parent.onCreateInteractiveShape(kind, rect, lineStart, lineEnd)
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

        func canvasDidFlushStrokeEraseBatch(removedIDs: [UUID], addedStrokes: [InkStroke]) {
            parent.onFlushEraseBatch(removedIDs, addedStrokes)
        }

        func canvasDidEraseShapesAndTapes(from a: Vec2, to b: Vec2, radius: Double, mode: EraserMode) {
            parent.onEraseShapesAndTapes(a, b, radius, mode)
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

        func canvasDidSingleFingerTapCanvas(at point: Vec2) {
            parent.onSingleFingerTapCanvas(point)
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

        func canvasDidRequestPencilSqueezePalette(at viewPoint: CGPoint?) {
            parent.onPencilSqueezePalette(viewPoint)
        }

        func canvasDidRequestMultiNoteSwitcher() {
            parent.onMultiNoteSwitcher()
        }

        func canvasDidLongPressBlankCanvas(at canvasPoint: Vec2) {
            parent.onLongPressBlankCanvas(canvasPoint)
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
    var liveWhiteboardPDFTransform: (id: UUID, rect: RectD)? = nil
    var committedWhiteboardPDFOverrides: [UUID: RectD] = [:]
    var lassoShiftedPDFPageIDs: Set<UUID> = []
    var lassoDragTranslation: Vec2 = .zero

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> PDFCanvasHostView {
        let v = PDFCanvasHostView()
        v.isUserInteractionEnabled = false
        v.backgroundColor = .clear
        v.isOpaque = false
        v.contentMode = .redraw
        return v
    }

    func updateUIView(_ uiView: PDFCanvasHostView, context: Context) {
        let pageSig = document.pages.map {
            "\($0.id.uuidString)|\($0.pdfAssetFilename ?? "")|\($0.pdfPageIndex ?? -1)|\($0.originX ?? 0)|\($0.originY ?? 0)|\($0.width)|\($0.height)"
        }
        let c = context.coordinator
        let dirty =
            c.lastDocID != document.id ||
            c.lastLayoutMode != document.layoutMode ||
            c.lastPagesSignature != pageSig ||
            c.lastViewport != viewport ||
            c.lastAssetDir != assetDirectory ||
            c.lastLiveID != liveWhiteboardPDFTransform?.id ||
            c.lastLiveRect != liveWhiteboardPDFTransform?.rect ||
            c.lastCommittedOverrides != committedWhiteboardPDFOverrides ||
            c.lastLassoIDs != lassoShiftedPDFPageIDs ||
            c.lastLassoTranslation != lassoDragTranslation

        uiView.document = document
        uiView.viewport = viewport
        uiView.assetDirectory = assetDirectory
        uiView.liveWhiteboardPDFTransform = liveWhiteboardPDFTransform
        uiView.committedWhiteboardPDFOverrides = committedWhiteboardPDFOverrides
        uiView.lassoShiftedPDFPageIDs = lassoShiftedPDFPageIDs
        uiView.lassoDragTranslation = lassoDragTranslation

        if dirty {
            c.lastDocID = document.id
            c.lastLayoutMode = document.layoutMode
            c.lastPagesSignature = pageSig
            c.lastViewport = viewport
            c.lastAssetDir = assetDirectory
            c.lastLiveID = liveWhiteboardPDFTransform?.id
            c.lastLiveRect = liveWhiteboardPDFTransform?.rect
            c.lastCommittedOverrides = committedWhiteboardPDFOverrides
            c.lastLassoIDs = lassoShiftedPDFPageIDs
            c.lastLassoTranslation = lassoDragTranslation
            uiView.setNeedsDisplay()
        }
    }

    final class Coordinator {
        var lastDocID: UUID?
        var lastLayoutMode: CanvasLayoutMode?
        var lastPagesSignature: [String] = []
        var lastViewport = CanvasViewportTransform()
        var lastAssetDir: URL?
        var lastLiveID: UUID?
        var lastLiveRect: RectD?
        var lastCommittedOverrides: [UUID: RectD] = [:]
        var lastLassoIDs: Set<UUID> = []
        var lastLassoTranslation: Vec2 = .zero
    }

    final class PDFCanvasHostView: UIView {
        var document: VeritasDocument?
        var viewport = CanvasViewportTransform()
        var assetDirectory: URL?
        var liveWhiteboardPDFTransform: (id: UUID, rect: RectD)?
        var committedWhiteboardPDFOverrides: [UUID: RectD] = [:]
        var lassoShiftedPDFPageIDs: Set<UUID> = []
        var lassoDragTranslation: Vec2 = .zero
        private var cachedPDFDocs: [String: PDFDocument] = [:]

        private static let renderedPageCache: NSCache<NSString, UIImage> = {
            let c = NSCache<NSString, UIImage>()
            c.countLimit = 48
            return c
        }()

        private static let latestPageCache: NSCache<NSString, UIImage> = {
            let c = NSCache<NSString, UIImage>()
            c.countLimit = 48
            return c
        }()

        override func draw(_ rect: CGRect) {
            guard let document, let assetDirectory, let cg = UIGraphicsGetCurrentContext() else { return }

            var cumulativeY = 0.0
            for page in document.pages {
                let pageOrigin: Vec2
                let pageW: Double
                let pageH: Double
                if document.layoutMode == .whiteboard {
                    let committed = committedWhiteboardPDFOverrides[page.id]
                    if let ov = liveWhiteboardPDFTransform, ov.id == page.id {
                        pageOrigin = Vec2(ov.rect.x, ov.rect.y)
                        pageW = ov.rect.width
                        pageH = ov.rect.height
                    } else if let committed {
                        pageOrigin = Vec2(committed.x, committed.y)
                        pageW = committed.width
                        pageH = committed.height
                    } else if lassoShiftedPDFPageIDs.contains(page.id) {
                        pageOrigin = Vec2((page.originX ?? 0.0) + lassoDragTranslation.x, (page.originY ?? 0.0) + lassoDragTranslation.y)
                        pageW = page.width
                        pageH = page.height
                    } else {
                        pageOrigin = Vec2(page.originX ?? 0.0, page.originY ?? 0.0)
                        pageW = page.width
                        pageH = page.height
                    }
                } else {
                    pageOrigin = Vec2(0.0, cumulativeY)
                    pageW = page.width
                    pageH = page.height
                }
                let origin = viewport.canvasToView(pageOrigin)
                let w = CGFloat(pageW) * viewport.zoom
                let h = CGFloat(pageH) * viewport.zoom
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
                        let isRotated = (pdfPage.rotation % 180 != 0)
                        let uprightW = max(1, isRotated ? crop.height : crop.width)
                        let uprightH = max(1, isRotated ? crop.width : crop.height)

                        let scale = max(contentScaleFactor, window?.screen.scale ?? 2.0)
                        let maxPxDim = max(max(64.0, pageRect.width * scale), max(64.0, pageRect.height * scale))
                        let bucketPx = min(1800, max(512, Int(ceil(maxPxDim / 256.0)) * 256))
                        let exactKey = "\(assetDirectory.lastPathComponent)|\(filename)|\(pdfIdx)|\(bucketPx)" as NSString
                        let latestKey = "\(assetDirectory.lastPathComponent)|\(filename)|\(pdfIdx)|latest" as NSString

                        let isActivelyTransforming = (liveWhiteboardPDFTransform?.id == page.id) ||
                            (lassoShiftedPDFPageIDs.contains(page.id) && (abs(lassoDragTranslation.x) > 0.1 || abs(lassoDragTranslation.y) > 0.1))

                        let bitmap: UIImage?
                        if let exact = Self.renderedPageCache.object(forKey: exactKey) {
                            bitmap = exact
                        } else if isActivelyTransforming, let fastReuse = Self.latestPageCache.object(forKey: latestKey) {
                            bitmap = fastReuse
                        } else {
                            let aspect = uprightH / uprightW
                            let renderW = uprightW >= uprightH ? CGFloat(bucketPx) : max(64, CGFloat(bucketPx) / aspect)
                            let renderH = uprightW >= uprightH ? max(64, CGFloat(bucketPx) * aspect) : CGFloat(bucketPx)
                            let renderSize = CGSize(width: renderW, height: renderH)
                            let format = UIGraphicsImageRendererFormat()
                            format.scale = 1.0
                            format.opaque = true
                            let renderer = UIGraphicsImageRenderer(size: renderSize, format: format)
                            let rendered = renderer.image { ctx in
                                let rcg = ctx.cgContext
                                rcg.setFillColor(UIColor.white.cgColor)
                                rcg.fill(CGRect(origin: .zero, size: renderSize))
                                rcg.translateBy(x: 0, y: renderH)
                                rcg.scaleBy(x: renderW / uprightW, y: -(renderH / uprightH))
                                pdfPage.draw(with: .cropBox, to: rcg)
                            }
                            Self.renderedPageCache.setObject(rendered, forKey: exactKey)
                            Self.latestPageCache.setObject(rendered, forKey: latestKey)
                            bitmap = rendered
                        }

                        if let bitmap {
                            cg.saveGState()
                            cg.clip(to: pageRect)
                            bitmap.draw(in: pageRect)
                            cg.restoreGState()
                        }
                    }
                }
                cumulativeY += page.height + 16.0
            }
        }
    }
}

// MARK: - Shared Shape & Tape Eraser / Hit-Test Helper

private enum CanvasShapeEraserHelper {
    static func tapeBoundingRect(_ tape: TapeStrip) -> RectD {
        let pts = tape.pathPoints
        guard let first = pts.first else { return .zero }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in pts.dropFirst() {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        let pad = max(8.0, tape.thickness * 0.5)
        return RectD(x: minX - pad, y: minY - pad, width: (maxX - minX) + pad * 2.0, height: (maxY - minY) + pad * 2.0)
    }

    static func tapeIntersectsPolygon(_ tape: TapeStrip, polygon: [Vec2], spatialIndex: SpatialStrokeIndex) -> Bool {
        let pts = tape.pathPoints
        guard pts.count >= 2 else { return false }
        let pad = max(8.0, tape.thickness * 0.5)
        for k in 0..<(pts.count - 1) {
            let a = pts[k], b = pts[k + 1]
            let segRect = RectD(
                x: min(a.x, b.x) - pad,
                y: min(a.y, b.y) - pad,
                width: abs(b.x - a.x) + pad * 2.0,
                height: abs(b.y - a.y) + pad * 2.0
            )
            if spatialIndex.rectIntersectsPolygon(segRect, polygon: polygon) {
                return true
            }
        }
        return false
    }

    @discardableResult
    static func eraseShapesAndTapes(
        in doc: inout VeritasDocument,
        from a: Vec2,
        to b: Vec2,
        radius: Double,
        mode: EraserMode,
        activeMasks: inout [UUID: Int],
        beforeFirstMutation: () -> Void
    ) -> Bool {
        var didMutate = false

        // 1. Tapes: .whole deletes entire strip; .partial splits touched segment cleanly
        if mode == .whole {
            var erasedAny = false
            let remainingTapes = doc.tapes.filter { tape in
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
                beforeFirstMutation()
                doc.tapes = remainingTapes
                didMutate = true
            }
        } else {
            var updatedTapes: [TapeStrip] = []
            var tapeMutated = false
            for tape in doc.tapes {
                let hitR = radius + tape.thickness * 0.30
                let split = splitTapeStrip(tape, erasingFrom: a, to: b, hitRadius: hitR)
                if split.changed {
                    tapeMutated = true
                    updatedTapes.append(contentsOf: split.pieces)
                } else {
                    updatedTapes.append(tape)
                }
            }
            if tapeMutated {
                beforeFirstMutation()
                doc.tapes = updatedTapes
                didMutate = true
            }
        }

        // 2. Shapes: .whole deletes entire shape; .partial carves clean vector cutout mask
        if mode == .whole {
            var shapeHit = false
            let remainingShapes = doc.shapes.filter { shape in
                guard !shape.isLocked else { return true }
                if shapeIntersectsEraseSegment(shape, a: a, b: b, radius: radius) {
                    shapeHit = true
                    return false
                }
                return true
            }
            if shapeHit {
                beforeFirstMutation()
                doc.shapes = remainingShapes
                didMutate = true
            }
        } else {
            var shapeMasked = false
            for i in doc.shapes.indices {
                let shape = doc.shapes[i]
                guard !shape.isLocked else { continue }
                if shapeIntersectsEraseSegment(shape, a: a, b: b, radius: radius) {
                    beforeFirstMutation()
                    if let activeMaskIdx = activeMasks[shape.id],
                       doc.shapes[i].erasedPaths.indices.contains(activeMaskIdx) {
                        if let lastPt = doc.shapes[i].erasedPaths[activeMaskIdx].points.last {
                            if lastPt.distance(to: a) > 1.0 {
                                doc.shapes[i].erasedPaths[activeMaskIdx].points.append(a)
                            }
                            if b.distance(to: a) > 0.5 {
                                doc.shapes[i].erasedPaths[activeMaskIdx].points.append(b)
                            }
                        }
                    } else {
                        let newMask = ErasedMaskPath(points: [a, b], radius: radius)
                        doc.shapes[i].erasedPaths.append(newMask)
                        activeMasks[shape.id] = doc.shapes[i].erasedPaths.count - 1
                    }
                    shapeMasked = true
                } else {
                    activeMasks.removeValue(forKey: shape.id)
                }
            }
            if shapeMasked {
                didMutate = true
            }
        }
        return didMutate
    }

    static func shapeIntersectsEraseSegment(_ shape: ShapeObject, a: Vec2, b: Vec2, radius: Double) -> Bool {
        let hitR = radius + max(shape.strokeWidth * 0.5, 4.0)
        if shape.kind == .connector || shape.kind == .arrow {
            let p1 = shape.lineStart ?? Vec2(shape.rect.x, shape.rect.y)
            let p2 = shape.lineEnd ?? Vec2(shape.rect.x + shape.rect.width, shape.rect.y + shape.rect.height)
            let samples = max(2, Int(ceil(a.distance(to: b) / max(2.0, hitR * 0.5))))
            for s in 0...samples {
                let tSeg = Double(s) / Double(samples)
                let q = Vec2(a.x + (b.x - a.x) * tSeg, a.y + (b.y - a.y) * tSeg)
                if let cp = shape.controlPoint {
                    let steps = 12
                    var prev = p1
                    for k in 1...steps {
                        let t = Double(k) / Double(steps)
                        let u = 1.0 - t
                        let cur = Vec2(
                            u * u * p1.x + 2.0 * u * t * cp.x + t * t * p2.x,
                            u * u * p1.y + 2.0 * u * t * cp.y + t * t * p2.y
                        )
                        if HoldToSnapRecognizer.pointToSegmentDistance(q, prev, cur) <= hitR {
                            return true
                        }
                        prev = cur
                    }
                } else if HoldToSnapRecognizer.pointToSegmentDistance(q, p1, p2) <= hitR {
                    return true
                }
            }
            return false
        }

        let r = shape.rect
        let pad = hitR + max(r.width, r.height) * 0.42
        let broad = r.insetBy(dx: -pad, dy: -pad)
        guard broad.contains(a) || broad.contains(b) || broad.contains(Vec2((a.x + b.x) * 0.5, (a.y + b.y) * 0.5)) else {
            return false
        }

        let localRect = CGRect(x: 0, y: 0, width: max(1, r.width), height: max(1, r.height))
        let swiftPath = PaperCanvasUnderlayView.shapePath(for: shape, in: localRect, zoom: 1.0)
        var xf = CGAffineTransform(translationX: r.midX, y: r.midY)
        if abs(shape.rotation) > 1e-4 {
            xf = xf.rotated(by: CGFloat(shape.rotation))
        }
        xf = xf.translatedBy(x: -CGFloat(r.width) * 0.5, y: -CGFloat(r.height) * 0.5)
        guard let worldPath = swiftPath.cgPath.copy(using: &xf) else { return false }

        let strokedPath = worldPath.copy(
            strokingWithWidth: CGFloat(hitR * 2.0),
            lineCap: .round,
            lineJoin: .round,
            miterLimit: 4.0
        )
        let samples = max(2, Int(ceil(a.distance(to: b) / max(2.0, hitR * 0.5))))
        for s in 0...samples {
            let t = Double(s) / Double(samples)
            let p = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
            if shape.fillColor != nil && worldPath.contains(p) {
                return true
            }
            if strokedPath.contains(p) {
                return true
            }
        }
        return false
    }

    static func splitTapeStrip(_ tape: TapeStrip, erasingFrom a: Vec2, to b: Vec2, hitRadius: Double) -> (changed: Bool, pieces: [TapeStrip]) {
        let raw = tape.pathPoints
        guard raw.count >= 2 else { return (false, [tape]) }
        var dense: [Vec2] = [raw[0]]
        for i in 0..<(raw.count - 1) {
            let p0 = raw[i], p1 = raw[i + 1]
            let dist = p0.distance(to: p1)
            let steps = max(1, Int(ceil(dist / 3.0)))
            for s in 1...steps {
                let t = Double(s) / Double(steps)
                dense.append(Vec2(p0.x + (p1.x - p0.x) * t, p0.y + (p1.y - p0.y) * t))
            }
        }
        var didHitAny = false
        var runs: [[Vec2]] = []
        var cur: [Vec2] = []
        for pt in dense {
            let hit = HoldToSnapRecognizer.pointToSegmentDistance(pt, a, b) <= hitRadius
            if hit {
                didHitAny = true
                if cur.count >= 2 { runs.append(cur) }
                cur.removeAll(keepingCapacity: true)
            } else {
                cur.append(pt)
            }
        }
        if cur.count >= 2 { runs.append(cur) }
        guard didHitAny else { return (false, [tape]) }

        let pieces: [TapeStrip] = runs.compactMap { pts in
            guard pts.count >= 2, (pts.first?.distance(to: pts.last!) ?? 0) >= 3.0 || pts.count >= 3 else { return nil }
            return TapeStrip(
                id: UUID(),
                start: pts.first!,
                end: pts.last!,
                points: pts,
                thickness: tape.thickness,
                color: tape.color,
                pattern: tape.pattern,
                isRevealed: tape.isRevealed,
                pageIndex: tape.pageIndex
            )
        }
        return (true, pieces)
    }

    static func hitTestShape(in document: VeritasDocument, at pt: Vec2, zoom: CGFloat) -> UUID? {
        let zoomScale = max(Double(zoom), 0.25)
        let cgPt = CGPoint(x: pt.x, y: pt.y)

        for shape in document.shapes.reversed() {
            let hitWidth = max(28.0 / zoomScale, shape.strokeWidth + 14.0)
            if shape.kind == .connector || shape.kind == .arrow {
                let p1 = shape.lineStart ?? Vec2(shape.rect.x, shape.rect.y)
                let p2 = shape.lineEnd ?? Vec2(shape.rect.x + shape.rect.width, shape.rect.y + shape.rect.height)
                let cgPath = CGMutablePath()
                cgPath.move(to: CGPoint(x: p1.x, y: p1.y))
                if let cp = shape.controlPoint {
                    cgPath.addQuadCurve(to: CGPoint(x: p2.x, y: p2.y), control: CGPoint(x: cp.x, y: cp.y))
                } else {
                    cgPath.addLine(to: CGPoint(x: p2.x, y: p2.y))
                }
                let stroked = cgPath.copy(strokingWithWidth: CGFloat(hitWidth), lineCap: .round, lineJoin: .round, miterLimit: 4.0)
                if stroked.contains(cgPt) {
                    return shape.id
                }
                continue
            }

            let r = shape.rect
            let broadPad = hitWidth + max(r.width, r.height) * 0.42
            guard r.insetBy(dx: -broadPad, dy: -broadPad).contains(pt) else { continue }

            let localRect = CGRect(x: 0, y: 0, width: max(1, r.width), height: max(1, r.height))
            let swiftPath = PaperCanvasUnderlayView.shapePath(for: shape, in: localRect, zoom: 1.0)
            var xf = CGAffineTransform(translationX: r.midX, y: r.midY)
            if abs(shape.rotation) > 1e-4 {
                xf = xf.rotated(by: CGFloat(shape.rotation))
            }
            xf = xf.translatedBy(x: -CGFloat(r.width) * 0.5, y: -CGFloat(r.height) * 0.5)
            guard let worldPath = swiftPath.cgPath.copy(using: &xf) else { continue }

            if shape.fillColor != nil && worldPath.contains(cgPt) {
                return shape.id
            }
            let stroked = worldPath.copy(strokingWithWidth: CGFloat(hitWidth), lineCap: .round, lineJoin: .round, miterLimit: 4.0)
            if stroked.contains(cgPt) {
                return shape.id
            }
            if let label = shape.labelText, !label.isEmpty, worldPath.contains(cgPt) {
                return shape.id
            }
        }
        return nil
    }
}

private enum StickerMiniCanvasAttachmentHelper {
    static func isPaperCanvasSticker(_ sticker: StickerObject) -> Bool {
        VeritasBuiltInSticker(rawValue: sticker.stickerKind)?.family == .paper
    }

    static func hasActiveSticker(_ pid: UUID?, in stickers: [StickerObject]) -> Bool {
        guard let pid else { return false }
        return stickers.contains { $0.id == pid }
    }

    static func owningPaperSticker(
        for point: Vec2,
        pageIndex: Int,
        in stickers: [StickerObject],
        layoutMode: CanvasLayoutMode,
        excluding: Set<UUID> = []
    ) -> StickerObject? {
        stickers.reversed().first { st in
            guard !excluding.contains(st.id), isPaperCanvasSticker(st) else { return false }
            if layoutMode != .whiteboard && st.pageIndex != pageIndex { return false }
            return st.rect.contains(point)
        }
    }

    static func owningPaperSticker(
        forRect rect: RectD,
        pageIndex: Int,
        in stickers: [StickerObject],
        layoutMode: CanvasLayoutMode,
        excluding: Set<UUID> = []
    ) -> StickerObject? {
        let mid = Vec2(rect.midX, rect.midY)
        let area = max(rect.width * rect.height, 1.0)
        return stickers.reversed().first { st in
            guard !excluding.contains(st.id), isPaperCanvasSticker(st) else { return false }
            if layoutMode != .whiteboard && st.pageIndex != pageIndex { return false }
            if st.rect.contains(mid) { return true }
            let ix = max(0.0, min(st.rect.maxX, rect.maxX) - max(st.rect.x, rect.x))
            let iy = max(0.0, min(st.rect.maxY, rect.maxY) - max(st.rect.y, rect.y))
            return (ix * iy) >= area * 0.35
        }
    }

    static func attachStrokeIfEligible(
        _ stroke: inout InkStroke,
        in stickers: [StickerObject],
        layoutMode: CanvasLayoutMode,
        excluding: Set<UUID> = []
    ) {
        if hasActiveSticker(stroke.parentStickerID, in: stickers) { return }
        let startPt = stroke.segments.first?.p0 ?? Vec2(stroke.bounds.midX, stroke.bounds.midY)
        if let owner = owningPaperSticker(for: startPt, pageIndex: stroke.pageIndex, in: stickers, layoutMode: layoutMode, excluding: excluding)
            ?? owningPaperSticker(forRect: stroke.bounds, pageIndex: stroke.pageIndex, in: stickers, layoutMode: layoutMode, excluding: excluding) {
            stroke.parentStickerID = owner.id
        } else if stroke.parentStickerID != nil {
            stroke.parentStickerID = nil
        }
    }

    static func attachShapeIfEligible(
        _ shape: inout ShapeObject,
        in stickers: [StickerObject],
        layoutMode: CanvasLayoutMode,
        excluding: Set<UUID> = []
    ) {
        if hasActiveSticker(shape.parentStickerID, in: stickers) { return }
        let owner: StickerObject?
        if shape.kind == .connector || shape.kind == .arrow,
           let ls = shape.lineStart,
           let le = shape.lineEnd {
            let mid = (ls + le) * 0.5
            owner = owningPaperSticker(for: mid, pageIndex: shape.pageIndex, in: stickers, layoutMode: layoutMode, excluding: excluding)
                ?? owningPaperSticker(for: ls, pageIndex: shape.pageIndex, in: stickers, layoutMode: layoutMode, excluding: excluding)
                ?? owningPaperSticker(for: le, pageIndex: shape.pageIndex, in: stickers, layoutMode: layoutMode, excluding: excluding)
        } else {
            owner = owningPaperSticker(forRect: shape.rect, pageIndex: shape.pageIndex, in: stickers, layoutMode: layoutMode, excluding: excluding)
        }
        if let owner {
            shape.parentStickerID = owner.id
            shape.zOrder = max(shape.zOrder, owner.zOrder + 0.25)
        } else if shape.parentStickerID != nil {
            shape.parentStickerID = nil
        }
    }

    static func attachTextBoxIfEligible(
        _ box: inout NoteTextBox,
        in stickers: [StickerObject],
        inkZOrder: Double,
        layoutMode: CanvasLayoutMode,
        excluding: Set<UUID> = []
    ) {
        if hasActiveSticker(box.parentStickerID, in: stickers) { return }
        if let owner = owningPaperSticker(forRect: box.rect, pageIndex: box.pageIndex, in: stickers, layoutMode: layoutMode, excluding: excluding) {
            box.parentStickerID = owner.id
            box.zOrder = max(box.zOrder, max(inkZOrder + 0.5, owner.zOrder + 0.5))
        } else if box.parentStickerID != nil {
            box.parentStickerID = nil
        }
    }
}

// MARK: - Secondary Side-by-Side Split Note Pane

private struct SecondarySplitPaneView: View {
    enum TappedSelection: Equatable {
        case shape(UUID)
        case textBox(UUID)
        case image(UUID)
        case sticker(UUID)
        case media(UUID)
    }

    @Binding var document: VeritasDocument
    @Binding var settingsBinding: VeritasSettings
    let store: VeritasLibraryStore
    let ocrIndexer: VisionOCRIndexer
    let audioManager: AudioSyncManager
    let palette: VeritasThemePalette
    let contentMatchesTheme: Bool
    let assetDirectory: URL
    let stickersDirectory: URL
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
    let calibrationPreset: InkCalibrationPreset
    let settings: VeritasSettings
    let isPrimaryTextDoc: Bool
    let isDualCanvasSplit: Bool
    @Binding var activeToolBinding: ActiveEditorTool
    @Binding var isRulerVisibleBinding: Bool
    @Binding var isCompassVisibleBinding: Bool
    @Binding var eraserModeBinding: EraserMode
    @Binding var eraserRadiusBinding: Double
    @Binding var styleStateBinding: ToolbarToolStyleState
    @Binding var calibrationPresetBinding: InkCalibrationPreset
    let isFocusedPane: Bool
    @Binding var canUndoExternal: Bool
    @Binding var canRedoExternal: Bool
    let externalUndoTrigger: Int
    let externalRedoTrigger: Int
    let onFocusPane: () -> Void
    let onSaveDebounced: (VeritasDocument) -> Void
    let onOpenSettings: () -> Void
    let onOpenTemplates: () -> Void
    let onOpenAudioSheet: () -> Void
    let onInsertPhotoLibrary: () -> Void
    let onInsertImageFile: () -> Void
    let onScanDocument: (() -> Void)?
    let onExportPDF: () -> Void
    let onExportVeritas: () -> Void
    let onPencilDoubleTap: () -> Void
    let onPencilSqueezePalette: (CGPoint?, CGSize) -> Void
    let onSwapWithPrimary: () -> Void
    let onClose: () -> Void
    var onTapSyncedAudio: (Double) -> Void = { _ in }
    var onToast: (String) -> Void = { _ in }

    @State private var viewport = CanvasViewportTransform(offset: CGPoint(x: 40, y: 70), zoom: 0.72)
    @State private var spatialIndex = SpatialStrokeIndex()
    @State private var undoStack: [VeritasDocument] = []
    @State private var redoStack: [VeritasDocument] = []

    @State private var hasPushedEraseUndo = false
    @State private var didEraseMutate = false
    @State private var activeShapeMasks: [UUID: Int] = [:]
    @State private var showSplitSqueezeArchMenu = false
    @State private var splitSqueezeArchAnchor: CGPoint = .zero
    @State private var lastSplitPencilSqueezeAt: Date = .distantPast

    @State private var lassoSelectedStrokeIDs: [UUID] = []
    @State private var lassoSelectedShapeIDs: [UUID] = []
    @State private var lassoSelectedTextBoxIDs: [UUID] = []
    @State private var lassoSelectedImageIDs: [UUID] = []
    @State private var lassoSelectedStickerIDs: [UUID] = []
    @State private var lassoSelectedMediaIDs: [UUID] = []
    @State private var lassoSelectedTapeIDs: [UUID] = []
    @State private var lassoSelectionPolygon: [Vec2] = []
    @State private var lassoSelectionRect: RectD = .zero
    @State private var lassoDragTranslationCanvas: Vec2 = .zero

    @State private var tappedSelection: TappedSelection?
    @State private var editingTextBoxID: UUID?

    private var hasLassoSelection: Bool {
        !lassoSelectedStrokeIDs.isEmpty ||
        !lassoSelectedShapeIDs.isEmpty ||
        !lassoSelectedTextBoxIDs.isEmpty ||
        !lassoSelectedImageIDs.isEmpty ||
        !lassoSelectedStickerIDs.isEmpty ||
        !lassoSelectedMediaIDs.isEmpty ||
        !lassoSelectedTapeIDs.isEmpty
    }

    private var shiftedLassoRect: RectD? {
        guard hasLassoSelection, lassoSelectionRect.width > 0 else { return nil }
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

    var body: some View {
        Group {
            if document.layoutMode == .textDocument {
                TextDocumentEditorView(
                    document: $document,
                    settings: $settingsBinding,
                    store: store,
                    ocrIndexer: ocrIndexer,
                    audioManager: audioManager,
                    palette: palette,
                    assetDirectory: assetDirectory,
                    hasNoteSwitcherTarget: false,
                    onBack: { onClose() },
                    onToggleSwitcher: {},
                    onSaveDocument: { updated in onSaveDebounced(updated) },
                    onOpenSettings: { onOpenSettings() },
                    onOpenTemplates: { onOpenTemplates() },
                    onOpenAudioSheet: { onOpenAudioSheet() },
                    onInsertPhotoLibrary: { onInsertPhotoLibrary() },
                    onInsertImageFile: { onInsertImageFile() },
                    onScanDocument: onScanDocument,
                    onExportPDF: { onExportPDF() },
                    onExportVeritas: { onExportVeritas() },
                    isSplitSecondary: true,
                    onSwapSplit: onSwapWithPrimary,
                    onCloseSplit: onClose
                )
            } else {
                GeometryReader { sGeo in
                    ZStack(alignment: .topTrailing) {
                        splitCanvasLayers(paneSize: sGeo.size)
                            .frame(width: sGeo.size.width, height: sGeo.size.height)
                            .ignoresSafeArea(.all, edges: .bottom)
                        if !isDualCanvasSplit {
                            splitHeaderPill
                        }
                        VStack(spacing: 8) {
                            Spacer()
                            splitBottomActionPill
                            if isPrimaryTextDoc {
                                splitFloatingToolbar(containerSize: sGeo.size)
                                    .padding(.horizontal, 8)
                                    .padding(.bottom, 12)
                            }
                        }
                        .frame(width: sGeo.size.width, height: sGeo.size.height)

                        if isPrimaryTextDoc && showSplitSqueezeArchMenu {
                            PencilSqueezeArchMenu(
                                activeTool: $activeToolBinding,
                                styleState: $styleStateBinding,
                                eraserMode: $eraserModeBinding,
                                eraserRadius: $eraserRadiusBinding,
                                palette: palette,
                                isDarkPaper: document.paperColor.isDarkPaper,
                                contentMatchesTheme: contentMatchesTheme,
                                anchorPoint: splitSqueezeArchAnchor,
                                containerSize: sGeo.size,
                                canUndo: !undoStack.isEmpty,
                                onUndo: { performSplitUndo() },
                                onColorPickCustom: { swiftUIColor in
                                    let uiColor = UIColor(swiftUIColor)
                                    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
                                    uiColor.getRed(&r, green: &g, blue: &b, alpha: &a)
                                    let picked = ColorRGBA(r: Double(r), g: Double(g), b: Double(b), a: Double(a))
                                    switch activeToolBinding {
                                    case .pencil: styleStateBinding.pencilColor = picked
                                    case .highlighter: styleStateBinding.highlighterColor = ColorRGBA(r: Double(r), g: Double(g), b: Double(b), a: 0.42)
                                    default: styleStateBinding.penColor = picked
                                    }
                                },
                                onSqueezeToggle: {
                                    toggleSplitSqueezeArchMenu(at: nil, containerSize: sGeo.size)
                                },
                                onDismiss: {
                                    withAnimation(.spring(response: 0.20, dampingFraction: 0.86)) {
                                        showSplitSqueezeArchMenu = false
                                    }
                                }
                            )
                            .zIndex(46)
                        }
                    }
                    .frame(width: sGeo.size.width, height: sGeo.size.height)
                    .clipped()
                }
                .ignoresSafeArea(.all, edges: .bottom)
                .overlay(
                    RoundedRectangle(cornerRadius: 2)
                        .stroke(isFocusedPane ? palette.accentBlue.opacity(0.45) : Color.clear, lineWidth: 2)
                        .allowsHitTesting(false)
                )
                .onAppear {
                    spatialIndex.rebuild(from: document.strokes)
                    syncExternalUndoState()
                }
                .onChange(of: document.id) { _, _ in
                    undoStack.removeAll()
                    redoStack.removeAll()
                    clearLassoSelection()
                    tappedSelection = nil
                    editingTextBoxID = nil
                    spatialIndex.rebuild(from: document.strokes)
                    syncExternalUndoState()
                }
                .onChange(of: externalUndoTrigger) { _, _ in
                    performSplitUndo()
                }
                .onChange(of: externalRedoTrigger) { _, _ in
                    performSplitRedo()
                }
            }
        }
    }

    private func splitCanvasLayers(paneSize: CGSize) -> some View {
        ZStack {
            splitBaseUnderlayView
            splitInkCanvasRepresentable(paneSize: paneSize)
            splitAboveInkOverlaysView
        }
    }

    private var splitBaseUnderlayView: some View {
        ZStack {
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
                assetDirectory: assetDirectory,
                stickersDirectory: stickersDirectory,
                lassoShiftedShapeIDs: Set(lassoSelectedShapeIDs),
                lassoShiftedStickerIDs: Set(lassoSelectedStickerIDs),
                lassoShiftedTapeIDs: Set(lassoSelectedTapeIDs),
                lassoDragTranslation: lassoDragTranslationCanvas,
                filterElementsAboveInk: false
            )
        }
    }

    private var splitAboveInkOverlaysView: some View {
        ZStack {
            PaperCanvasUnderlayView(
                document: document,
                palette: palette,
                viewport: viewport,
                contentMatchesTheme: contentMatchesTheme,
                highlightedHitRect: nil,
                assetDirectory: assetDirectory,
                stickersDirectory: stickersDirectory,
                lassoShiftedShapeIDs: Set(lassoSelectedShapeIDs),
                lassoShiftedStickerIDs: Set(lassoSelectedStickerIDs),
                lassoShiftedTapeIDs: Set(lassoSelectedTapeIDs),
                lassoDragTranslation: lassoDragTranslationCanvas,
                filterElementsAboveInk: true,
                includePattern: false
            )
            .allowsHitTesting(false)

            splitTextBoxesOverlay

            splitLassoAndSelectionOverlay
                .allowsHitTesting(false)

            TapeCanvasOverlayView(
                document: document,
                viewport: viewport,
                lassoShiftedTapeIDs: Set(lassoSelectedTapeIDs),
                lassoDragTranslation: lassoDragTranslationCanvas
            )
            .allowsHitTesting(false)
        }
    }

    private func splitInkCanvasRepresentable(paneSize: CGSize) -> some View {
        InkCanvasViewRepresentable(
                document: $document,
                spatialIndex: spatialIndex,
                activeTool: activeTool,
                eraserMode: eraserMode,
                eraserRadius: eraserRadius,
                activeColor: activeColor,
                activeBaseWidth: activeBaseWidth,
                activeDashPattern: activeDashPattern,
                activeNibAngle: activeNibAngle,
                activeShapeKind: activeShapeKind,
                activeShapeHasStroke: activeShapeHasStroke,
                activeShapeFillColor: activeShapeFillColor,
                activeTapeColor: activeTapeColor,
                activeTapeThickness: activeTapeThickness,
                activePointerColor: activePointerColor,
                activePointerHasTail: activePointerHasTail,
                lassoBoxMode: lassoBoxMode,
                lassoCombineModeIsReplace: true,
                lassoSelectionRect: shiftedLassoRect,
                lassoSelectionPolygon: shiftedLassoPolygon,
                selectedStrokeIDs: Set(lassoSelectedStrokeIDs),
                selectedStrokeTranslation: lassoDragTranslationCanvas,
                existingTapes: document.tapes,
                layoutMode: document.layoutMode,
                basePageWidth: document.pages.first?.width ?? document.paperSize.pointSize.width,
                activeRulerGeometry: nil,
                activeCompassGeometry: nil,
                calibrationPreset: calibrationPreset,
                settings: settings,
                palette: palette,
                audioPlaybackHighlightTime: nil,
                activeAudioTimeProvider: { nil },
                pageIndexForPoint: { splitPageIndex(at: $0) },
                pageBoundsForPoint: document.layoutMode == .whiteboard ? nil : { pt in
                    var cumY = 0.0
                    for p in document.pages {
                        let rect = RectD(x: 0, y: cumY, width: p.width, height: p.height)
                        if pt.y < cumY + p.height + 16.0 { return rect }
                        cumY += p.height + 16.0
                    }
                    return nil
                },
                isActiveSplitPane: isFocusedPane,
                shouldResignFirstResponderOnTouch: editingTextBoxID != nil,
                onViewportChange: { viewport = $0 },
                onCommitStroke: { stroke in
                    onFocusPane()
                    pushSplitUndo()
                    var updated = document
                    var committed = stroke
                    StickerMiniCanvasAttachmentHelper.attachStrokeIfEligible(
                        &committed,
                        in: updated.stickers,
                        layoutMode: updated.layoutMode
                    )
                    updated.strokes.append(committed)
                    updated.modifiedAt = Date()
                    document = updated
                    spatialIndex.insert(committed)
                    onSaveDebounced(updated)
                },
                onHoldShapeSnap: { rawStroke in
                    onFocusPane()
                    pushSplitUndo()
                    var updated = document
                    if let recognized = HoldToSnapRecognizer.recognize(stroke: rawStroke) {
                        var newShape: ShapeObject?
                        switch recognized {
                        case .line(let s, let e):
                            newShape = ShapeObject(
                                kind: .connector,
                                rect: RectD.bounding(points: [s, e]),
                                strokeColor: rawStroke.color,
                                fillColor: nil,
                                strokeWidth: rawStroke.baseWidth,
                                dashPattern: rawStroke.dashPattern,
                                pageIndex: rawStroke.pageIndex,
                                lineStart: s,
                                lineEnd: e,
                                toolKind: rawStroke.tool
                            )
                        case .arrow(let s, let e, let cp):
                            newShape = ShapeObject(
                                kind: .arrow,
                                rect: RectD.bounding(points: [s, e, cp ?? s]),
                                strokeColor: rawStroke.color,
                                fillColor: nil,
                                strokeWidth: rawStroke.baseWidth,
                                dashPattern: rawStroke.dashPattern,
                                pageIndex: rawStroke.pageIndex,
                                lineStart: s,
                                lineEnd: e,
                                controlPoint: cp,
                                toolKind: rawStroke.tool
                            )
                        case .circle(let c, let r):
                            newShape = ShapeObject(
                                kind: .circle,
                                rect: RectD(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2),
                                strokeColor: rawStroke.color,
                                fillColor: activeShapeFillColor,
                                strokeWidth: rawStroke.baseWidth,
                                dashPattern: rawStroke.dashPattern,
                                pageIndex: rawStroke.pageIndex,
                                toolKind: rawStroke.tool
                            )
                        case .ellipse(let rect, let rot):
                            newShape = ShapeObject(
                                kind: .circle,
                                rect: rect,
                                rotation: rot,
                                strokeColor: rawStroke.color,
                                fillColor: activeShapeFillColor,
                                strokeWidth: rawStroke.baseWidth,
                                dashPattern: rawStroke.dashPattern,
                                pageIndex: rawStroke.pageIndex,
                                toolKind: rawStroke.tool
                            )
                        case .rectangle(let rect):
                            newShape = ShapeObject(
                                kind: .rectangle,
                                rect: rect,
                                strokeColor: rawStroke.color,
                                fillColor: activeShapeFillColor,
                                strokeWidth: rawStroke.baseWidth,
                                dashPattern: rawStroke.dashPattern,
                                pageIndex: rawStroke.pageIndex,
                                toolKind: rawStroke.tool
                            )
                        case .triangle(let verts):
                            let tb = RectD.bounding(points: verts)
                            let norm = (tb.width > 1 && tb.height > 1) ? verts.map { Vec2(($0.x - tb.x) / tb.width, ($0.y - tb.y) / tb.height) } : nil
                            newShape = ShapeObject(
                                kind: .triangle,
                                rect: tb,
                                strokeColor: rawStroke.color,
                                fillColor: activeShapeFillColor,
                                strokeWidth: rawStroke.baseWidth,
                                dashPattern: rawStroke.dashPattern,
                                pageIndex: rawStroke.pageIndex,
                                customVertices: norm,
                                toolKind: rawStroke.tool
                            )
                        }
                        if var shapeToAdd = newShape {
                            StickerMiniCanvasAttachmentHelper.attachShapeIfEligible(
                                &shapeToAdd,
                                in: updated.stickers,
                                layoutMode: updated.layoutMode
                            )
                            updated.shapes.append(shapeToAdd)
                        }
                    } else {
                        var kept = rawStroke
                        StickerMiniCanvasAttachmentHelper.attachStrokeIfEligible(
                            &kept,
                            in: updated.stickers,
                            layoutMode: updated.layoutMode
                        )
                        updated.strokes.append(kept)
                        spatialIndex.insert(kept)
                    }
                    updated.modifiedAt = Date()
                    document = updated
                    onSaveDebounced(updated)
                },
                onCommitHoldSnappedLine: { start, end, color, width, dashPattern, pIdx in
                    onFocusPane()
                    pushSplitUndo()
                    var updated = document
                    var shape = ShapeObject(
                        kind: .connector,
                        rect: RectD.bounding(points: [start, end]),
                        strokeColor: color,
                        fillColor: nil,
                        strokeWidth: width,
                        dashPattern: dashPattern,
                        pageIndex: pIdx,
                        lineStart: start,
                        lineEnd: end,
                        toolKind: activeTool == .pencil ? .pencil : (activeTool == .highlighter ? .highlighter : .pen)
                    )
                    StickerMiniCanvasAttachmentHelper.attachShapeIfEligible(
                        &shape,
                        in: updated.stickers,
                        layoutMode: updated.layoutMode
                    )
                    updated.shapes.append(shape)
                    updated.modifiedAt = Date()
                    document = updated
                    onSaveDebounced(updated)
                },
                onStartDrawingInteraction: {
                    onFocusPane()
                    tappedSelection = nil
                    editingTextBoxID = nil
                },
                onCreateInteractiveShape: { kind, rect, ls, le in
                    onFocusPane()
                    pushSplitUndo()
                    var updated = document
                    var shape = ShapeObject(
                        kind: kind,
                        rect: rect,
                        strokeColor: activeColor,
                        fillColor: activeShapeFillColor,
                        strokeWidth: activeShapeHasStroke ? activeBaseWidth : 0,
                        dashPattern: activeDashPattern,
                        lineStart: ls,
                        lineEnd: le,
                        toolKind: .pen
                    )
                    StickerMiniCanvasAttachmentHelper.attachShapeIfEligible(
                        &shape,
                        in: updated.stickers,
                        layoutMode: updated.layoutMode
                    )
                    updated.shapes.append(shape)
                    updated.modifiedAt = Date()
                    document = updated
                    onSaveDebounced(updated)
                },
                onBeginEraseGesture: {
                    onFocusPane()
                    hasPushedEraseUndo = false
                    didEraseMutate = false
                    activeShapeMasks.removeAll()
                },
                onEraseWhole: { ids in
                    guard !ids.isEmpty else { return }
                    if !hasPushedEraseUndo {
                        pushSplitUndo()
                        hasPushedEraseUndo = true
                    }
                    let s = Set(ids)
                    var updated = document
                    updated.strokes.removeAll { s.contains($0.id) }
                    for id in ids { spatialIndex.remove(id: id) }
                    updated.modifiedAt = Date()
                    document = updated
                    didEraseMutate = true
                },
                onPartialErase: { removed, reps in
                    guard !removed.isEmpty || !reps.isEmpty else { return }
                    if !hasPushedEraseUndo {
                        pushSplitUndo()
                        hasPushedEraseUndo = true
                    }
                    let s = Set(removed)
                    var updated = document
                    updated.strokes.removeAll { s.contains($0.id) }
                    for id in removed { spatialIndex.remove(id: id) }
                    for r in reps {
                        updated.strokes.append(r)
                        spatialIndex.insert(r)
                    }
                    updated.modifiedAt = Date()
                    document = updated
                    didEraseMutate = true
                },
                onFlushEraseBatch: { removedIDs, addedStrokes in
                    guard !removedIDs.isEmpty || !addedStrokes.isEmpty else { return }
                    if !hasPushedEraseUndo {
                        pushSplitUndo()
                        hasPushedEraseUndo = true
                    }
                    let s = Set(removedIDs)
                    var updated = document
                    updated.strokes.removeAll { s.contains($0.id) }
                    updated.strokes.append(contentsOf: addedStrokes)
                    updated.modifiedAt = Date()
                    document = updated
                    didEraseMutate = true
                },
                onEraseShapesAndTapes: { a, b, radius, mode in
                    var updated = document
                    let hit = CanvasShapeEraserHelper.eraseShapesAndTapes(
                        in: &updated,
                        from: a,
                        to: b,
                        radius: radius,
                        mode: mode,
                        activeMasks: &activeShapeMasks,
                        beforeFirstMutation: {
                            if !hasPushedEraseUndo {
                                pushSplitUndo()
                                hasPushedEraseUndo = true
                            }
                        }
                    )
                    if hit {
                        updated.modifiedAt = Date()
                        document = updated
                        didEraseMutate = true
                    }
                },
                onEndEraseGesture: {
                    activeShapeMasks.removeAll()
                    hasPushedEraseUndo = false
                    if didEraseMutate {
                        onSaveDebounced(document)
                        didEraseMutate = false
                    }
                },
                onCompleteLasso: { polygon, strokeIDs in
                    onFocusPane()
                    tappedSelection = nil
                    editingTextBoxID = nil
                    let newShapes = document.shapes.filter { !$0.isLocked && spatialIndex.rectIntersectsPolygon($0.rect, polygon: polygon) }.map(\.id)
                    let newBoxes = document.textBoxes.filter { !$0.isLocked && spatialIndex.rectIntersectsPolygon($0.rect, polygon: polygon) }.map(\.id)
                    let newStickers = document.stickers.filter { !$0.isLocked && spatialIndex.rectIntersectsPolygon($0.rect, polygon: polygon) }.map(\.id)
                    let paperStickerIDs = Set(newStickers.filter { sid in
                        document.stickers.first(where: { $0.id == sid }).map { StickerMiniCanvasAttachmentHelper.isPaperCanvasSticker($0) } ?? false
                    })
                    let mergedStrokes = paperStickerIDs.isEmpty
                        ? strokeIDs
                        : Array(Set(strokeIDs).union(document.strokes.compactMap { st in
                            guard let pid = st.parentStickerID, paperStickerIDs.contains(pid) else { return nil }
                            return st.id
                        }))
                    let mergedShapes = paperStickerIDs.isEmpty
                        ? newShapes
                        : Array(Set(newShapes).union(document.shapes.compactMap { sh in
                            guard let pid = sh.parentStickerID, paperStickerIDs.contains(pid) else { return nil }
                            return sh.id
                        }))
                    let mergedBoxes = paperStickerIDs.isEmpty
                        ? newBoxes
                        : Array(Set(newBoxes).union(document.textBoxes.compactMap { tb in
                            guard let pid = tb.parentStickerID, paperStickerIDs.contains(pid) else { return nil }
                            return tb.id
                        }))
                    lassoSelectedStrokeIDs = mergedStrokes
                    lassoSelectedShapeIDs = mergedShapes
                    lassoSelectedTextBoxIDs = mergedBoxes
                    lassoSelectedImageIDs = document.images.filter { spatialIndex.rectIntersectsPolygon($0.rect, polygon: polygon) }.map(\.id)
                    lassoSelectedStickerIDs = newStickers
                    lassoSelectedMediaIDs = document.mediaEmbeds.filter { !$0.isLocked && spatialIndex.rectIntersectsPolygon($0.rect, polygon: polygon) }.map(\.id)
                    lassoSelectedTapeIDs = document.tapes.filter { CanvasShapeEraserHelper.tapeIntersectsPolygon($0, polygon: polygon, spatialIndex: spatialIndex) }.map(\.id)
                    lassoSelectionPolygon = lassoBoxMode ? [] : polygon
                    lassoDragTranslationCanvas = .zero
                    recomputeSplitLassoBounds()
                },
                onUpdateLassoDrag: { translation, ended in
                    if ended {
                        lassoDragTranslationCanvas = translation
                        commitSplitLassoTranslation()
                    } else {
                        lassoDragTranslationCanvas = translation
                    }
                },
                onClearLassoSelection: {
                    clearLassoSelection()
                },
                onTapStrokeAudio: { offsetSeconds in
                    onTapSyncedAudio(offsetSeconds)
                },
                onCreateTapeStrip: { pts in
                    onFocusPane()
                    guard pts.count >= 2 else { return }
                    pushSplitUndo()
                    var updated = document
                    updated.tapes.append(TapeStrip(
                        start: pts[0],
                        end: pts[pts.count - 1],
                        points: pts,
                        thickness: activeTapeThickness,
                        color: activeTapeColor
                    ))
                    updated.modifiedAt = Date()
                    document = updated
                    onSaveDebounced(updated)
                },
                onTapTapeStrip: { tapeID in
                    onFocusPane()
                    if let idx = document.tapes.firstIndex(where: { $0.id == tapeID }) {
                        var updated = document
                        updated.tapes[idx].isRevealed.toggle()
                        updated.modifiedAt = Date()
                        document = updated
                        onSaveDebounced(updated)
                    }
                },
                onTapTextCanvas: { pt in
                    onFocusPane()
                    handleSplitTapTextCanvas(at: pt)
                },
                onSingleFingerTapCanvas: { pt in
                    onFocusPane()
                    handleSplitSingleTap(at: pt)
                },
                onTapFillShape: { pt in
                    onFocusPane()
                    if let hitID = CanvasShapeEraserHelper.hitTestShape(in: document, at: pt, zoom: viewport.zoom),
                       let idx = document.shapes.firstIndex(where: { $0.id == hitID }) {
                        pushSplitUndo()
                        var updated = document
                        updated.shapes[idx].fillColor = activeShapeFillColor ?? activeColor.withAlpha(0.35)
                        updated.modifiedAt = Date()
                        document = updated
                        onSaveDebounced(updated)
                    }
                },
                onTwoFingerUndo: {
                    onFocusPane()
                    performSplitUndo()
                },
                onThreeFingerRedo: {
                    onFocusPane()
                    performSplitRedo()
                },
                onPencilDoubleTap: {
                    onFocusPane()
                    onPencilDoubleTap()
                },
                onPencilSqueezePalette: { viewPt in
                    onFocusPane()
                    if isPrimaryTextDoc {
                        toggleSplitSqueezeArchMenu(at: viewPt, containerSize: paneSize)
                    } else {
                        onPencilSqueezePalette(viewPt, paneSize)
                    }
                },
                onMultiNoteSwitcher: {},
                onLongPressBlankCanvas: { _ in },
                viewportExternal: viewport
            )
    }

    private func toggleSplitSqueezeArchMenu(at viewPoint: CGPoint?, containerSize: CGSize) {
        let now = Date()
        guard now.timeIntervalSince(lastSplitPencilSqueezeAt) > 0.18 else { return }
        lastSplitPencilSqueezeAt = now
        if showSplitSqueezeArchMenu {
            withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
                showSplitSqueezeArchMenu = false
            }
        } else {
            splitSqueezeArchAnchor = viewPoint ?? CGPoint(x: containerSize.width * 0.5, y: containerSize.height * 0.45)
            withAnimation(.spring(response: 0.22, dampingFraction: 0.80)) {
                showSplitSqueezeArchMenu = true
            }
        }
    }

    @ViewBuilder
    private var splitTextBoxesOverlay: some View {
        let shiftedBoxes = Set(lassoSelectedTextBoxIDs)
        ForEach(document.textBoxes, id: \.id) { box in
            let isLassoMoving = shiftedBoxes.contains(box.id) && !box.isLocked
            let dx = isLassoMoving ? lassoDragTranslationCanvas.x : 0
            let dy = isLassoMoving ? lassoDragTranslationCanvas.y : 0
            let tl = viewport.canvasToView(Vec2(box.rect.x + dx, box.rect.y + dy))
            let w = max(60, CGFloat(box.rect.width) * viewport.zoom)
            let h = max(32, CGFloat(box.rect.height) * viewport.zoom)
            let isEditing = (editingTextBoxID == box.id)
            let isSel = (tappedSelection == .textBox(box.id))
            let darkPage = document.paperColor.isDarkPaper
            let displayCol: ColorRGBA = (darkPage && contentMatchesTheme) ? box.color.invertedForDarkPaper() : box.color

            RichTextBoxHostView(
                text: Binding(
                    get: { document.textBoxes.first(where: { $0.id == box.id })?.text ?? "" },
                    set: { val in
                        if let i = document.textBoxes.firstIndex(where: { $0.id == box.id }) {
                            document.textBoxes[i].text = val
                        }
                    }
                ),
                fontFamily: .constant(box.fontFamily),
                fontSize: .constant(box.fontSize),
                isBold: .constant(box.isBold),
                isItalic: .constant(box.isItalic),
                isUnderline: .constant(box.isUnderline),
                textAlignmentRaw: .constant(box.textAlignmentRaw),
                isRTL: .constant(box.isRTL),
                narrowMargins: .constant(box.narrowMargins),
                color: .constant(box.color),
                isEditing: isEditing,
                isCentered: false,
                zoom: viewport.zoom,
                canvasWidth: box.rect.width,
                displayTextColor: displayCol,
                onMeasuredCanvasHeight: { measuredH in
                    if let i = document.textBoxes.firstIndex(where: { $0.id == box.id }),
                       abs(document.textBoxes[i].rect.height - measuredH) > 4.0 {
                        document.textBoxes[i].rect.height = max(32.0, measuredH)
                    }
                },
                onCommit: {
                    onSaveDebounced(document)
                },
                onEndEditing: {
                    editingTextBoxID = nil
                    onSaveDebounced(document)
                }
            )
            .frame(width: w, height: h)
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .stroke(isEditing || isSel ? palette.accentBlue : Color.clear, lineWidth: 1.5)
                    .allowsHitTesting(false)
            )
            .allowsHitTesting(isEditing)
            .position(x: tl.x + w * 0.5, y: tl.y + h * 0.5)
            .zIndex(box.zOrder)
        }
    }

    @ViewBuilder
    private var splitLassoAndSelectionOverlay: some View {
        ZStack(alignment: .topLeading) {
            if let r = shiftedLassoRect {
                let tl = viewport.canvasToView(Vec2(r.x, r.y))
                let w = max(20, CGFloat(r.width) * viewport.zoom)
                let h = max(20, CGFloat(r.height) * viewport.zoom)
                if !shiftedLassoPolygon.isEmpty {
                    Path { p in
                        for (idx, pt) in shiftedLassoPolygon.enumerated() {
                            let vp = viewport.canvasToView(pt)
                            if idx == 0 { p.move(to: vp) } else { p.addLine(to: vp) }
                        }
                        p.closeSubpath()
                    }
                    .stroke(palette.accentBlue, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                } else {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(palette.accentBlue, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                        .frame(width: w, height: h)
                        .position(x: tl.x + w * 0.5, y: tl.y + h * 0.5)
                }
            } else if let sel = tappedSelection, let r = rectForSplitSelection(sel) {
                let tl = viewport.canvasToView(Vec2(r.x, r.y))
                let w = max(24, CGFloat(r.width) * viewport.zoom)
                let h = max(24, CGFloat(r.height) * viewport.zoom)
                RoundedRectangle(cornerRadius: 5)
                    .stroke(palette.accentBlue, style: StrokeStyle(lineWidth: 2, dash: [5, 3]))
                    .frame(width: w, height: h)
                    .position(x: tl.x + w * 0.5, y: tl.y + h * 0.5)
            }
        }
    }

    private var splitHeaderPill: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(isFocusedPane ? palette.accentBlue : palette.secondaryText.opacity(0.4))
                .frame(width: 7, height: 7)
            Text(document.title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.primaryText)
                .lineLimit(1)
            Divider().frame(height: 14).overlay(palette.pillBorder)
            Button {
                onFocusPane()
                performSplitUndo()
            } label: {
                Image(systemName: "arrow.uturn.backward")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(undoStack.isEmpty ? palette.secondaryText.opacity(0.4) : palette.pillIcon)
            }
            .disabled(undoStack.isEmpty)
            .help("Undo")
            Button {
                onFocusPane()
                performSplitRedo()
            } label: {
                Image(systemName: "arrow.uturn.forward")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(redoStack.isEmpty ? palette.secondaryText.opacity(0.4) : palette.pillIcon)
            }
            .disabled(redoStack.isEmpty)
            .help("Redo")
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
        .overlay(Capsule().stroke(isFocusedPane ? palette.accentBlue : palette.pillBorder, lineWidth: isFocusedPane ? 1.5 : 1))
        .padding(12)
    }

    private func splitFloatingToolbar(containerSize: CGSize) -> some View {
        FloatingToolbarView(
            activeTool: $activeToolBinding,
            isRulerVisible: $isRulerVisibleBinding,
            isCompassVisible: $isCompassVisibleBinding,
            eraserMode: $eraserModeBinding,
            eraserRadius: $eraserRadiusBinding,
            styleState: $styleStateBinding,
            calibrationPreset: $calibrationPresetBinding,
            dockEdge: .constant(.bottom),
            palette: palette,
            isDarkPaper: document.paperColor.isDarkPaper,
            contentMatchesTheme: contentMatchesTheme,
            containerSize: containerSize,
            isRecordingAudio: audioManager.isRecording,
            onTogglePageManager: {},
            onInsertAction: {},
            onToggleAudioRecording: {},
            onOpenEditorSettings: { onOpenSettings() },
            onOpenCalibrationHUD: {},
            onColorPickCustom: { swiftUIColor in
                let uiColor = UIColor(swiftUIColor)
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
                uiColor.getRed(&r, green: &g, blue: &b, alpha: &a)
                let picked = ColorRGBA(r: Double(r), g: Double(g), b: Double(b), a: Double(a))
                switch activeToolBinding {
                case .pencil: styleStateBinding.pencilColor = picked
                case .highlighter: styleStateBinding.highlighterColor = ColorRGBA(r: Double(r), g: Double(g), b: Double(b), a: 0.42)
                default: styleStateBinding.penColor = picked
                }
            },
            onClearAllTapes: {
                guard !document.tapes.isEmpty else { return }
                pushSplitUndo()
                document.tapes.removeAll()
                document.modifiedAt = Date()
                onSaveDebounced(document)
                onToast("Cleared all tapes")
            },
            onDragDockStateChanged: nil
        )
    }

    @ViewBuilder
    private var splitBottomActionPill: some View {
        if hasLassoSelection {
            HStack(spacing: 12) {
                Text("Selected")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                Button { duplicateSplitLassoSelection() } label: {
                    Label("Duplicate", systemImage: "plus.square.on.square")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.plain)
                Button("Delete", role: .destructive) {
                    deleteSplitLassoSelection()
                }
                .font(.caption.weight(.semibold))
                Button("Done") { clearLassoSelection() }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(palette.pillBackground, in: Capsule())
            .overlay(Capsule().stroke(palette.pillBorder, lineWidth: 1))
            .shadow(radius: 8)
            .padding(.bottom, 16)
        } else if let sel = tappedSelection {
            HStack(spacing: 12) {
                Text("Selection")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                if case .textBox(let tid) = sel {
                    Button("Edit") { editingTextBoxID = tid }
                        .font(.caption.weight(.semibold))
                }
                Button("Delete", role: .destructive) {
                    deleteTappedSelection(sel)
                }
                .font(.caption.weight(.semibold))
                Button("Done") { tappedSelection = nil }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(palette.pillBackground, in: Capsule())
            .overlay(Capsule().stroke(palette.pillBorder, lineWidth: 1))
            .shadow(radius: 8)
            .padding(.bottom, 16)
        }
    }

    private func splitPageIndex(at pt: Vec2) -> Int {
        guard document.layoutMode != .whiteboard, !document.pages.isEmpty else { return 0 }
        var cumY = 0.0
        for (idx, p) in document.pages.enumerated() {
            if pt.y < cumY + p.height + 16.0 || idx == document.pages.count - 1 {
                return idx
            }
            cumY += p.height + 16.0
        }
        return 0
    }

    private func rectForSplitSelection(_ sel: TappedSelection) -> RectD? {
        switch sel {
        case .shape(let id): return document.shapes.first(where: { $0.id == id })?.rect
        case .textBox(let id): return document.textBoxes.first(where: { $0.id == id })?.rect
        case .image(let id): return document.images.first(where: { $0.id == id })?.rect
        case .sticker(let id): return document.stickers.first(where: { $0.id == id })?.rect
        case .media(let id): return document.mediaEmbeds.first(where: { $0.id == id })?.rect
        }
    }

    private func handleSplitSingleTap(at pt: Vec2) {
        if let hitImg = document.images.last(where: { $0.rect.insetBy(dx: -4, dy: -4).contains(pt) })?.id {
            clearLassoSelection(); editingTextBoxID = nil; tappedSelection = .image(hitImg); return
        }
        if let hitBox = document.textBoxes.last(where: { $0.rect.insetBy(dx: -6, dy: -6).contains(pt) })?.id {
            clearLassoSelection(); editingTextBoxID = nil; tappedSelection = .textBox(hitBox); return
        }
        if let hitShape = CanvasShapeEraserHelper.hitTestShape(in: document, at: pt, zoom: viewport.zoom) {
            clearLassoSelection(); editingTextBoxID = nil; tappedSelection = .shape(hitShape); return
        }
        if let hitSticker = document.stickers.last(where: { $0.rect.insetBy(dx: -6, dy: -6).contains(pt) })?.id {
            clearLassoSelection(); editingTextBoxID = nil; tappedSelection = .sticker(hitSticker); return
        }
        if let hitMedia = document.mediaEmbeds.last(where: { $0.rect.insetBy(dx: -4, dy: -4).contains(pt) })?.id {
            clearLassoSelection(); editingTextBoxID = nil; tappedSelection = .media(hitMedia); return
        }
        editingTextBoxID = nil
        tappedSelection = nil
        clearLassoSelection()
    }

    private func handleSplitTapTextCanvas(at pt: Vec2) {
        if let hitBox = document.textBoxes.last(where: { $0.rect.insetBy(dx: -8, dy: -8).contains(pt) }) {
            tappedSelection = .textBox(hitBox.id)
            editingTextBoxID = hitBox.id
            return
        }
        if editingTextBoxID != nil {
            editingTextBoxID = nil
            tappedSelection = nil
            onSaveDebounced(document)
            return
        }
        let pIdx = splitPageIndex(at: pt)
        let pageW = document.pages.indices.contains(pIdx) ? document.pages[pIdx].width : 612.0
        let ownerSticker = StickerMiniCanvasAttachmentHelper.owningPaperSticker(
            for: pt,
            pageIndex: pIdx,
            in: document.stickers,
            layoutMode: document.layoutMode
        )
        let startX: Double
        let flowW: Double
        let startY: Double
        let resolvedColor: ColorRGBA
        let resolvedZ: Double
        if let ownerSticker {
            startX = max(ownerSticker.rect.x + 12.0, min(pt.x, ownerSticker.rect.maxX - 80.0))
            flowW = max(72.0, ownerSticker.rect.maxX - startX - 10.0)
            startY = max(ownerSticker.rect.y + 8.0, min(pt.y - 12.0, ownerSticker.rect.maxY - 30.0))
            resolvedColor = .black
            resolvedZ = max(10.0, ownerSticker.zOrder + 0.5)
        } else {
            startX = pt.x
            flowW = document.layoutMode == .whiteboard ? 420.0 : max(120.0, pageW - pt.x - 36.0)
            startY = max(20.0, pt.y - 12.0)
            let darkPaper = document.paperColor.isDarkPaper
            resolvedColor = (darkPaper && !contentMatchesTheme) ? .white : .black
            resolvedZ = 10.0
        }
        let newBox = NoteTextBox(
            rect: RectD(x: startX, y: startY, width: flowW, height: 40.0),
            text: "",
            fontFamily: document.defaultFontFamily,
            fontSize: document.defaultFontSize,
            color: resolvedColor,
            narrowMargins: document.narrowMargins,
            isDocumentFlow: true,
            pageIndex: pIdx,
            zOrder: resolvedZ,
            parentStickerID: ownerSticker?.id
        )
        pushSplitUndo()
        var updated = document
        updated.textBoxes.append(newBox)
        updated.modifiedAt = Date()
        document = updated
        tappedSelection = .textBox(newBox.id)
        editingTextBoxID = newBox.id
        onSaveDebounced(updated)
    }

    private func deleteTappedSelection(_ sel: TappedSelection) {
        pushSplitUndo()
        var updated = document
        switch sel {
        case .shape(let id): updated.shapes.removeAll { $0.id == id }
        case .textBox(let id): updated.textBoxes.removeAll { $0.id == id }
        case .image(let id): updated.images.removeAll { $0.id == id }
        case .sticker(let id): updated.stickers.removeAll { $0.id == id }
        case .media(let id):
            NotificationCenter.default.post(name: .veritasStopMediaEmbed, object: Set([id]))
            updated.mediaEmbeds.removeAll { $0.id == id }
        }
        tappedSelection = nil
        editingTextBoxID = nil
        updated.modifiedAt = Date()
        document = updated
        onSaveDebounced(updated)
    }

    private func recomputeSplitLassoBounds() {
        var rects: [RectD] = []
        let sSet = Set(lassoSelectedStrokeIDs)
        let shSet = Set(lassoSelectedShapeIDs)
        let tbSet = Set(lassoSelectedTextBoxIDs)
        let imSet = Set(lassoSelectedImageIDs)
        let stSet = Set(lassoSelectedStickerIDs)
        let mSet = Set(lassoSelectedMediaIDs)
        let tpSet = Set(lassoSelectedTapeIDs)
        rects.append(contentsOf: document.strokes.filter { sSet.contains($0.id) }.map(\.bounds))
        rects.append(contentsOf: document.shapes.filter { shSet.contains($0.id) }.map(\.rect))
        rects.append(contentsOf: document.textBoxes.filter { tbSet.contains($0.id) }.map(\.rect))
        rects.append(contentsOf: document.images.filter { imSet.contains($0.id) }.map(\.rect))
        rects.append(contentsOf: document.stickers.filter { stSet.contains($0.id) }.map(\.rect))
        rects.append(contentsOf: document.mediaEmbeds.filter { mSet.contains($0.id) }.map(\.rect))
        rects.append(contentsOf: document.tapes.filter { tpSet.contains($0.id) }.map { CanvasShapeEraserHelper.tapeBoundingRect($0) })
        if let first = rects.first {
            lassoSelectionRect = rects.dropFirst().reduce(first) { $0.union($1) }
        } else {
            lassoSelectionRect = .zero
            lassoSelectionPolygon.removeAll()
        }
    }

    private func commitSplitLassoTranslation() {
        let d = lassoDragTranslationCanvas
        guard abs(d.x) > 0.5 || abs(d.y) > 0.5 else {
            lassoDragTranslationCanvas = .zero
            return
        }
        pushSplitUndo()
        var updated = document
        let movedStickerIDs = Set(lassoSelectedStickerIDs)
        let sSet = Set(lassoSelectedStrokeIDs)
        for i in updated.strokes.indices where sSet.contains(updated.strokes[i].id) {
            for j in updated.strokes[i].segments.indices {
                updated.strokes[i].segments[j].p0 = updated.strokes[i].segments[j].p0 + d
                updated.strokes[i].segments[j].cp1 = updated.strokes[i].segments[j].cp1 + d
                updated.strokes[i].segments[j].cp2 = updated.strokes[i].segments[j].cp2 + d
                updated.strokes[i].segments[j].p1 = updated.strokes[i].segments[j].p1 + d
            }
            updated.strokes[i].recomputeBounds()
            StickerMiniCanvasAttachmentHelper.attachStrokeIfEligible(
                &updated.strokes[i],
                in: updated.stickers,
                layoutMode: updated.layoutMode,
                excluding: movedStickerIDs
            )
        }
        let shSet = Set(lassoSelectedShapeIDs)
        for i in updated.shapes.indices where shSet.contains(updated.shapes[i].id) && !updated.shapes[i].isLocked {
            updated.shapes[i].rect.x += d.x; updated.shapes[i].rect.y += d.y
            if let ls = updated.shapes[i].lineStart, let le = updated.shapes[i].lineEnd {
                updated.shapes[i].lineStart = ls + d; updated.shapes[i].lineEnd = le + d
            }
            if let cp = updated.shapes[i].controlPoint { updated.shapes[i].controlPoint = cp + d }
            for eIdx in updated.shapes[i].erasedPaths.indices {
                updated.shapes[i].erasedPaths[eIdx].points = updated.shapes[i].erasedPaths[eIdx].points.map { $0 + d }
            }
            StickerMiniCanvasAttachmentHelper.attachShapeIfEligible(
                &updated.shapes[i],
                in: updated.stickers,
                layoutMode: updated.layoutMode,
                excluding: movedStickerIDs
            )
        }
        let tbSet = Set(lassoSelectedTextBoxIDs)
        for i in updated.textBoxes.indices where tbSet.contains(updated.textBoxes[i].id) && !updated.textBoxes[i].isLocked {
            updated.textBoxes[i].rect.x += d.x; updated.textBoxes[i].rect.y += d.y
            StickerMiniCanvasAttachmentHelper.attachTextBoxIfEligible(
                &updated.textBoxes[i],
                in: updated.stickers,
                inkZOrder: updated.inkZOrder,
                layoutMode: updated.layoutMode,
                excluding: movedStickerIDs
            )
        }
        let imSet = Set(lassoSelectedImageIDs)
        for i in updated.images.indices where imSet.contains(updated.images[i].id) {
            updated.images[i].rect.x += d.x; updated.images[i].rect.y += d.y
        }
        let stSet = Set(lassoSelectedStickerIDs)
        for i in updated.stickers.indices where stSet.contains(updated.stickers[i].id) && !updated.stickers[i].isLocked {
            updated.stickers[i].rect.x += d.x; updated.stickers[i].rect.y += d.y
        }
        let mSet = Set(lassoSelectedMediaIDs)
        for i in updated.mediaEmbeds.indices where mSet.contains(updated.mediaEmbeds[i].id) && !updated.mediaEmbeds[i].isLocked {
            updated.mediaEmbeds[i].rect.x += d.x; updated.mediaEmbeds[i].rect.y += d.y
        }
        let tpSet = Set(lassoSelectedTapeIDs)
        for i in updated.tapes.indices where tpSet.contains(updated.tapes[i].id) {
            updated.tapes[i].start = updated.tapes[i].start + d
            updated.tapes[i].end = updated.tapes[i].end + d
            updated.tapes[i].points = updated.tapes[i].points.map { $0 + d }
        }
        updated.modifiedAt = Date()
        document = updated
        lassoSelectionRect.x += d.x
        lassoSelectionRect.y += d.y
        if !lassoSelectionPolygon.isEmpty {
            lassoSelectionPolygon = lassoSelectionPolygon.map { $0 + d }
        }
        lassoDragTranslationCanvas = .zero
        spatialIndex.rebuild(from: updated.strokes)
        onSaveDebounced(updated)
    }

    private func duplicateSplitLassoSelection() {
        pushSplitUndo()
        let off = Vec2(24, 24)
        var updated = document
        var newS: [UUID] = []
        let sSet = Set(lassoSelectedStrokeIDs)
        for var st in updated.strokes where sSet.contains(st.id) {
            st.id = UUID()
            for j in st.segments.indices {
                st.segments[j].p0 = st.segments[j].p0 + off
                st.segments[j].cp1 = st.segments[j].cp1 + off
                st.segments[j].cp2 = st.segments[j].cp2 + off
                st.segments[j].p1 = st.segments[j].p1 + off
            }
            st.recomputeBounds()
            updated.strokes.append(st)
            newS.append(st.id)
        }
        var newSh: [UUID] = []
        let shSet = Set(lassoSelectedShapeIDs)
        for var sh in updated.shapes where shSet.contains(sh.id) {
            sh.id = UUID(); sh.rect.x += off.x; sh.rect.y += off.y
            if let ls = sh.lineStart, let le = sh.lineEnd { sh.lineStart = ls + off; sh.lineEnd = le + off }
            if let cp = sh.controlPoint { sh.controlPoint = cp + off }
            updated.shapes.append(sh); newSh.append(sh.id)
        }
        lassoSelectedStrokeIDs = newS
        lassoSelectedShapeIDs = newSh
        lassoSelectionPolygon.removeAll()
        updated.modifiedAt = Date()
        document = updated
        recomputeSplitLassoBounds()
        spatialIndex.rebuild(from: updated.strokes)
        onSaveDebounced(updated)
    }

    private func deleteSplitLassoSelection() {
        pushSplitUndo()
        var updated = document
        let sSet = Set(lassoSelectedStrokeIDs)
        let shSet = Set(lassoSelectedShapeIDs)
        let tbSet = Set(lassoSelectedTextBoxIDs)
        let imSet = Set(lassoSelectedImageIDs)
        let stSet = Set(lassoSelectedStickerIDs)
        let mSet = Set(lassoSelectedMediaIDs)
        let tpSet = Set(lassoSelectedTapeIDs)
        updated.strokes.removeAll { sSet.contains($0.id) }
        updated.shapes.removeAll { shSet.contains($0.id) }
        updated.textBoxes.removeAll { tbSet.contains($0.id) }
        updated.images.removeAll { imSet.contains($0.id) }
        updated.stickers.removeAll { stSet.contains($0.id) }
        if !mSet.isEmpty {
            NotificationCenter.default.post(name: .veritasStopMediaEmbed, object: mSet)
        }
        updated.mediaEmbeds.removeAll { mSet.contains($0.id) }
        updated.tapes.removeAll { tpSet.contains($0.id) }
        clearLassoSelection()
        updated.modifiedAt = Date()
        document = updated
        spatialIndex.rebuild(from: updated.strokes)
        onSaveDebounced(updated)
    }

    private func clearLassoSelection() {
        lassoSelectedStrokeIDs.removeAll()
        lassoSelectedShapeIDs.removeAll()
        lassoSelectedTextBoxIDs.removeAll()
        lassoSelectedImageIDs.removeAll()
        lassoSelectedStickerIDs.removeAll()
        lassoSelectedMediaIDs.removeAll()
        lassoSelectedTapeIDs.removeAll()
        lassoSelectionPolygon.removeAll()
        lassoSelectionRect = .zero
        lassoDragTranslationCanvas = .zero
    }

    private func performSplitUndo() {
        guard let prev = undoStack.popLast() else { return }
        redoStack.append(document)
        document = prev
        clearLassoSelection()
        tappedSelection = nil
        editingTextBoxID = nil
        spatialIndex.rebuild(from: prev.strokes)
        syncExternalUndoState()
        onSaveDebounced(prev)
        onToast("Undo")
    }

    private func performSplitRedo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(document)
        document = next
        clearLassoSelection()
        tappedSelection = nil
        editingTextBoxID = nil
        spatialIndex.rebuild(from: next.strokes)
        syncExternalUndoState()
        onSaveDebounced(next)
        onToast("Redo")
    }

    private func syncExternalUndoState() {
        canUndoExternal = !undoStack.isEmpty
        canRedoExternal = !redoStack.isEmpty
    }

    private func pushSplitUndo() {
        undoStack.append(document)
        if undoStack.count > 25 { undoStack.removeFirst() }
        redoStack.removeAll()
        syncExternalUndoState()
    }
}

// MARK: - Helper Sheets (Templates, Audio Transcripts, Pickers, Share)

private struct PaperTemplateConfigSheet: View {
    @Binding var document: VeritasDocument
    let palette: VeritasThemePalette
    @Environment(\.dismiss) private var dismiss

    private let colorCols = Array(repeating: GridItem(.adaptive(minimum: 56), spacing: 10), count: 4)

    var body: some View {
        NavigationStack {
            Form {
                Section("Live Preview") {
                    HStack {
                        Spacer()
                        GeometryReader { geo in
                            Canvas { ctx, size in
                                let r = CGRect(origin: .zero, size: size)
                                let bg = document.paperColor.lightColor
                                ctx.fill(Path(r), with: .color(Color(rgba: bg)))
                                PaperCanvasUnderlayView.drawThumbnailPattern(
                                    in: &ctx,
                                    rect: r,
                                    pattern: document.paperPattern,
                                    isDark: document.paperColor.isDarkPaper
                                )
                            }
                            .frame(width: geo.size.width, height: geo.size.height)
                        }
                        .frame(width: 170, height: 210)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(palette.cardBorder, lineWidth: 1)
                        )
                        .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                        Spacer()
                    }
                    .listRowBackground(Color.clear)
                }

                Section("Paper Theme") {
                    LazyVGrid(columns: colorCols, spacing: 10) {
                        ForEach(PaperThemeColor.allCases, id: \.self) { tone in
                            let selected = document.paperColor == tone
                            Button {
                                document.paperColor = tone
                                document.modifiedAt = Date()
                            } label: {
                                VStack(spacing: 4) {
                                    Circle()
                                        .fill(Color(rgba: tone.lightColor))
                                        .frame(width: 32, height: 32)
                                        .overlay(
                                            Circle().stroke(
                                                selected ? palette.accentBlue : Color.gray.opacity(0.35),
                                                lineWidth: selected ? 3 : 1
                                            )
                                        )
                                    Text(tone.displayName)
                                        .font(.caption2.weight(selected ? .bold : .regular))
                                        .foregroundStyle(palette.primaryText)
                                        .lineLimit(1)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }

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
                        Text("Music Staff").tag(PaperTemplatePattern.music)
                        Text("Checklist").tag(PaperTemplatePattern.checklist)
                        Text("Penmanship").tag(PaperTemplatePattern.penmanship)
                        Text("Day Planner").tag(PaperTemplatePattern.dayPlanner)
                        Text("Week Planner").tag(PaperTemplatePattern.weekPlanner)
                        Text("Storyboard").tag(PaperTemplatePattern.storyboard)
                    }
                }

                Section("Paper Size") {
                    if document.layoutMode == .whiteboard {
                        LabeledContent("Paper Size") {
                            Label("Infinite Whiteboard (Locked)", systemImage: "lock.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Picker("Paper Size", selection: $document.paperSize) {
                            Text("US Letter").tag(PaperSizePreset.letter)
                            Text("US Legal").tag(PaperSizePreset.legal)
                            Text("Tabloid").tag(PaperSizePreset.tabloid)
                            Text("A4").tag(PaperSizePreset.a4)
                            Text("A5").tag(PaperSizePreset.a5)
                            Text("A3").tag(PaperSizePreset.a3)
                            Text("Widescreen 16:9").tag(PaperSizePreset.widescreen)
                        }
                    }
                }

                Section("Text & Margins") {
                    Toggle("Narrow Margins", isOn: $document.narrowMargins)
                    Picker("Default Font", selection: $document.defaultFontFamily) {
                        ForEach(["Inter"] + UIFont.familyNames.sorted(), id: \.self) { fam in
                            Text(fam).tag(fam)
                        }
                    }
                    Picker("Handwriting Language", selection: $document.handwritingLanguage) {
                        Text("English (US)").tag("en_US")
                        Text("English (UK)").tag("en_GB")
                        Text("Hindi (Devanagari)").tag("hi_IN")
                        Text("Hinglish (English + India)").tag("en_IN")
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
    @State private var transcriptionLangCode: String = "auto"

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
                                    .tint(abs(audioManager.playbackRate - rate) < 0.05 ? palette.accentBlue : Color.secondary)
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

                Section("Speech Language & Transcription") {
                    Picker("Language", selection: $transcriptionLangCode) {
                        Text("Auto (Note Default)").tag("auto")
                        Text("English (US)").tag("en-US")
                        Text("Hindi (हिन्दी)").tag("hi-IN")
                        Text("Hinglish (Eng + Hindi)").tag("hi-Latn")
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
                                        let chosenLocale = transcriptionLangCode == "auto"
                                            ? document.handwritingLanguage
                                            : transcriptionLangCode
                                        let segs = await audioManager.transcribeOnDevice(
                                            url: fileURL,
                                            localeIdentifier: chosenLocale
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
                                                .foregroundStyle(isSpokenNow ? Color.white : Color.blue)
                                            Text(seg.text)
                                                .font(.caption)
                                                .foregroundStyle(isSpokenNow ? Color.white : Color.primary)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 3)
                                        .background(isSpokenNow ? palette.accentBlue : Color.clear, in: RoundedRectangle(cornerRadius: 6))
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
