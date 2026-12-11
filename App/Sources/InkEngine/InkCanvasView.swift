import UIKit
import UIKit.UIGestureRecognizerSubclass
import Combine
import MetalKit
import DocumentModel
import InkEngineMath

@MainActor
public final class VeritasFingerModifierTracker: ObservableObject {
    public static let shared = VeritasFingerModifierTracker()

    @Published public private(set) var isShiftHeldPublished = false

    private let activeDirectTouches = NSHashTable<UITouch>.weakObjects()
    private let activePencilTouches = NSHashTable<UITouch>.weakObjects()
    private let listeners = NSHashTable<InkCanvasView>.weakObjects()
    private weak var attachedWindow: UIWindow?
    private var modifierRecognizer: WindowModifierRecognizer?
    private var lastReportedShift = false
    private var lastShiftHeldAt: Date = .distantPast

    public var isShiftHeld: Bool {
        pruneEndedTouches()
        let directCount = activeDirectTouches.allObjects.count
        let pencilCount = activePencilTouches.allObjects.count
        let active = (pencilCount > 0 && directCount >= 1) || directCount >= 2
        if active {
            lastShiftHeldAt = Date()
        }
        return active
    }

    /// Evaluates Shift lock at stroke/drag lift-off so releasing the Pencil (with or without
    /// simultaneously lifting the holding finger) never snaps the shape back to unconstrained geometry.
    public func isShiftHeldForCommit(endingTouch: UITouch? = nil, graceSeconds: TimeInterval = 0.14) -> Bool {
        if isShiftHeld { return true }
        pruneEndedTouches()
        let activeDirect = activeDirectTouches.allObjects
        if let ending = endingTouch {
            if ending.type == .pencil && !activeDirect.isEmpty {
                return true
            }
            if ending.type == .direct && activeDirect.contains(where: { $0 !== ending }) {
                return true
            }
        }
        return Date().timeIntervalSince(lastShiftHeldAt) <= graceSeconds
    }

    private init() {}

    func attach(to window: UIWindow?, listener: InkCanvasView) {
        if !listeners.contains(listener) {
            listeners.add(listener)
        }
        guard let window else { return }
        if attachedWindow !== window {
            if let oldWin = attachedWindow, let oldRec = modifierRecognizer {
                oldWin.removeGestureRecognizer(oldRec)
            }
            let rec = WindowModifierRecognizer(tracker: self)
            window.addGestureRecognizer(rec)
            attachedWindow = window
            modifierRecognizer = rec
            activeDirectTouches.removeAllObjects()
            activePencilTouches.removeAllObjects()
            lastReportedShift = false
            isShiftHeldPublished = false
        }
    }

    func syncFromEvent(_ event: UIEvent?) {
        guard let all = event?.allTouches else { return }
        for t in all {
            if t.phase == .ended || t.phase == .cancelled {
                activePencilTouches.remove(t)
                activeDirectTouches.remove(t)
            } else {
                if t.type == .pencil {
                    if !activePencilTouches.contains(t) { activePencilTouches.add(t) }
                } else if t.type == .direct, t.majorRadius <= 36.0 {
                    if !activeDirectTouches.contains(t) { activeDirectTouches.add(t) }
                }
            }
        }
        notifyIfNeeded()
    }

    fileprivate func handleTouchesBegan(_ touches: Set<UITouch>, event: UIEvent?) {
        for t in touches where t.phase != .ended && t.phase != .cancelled {
            if t.type == .pencil {
                if !activePencilTouches.contains(t) { activePencilTouches.add(t) }
            } else if t.type == .direct, t.majorRadius <= 36.0 {
                if !activeDirectTouches.contains(t) { activeDirectTouches.add(t) }
            }
        }
        syncFromEvent(event)
    }

    fileprivate func handleTouchesEnded(_ touches: Set<UITouch>, event: UIEvent?) {
        _ = isShiftHeld
        for t in touches {
            activePencilTouches.remove(t)
            activeDirectTouches.remove(t)
        }
        syncFromEvent(event)
    }

    private func pruneEndedTouches() {
        for t in activeDirectTouches.allObjects where t.phase == .ended || t.phase == .cancelled {
            activeDirectTouches.remove(t)
        }
        for t in activePencilTouches.allObjects where t.phase == .ended || t.phase == .cancelled {
            activePencilTouches.remove(t)
        }
    }

    private func notifyIfNeeded() {
        let now = isShiftHeld
        guard now != lastReportedShift else { return }
        lastReportedShift = now
        isShiftHeldPublished = now
        for canvas in listeners.allObjects {
            canvas.modifierStateDidChange()
        }
    }

    private final class WindowModifierRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
        weak var tracker: VeritasFingerModifierTracker?

        init(tracker: VeritasFingerModifierTracker) {
            self.tracker = tracker
            super.init(target: nil, action: nil)
            allowedTouchTypes = [
                NSNumber(value: UITouch.TouchType.direct.rawValue),
                NSNumber(value: UITouch.TouchType.pencil.rawValue)
            ]
            // Crucial: UIKit defaults requiresExclusiveTouchType to true, which blocks simultaneous Pencil + Finger!
            requiresExclusiveTouchType = false
            cancelsTouchesInView = false
            delaysTouchesBegan = false
            delaysTouchesEnded = false
            delegate = self
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            tracker?.handleTouchesBegan(touches, event: event)
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
            tracker?.syncFromEvent(event)
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            tracker?.handleTouchesEnded(touches, event: event)
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
            tracker?.handleTouchesEnded(touches, event: event)
        }

        override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
        override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
        override func shouldRequireFailure(of otherGestureRecognizer: UIGestureRecognizer) -> Bool { false }
        override func shouldBeRequiredToFail(by otherGestureRecognizer: UIGestureRecognizer) -> Bool { false }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            true
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }
}

public enum VeritasShapeConstraintHelper {
    public static func snapEndpoint45(from start: Vec2, to end: Vec2, bounds: RectD? = nil) -> Vec2 {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let len = hypot(dx, dy)
        guard len > 1e-3 else { return end }
        let angle = atan2(dy, dx)
        let step = Double.pi / 4.0
        let snapped = (angle / step).rounded() * step
        var out = Vec2(start.x + len * cos(snapped), start.y + len * sin(snapped))
        if let bounds {
            out = Vec2(min(max(out.x, bounds.minX), bounds.maxX), min(max(out.y, bounds.minY), bounds.maxY))
        }
        return out
    }

    public static func constrainedBoxEnd(
        kind: GeometricShapeKind,
        start: Vec2,
        end: Vec2,
        bounds: RectD? = nil
    ) -> Vec2 {
        if kind == .connector || kind == .arrow {
            return snapEndpoint45(from: start, to: end, bounds: bounds)
        }
        let dx = end.x - start.x
        let dy = end.y - start.y
        let signX = dx >= 0 ? 1.0 : -1.0
        let signY = dy >= 0 ? 1.0 : -1.0
        let aspect: Double = (kind == .triangle) ? (sqrt(3.0) * 0.5) : 1.0
        var w = max(12.0, max(abs(dx), abs(dy) / aspect))
        var h = w * aspect
        if let bounds {
            let maxAvailW = signX > 0 ? max(12.0, bounds.maxX - start.x) : max(12.0, start.x - bounds.minX)
            let maxAvailH = signY > 0 ? max(12.0, bounds.maxY - start.y) : max(12.0, start.y - bounds.minY)
            if w > maxAvailW {
                w = maxAvailW
                h = w * aspect
            }
            if h > maxAvailH {
                h = maxAvailH
                w = h / aspect
            }
        }
        return Vec2(start.x + signX * w, start.y + signY * h)
    }
}

public enum ActiveEditorTool: String, CaseIterable {
    case pen
    case fountain
    case pencil
    case calligraphy
    case highlighter
    case eraser
    case lasso
    case shapes
    case textBox
    case ruler
    case pointer
    case tape
    case pan
}

public enum EraserMode: String, CaseIterable {
    case whole
    case partial
}

@MainActor
public protocol InkCanvasInteractionDelegate: AnyObject {
    func canvasDidCommitStroke(_ stroke: InkStroke)
    func canvasDidRequestHoldShapeSnap(for stroke: InkStroke)
    func canvasDidCommitHoldSnappedLine(start: Vec2, end: Vec2, color: ColorRGBA, width: Double, dashPattern: InkDashPattern, pageIndex: Int)
    func canvasDidStartDrawingInteraction()
    func canvasDidCreateInteractiveShape(kind: GeometricShapeKind, rect: RectD, lineStart: Vec2?, lineEnd: Vec2?)
    func canvasDidEraseWholeStrokes(_ ids: [UUID])
    func canvasDidPartialErase(removed: [UUID], replacements: [InkStroke])
    func canvasDidFlushStrokeEraseBatch(removedIDs: [UUID], addedStrokes: [InkStroke])
    func canvasDidBeginEraseGesture()
    func canvasDidEraseShapesAndTapes(from a: Vec2, to b: Vec2, radius: Double, mode: EraserMode)
    func canvasDidEndEraseGesture()
    func canvasDidCompleteLasso(polygon: [Vec2], selectedIDs: [UUID])
    func canvasDidUpdateLassoDrag(translation: Vec2, ended: Bool)
    func canvasDidClearLassoSelection()
    func canvasDidTapStrokeWithAudio(offsetSeconds: Double)
    func canvasDidCreateTapeStrip(points: [Vec2])
    func canvasDidTapTapeStrip(id: UUID)
    func canvasDidTapTextCanvas(at point: Vec2)
    func canvasDidSingleFingerTapCanvas(at point: Vec2)
    func canvasDidTapFillShape(at point: Vec2)
    func canvasDidRequestTwoFingerUndo()
    func canvasDidRequestThreeFingerRedo()
    func canvasDidRequestPencilDoubleTapToggle()
    func canvasDidRequestPencilSqueezePalette(at viewPoint: CGPoint?)
    func canvasDidRequestMultiNoteSwitcher()
    func canvasDidUpdateViewport(_ viewport: CanvasViewportTransform)
    func canvasDidLongPressBlankCanvas(at canvasPoint: Vec2)
}

/// Custom UIKit 240Hz touch + Metal host enforcing strict palm rejection, coalesced + predicted touches,
/// Apple Pencil hover nib preview, barrel double-tap, two-finger Undo, three-finger Redo,
/// live Shape rubber-banding, live Tape strips, Pointer Tail/No-Tail, and Magnetic Ruler straight-edge snap.
public final class InkCanvasView: UIView, UIGestureRecognizerDelegate, UIPencilInteractionDelegate, UIScribbleInteractionDelegate {
    public let mtkView: MTKView
    public let renderer: MetalInkRenderer?
    public weak var interactionDelegate: InkCanvasInteractionDelegate?

    public var activeTool: ActiveEditorTool = .pen
    public var eraserMode: EraserMode = .partial
    public var eraserRadius: Double = 14.0
    public var activeColor: ColorRGBA = .black
    public var activeBaseWidth: Double = 3.1875
    public var activeDashPattern: InkDashPattern = .solid
    public var activeNibAngle: Double = .pi / 4.0
    public var activeShapeKind: GeometricShapeKind = .rectangle
    public var activeShapeHasStroke: Bool = true
    public var activeShapeFillColor: ColorRGBA?
    public var activeTapeColor: ColorRGBA = ColorRGBA(hex: "#F6C33D")
    public var activeTapeThickness: Double = 28.0
    public var activePointerColor: ColorRGBA = ColorRGBA(hex: "#F05F50")
    public var activePointerHasTail: Bool = true
    public var lassoBoxMode: Bool = false
    public var lassoCombineModeIsReplace: Bool = true
    public var currentLassoSelectionRect: RectD?
    public var currentLassoPolygon: [Vec2] = []
    public var activeRulerGeometry: ActiveRulerGeometry?
    public var activeCompassGeometry: ActiveCompassGeometry?
    public var existingTapes: [TapeStrip] = []
    public var layoutMode: CanvasLayoutMode = .seamless
    public var basePageWidth: Double = 612.0

    public var calibrationPreset: InkCalibrationPreset = .veritasDefault
    public var settings: VeritasSettings = VeritasSettings()
    public var spatialIndex: SpatialStrokeIndex?
    public var activeAudioOffsetProvider: (() -> Double?)?
    public var pageHeightProvider: ((Vec2) -> Int)?
    public var pageBoundsForPoint: ((Vec2) -> RectD?)?
    public var isActiveSplitPane: Bool = true {
        didSet {
            pencilInteraction?.isEnabled = isActiveSplitPane
        }
    }
    public var shouldResignFirstResponderOnTouch: Bool = false
    public var hasErasableShapesOrTapes: Bool = true

    public var isActivelyDraggingLasso: Bool { isDraggingLassoSelection }
    public var isActivelyNavigating: Bool {
        panGesture.state == .began || panGesture.state == .changed ||
        pinchGesture.state == .began || pinchGesture.state == .changed
    }

    // Live state
    private weak var activePencilTouch: UITouch?
    private weak var activeFingerDrawTouch: UITouch?
    private var liveBuilder: LiveInkStrokeBuilder?
    private var activeDrawingPageBounds: RectD?
    private var snappedRulerEdge: (start: Vec2, dir: Vec2)?
    private var snappedCompassArc: ActiveCompassGeometry?
    private var lastErasePoint: Vec2?
    private var lastShapeErasePoint: Vec2?
    private var isErasingActive = false
    private var eraseSessionRemovedIDs: Set<UUID> = []
    private var eraseSessionAddedByID: [UUID: InkStroke] = [:]
    private weak var pencilInteraction: UIPencilInteraction?
    private var lassoPoints: [Vec2] = []
    private var isDraggingLassoSelection = false
    private var lassoDragAnchor: Vec2?
    private var shapeStartPoint: Vec2?
    private var shapeCurrentPoint: Vec2?
    private var tapePoints: [Vec2] = []
    private var pointerTrail: [Vec2] = []
    private var pointerFadeWorkItem: DispatchWorkItem?
    private var holdSnapWorkItem: DispatchWorkItem?
    private var holdFillWorkItem: DispatchWorkItem?
    private var lastHoldMotionAnchor: Vec2?

    private struct ActiveHoldSnappedLine {
        var start: Vec2
        var end: Vec2
        let color: ColorRGBA
        let baseWidth: Double
        let dashPattern: InkDashPattern
        let pageIndex: Int
        let sheetBounds: RectD?
        let toolKind: InkToolKind
    }

    private var activeHoldLine: ActiveHoldSnappedLine?
    private var lastHoverLocation: CGPoint?

    // Hover, Lasso, Shape, Tape & Pointer Overlays
    private var isPencilHovering = false
    private let hoverPreviewLayer = CAShapeLayer()
    private let lassoOverlayLayer = CAShapeLayer()
    private let shapePreviewLayer = CAShapeLayer()
    private let tapePreviewLayer = CAShapeLayer()
    private let pointerOverlayLayer = CAShapeLayer()

    // Gestures (explicitly restricted to .direct finger touches so .pencil strokes are never cancelled)
    private var panGesture: UIPanGestureRecognizer!
    private var pinchGesture: UIPinchGestureRecognizer!
    private var singleFingerTap: UITapGestureRecognizer!
    private var twoFingerTap: UITapGestureRecognizer!
    private var threeFingerTap: UITapGestureRecognizer!
    private var longPressGesture: UILongPressGestureRecognizer!
    private var leftEdgePanGesture: UIScreenEdgePanGestureRecognizer!
    private var hoverRecognizer: UIHoverGestureRecognizer!

    private var pinchAnchorCanvas: Vec2 = .zero
    private var initialPinchZoom: CGFloat = 1.0

    public override init(frame: CGRect) {
        self.mtkView = MTKView(frame: frame)
        self.renderer = MetalInkRenderer(mtkView: mtkView)
        super.init(frame: frame)
        setupView()
    }

    public required init?(coder: NSCoder) {
        self.mtkView = MTKView(frame: .zero)
        self.renderer = MetalInkRenderer(mtkView: mtkView)
        super.init(coder: coder)
        setupView()
    }

    private func setupView() {
        isMultipleTouchEnabled = true
        backgroundColor = .clear

        mtkView.frame = bounds
        mtkView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        mtkView.isUserInteractionEnabled = false
        mtkView.isPaused = true
        mtkView.enableSetNeedsDisplay = true
        addSubview(mtkView)

        hoverPreviewLayer.fillColor = UIColor.clear.cgColor
        hoverPreviewLayer.strokeColor = UIColor.systemBlue.withAlphaComponent(0.65).cgColor
        hoverPreviewLayer.lineWidth = 1.25
        hoverPreviewLayer.isHidden = true
        layer.addSublayer(hoverPreviewLayer)

        lassoOverlayLayer.fillColor = UIColor.systemBlue.withAlphaComponent(0.08).cgColor
        lassoOverlayLayer.strokeColor = UIColor.systemBlue.cgColor
        lassoOverlayLayer.lineWidth = 1.75
        lassoOverlayLayer.lineDashPattern = [6, 4]
        layer.addSublayer(lassoOverlayLayer)

        shapePreviewLayer.fillColor = UIColor.clear.cgColor
        shapePreviewLayer.strokeColor = UIColor.white.cgColor
        shapePreviewLayer.lineWidth = 2.0
        shapePreviewLayer.lineCap = .round
        shapePreviewLayer.lineJoin = .round
        layer.addSublayer(shapePreviewLayer)

        tapePreviewLayer.fillColor = UIColor.clear.cgColor
        tapePreviewLayer.strokeColor = UIColor.systemYellow.withAlphaComponent(0.75).cgColor
        tapePreviewLayer.lineWidth = 28.0
        tapePreviewLayer.lineCap = .round
        tapePreviewLayer.lineJoin = .round
        layer.addSublayer(tapePreviewLayer)

        pointerOverlayLayer.fillColor = UIColor.clear.cgColor
        pointerOverlayLayer.strokeColor = UIColor.systemRed.withAlphaComponent(0.92).cgColor
        pointerOverlayLayer.lineWidth = 5.0
        pointerOverlayLayer.lineCap = .round
        pointerOverlayLayer.lineJoin = .round
        pointerOverlayLayer.shadowColor = UIColor.systemRed.cgColor
        pointerOverlayLayer.shadowRadius = 9.0
        pointerOverlayLayer.shadowOpacity = 0.85
        pointerOverlayLayer.shadowOffset = .zero
        layer.addSublayer(pointerOverlayLayer)

        let fingerOnly = [NSNumber(value: UITouch.TouchType.direct.rawValue)]

        // Single-finger / multi-finger pan & pinch zoom (never steals or cancels Apple Pencil)
        panGesture = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        panGesture.minimumNumberOfTouches = 1
        panGesture.maximumNumberOfTouches = 2
        panGesture.allowedTouchTypes = fingerOnly
        panGesture.delaysTouchesBegan = false
        panGesture.delaysTouchesEnded = false
        panGesture.cancelsTouchesInView = false
        panGesture.delegate = self
        addGestureRecognizer(panGesture)

        pinchGesture = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinchGesture.allowedTouchTypes = fingerOnly
        pinchGesture.delaysTouchesBegan = false
        pinchGesture.delaysTouchesEnded = false
        pinchGesture.cancelsTouchesInView = false
        pinchGesture.delegate = self
        addGestureRecognizer(pinchGesture)

        // Single-finger tap (Tape reveal, Text placement, or outside Lasso clear)
        singleFingerTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleFingerTap(_:)))
        singleFingerTap.numberOfTouchesRequired = 1
        singleFingerTap.numberOfTapsRequired = 1
        singleFingerTap.allowedTouchTypes = fingerOnly
        singleFingerTap.delaysTouchesBegan = false
        singleFingerTap.delaysTouchesEnded = false
        singleFingerTap.cancelsTouchesInView = false
        singleFingerTap.delegate = self
        addGestureRecognizer(singleFingerTap)

        // Two-finger tap -> Undo, Three-finger tap -> Redo
        twoFingerTap = UITapGestureRecognizer(target: self, action: #selector(handleTwoFingerTap(_:)))
        twoFingerTap.numberOfTouchesRequired = 2
        twoFingerTap.numberOfTapsRequired = 1
        twoFingerTap.allowedTouchTypes = fingerOnly
        twoFingerTap.delaysTouchesBegan = false
        twoFingerTap.delaysTouchesEnded = false
        twoFingerTap.cancelsTouchesInView = false
        twoFingerTap.delegate = self
        addGestureRecognizer(twoFingerTap)

        threeFingerTap = UITapGestureRecognizer(target: self, action: #selector(handleThreeFingerTap(_:)))
        threeFingerTap.numberOfTouchesRequired = 3
        threeFingerTap.numberOfTapsRequired = 1
        threeFingerTap.allowedTouchTypes = fingerOnly
        threeFingerTap.delaysTouchesBegan = false
        threeFingerTap.delaysTouchesEnded = false
        threeFingerTap.cancelsTouchesInView = false
        threeFingerTap.delegate = self
        addGestureRecognizer(threeFingerTap)

        singleFingerTap.require(toFail: twoFingerTap)
        twoFingerTap.require(toFail: threeFingerTap)

        // Left-edge finger swipe to open multi-note switcher without interfering with Pencil ink
        leftEdgePanGesture = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handleLeftEdgeSwipe(_:)))
        leftEdgePanGesture.edges = .left
        leftEdgePanGesture.allowedTouchTypes = fingerOnly
        leftEdgePanGesture.delaysTouchesBegan = false
        leftEdgePanGesture.cancelsTouchesInView = false
        leftEdgePanGesture.delegate = self
        addGestureRecognizer(leftEdgePanGesture)

        // Long-press on blank canvas to drop Pin / Quick Insert capsule (direct finger only)
        longPressGesture = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPressGesture.minimumPressDuration = 0.48
        longPressGesture.allowableMovement = 14
        longPressGesture.allowedTouchTypes = fingerOnly
        longPressGesture.delaysTouchesBegan = false
        longPressGesture.cancelsTouchesInView = false
        longPressGesture.delegate = self
        addGestureRecognizer(longPressGesture)

        // Apple Pencil hover nib preview
        hoverRecognizer = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
        addGestureRecognizer(hoverRecognizer)

        // Apple Pencil barrel double-tap interaction
        let interaction = UIPencilInteraction()
        interaction.delegate = self
        interaction.isEnabled = isActiveSplitPane
        addInteraction(interaction)
        self.pencilInteraction = interaction

        // Prevent iPadOS Scribble from hijacking Apple Pencil strokes on the canvas
        let scribble = UIScribbleInteraction(delegate: self)
        addInteraction(scribble)
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        VeritasFingerModifierTracker.shared.attach(to: window, listener: self)
    }

    func modifierStateDidChange() {
        if activeTool == .shapes && shapeStartPoint != nil {
            updateShapePreviewOverlay()
        } else if activeHoldLine != nil {
            updateHoldLinePreviewOverlay()
        }
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        if let renderer {
            let clamped = clampedViewport(renderer.viewport)
            if clamped != renderer.viewport {
                renderer.viewport = clamped
                mtkView.setNeedsDisplay()
            }
        }
    }

    public func setPanOneFingerEnabled(_ enabled: Bool) {
        panGesture.minimumNumberOfTouches = (enabled || settings.fingerPansOnly) ? 1 : 2
    }

    // MARK: - UIScribbleInteractionDelegate

    public func scribbleInteraction(_ interaction: UIScribbleInteraction, shouldBeginAt location: CGPoint) -> Bool {
        false
    }

    // MARK: - 240Hz Raw Touch Pipeline (Coalesced + Predicted + Strict Palm Rejection)

    public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        VeritasFingerModifierTracker.shared.handleTouchesBegan(touches, event: event)
        let pencilTouches = touches.filter { $0.type == .pencil }
        if !pencilTouches.isEmpty {
            if shouldResignFirstResponderOnTouch && activeTool != .textBox {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
            activeFingerDrawTouch = nil
            if activePencilTouch == nil, let firstPencil = pencilTouches.first {
                activePencilTouch = firstPencil
                hoverPreviewLayer.isHidden = true
                interactionDelegate?.canvasDidStartDrawingInteraction()
                beginDrawingTouch(firstPencil, event: event)
            }
            return
        }

        // Strict Finger-Pan Mode: finger touches only pan/pinch/tap (never draw strokes/lasso/tape)
        if settings.fingerPansOnly {
            return
        }

        if activePencilTouch != nil || isPencilHovering || (event?.allTouches?.count ?? 0) > 1 {
            return
        }

        if activeTool == .pan || activeTool == .ruler || activeTool == .textBox {
            return
        }

        if let firstDirect = touches.first(where: { $0.type == .direct }) {
            if firstDirect.majorRadius > 32.0 {
                return
            }
            if activeTool == .shapes, let renderer {
                let pt = renderer.viewport.viewToCanvas(firstDirect.location(in: self))
                scheduleTapHoldFill(at: pt)
            }
            activeFingerDrawTouch = firstDirect
            interactionDelegate?.canvasDidStartDrawingInteraction()
            beginDrawingTouch(firstDirect, event: event)
        }
    }

    public override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        VeritasFingerModifierTracker.shared.syncFromEvent(event)
        holdFillWorkItem?.cancel()

        if let pencil = activePencilTouch, touches.contains(pencil) {
            continueDrawingTouch(pencil, event: event)
            return
        }
        if activePencilTouch == nil && !isPencilHovering,
           let direct = activeFingerDrawTouch, touches.contains(direct) {
            continueDrawingTouch(direct, event: event)
        }
    }

    public override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        holdSnapWorkItem?.cancel()
        holdSnapWorkItem = nil
        holdFillWorkItem?.cancel()
        holdFillWorkItem = nil

        if let pencil = activePencilTouch, touches.contains(pencil) {
            endDrawingTouch(pencil, event: event)
            activePencilTouch = nil
            VeritasFingerModifierTracker.shared.handleTouchesEnded(touches, event: event)
            return
        }
        if let direct = activeFingerDrawTouch, touches.contains(direct) {
            endDrawingTouch(direct, event: event)
            activeFingerDrawTouch = nil
            VeritasFingerModifierTracker.shared.handleTouchesEnded(touches, event: event)
            return
        }
        VeritasFingerModifierTracker.shared.handleTouchesEnded(touches, event: event)
    }

    public override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        VeritasFingerModifierTracker.shared.handleTouchesEnded(touches, event: event)
        holdSnapWorkItem?.cancel()
        holdSnapWorkItem = nil
        holdFillWorkItem?.cancel()
        holdFillWorkItem = nil

        if let pencil = activePencilTouch, touches.contains(pencil) {
            commitPartialOnCancelOrClear()
            activePencilTouch = nil
            return
        }
        if let direct = activeFingerDrawTouch, touches.contains(direct) {
            commitPartialOnCancelOrClear()
            activeFingerDrawTouch = nil
        }
    }

    private func clampPoint(_ pt: Vec2, to rect: RectD) -> Vec2 {
        Vec2(
            min(max(pt.x, rect.minX), rect.maxX),
            min(max(pt.y, rect.minY), rect.maxY)
        )
    }

    private func clampSample(_ sample: StrokeInputSample, to rect: RectD?) -> StrokeInputSample {
        guard let rect else { return sample }
        let clamped = clampPoint(sample.position, to: rect)
        if clamped == sample.position { return sample }
        return StrokeInputSample(
            position: clamped,
            timestamp: sample.timestamp,
            force: sample.force,
            altitude: sample.altitude,
            azimuth: sample.azimuth,
            isPredicted: sample.isPredicted,
            estimationIndex: sample.estimationIndex
        )
    }

    private func pointHitsCurrentLassoSelection(_ pt: Vec2, pad: Double) -> Bool {
        if let selRect = currentLassoSelectionRect, selRect.width > 0, selRect.height > 0 {
            if selRect.insetBy(dx: -pad * 0.5, dy: -pad * 0.5).contains(pt) {
                return true
            }
        }
        if !lassoBoxMode && currentLassoPolygon.count >= 3, let spatialIndex {
            return spatialIndex.polygonContains(pt, in: currentLassoPolygon, padding: pad)
        }
        return false
    }

    private func beginDrawingTouch(_ touch: UITouch, event: UIEvent?) {
        guard let renderer else { return }
        holdSnapWorkItem?.cancel()
        holdSnapWorkItem = nil
        activeHoldLine = nil
        let coalesced = event?.coalescedTouches(for: touch) ?? [touch]
        var samples = makeSamples(from: coalesced, viewport: renderer.viewport, isPredicted: false)
        guard let first = samples.first else { return }

        switch activeTool {
        case .pen, .fountain, .pencil, .calligraphy, .highlighter:
            if layoutMode != .whiteboard, let lookup = pageBoundsForPoint {
                guard let sheet = lookup(first.position) else {
                    activeDrawingPageBounds = nil
                    return
                }
                activeDrawingPageBounds = sheet
                samples = samples.map { clampSample($0, to: sheet) }
            } else {
                activeDrawingPageBounds = nil
            }
            guard let boundedFirst = samples.first else { return }

            snappedRulerEdge = matchingRulerEdge(near: boundedFirst.position)
            snappedCompassArc = nil
            if let edge = snappedRulerEdge {
                samples = samples.map { clampSample(projectSample($0, onto: edge), to: activeDrawingPageBounds) }
            } else if let compass = matchingCompassRing(near: boundedFirst.position) {
                snappedCompassArc = compass
                samples = samples.map { clampSample(projectSample($0, ontoCompass: compass), to: activeDrawingPageBounds) }
            }
            lastHoldMotionAnchor = samples.first?.position

            let toolKind = currentInkToolKind()
            let pageIdx = pageHeightProvider?(boundedFirst.position) ?? 0
            let currentZoom = Double(renderer.viewport.zoom)
            let currentScale = Double(max(mtkView.contentScaleFactor, 1.0))
            let builder = LiveInkStrokeBuilder(
                tool: toolKind,
                dashPattern: activeDashPattern,
                color: activeColor,
                baseWidth: activeBaseWidth,
                nibAngle: activeNibAngle,
                pageIndex: pageIdx,
                audioOffsetSeconds: activeAudioOffsetProvider?(),
                preset: calibrationPreset,
                zoomScale: currentZoom,
                screenScale: currentScale
            )
            builder.appendCoalesced(samples)
            self.liveBuilder = builder
            updateRendererActiveSnapshot()

        case .shapes:
            if layoutMode != .whiteboard, let lookup = pageBoundsForPoint {
                guard let sheet = lookup(first.position) else {
                    activeDrawingPageBounds = nil
                    return
                }
                activeDrawingPageBounds = sheet
            } else {
                activeDrawingPageBounds = nil
            }
            let clamped = activeDrawingPageBounds.map { clampPoint(first.position, to: $0) } ?? first.position
            shapeStartPoint = clamped
            shapeCurrentPoint = clamped
            updateShapePreviewOverlay()

        case .eraser:
            activeDrawingPageBounds = nil
            snappedRulerEdge = matchingRulerEdge(near: first.position)
            snappedCompassArc = nil
            let startPt = snappedRulerEdge.map { projectSample(first, onto: $0).position } ?? first.position
            if !isErasingActive {
                isErasingActive = true
                eraseSessionRemovedIDs.removeAll(keepingCapacity: true)
                eraseSessionAddedByID.removeAll(keepingCapacity: true)
                lastShapeErasePoint = nil
                interactionDelegate?.canvasDidBeginEraseGesture()
            }
            lastErasePoint = startPt
            performErase(from: startPt, to: startPt)

        case .lasso:
            activeDrawingPageBounds = nil
            let pad = 16.0 / max(Double(renderer.viewport.zoom), 0.25)
            let hasActiveSel = (currentLassoSelectionRect?.width ?? 0) > 0 || currentLassoPolygon.count >= 3
            if hasActiveSel && lassoCombineModeIsReplace && pointHitsCurrentLassoSelection(first.position, pad: pad) {
                isDraggingLassoSelection = true
                lassoDragAnchor = first.position
                lassoPoints.removeAll()
                lassoOverlayLayer.path = nil
                return
            }
            if hasActiveSel && lassoCombineModeIsReplace {
                interactionDelegate?.canvasDidClearLassoSelection()
            }
            isDraggingLassoSelection = false
            lassoDragAnchor = nil
            lassoPoints = [first.position]
            updateLassoOverlay()

        case .tape:
            if layoutMode != .whiteboard, let lookup = pageBoundsForPoint {
                guard let sheet = lookup(first.position) else {
                    activeDrawingPageBounds = nil
                    return
                }
                activeDrawingPageBounds = sheet
            } else {
                activeDrawingPageBounds = nil
            }
            let clamped = activeDrawingPageBounds.map { clampPoint(first.position, to: $0) } ?? first.position
            tapePoints = [clamped]
            updateTapePreviewOverlay()

        case .pointer:
            activeDrawingPageBounds = nil
            pointerFadeWorkItem?.cancel()
            pointerFadeWorkItem = nil
            pointerOverlayLayer.removeAnimation(forKey: "fadePointer")
            pointerOverlayLayer.opacity = 1.0
            pointerTrail = [first.position]
            updatePointerOverlay()

        case .textBox:
            activeDrawingPageBounds = nil
            if layoutMode != .whiteboard, let lookup = pageBoundsForPoint, lookup(first.position) == nil {
                return
            }
            interactionDelegate?.canvasDidTapTextCanvas(at: first.position)

        case .ruler, .pan:
            activeDrawingPageBounds = nil
        }
    }

    private func continueDrawingTouch(_ touch: UITouch, event: UIEvent?) {
        guard let renderer else { return }
        let coalesced = event?.coalescedTouches(for: touch) ?? [touch]
        var samples = makeSamples(from: coalesced, viewport: renderer.viewport, isPredicted: false)
        let predictedRaw = event?.predictedTouches(for: touch) ?? []
        var predictedSamples = makeSamples(from: predictedRaw, viewport: renderer.viewport, isPredicted: true)

        if var holdLine = activeHoldLine, let last = samples.last {
            var targetEnd = holdLine.sheetBounds.map { clampPoint(last.position, to: $0) } ?? last.position
            if VeritasFingerModifierTracker.shared.isShiftHeld {
                targetEnd = VeritasShapeConstraintHelper.snapEndpoint45(
                    from: holdLine.start,
                    to: targetEnd,
                    bounds: holdLine.sheetBounds
                )
            }
            holdLine.end = targetEnd
            activeHoldLine = holdLine
            updateHoldLinePreviewOverlay()
            return
        }

        switch activeTool {
        case .pen, .fountain, .pencil, .calligraphy, .highlighter:
            guard let builder = liveBuilder else { return }
            if let sheet = activeDrawingPageBounds {
                samples = samples.map { clampSample($0, to: sheet) }
                predictedSamples = predictedSamples.map { clampSample($0, to: sheet) }
            }
            if let edge = snappedRulerEdge {
                samples = samples.map { clampSample(projectSample($0, onto: edge), to: activeDrawingPageBounds) }
                predictedSamples = predictedSamples.map { clampSample(projectSample($0, onto: edge), to: activeDrawingPageBounds) }
            } else if let compass = snappedCompassArc {
                samples = samples.map { clampSample(projectSample($0, ontoCompass: compass), to: activeDrawingPageBounds) }
                predictedSamples = predictedSamples.map { clampSample(projectSample($0, ontoCompass: compass), to: activeDrawingPageBounds) }
            }
            if let lastPos = samples.last?.position,
               let anchor = lastHoldMotionAnchor,
               lastPos.distance(to: anchor) > 4.5 {
                lastHoldMotionAnchor = lastPos
                holdSnapWorkItem?.cancel()
                scheduleHoldToSnap()
            } else if holdSnapWorkItem == nil && snappedRulerEdge == nil && snappedCompassArc == nil {
                scheduleHoldToSnap()
            }

            builder.preset = calibrationPreset
            builder.appendCoalesced(samples)
            builder.setPredicted(predictedSamples)
            updateRendererActiveSnapshot()

        case .shapes:
            guard shapeStartPoint != nil else { return }
            if let last = samples.last {
                let pt = activeDrawingPageBounds.map { clampPoint(last.position, to: $0) } ?? last.position
                shapeCurrentPoint = pt
                updateShapePreviewOverlay()
            }

        case .eraser:
            for (idx, s) in samples.enumerated() {
                let pt = snappedRulerEdge.map { projectSample(s, onto: $0).position } ?? s.position
                let prev = lastErasePoint ?? pt
                if idx < samples.count - 1 && prev.distance(to: pt) < 1.5 {
                    continue
                }
                performErase(from: prev, to: pt)
                lastErasePoint = pt
            }

        case .lasso:
            if isDraggingLassoSelection, let anchor = lassoDragAnchor, let last = samples.last {
                let delta = last.position - anchor
                renderer.selectedStrokeTranslation = delta
                mtkView.setNeedsDisplay()
                interactionDelegate?.canvasDidUpdateLassoDrag(translation: delta, ended: false)
                return
            }
            if lassoBoxMode {
                if let last = samples.last, let first = lassoPoints.first {
                    lassoPoints = [
                        first,
                        Vec2(last.position.x, first.y),
                        last.position,
                        Vec2(first.x, last.position.y)
                    ]
                }
            } else {
                for s in samples {
                    if let prev = lassoPoints.last, prev.distance(to: s.position) < 2.0 { continue }
                    lassoPoints.append(s.position)
                }
            }
            updateLassoOverlay()

        case .tape:
            guard !tapePoints.isEmpty else { return }
            for s in samples {
                let pt = activeDrawingPageBounds.map { clampPoint(s.position, to: $0) } ?? s.position
                if let prev = tapePoints.last, prev.distance(to: pt) < 2.5 { continue }
                tapePoints.append(pt)
            }
            updateTapePreviewOverlay()

        case .pointer:
            if activePointerHasTail {
                // Keep FULL tail from first contact until lift!
                for s in samples {
                    if let prev = pointerTrail.last, prev.distance(to: s.position) < 1.5 { continue }
                    pointerTrail.append(s.position)
                }
            } else if let last = samples.last {
                pointerTrail = [last.position]
            }
            updatePointerOverlay()

        default:
            break
        }
    }

    private func endDrawingTouch(_ touch: UITouch, event: UIEvent?) {
        guard let renderer else { return }
        let coalesced = event?.coalescedTouches(for: touch) ?? [touch]
        var samples = makeSamples(from: coalesced, viewport: renderer.viewport, isPredicted: false)
        let sheetBounds = activeDrawingPageBounds

        if let holdLine = activeHoldLine {
            let rawEnd = samples.last?.position ?? holdLine.end
            var finalEnd = holdLine.sheetBounds.map { clampPoint(rawEnd, to: $0) } ?? rawEnd
            if VeritasFingerModifierTracker.shared.isShiftHeldForCommit(endingTouch: touch) {
                finalEnd = VeritasShapeConstraintHelper.snapEndpoint45(
                    from: holdLine.start,
                    to: finalEnd,
                    bounds: holdLine.sheetBounds
                )
            }
            activeHoldLine = nil
            activeDrawingPageBounds = nil
            liveBuilder = nil
            snappedRulerEdge = nil
            snappedCompassArc = nil
            lastHoldMotionAnchor = nil
            renderer.activeStrokeSnapshot = nil
            mtkView.setNeedsDisplay()
            shapePreviewLayer.path = nil
            shapePreviewLayer.lineDashPattern = nil
            interactionDelegate?.canvasDidCommitHoldSnappedLine(
                start: holdLine.start,
                end: finalEnd,
                color: holdLine.color,
                width: holdLine.baseWidth,
                dashPattern: holdLine.dashPattern,
                pageIndex: holdLine.pageIndex
            )
            return
        }

        activeDrawingPageBounds = nil

        switch activeTool {
        case .pen, .fountain, .pencil, .calligraphy, .highlighter:
            guard let builder = liveBuilder else { return }
            if let sheetBounds {
                samples = samples.map { clampSample($0, to: sheetBounds) }
            }
            if let edge = snappedRulerEdge {
                samples = samples.map { clampSample(projectSample($0, onto: edge), to: sheetBounds) }
            } else if let compass = snappedCompassArc {
                samples = samples.map { clampSample(projectSample($0, ontoCompass: compass), to: sheetBounds) }
            }
            builder.appendCoalesced(samples)
            let finished = builder.finalizeStroke()
            self.liveBuilder = nil
            self.snappedRulerEdge = nil
            self.snappedCompassArc = nil
            self.lastHoldMotionAnchor = nil
            renderer.activeStrokeSnapshot = nil

            if activeAudioOffsetProvider?() == nil,
               finished.bounds.width < 12 && finished.bounds.height < 12,
               let audioTime = findTappedAudioOffset(near: samples.last?.position ?? finished.segments.first?.p0, radius: 16.0) {
                interactionDelegate?.canvasDidTapStrokeWithAudio(offsetSeconds: audioTime)
                return
            }
            let zoom = Double(renderer.viewport.zoom)
            let screenScale = Double(max(mtkView.contentScaleFactor, 1.0))
            let stats = InkWidthPhysics.widthMultiplierStats(for: finished)
            let endZones = InkWidthPhysics.endZoneWidthMultipliers(
                for: finished,
                zoomScale: zoom,
                screenScale: screenScale,
                screenPixels: 12.0
            )
            let capDeg = StrokeTessellator.capJunctionAngleDegrees(segments: finished.segments, zoomScale: zoom)
            let appVer = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
            let appBuild = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
            AppLogManager.shared.log(
                .info,
                category: "INK",
                String(
                    format: "Stroke tool=%@ base=%.2fpt mult(min=%.3fx mean=%.3fx max=%.3fx) first12px=%.3fx last12px=%.3fx capStep=(%.2fdeg,%.2fdeg) zoom=%.2f scale=%.1f stab=%.2f wobble=%d build=%@ (%@) commit=%@ segs=%d",
                    finished.tool.rawValue,
                    finished.baseWidth,
                    stats.min,
                    stats.mean,
                    stats.max,
                    endZones.firstPx,
                    endZones.lastPx,
                    capDeg.startDeg,
                    capDeg.endDeg,
                    zoom,
                    screenScale,
                    calibrationPreset.stabilizationStrength,
                    calibrationPreset.enableWobbleSmoother ? 1 : 0,
                    appVer,
                    appBuild,
                    AppLogManager.buildCommitTag,
                    finished.segments.count
                )
            )
            interactionDelegate?.canvasDidCommitStroke(finished)

        case .shapes:
            shapePreviewLayer.path = nil
            if let start = shapeStartPoint, let rawEnd = samples.last?.position ?? shapeCurrentPoint {
                let clampedEnd = sheetBounds.map { clampPoint(rawEnd, to: $0) } ?? rawEnd
                let end = VeritasFingerModifierTracker.shared.isShiftHeldForCommit(endingTouch: touch)
                    ? VeritasShapeConstraintHelper.constrainedBoxEnd(
                        kind: activeShapeKind,
                        start: start,
                        end: clampedEnd,
                        bounds: sheetBounds
                    )
                    : clampedEnd
                let minX = min(start.x, end.x)
                let minY = min(start.y, end.y)
                let w = abs(end.x - start.x)
                let h = abs(end.y - start.y)
                if w > 8 || h > 8 {
                    let rect = RectD(x: minX, y: minY, width: max(12, w), height: max(12, h))
                    if activeShapeKind == .connector || activeShapeKind == .arrow {
                        interactionDelegate?.canvasDidCreateInteractiveShape(
                            kind: activeShapeKind,
                            rect: rect,
                            lineStart: start,
                            lineEnd: end
                        )
                    } else {
                        interactionDelegate?.canvasDidCreateInteractiveShape(
                            kind: activeShapeKind,
                            rect: rect,
                            lineStart: nil,
                            lineEnd: nil
                        )
                    }
                }
            }
            shapeStartPoint = nil
            shapeCurrentPoint = nil

        case .eraser:
            for (idx, s) in samples.enumerated() {
                let pt = snappedRulerEdge.map { projectSample(s, onto: $0).position } ?? s.position
                let prev = lastErasePoint ?? pt
                if idx < samples.count - 1 && prev.distance(to: pt) < 1.5 {
                    continue
                }
                performErase(from: prev, to: pt)
                lastErasePoint = pt
            }
            snappedRulerEdge = nil
            lastErasePoint = nil
            lastShapeErasePoint = nil
            flushPendingEraseBatch()
            if isErasingActive {
                isErasingActive = false
                interactionDelegate?.canvasDidEndEraseGesture()
            }

        case .lasso:
            if isDraggingLassoSelection {
                let finalDelta: Vec2
                if let anchor = lassoDragAnchor, let last = samples.last?.position {
                    finalDelta = last - anchor
                } else {
                    finalDelta = renderer.selectedStrokeTranslation
                }
                isDraggingLassoSelection = false
                lassoDragAnchor = nil
                interactionDelegate?.canvasDidUpdateLassoDrag(translation: finalDelta, ended: true)
                renderer.selectedStrokeTranslation = .zero
                mtkView.setNeedsDisplay()
                return
            }

            let bounds = RectD.bounding(points: lassoPoints)
            let span = hypot(bounds.width, bounds.height)
            if span < 8.0 {
                // Tap cleanly outside selection clears selection and resets
                if let pt = lassoPoints.first, let hitTape = hitTestTapeStrip(at: pt) {
                    interactionDelegate?.canvasDidTapTapeStrip(id: hitTape.id)
                } else {
                    interactionDelegate?.canvasDidClearLassoSelection()
                }
            } else if lassoPoints.count >= 3 {
                let closedPoly = lassoPoints + [lassoPoints[0]]
                let selected = spatialIndex?.strokesInsidePolygon(closedPoly, pageIndex: nil).map { $0.id } ?? []
                interactionDelegate?.canvasDidCompleteLasso(polygon: closedPoly, selectedIDs: selected)
            }
            lassoPoints.removeAll()
            lassoOverlayLayer.path = nil

        case .tape:
            tapePreviewLayer.path = nil
            guard !tapePoints.isEmpty else { return }
            if let last = samples.last {
                let pt = sheetBounds.map { clampPoint(last.position, to: $0) } ?? last.position
                if (tapePoints.last?.distance(to: pt) ?? 0) > 1.5 {
                    tapePoints.append(pt)
                }
            }
            let bounds = RectD.bounding(points: tapePoints)
            let span = hypot(bounds.width, bounds.height)
            if span < 8.0, let tapPt = tapePoints.first {
                if let hitTape = hitTestTapeStrip(at: tapPt) {
                    interactionDelegate?.canvasDidTapTapeStrip(id: hitTape.id)
                }
            } else if tapePoints.count >= 2 {
                interactionDelegate?.canvasDidCreateTapeStrip(points: tapePoints)
            }
            tapePoints.removeAll()

        case .pointer:
            let item = DispatchWorkItem { [weak self] in
                guard let self else { return }
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 1.0
                fade.toValue = 0.0
                fade.duration = 0.45
                fade.isRemovedOnCompletion = true
                self.pointerOverlayLayer.add(fade, forKey: "fadePointer")
                self.pointerOverlayLayer.opacity = 0.0
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.46) { [weak self] in
                    guard let self, self.activePencilTouch == nil else { return }
                    self.pointerTrail.removeAll()
                    self.pointerOverlayLayer.path = nil
                    self.pointerOverlayLayer.opacity = 1.0
                }
            }
            pointerFadeWorkItem?.cancel()
            pointerFadeWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + (activePointerHasTail ? 0.50 : 0.16), execute: item)

        default:
            break
        }
    }

    private func commitPartialOnCancelOrClear() {
        if let builder = liveBuilder {
            let committedSegs = builder.currentCommittedSegments()
            self.liveBuilder = nil
            self.snappedRulerEdge = nil
            self.snappedCompassArc = nil
            self.lastHoldMotionAnchor = nil
            renderer?.activeStrokeSnapshot = nil

            if !committedSegs.isEmpty {
                let finished = builder.finalizeStroke()
                let stats = InkWidthPhysics.widthMultiplierStats(for: finished)
                AppLogManager.shared.log(
                    .warning,
                    category: "INK",
                    String(format: "touchesCancelled recovered tool=%@ base=%.2fpt mult(min=%.3fx mean=%.3fx max=%.3fx) segs=%d",
                           finished.tool.rawValue, finished.baseWidth, stats.min, stats.mean, stats.max, finished.segments.count)
                )
                interactionDelegate?.canvasDidCommitStroke(finished)
                return
            }
        }
        cancelActiveDrawing()
    }

    private func cancelActiveDrawing() {
        liveBuilder = nil
        activeHoldLine = nil
        activeDrawingPageBounds = nil
        snappedRulerEdge = nil
        snappedCompassArc = nil
        lastHoldMotionAnchor = nil
        renderer?.activeStrokeSnapshot = nil
        renderer?.selectedStrokeTranslation = .zero
        isDraggingLassoSelection = false
        lassoDragAnchor = nil
        lassoPoints.removeAll()
        lassoOverlayLayer.path = nil
        shapeStartPoint = nil
        shapeCurrentPoint = nil
        shapePreviewLayer.path = nil
        shapePreviewLayer.lineDashPattern = nil
        tapePoints.removeAll()
        tapePreviewLayer.path = nil
        lastErasePoint = nil
        lastShapeErasePoint = nil
        if isErasingActive {
            isErasingActive = false
            flushPendingEraseBatch()
            interactionDelegate?.canvasDidEndEraseGesture()
        }
        mtkView.setNeedsDisplay()
    }

    private func hitTestTapeStrip(at point: Vec2) -> TapeStrip? {
        for tape in existingTapes.reversed() {
            let pts = tape.pathPoints
            let hitR = max(16.0, tape.thickness * 0.65)
            for idx in 0..<max(0, pts.count - 1) {
                if HoldToSnapRecognizer.pointToSegmentDistance(point, pts[idx], pts[idx + 1]) <= hitR {
                    return tape
                }
            }
        }
        return nil
    }

    private func currentInkToolKind() -> InkToolKind {
        switch activeTool {
        case .fountain: return .fountain
        case .pencil: return .pencil
        case .calligraphy: return .calligraphy
        case .highlighter: return .highlighter
        default: return .pen
        }
    }

    // MARK: - Ruler Straight-Edge Snap

    private func matchingRulerEdge(near pt: Vec2) -> (start: Vec2, dir: Vec2)? {
        guard let ruler = activeRulerGeometry else { return nil }
        let distA = HoldToSnapRecognizer.pointToSegmentDistance(pt, ruler.edgeAStart, ruler.edgeAEnd)
        let distB = HoldToSnapRecognizer.pointToSegmentDistance(pt, ruler.edgeBStart, ruler.edgeBEnd)

        if distA <= ruler.snapThresholdCanvas && distA <= distB {
            let dir = (ruler.edgeAEnd - ruler.edgeAStart).normalized()
            return (ruler.edgeAStart, dir)
        } else if distB <= ruler.snapThresholdCanvas {
            let dir = (ruler.edgeBEnd - ruler.edgeBStart).normalized()
            return (ruler.edgeBStart, dir)
        }
        return nil
    }

    private func projectSample(_ sample: StrokeInputSample, onto edge: (start: Vec2, dir: Vec2)) -> StrokeInputSample {
        let v = sample.position - edge.start
        let projLen = v.x * edge.dir.x + v.y * edge.dir.y
        let projected = Vec2(edge.start.x + edge.dir.x * projLen, edge.start.y + edge.dir.y * projLen)
        return StrokeInputSample(
            position: projected,
            timestamp: sample.timestamp,
            force: sample.force,
            altitude: sample.altitude,
            azimuth: sample.azimuth,
            isPredicted: sample.isPredicted,
            estimationIndex: sample.estimationIndex
        )
    }

    // MARK: - Compass Ring Arc Snap

    private func matchingCompassRing(near pt: Vec2) -> ActiveCompassGeometry? {
        guard let compass = activeCompassGeometry, compass.radius > 10 else { return nil }
        let dist = pt.distance(to: compass.center)
        if abs(dist - compass.radius) <= compass.snapThresholdCanvas {
            return compass
        }
        return nil
    }

    private func projectSample(_ sample: StrokeInputSample, ontoCompass compass: ActiveCompassGeometry) -> StrokeInputSample {
        let dx = sample.position.x - compass.center.x
        let dy = sample.position.y - compass.center.y
        let angle = atan2(dy, dx)
        let projected = Vec2(
            compass.center.x + cos(angle) * compass.radius,
            compass.center.y + sin(angle) * compass.radius
        )
        return StrokeInputSample(
            position: projected,
            timestamp: sample.timestamp,
            force: sample.force,
            altitude: sample.altitude,
            azimuth: sample.azimuth,
            isPredicted: sample.isPredicted,
            estimationIndex: sample.estimationIndex
        )
    }

    // MARK: - Hold-to-Snap & Erase

    private func scheduleHoldToSnap() {
        holdSnapWorkItem?.cancel()
        guard snappedRulerEdge == nil, activeHoldLine == nil, activeTool != .shapes, let builder = liveBuilder else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self, let activeBuilder = self.liveBuilder, activeBuilder === builder else { return }
            let candidateStroke = activeBuilder.previewStrokeSnapshot()
            let totalArc = candidateStroke.segments.reduce(0.0) { $0 + $1.p0.distance(to: $1.p1) }
            guard totalArc >= 30.0 else { return }
            if let recognized = HoldToSnapRecognizer.recognize(stroke: candidateStroke) {
                self.holdSnapWorkItem = nil
                let previewStroke = activeBuilder.finalizeStroke()
                self.liveBuilder = nil
                self.renderer?.activeStrokeSnapshot = nil
                self.mtkView.setNeedsDisplay()
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                if case .line(let start, let end) = recognized {
                    // Keep straight line interactive while Apple Pencil remains down so direction & length drag live
                    let latest = self.lastHoldMotionAnchor ?? end
                    let clampedEnd = self.activeDrawingPageBounds.map { self.clampPoint(latest, to: $0) } ?? latest
                    self.activeHoldLine = ActiveHoldSnappedLine(
                        start: start,
                        end: clampedEnd,
                        color: self.activeColor,
                        baseWidth: self.activeBaseWidth,
                        dashPattern: self.activeDashPattern,
                        pageIndex: previewStroke.pageIndex,
                        sheetBounds: self.activeDrawingPageBounds,
                        toolKind: self.currentInkToolKind()
                    )
                    self.updateHoldLinePreviewOverlay()
                } else {
                    self.activeDrawingPageBounds = nil
                    self.interactionDelegate?.canvasDidRequestHoldShapeSnap(for: previewStroke)
                }
            }
        }
        holdSnapWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.56, execute: item)
    }

    private func scheduleTapHoldFill(at point: Vec2) {
        holdFillWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.interactionDelegate?.canvasDidTapFillShape(at: point)
        }
        holdFillWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55, execute: item)
    }

    private func performErase(from a: Vec2, to b: Vec2) {
        let zoomFactor = min(max(Double(renderer?.viewport.zoom ?? 1.0), 0.70), 2.40)
        let effectiveRadius = max(2.5, eraserRadius / zoomFactor)
        let queryPage: Int? = (layoutMode == .whiteboard) ? nil : (pageHeightProvider?(b) ?? 0)

        if let spatialIndex {
            switch eraserMode {
            case .whole:
                let hit = spatialIndex.strokesIntersecting(point: b, radius: effectiveRadius, pageIndex: queryPage)
                if !hit.isEmpty {
                    for s in hit {
                        spatialIndex.remove(id: s.id)
                        renderer?.invalidateCache(for: s.id)
                        if eraseSessionAddedByID.removeValue(forKey: s.id) == nil {
                            eraseSessionRemovedIDs.insert(s.id)
                        }
                    }
                    mtkView.setNeedsDisplay()
                }
            case .partial:
                let res = spatialIndex.erasePartial(from: a, to: b, radius: effectiveRadius, pageIndex: queryPage)
                if !res.removedStrokeIDs.isEmpty {
                    for id in res.removedStrokeIDs {
                        spatialIndex.remove(id: id)
                        renderer?.invalidateCache(for: id)
                        if eraseSessionAddedByID.removeValue(forKey: id) == nil {
                            eraseSessionRemovedIDs.insert(id)
                        }
                    }
                    for rep in res.replacementStrokes {
                        spatialIndex.insert(rep)
                        eraseSessionAddedByID[rep.id] = rep
                    }
                    mtkView.setNeedsDisplay()
                }
            }
        }
        if hasErasableShapesOrTapes {
            if lastShapeErasePoint == nil || lastShapeErasePoint!.distance(to: b) >= 2.0 {
                lastShapeErasePoint = b
                interactionDelegate?.canvasDidEraseShapesAndTapes(from: a, to: b, radius: effectiveRadius, mode: eraserMode)
            }
        }
    }

    private func flushPendingEraseBatch() {
        guard !eraseSessionRemovedIDs.isEmpty || !eraseSessionAddedByID.isEmpty else { return }
        let removed = Array(eraseSessionRemovedIDs)
        let added = Array(eraseSessionAddedByID.values)
        eraseSessionRemovedIDs.removeAll(keepingCapacity: true)
        eraseSessionAddedByID.removeAll(keepingCapacity: true)
        interactionDelegate?.canvasDidFlushStrokeEraseBatch(removedIDs: removed, addedStrokes: added)
    }

    private func findTappedAudioOffset(near point: Vec2?, radius: Double = 22.0) -> Double? {
        guard let point, let spatialIndex else { return nil }
        let zoomScale = max(Double(renderer?.viewport.zoom ?? 1.0), 0.25)
        let scaledRadius = max(radius, radius / zoomScale)
        let pageIdx = pageHeightProvider?(point) ?? 0
        let nearby = spatialIndex.strokesIntersecting(point: point, radius: scaledRadius, pageIndex: pageIdx)
        let synced = nearby.filter { $0.audioOffsetSeconds != nil }
        guard !synced.isEmpty else { return nil }
        let closest = synced.min { a, b in
            minDistance(from: point, to: a) < minDistance(from: point, to: b)
        }
        return closest?.audioOffsetSeconds
    }

    private func minDistance(from point: Vec2, to stroke: InkStroke) -> Double {
        var best = Double.greatestFiniteMagnitude
        for seg in stroke.segments {
            let d = HoldToSnapRecognizer.pointToSegmentDistance(point, seg.p0, seg.p1)
            if d < best { best = d }
        }
        return best
    }

    private func makeSamples(
        from touches: [UITouch],
        viewport: CanvasViewportTransform,
        isPredicted: Bool
    ) -> [StrokeInputSample] {
        touches.map { t in
            let loc = t.preciseLocation(in: self)
            let canvasPt = viewport.viewToCanvas(loc)
            let forceVal = t.maximumPossibleForce > 0 ? Double(t.force) : 1.0
            let azVec = t.azimuthUnitVector(in: self)
            let az = atan2(Double(azVec.dy), Double(azVec.dx))
            return StrokeInputSample(
                position: canvasPt,
                timestamp: t.timestamp,
                force: t.type == .pencil ? max(0.05, forceVal) : 1.0,
                altitude: t.type == .pencil ? Double(t.altitudeAngle) : (.pi * 0.5),
                azimuth: t.type == .pencil ? az : 0.0,
                isPredicted: isPredicted,
                estimationIndex: t.estimationUpdateIndex?.intValue
            )
        }
    }

    private func updateRendererActiveSnapshot() {
        guard let builder = liveBuilder else {
            renderer?.activeStrokeSnapshot = nil
            mtkView.setNeedsDisplay()
            return
        }
        renderer?.activeStrokeSnapshot = (
            tool: builder.tool,
            dash: builder.dashPattern,
            color: builder.color,
            baseWidth: builder.baseWidth,
            committed: builder.currentCommittedSegments(),
            predicted: builder.currentPredictedSegments()
        )
        mtkView.setNeedsDisplay()
    }

    // MARK: - Live Previews (Lasso, Shape, Tape, Pointer, Hover)

    private func updateLassoOverlay() {
        guard let renderer, lassoPoints.count >= 2 else {
            lassoOverlayLayer.path = nil
            return
        }
        let path = UIBezierPath()
        path.move(to: renderer.viewport.canvasToView(lassoPoints[0]))
        for pt in lassoPoints.dropFirst() {
            path.addLine(to: renderer.viewport.canvasToView(pt))
        }
        if lassoBoxMode {
            path.close()
        }
        lassoOverlayLayer.path = path.cgPath
    }

    private func updateShapePreviewOverlay() {
        guard let renderer, let start = shapeStartPoint, let rawEnd = shapeCurrentPoint else {
            shapePreviewLayer.path = nil
            return
        }
        let end = VeritasFingerModifierTracker.shared.isShiftHeld
            ? VeritasShapeConstraintHelper.constrainedBoxEnd(
                kind: activeShapeKind,
                start: start,
                end: rawEnd,
                bounds: activeDrawingPageBounds
            )
            : rawEnd
        let pStart = renderer.viewport.canvasToView(start)
        let pEnd = renderer.viewport.canvasToView(end)
        let rect = CGRect(
            x: min(pStart.x, pEnd.x),
            y: min(pStart.y, pEnd.y),
            width: abs(pEnd.x - pStart.x),
            height: abs(pEnd.y - pStart.y)
        )

        let path = UIBezierPath()
        switch activeShapeKind {
        case .connector:
            path.move(to: pStart)
            path.addLine(to: pEnd)
        case .arrow:
            path.move(to: pStart)
            path.addLine(to: pEnd)
            let dx = pEnd.x - pStart.x
            let dy = pEnd.y - pStart.y
            let len = hypot(dx, dy)
            if len > 4.0 {
                let ang = atan2(dy, dx)
                let headLen = min(max(12.0, CGFloat(activeBaseWidth) * renderer.viewport.zoom * 3.8), len * 0.45)
                let wing1 = CGPoint(x: pEnd.x - headLen * cos(ang - 0.52), y: pEnd.y - headLen * sin(ang - 0.52))
                let wing2 = CGPoint(x: pEnd.x - headLen * cos(ang + 0.52), y: pEnd.y - headLen * sin(ang + 0.52))
                path.move(to: wing1)
                path.addLine(to: pEnd)
                path.addLine(to: wing2)
            }
        case .rectangle:
            path.append(UIBezierPath(rect: rect))
        case .circle:
            path.append(UIBezierPath(ovalIn: rect))
        case .triangle:
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.close()
        case .diamond:
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
            path.close()
        case .hexagon:
            let dx = rect.width * 0.25
            path.move(to: CGPoint(x: rect.minX + dx, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX - dx, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX - dx, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX + dx, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
            path.close()
        case .star:
            let c = CGPoint(x: rect.midX, y: rect.midY)
            let outerR = min(rect.width, rect.height) * 0.5
            let innerR = outerR * 0.42
            for i in 0..<10 {
                let r = (i % 2 == 0) ? outerR : innerR
                let angle = (Double(i) * .pi / 5.0) - (.pi * 0.5)
                let pt = CGPoint(x: c.x + CGFloat(cos(angle)) * r, y: c.y + CGFloat(sin(angle)) * r)
                if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
            }
            path.close()
        }

        let displayStroke = (renderer.isDarkPaper && settings.contentMatchesTheme)
            ? activeColor.invertedForDarkPaper()
            : activeColor
        shapePreviewLayer.strokeColor = activeShapeHasStroke ? UIColor(rgba: displayStroke).cgColor : UIColor.systemBlue.withAlphaComponent(0.75).cgColor
        shapePreviewLayer.fillColor = activeShapeFillColor.map { UIColor(rgba: $0).cgColor } ?? UIColor.clear.cgColor
        shapePreviewLayer.lineWidth = CGFloat(activeBaseWidth) * renderer.viewport.zoom
        shapePreviewLayer.lineDashPattern = activeDashPattern == .dashed ? [8, 6] : (activeDashPattern == .dotted ? [2, 5] : nil)
        shapePreviewLayer.path = path.cgPath
    }

    private func updateHoldLinePreviewOverlay() {
        guard let renderer, let line = activeHoldLine else {
            shapePreviewLayer.path = nil
            shapePreviewLayer.lineDashPattern = nil
            return
        }
        let pStart = renderer.viewport.canvasToView(line.start)
        let pEnd = renderer.viewport.canvasToView(line.end)
        let path = UIBezierPath()
        path.move(to: pStart)
        path.addLine(to: pEnd)

        let displayStroke = (renderer.isDarkPaper && settings.contentMatchesTheme && line.toolKind != .highlighter)
            ? line.color.invertedForDarkPaper()
            : line.color
        shapePreviewLayer.strokeColor = UIColor(rgba: displayStroke).cgColor
        shapePreviewLayer.fillColor = UIColor.clear.cgColor
        let lw = CGFloat(line.baseWidth) * renderer.viewport.zoom
        shapePreviewLayer.lineWidth = lw
        shapePreviewLayer.lineCap = .round
        if line.dashPattern == .dashed {
            shapePreviewLayer.lineDashPattern = [NSNumber(value: Float(max(lw * 2.6, 5.2))), NSNumber(value: Float(max(lw * 2.2, 5.0)))]
        } else if line.dashPattern == .dotted {
            shapePreviewLayer.lineDashPattern = [NSNumber(value: 0.1), NSNumber(value: Float(max(lw * 2.6, 5.5)))]
        } else {
            shapePreviewLayer.lineDashPattern = nil
        }
        shapePreviewLayer.path = path.cgPath
    }

    private func updateTapePreviewOverlay() {
        guard let renderer, tapePoints.count >= 2 else {
            tapePreviewLayer.path = nil
            return
        }
        let path = UIBezierPath()
        let vPts = tapePoints.map { renderer.viewport.canvasToView($0) }
        path.move(to: vPts[0])
        if vPts.count == 2 {
            path.addLine(to: vPts[1])
        } else {
            for i in 1..<(vPts.count - 1) {
                let mid = CGPoint(x: (vPts[i].x + vPts[i + 1].x) * 0.5, y: (vPts[i].y + vPts[i + 1].y) * 0.5)
                path.addQuadCurve(to: mid, controlPoint: vPts[i])
            }
            if let last = vPts.last { path.addLine(to: last) }
        }
        tapePreviewLayer.strokeColor = UIColor(rgba: activeTapeColor).withAlphaComponent(0.84).cgColor
        tapePreviewLayer.lineWidth = CGFloat(activeTapeThickness) * renderer.viewport.zoom
        tapePreviewLayer.path = path.cgPath
    }

    private func updatePointerOverlay() {
        guard let renderer, !pointerTrail.isEmpty else {
            pointerOverlayLayer.path = nil
            return
        }
        let glowCol = UIColor(rgba: activePointerColor)
        pointerOverlayLayer.strokeColor = glowCol.withAlphaComponent(0.95).cgColor
        pointerOverlayLayer.shadowColor = glowCol.cgColor
        pointerOverlayLayer.shadowRadius = 9.0
        pointerOverlayLayer.shadowOpacity = 0.85
        if !activePointerHasTail || pointerTrail.count == 1, let last = pointerTrail.last {
            let vp = renderer.viewport.canvasToView(last)
            let r = max(7.0, CGFloat(activeBaseWidth) * renderer.viewport.zoom * 1.4)
            pointerOverlayLayer.fillColor = glowCol.withAlphaComponent(0.92).cgColor
            pointerOverlayLayer.path = UIBezierPath(ovalIn: CGRect(x: vp.x - r, y: vp.y - r, width: r * 2, height: r * 2)).cgPath
            return
        }
        pointerOverlayLayer.fillColor = UIColor.clear.cgColor
        pointerOverlayLayer.lineWidth = max(4.5, CGFloat(activeBaseWidth) * renderer.viewport.zoom)
        let vPts = pointerTrail.map { renderer.viewport.canvasToView($0) }
        let path = UIBezierPath()
        path.move(to: vPts[0])
        if vPts.count == 2 {
            path.addLine(to: vPts[1])
        } else {
            for i in 1..<(vPts.count - 1) {
                let mid = CGPoint(x: (vPts[i].x + vPts[i + 1].x) * 0.5, y: (vPts[i].y + vPts[i + 1].y) * 0.5)
                path.addQuadCurve(to: mid, controlPoint: vPts[i])
            }
            if let last = vPts.last { path.addLine(to: last) }
        }
        pointerOverlayLayer.path = path.cgPath
    }

    @objc private func handleHover(_ gesture: UIHoverGestureRecognizer) {
        switch gesture.state {
        case .began, .changed:
            lastHoverLocation = gesture.location(in: self)
        default:
            lastHoverLocation = nil
        }

        guard settings.applePencilHoverEnabled, let renderer else {
            isPencilHovering = false
            hoverPreviewLayer.isHidden = true
            return
        }
        switch gesture.state {
        case .began, .changed:
            isPencilHovering = true
            let pt = gesture.location(in: self)
            let rawR = activeTool == .eraser
                ? CGFloat(eraserRadius) * renderer.viewport.zoom
                : max(3.5, (CGFloat(activeBaseWidth) * renderer.viewport.zoom) * 0.5)
            let rect = CGRect(x: pt.x - rawR, y: pt.y - rawR, width: rawR * 2, height: rawR * 2)
            hoverPreviewLayer.path = UIBezierPath(ovalIn: rect).cgPath

            let displayHoverCol: UIColor
            if activeTool == .eraser {
                displayHoverCol = renderer.isDarkPaper ? UIColor.white.withAlphaComponent(0.85) : UIColor.darkGray.withAlphaComponent(0.85)
            } else if renderer.isDarkPaper {
                let adapted = (renderer.contentMatchesTheme && activeTool != .highlighter)
                    ? activeColor.invertedForDarkPaper()
                    : activeColor
                let lum = 0.2126 * adapted.r + 0.7152 * adapted.g + 0.0722 * adapted.b
                displayHoverCol = lum < 0.25 ? UIColor.white.withAlphaComponent(0.88) : UIColor(rgba: adapted).withAlphaComponent(0.85)
            } else {
                displayHoverCol = UIColor(rgba: activeColor).withAlphaComponent(0.75)
            }
            hoverPreviewLayer.strokeColor = displayHoverCol.cgColor
            hoverPreviewLayer.lineWidth = renderer.isDarkPaper ? 1.5 : 1.25
            hoverPreviewLayer.shadowColor = (renderer.isDarkPaper ? UIColor.white : UIColor.black).cgColor
            hoverPreviewLayer.shadowRadius = 1.6
            hoverPreviewLayer.shadowOpacity = renderer.isDarkPaper ? 0.55 : 0.22
            hoverPreviewLayer.shadowOffset = .zero
            hoverPreviewLayer.isHidden = (activePencilTouch != nil)
        default:
            isPencilHovering = false
            hoverPreviewLayer.isHidden = true
        }
    }

    // MARK: - Pan, Pinch & Multi-Finger Tap Shortcuts

    public func clampedViewport(_ vp: CanvasViewportTransform) -> CanvasViewportTransform {
        guard layoutMode != .whiteboard else { return vp }
        let viewW = max(bounds.width, 1)
        let scaledW = CGFloat(max(basePageWidth, 100.0)) * vp.zoom
        var out = vp
        if scaledW <= viewW - 12.0 {
            out.offset.x = (viewW - scaledW) * 0.5
        } else {
            let minX = viewW - scaledW - 24.0
            let maxX: CGFloat = 24.0
            out.offset.x = min(max(out.offset.x, minX), maxX)
        }
        return out
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard let renderer else { return }
        let trans = gesture.translation(in: self)
        var next = renderer.viewport
        next.offset.x += trans.x
        next.offset.y += trans.y
        renderer.viewport = clampedViewport(next)
        gesture.setTranslation(.zero, in: self)
        mtkView.setNeedsDisplay()
        interactionDelegate?.canvasDidUpdateViewport(renderer.viewport)
    }

    @objc private func handlePinch(_ gesture: UIPinchGestureRecognizer) {
        guard let renderer else { return }
        let loc = gesture.location(in: self)
        switch gesture.state {
        case .began:
            initialPinchZoom = renderer.viewport.zoom
            pinchAnchorCanvas = renderer.viewport.viewToCanvas(loc)
        case .changed:
            let newZoom = min(max(initialPinchZoom * gesture.scale, 0.10), 10.0)
            var next = renderer.viewport
            next.zoom = newZoom
            next.offset = CGPoint(
                x: loc.x - CGFloat(pinchAnchorCanvas.x) * newZoom,
                y: loc.y - CGFloat(pinchAnchorCanvas.y) * newZoom
            )
            renderer.viewport = clampedViewport(next)
            mtkView.setNeedsDisplay()
            interactionDelegate?.canvasDidUpdateViewport(renderer.viewport)
        default:
            break
        }
    }

    @objc private func handleSingleFingerTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended, let renderer else { return }
        if shouldResignFirstResponderOnTouch && activeTool != .textBox {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        let loc = gesture.location(in: self)
        let pt = renderer.viewport.viewToCanvas(loc)
        // Always allow tapping Tape strips to toggle reveal/hide without blocking other tools!
        if let hitTape = hitTestTapeStrip(at: pt) {
            interactionDelegate?.canvasDidTapTapeStrip(id: hitTape.id)
            return
        }
        // Allow tapping Audio-Synced ink strokes with finger to jump & play audio!
        if let audioTime = findTappedAudioOffset(near: pt, radius: 22.0) {
            interactionDelegate?.canvasDidTapStrokeWithAudio(offsetSeconds: audioTime)
            return
        }
        if activeTool == .lasso {
            let pad = 16.0 / max(Double(renderer.viewport.zoom), 0.25)
            let hasActiveSel = (currentLassoSelectionRect?.width ?? 0) > 0 || currentLassoPolygon.count >= 3
            if hasActiveSel && !pointHitsCurrentLassoSelection(pt, pad: pad) {
                interactionDelegate?.canvasDidClearLassoSelection()
                return
            }
        }
        if activeTool == .textBox {
            interactionDelegate?.canvasDidTapTextCanvas(at: pt)
            return
        }
        interactionDelegate?.canvasDidSingleFingerTapCanvas(at: pt)
    }

    @objc private func handleTwoFingerTap(_ gesture: UITapGestureRecognizer) {
        guard settings.twoFingerTapUndoEnabled, gesture.state == .ended else { return }
        interactionDelegate?.canvasDidRequestTwoFingerUndo()
    }

    @objc private func handleThreeFingerTap(_ gesture: UITapGestureRecognizer) {
        guard settings.threeFingerTapRedoEnabled, gesture.state == .ended else { return }
        interactionDelegate?.canvasDidRequestThreeFingerRedo()
    }

    @objc private func handleLeftEdgeSwipe(_ gesture: UIScreenEdgePanGestureRecognizer) {
        if gesture.state == .recognized {
            interactionDelegate?.canvasDidRequestMultiNoteSwitcher()
        }
    }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began,
              let renderer,
              activePencilTouch == nil,
              !isPencilHovering,
              !isErasingActive,
              !isDraggingLassoSelection else { return }
        let loc = gesture.location(in: self)
        guard loc.y >= 84.0 else { return }
        let canvasPt = renderer.viewport.viewToCanvas(loc)
        interactionDelegate?.canvasDidLongPressBlankCanvas(at: canvasPt)
    }

    public override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer == longPressGesture {
            if activePencilTouch != nil || isPencilHovering || activeTool == .lasso || activeTool == .eraser || activeTool == .pointer {
                return false
            }
            if gestureRecognizer.location(in: self).y < 84.0 {
                return false
            }
        }
        if gestureRecognizer == panGesture || gestureRecognizer == pinchGesture || gestureRecognizer == twoFingerTap {
            if activePencilTouch != nil || (activeFingerDrawTouch != nil && activeTool == .shapes) {
                return false
            }
            if activeTool == .shapes && isPencilHovering {
                return false
            }
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer == hoverRecognizer {
            return true
        }
        // Strictly ignore Apple Pencil in all pan/pinch/tap gestures so Pencil ink can never be cancelled
        if touch.type == .pencil {
            return false
        }
        let loc = touch.location(in: self)
        // Exclude top chrome bar zone so Back / Switcher / Undo / Menu buttons never lose touches
        if (gestureRecognizer == leftEdgePanGesture || gestureRecognizer == longPressGesture) && loc.y < 88.0 {
            return false
        }
        // Prevent palm rest or holding a Shift modifier finger while drawing a shape from panning/zooming
        if activePencilTouch != nil || (activeFingerDrawTouch != nil && activeTool == .shapes) {
            return false
        }
        if gestureRecognizer == panGesture && touch.majorRadius > 30.0 {
            return false
        }
        return true
    }

    public func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        let zoomPan = (gestureRecognizer == panGesture || gestureRecognizer == pinchGesture)
            && (otherGestureRecognizer == panGesture || otherGestureRecognizer == pinchGesture)
        return zoomPan
    }

    // MARK: - UIPencilInteractionDelegate

    public func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        guard isActiveSplitPane, settings.pencilDoubleTapTogglesEraser else { return }
        interactionDelegate?.canvasDidRequestPencilDoubleTapToggle()
    }

    @available(iOS 17.5, *)
    public func pencilInteraction(
        _ interaction: UIPencilInteraction,
        didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze
    ) {
        guard isActiveSplitPane else { return }
        guard squeeze.phase == .ended else { return }
        guard UIPencilInteraction.preferredSqueezeAction != .ignore else { return }
        let hoverPoint = squeeze.hoverPose?.location ?? lastHoverLocation
        interactionDelegate?.canvasDidRequestPencilSqueezePalette(at: hoverPoint)
    }
}
