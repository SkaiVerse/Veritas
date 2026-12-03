import UIKit
import MetalKit
import DocumentModel
import InkEngineMath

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
    func canvasDidEraseWholeStrokes(_ ids: [UUID])
    func canvasDidPartialErase(removed: [UUID], replacements: [InkStroke])
    func canvasDidCompleteLasso(polygon: [Vec2], selectedIDs: [UUID])
    func canvasDidTapStrokeWithAudio(offsetSeconds: Double)
    func canvasDidCreateTapeStrip(start: Vec2, end: Vec2)
    func canvasDidTapFillShape(at point: Vec2)
    func canvasDidRequestTwoFingerUndo()
    func canvasDidRequestThreeFingerRedo()
    func canvasDidRequestPencilDoubleTapToggle()
    func canvasDidUpdateViewport(_ viewport: CanvasViewportTransform)
}

/// Custom UIKit 240Hz touch + Metal host enforcing strict palm rejection, coalesced + predicted touches,
/// Apple Pencil hover nib preview, barrel double-tap, two-finger Undo, and three-finger Redo.
public final class InkCanvasView: UIView, UIGestureRecognizerDelegate, UIPencilInteractionDelegate {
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
    public var calibrationPreset: InkCalibrationPreset = .notabilityDefault
    public var settings: VeritasSettings = VeritasSettings()
    public var spatialIndex: SpatialStrokeIndex?
    public var activeAudioOffsetProvider: (() -> Double?)?
    public var pageHeightProvider: ((Vec2) -> Int)?

    // Live state
    private weak var activePencilTouch: UITouch?
    private weak var activeFingerDrawTouch: UITouch?
    private var liveBuilder: LiveInkStrokeBuilder?
    private var lastErasePoint: Vec2?
    private var lassoPoints: [Vec2] = []
    private var tapeStartPoint: Vec2?
    private var pointerTrail: [Vec2] = []
    private var holdSnapWorkItem: DispatchWorkItem?
    private var holdFillWorkItem: DispatchWorkItem?

    // Hover & Palm rejection
    private var isPencilHovering = false
    private let hoverPreviewLayer = CAShapeLayer()
    private let lassoOverlayLayer = CAShapeLayer()
    private let pointerOverlayLayer = CAShapeLayer()

    // Gestures
    private var panGesture: UIPanGestureRecognizer!
    private var pinchGesture: UIPinchGestureRecognizer!
    private var twoFingerTap: UITapGestureRecognizer!
    private var threeFingerTap: UITapGestureRecognizer!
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
        mtkView.isUserInteractionEnabled = false // Parent InkCanvasView captures raw 240Hz UITouch events directly
        addSubview(mtkView)

        hoverPreviewLayer.fillColor = UIColor.clear.cgColor
        hoverPreviewLayer.strokeColor = UIColor.systemBlue.withAlphaComponent(0.65).cgColor
        hoverPreviewLayer.lineWidth = 1.25
        hoverPreviewLayer.isHidden = true
        layer.addSublayer(hoverPreviewLayer)

        lassoOverlayLayer.fillColor = UIColor.systemBlue.withAlphaComponent(0.08).cgColor
        lassoOverlayLayer.strokeColor = UIColor.systemBlue.cgColor
        lassoOverlayLayer.lineWidth = 1.5
        lassoOverlayLayer.lineDashPattern = [6, 4]
        layer.addSublayer(lassoOverlayLayer)

        pointerOverlayLayer.fillColor = UIColor.clear.cgColor
        pointerOverlayLayer.strokeColor = UIColor.systemRed.withAlphaComponent(0.85).cgColor
        pointerOverlayLayer.lineWidth = 5.0
        pointerOverlayLayer.lineCap = .round
        pointerOverlayLayer.lineJoin = .round
        layer.addSublayer(pointerOverlayLayer)

        // Two-finger pan & pinch zoom
        panGesture = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        panGesture.minimumNumberOfTouches = 2
        panGesture.maximumNumberOfTouches = 2
        panGesture.delegate = self
        addGestureRecognizer(panGesture)

        pinchGesture = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinchGesture.delegate = self
        addGestureRecognizer(pinchGesture)

        // Two-finger tap -> Undo, Three-finger tap -> Redo
        twoFingerTap = UITapGestureRecognizer(target: self, action: #selector(handleTwoFingerTap(_:)))
        twoFingerTap.numberOfTouchesRequired = 2
        twoFingerTap.numberOfTapsRequired = 1
        twoFingerTap.delegate = self
        addGestureRecognizer(twoFingerTap)

        threeFingerTap = UITapGestureRecognizer(target: self, action: #selector(handleThreeFingerTap(_:)))
        threeFingerTap.numberOfTouchesRequired = 3
        threeFingerTap.numberOfTapsRequired = 1
        threeFingerTap.delegate = self
        addGestureRecognizer(threeFingerTap)

        twoFingerTap.require(toFail: threeFingerTap)

        // Apple Pencil hover nib preview
        hoverRecognizer = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
        addGestureRecognizer(hoverRecognizer)

        // Apple Pencil barrel double-tap interaction
        let pencilInteraction = UIPencilInteraction()
        pencilInteraction.delegate = self
        addInteraction(pencilInteraction)
    }

    public func setPanOneFingerEnabled(_ enabled: Bool) {
        panGesture.minimumNumberOfTouches = enabled ? 1 : 2
    }

    // MARK: - 240Hz Raw Touch Pipeline (Coalesced + Predicted + Strict Palm Rejection)

    public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        // Strict palm rejection: always prioritize .pencil touches and reject direct finger touches if pencil is present/hovering
        let pencilTouches = touches.filter { $0.type == .pencil }
        if !pencilTouches.isEmpty {
            activeFingerDrawTouch = nil
            if activePencilTouch == nil, let firstPencil = pencilTouches.first {
                activePencilTouch = firstPencil
                hoverPreviewLayer.isHidden = true
                beginDrawingTouch(firstPencil, event: event)
            }
            return
        }

        // If pencil is active or hovering, or 2+ fingers touch down (gestures), ignore direct touches
        if activePencilTouch != nil || isPencilHovering || (event?.allTouches?.count ?? 0) > 1 {
            return
        }

        // When pan tool or eraser/tape/lasso/shapes is selected, allow single touch on canvas if not hovering Pencil;
        // For ink tools when Apple Pencil isn't hovering, allow direct drawing only if finger fallback is desired or in shapes/tape
        if activeTool == .pan {
            return
        }
        if let firstDirect = touches.first(where: { $0.type == .direct }) {
            // Secondary geometric palm rejection: reject broad palm contacts (>35pt major radius)
            if firstDirect.majorRadius > 35.0 {
                return
            }
            // Long-press / tap inside closed shape check when Shapes tool active
            if activeTool == .shapes, let renderer {
                let pt = renderer.viewport.viewToCanvas(firstDirect.location(in: self))
                scheduleTapHoldFill(at: pt)
            }
            activeFingerDrawTouch = firstDirect
            beginDrawingTouch(firstDirect, event: event)
        }
    }

    public override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        holdSnapWorkItem?.cancel()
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
        holdFillWorkItem?.cancel()

        if let pencil = activePencilTouch, touches.contains(pencil) {
            endDrawingTouch(pencil, event: event)
            activePencilTouch = nil
            return
        }
        if let direct = activeFingerDrawTouch, touches.contains(direct) {
            endDrawingTouch(direct, event: event)
            activeFingerDrawTouch = nil
        }
    }

    public override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        holdSnapWorkItem?.cancel()
        holdFillWorkItem?.cancel()
        if let pencil = activePencilTouch, touches.contains(pencil) {
            cancelActiveDrawing()
            activePencilTouch = nil
            return
        }
        if let direct = activeFingerDrawTouch, touches.contains(direct) {
            cancelActiveDrawing()
            activeFingerDrawTouch = nil
        }
    }

    private func beginDrawingTouch(_ touch: UITouch, event: UIEvent?) {
        guard let renderer else { return }
        let coalesced = event?.coalescedTouches(for: touch) ?? [touch]
        let samples = makeSamples(from: coalesced, viewport: renderer.viewport, isPredicted: false)
        guard let first = samples.first else { return }

        switch activeTool {
        case .pen, .fountain, .pencil, .calligraphy, .highlighter, .shapes:
            let toolKind: InkToolKind
            switch activeTool {
            case .fountain: toolKind = .fountain
            case .pencil: toolKind = .pencil
            case .calligraphy: toolKind = .calligraphy
            case .highlighter: toolKind = .highlighter
            default: toolKind = .pen
            }
            let pageIdx = pageHeightProvider?(first.position) ?? 0
            let builder = LiveInkStrokeBuilder(
                tool: toolKind,
                dashPattern: activeDashPattern,
                color: activeColor,
                baseWidth: activeBaseWidth,
                nibAngle: activeNibAngle,
                pageIndex: pageIdx,
                audioOffsetSeconds: activeAudioOffsetProvider?(),
                preset: calibrationPreset
            )
            builder.appendCoalesced(samples)
            self.liveBuilder = builder
            updateRendererActiveSnapshot()

        case .eraser:
            lastErasePoint = first.position
            performErase(from: first.position, to: first.position)

        case .lasso:
            lassoPoints = samples.map { $0.position }
            updateLassoOverlay()

        case .tape:
            tapeStartPoint = first.position

        case .pointer:
            pointerTrail = samples.map { $0.position }
            updatePointerOverlay()

        case .textBox, .ruler, .pan:
            break
        }
    }

    private func continueDrawingTouch(_ touch: UITouch, event: UIEvent?) {
        guard let renderer else { return }
        let coalesced = event?.coalescedTouches(for: touch) ?? [touch]
        let samples = makeSamples(from: coalesced, viewport: renderer.viewport, isPredicted: false)
        let predictedRaw = event?.predictedTouches(for: touch) ?? []
        let predictedSamples = makeSamples(from: predictedRaw, viewport: renderer.viewport, isPredicted: true)

        switch activeTool {
        case .pen, .fountain, .pencil, .calligraphy, .highlighter, .shapes:
            guard let builder = liveBuilder else { return }
            builder.preset = calibrationPreset
            builder.appendCoalesced(samples)
            builder.setPredicted(predictedSamples)
            updateRendererActiveSnapshot()
            scheduleHoldToSnap()

        case .eraser:
            for s in samples {
                let prev = lastErasePoint ?? s.position
                performErase(from: prev, to: s.position)
                lastErasePoint = s.position
            }

        case .lasso:
            lassoPoints.append(contentsOf: samples.map { $0.position })
            updateLassoOverlay()

        case .pointer:
            pointerTrail.append(contentsOf: samples.map { $0.position })
            if pointerTrail.count > 28 {
                pointerTrail.removeFirst(pointerTrail.count - 28)
            }
            updatePointerOverlay()

        default:
            break
        }
    }

    private func endDrawingTouch(_ touch: UITouch, event: UIEvent?) {
        guard let renderer else { return }
        let coalesced = event?.coalescedTouches(for: touch) ?? [touch]
        let samples = makeSamples(from: coalesced, viewport: renderer.viewport, isPredicted: false)

        switch activeTool {
        case .pen, .fountain, .pencil, .calligraphy, .highlighter, .shapes:
            guard let builder = liveBuilder else { return }
            builder.appendCoalesced(samples)
            let finished = builder.finalizeStroke()
            self.liveBuilder = nil
            renderer.activeStrokeSnapshot = nil

            // Check if tap opened an audio-synced stroke
            if finished.segments.count <= 2, let audioTime = findTappedAudioOffset(near: samples.last?.position) {
                interactionDelegate?.canvasDidTapStrokeWithAudio(offsetSeconds: audioTime)
            }
            if activeTool == .shapes {
                interactionDelegate?.canvasDidRequestHoldShapeSnap(for: finished)
            } else {
                interactionDelegate?.canvasDidCommitStroke(finished)
            }

        case .eraser:
            lastErasePoint = nil

        case .lasso:
            if lassoPoints.count >= 3 {
                let pageIdx = pageHeightProvider?(lassoPoints[0]) ?? 0
                let selected = spatialIndex?.strokesInsidePolygon(lassoPoints, pageIndex: pageIdx).map { $0.id } ?? []
                interactionDelegate?.canvasDidCompleteLasso(polygon: lassoPoints, selectedIDs: selected)
            }
            lassoPoints.removeAll()
            lassoOverlayLayer.path = nil

        case .tape:
            if let start = tapeStartPoint, let endSample = samples.last {
                let end = endSample.position
                if start.distance(to: end) > 12 {
                    interactionDelegate?.canvasDidCreateTapeStrip(start: start, end: end)
                }
            }
            tapeStartPoint = nil

        case .pointer:
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                self?.pointerTrail.removeAll()
                self?.pointerOverlayLayer.path = nil
            }

        default:
            break
        }
    }

    private func cancelActiveDrawing() {
        liveBuilder = nil
        renderer?.activeStrokeSnapshot = nil
        lassoPoints.removeAll()
        lassoOverlayLayer.path = nil
        tapeStartPoint = nil
        lastErasePoint = nil
    }

    private func scheduleHoldToSnap() {
        holdSnapWorkItem?.cancel()
        guard let builder = liveBuilder else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self, let activeBuilder = self.liveBuilder, activeBuilder === builder else { return }
            let previewStroke = activeBuilder.finalizeStroke()
            if HoldToSnapRecognizer.recognize(stroke: previewStroke) != nil {
                self.liveBuilder = nil
                self.renderer?.activeStrokeSnapshot = nil
                self.interactionDelegate?.canvasDidRequestHoldShapeSnap(for: previewStroke)
            }
        }
        holdSnapWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.48, execute: item)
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
        guard let spatialIndex else { return }
        let pageIdx = pageHeightProvider?(b) ?? 0
        switch eraserMode {
        case .whole:
            let hit = spatialIndex.strokesIntersecting(point: b, radius: eraserRadius, pageIndex: pageIdx)
            if !hit.isEmpty {
                interactionDelegate?.canvasDidEraseWholeStrokes(hit.map { $0.id })
            }
        case .partial:
            let res = spatialIndex.erasePartial(from: a, to: b, radius: eraserRadius, pageIndex: pageIdx)
            if !res.removedStrokeIDs.isEmpty {
                interactionDelegate?.canvasDidPartialErase(removed: res.removedStrokeIDs, replacements: res.replacementStrokes)
            }
        }
    }

    private func findTappedAudioOffset(near point: Vec2?) -> Double? {
        guard let point, let spatialIndex else { return nil }
        let pageIdx = pageHeightProvider?(point) ?? 0
        let nearby = spatialIndex.strokesIntersecting(point: point, radius: 10, pageIndex: pageIdx)
        return nearby.compactMap { $0.audioOffsetSeconds }.first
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
    }

    // MARK: - Overlays & Hover Preview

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
        lassoOverlayLayer.path = path.cgPath
    }

    private func updatePointerOverlay() {
        guard let renderer, pointerTrail.count >= 2 else {
            pointerOverlayLayer.path = nil
            return
        }
        let path = UIBezierPath()
        path.move(to: renderer.viewport.canvasToView(pointerTrail[0]))
        for pt in pointerTrail.dropFirst() {
            path.addLine(to: renderer.viewport.canvasToView(pt))
        }
        pointerOverlayLayer.path = path.cgPath
    }

    @objc private func handleHover(_ gesture: UIHoverGestureRecognizer) {
        guard settings.applePencilHoverEnabled, let renderer else {
            isPencilHovering = false
            hoverPreviewLayer.isHidden = true
            return
        }
        switch gesture.state {
        case .began, .changed:
            isPencilHovering = true
            let pt = gesture.location(in: self)
            let radius = max(3.0, (CGFloat(activeBaseWidth) * renderer.viewport.zoom) * 0.5)
            let rect = CGRect(x: pt.x - radius, y: pt.y - radius, width: radius * 2, height: radius * 2)
            hoverPreviewLayer.path = UIBezierPath(ovalIn: rect).cgPath
            hoverPreviewLayer.strokeColor = UIColor(rgba: activeColor).withAlphaComponent(0.75).cgColor
            hoverPreviewLayer.isHidden = (activePencilTouch != nil)
        default:
            isPencilHovering = false
            hoverPreviewLayer.isHidden = true
        }
    }

    // MARK: - Pan, Pinch & Multi-Finger Tap Shortcuts

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard let renderer else { return }
        let trans = gesture.translation(in: self)
        renderer.viewport.offset.x += trans.x
        renderer.viewport.offset.y += trans.y
        gesture.setTranslation(.zero, in: self)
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
            renderer.viewport.zoom = newZoom
            renderer.viewport.offset = CGPoint(
                x: loc.x - CGFloat(pinchAnchorCanvas.x) * newZoom,
                y: loc.y - CGFloat(pinchAnchorCanvas.y) * newZoom
            )
            interactionDelegate?.canvasDidUpdateViewport(renderer.viewport)
        default:
            break
        }
    }

    @objc private func handleTwoFingerTap(_ gesture: UITapGestureRecognizer) {
        guard settings.twoFingerTapUndoEnabled, gesture.state == .ended else { return }
        interactionDelegate?.canvasDidRequestTwoFingerUndo()
    }

    @objc private func handleThreeFingerTap(_ gesture: UITapGestureRecognizer) {
        guard settings.threeFingerTapRedoEnabled, gesture.state == .ended else { return }
        interactionDelegate?.canvasDidRequestThreeFingerRedo()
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
        guard settings.pencilDoubleTapTogglesEraser else { return }
        interactionDelegate?.canvasDidRequestPencilDoubleTapToggle()
    }
}
