import SwiftUI
import DocumentModel
import InkEngineMath

public struct ActiveCompassGeometry: Equatable {
    public let center: Vec2
    public let radius: Double
    public let snapThresholdCanvas: Double

    public init(center: Vec2, radius: Double, snapThresholdCanvas: Double) {
        self.center = center
        self.radius = radius
        self.snapThresholdCanvas = snapThresholdCanvas
    }
}

/// Interactive precision compass overlay matching `Compass option in Pages.mp4`.
/// - Blue Pivot Center: drag outer handle to adjust radius cleanly (or tap radius badge to type an exact value).
/// - Tap Pivot Center to toggle Orange Sweep Mode: drag outer handle to sweep a live circular arc (`0°..360°`)
///   and commit a crisp geometric `InkStroke` right into the document using the active ink style.
public struct CompassOverlayView: View {
    @Binding public var isPresented: Bool
    @Binding public var centerCanvas: Vec2
    @Binding public var radiusCanvas: Double
    public let viewport: CanvasViewportTransform
    public let strokeTool: InkToolKind
    public let strokeColor: ColorRGBA
    public let strokeWidth: Double
    public let dashPattern: InkDashPattern
    public let isDarkPaper: Bool
    public let contentMatchesTheme: Bool
    public let pageIndex: Int
    public let palette: VeritasThemePalette
    public let onCommitArcStroke: (InkStroke) -> Void

    @State private var isPivotLockedForSweep = false
    @State private var handleAngle: Double = 0.0
    @State private var dragStartCenter: Vec2?
    @State private var isSweepingArc = false
    @State private var sweepStartAngle: Double = 0.0
    @State private var sweepAccumulatedRadians: Double = 0.0
    @State private var lastDragAngle: Double = 0.0
    @State private var showRadiusInputAlert = false
    @State private var radiusInputDraft = ""

    public init(
        isPresented: Binding<Bool>,
        centerCanvas: Binding<Vec2>,
        radiusCanvas: Binding<Double>,
        viewport: CanvasViewportTransform,
        strokeTool: InkToolKind,
        strokeColor: ColorRGBA,
        strokeWidth: Double,
        dashPattern: InkDashPattern,
        isDarkPaper: Bool,
        contentMatchesTheme: Bool,
        pageIndex: Int,
        palette: VeritasThemePalette,
        onCommitArcStroke: @escaping (InkStroke) -> Void
    ) {
        self._isPresented = isPresented
        self._centerCanvas = centerCanvas
        self._radiusCanvas = radiusCanvas
        self.viewport = viewport
        self.strokeTool = strokeTool
        self.strokeColor = strokeColor
        self.strokeWidth = strokeWidth
        self.dashPattern = dashPattern
        self.isDarkPaper = isDarkPaper
        self.contentMatchesTheme = contentMatchesTheme
        self.pageIndex = pageIndex
        self.palette = palette
        self.onCommitArcStroke = onCommitArcStroke
    }

    public var body: some View {
        let centerScreen = viewport.canvasToView(centerCanvas)
        let rScreen = max(24.0, CGFloat(radiusCanvas) * viewport.zoom)
        let handleScreen = CGPoint(
            x: centerScreen.x + CGFloat(cos(handleAngle)) * rScreen,
            y: centerScreen.y + CGFloat(sin(handleAngle)) * rScreen
        )
        let midScreen = CGPoint(
            x: (centerScreen.x + handleScreen.x) * 0.5,
            y: (centerScreen.y + handleScreen.y) * 0.5
        )
        let displayInkRGBA: ColorRGBA = (isDarkPaper && contentMatchesTheme && strokeTool != .highlighter)
            ? strokeColor.invertedForDarkPaper()
            : strokeColor

        ZStack(alignment: .topLeading) {
            // Dashed circle perimeter preview (non-blocking pass-through outside handles)
            Circle()
                .stroke(
                    Color.gray.opacity(0.75),
                    style: StrokeStyle(lineWidth: 1.75, dash: [5, 5])
                )
                .frame(width: rScreen * 2, height: rScreen * 2)
                .position(centerScreen)
                .allowsHitTesting(false)

            // Radius arm connecting center pivot and outer handle
            Path { p in
                p.move(to: centerScreen)
                p.addLine(to: handleScreen)
            }
            .stroke(Color.gray.opacity(0.65), lineWidth: 1.5)
            .allowsHitTesting(false)

            // Live Sweep Arc preview + angle measurement wedge while drawing
            if isSweepingArc && abs(sweepAccumulatedRadians) > 0.01 {
                let startPts = CGPoint(
                    x: centerScreen.x + CGFloat(cos(sweepStartAngle)) * rScreen,
                    y: centerScreen.y + CGFloat(sin(sweepStartAngle)) * rScreen
                )
                Path { p in
                    p.move(to: centerScreen)
                    p.addLine(to: startPts)
                    p.move(to: centerScreen)
                    p.addLine(to: handleScreen)
                }
                .stroke(palette.accentBlue.opacity(0.75), lineWidth: 1.5)
                .allowsHitTesting(false)

                Path { p in
                    let innerR = max(14.0, rScreen * 0.28)
                    p.addArc(
                        center: centerScreen,
                        radius: innerR,
                        startAngle: .radians(sweepStartAngle),
                        endAngle: .radians(sweepStartAngle + sweepAccumulatedRadians),
                        clockwise: sweepAccumulatedRadians < 0
                    )
                }
                .stroke(palette.accentBlue, lineWidth: 1.6)
                .allowsHitTesting(false)

                let deg = Int(min(360, abs(sweepAccumulatedRadians * 180.0 / .pi)).rounded())
                arcPath(
                    center: centerScreen,
                    radius: rScreen,
                    start: sweepStartAngle,
                    delta: sweepAccumulatedRadians
                )
                .stroke(
                    Color(rgba: displayInkRGBA),
                    style: StrokeStyle(
                        lineWidth: max(2.0, CGFloat(strokeWidth) * viewport.zoom),
                        lineCap: .round,
                        lineJoin: .round
                    )
                )
                .allowsHitTesting(false)

                Text("\(deg)°")
                    .font(.system(size: 12, weight: .bold).monospacedDigit())
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(palette.accentBlue, in: Capsule())
                    .position(x: centerScreen.x, y: centerScreen.y - max(28, rScreen * 0.35))
                    .allowsHitTesting(false)
            }

            // Radius readout pill (tap to type exact numeric radius)
            if !isSweepingArc {
                Button {
                    radiusInputDraft = "\(Int(radiusCanvas.rounded()))"
                    showRadiusInputAlert = true
                } label: {
                    Text("R \(Int(radiusCanvas.rounded()))")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.ultraThickMaterial, in: Capsule())
                        .overlay(Capsule().stroke(Color.gray.opacity(0.35), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .position(midScreen)
            }

            // Center Pivot Handle (drag to move, tap to toggle Blue Adjust vs Orange Sweep)
            ZStack {
                Color.clear.frame(width: 44, height: 44).contentShape(Rectangle())
                Circle()
                    .fill(isPivotLockedForSweep ? Color.orange : palette.accentBlue)
                    .frame(width: 14, height: 14)
                    .overlay(Circle().stroke(Color.white, lineWidth: 2))
                    .shadow(color: .black.opacity(0.25), radius: 3)
            }
            .position(centerScreen)
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.14)) {
                    isPivotLockedForSweep.toggle()
                }
            }
            .highPriorityGesture(
                DragGesture(minimumDistance: 3, coordinateSpace: .named("EditorCanvasSpace"))
                    .onChanged { val in
                        if dragStartCenter == nil {
                            dragStartCenter = centerCanvas
                        }
                        if let base = dragStartCenter {
                            centerCanvas = Vec2(
                                base.x + Double(val.translation.width / viewport.zoom),
                                base.y + Double(val.translation.height / viewport.zoom)
                            )
                        }
                    }
                    .onEnded { _ in
                        dragStartCenter = nil
                    }
            )

            // Outer Handle (Blue mode = resize radius & orient; Orange mode = sweep inked arc!)
            ZStack {
                Color.clear.frame(width: 48, height: 48).contentShape(Rectangle())
                if isPivotLockedForSweep {
                    Circle()
                        .fill(Color.white)
                        .frame(width: 16, height: 16)
                        .overlay(Circle().stroke(Color.gray.opacity(0.6), lineWidth: 1.5))
                        .shadow(color: .black.opacity(0.25), radius: 3)
                } else {
                    Image(systemName: "arrow.left.and.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 20, height: 20)
                        .background(palette.accentBlue, in: Circle())
                        .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
                        .shadow(color: .black.opacity(0.22), radius: 3)
                }
            }
            .position(handleScreen)
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.14)) {
                    isPivotLockedForSweep.toggle()
                }
            }
            .highPriorityGesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named("EditorCanvasSpace"))
                    .onChanged { val in
                        let locCanvas = viewport.viewToCanvas(val.location)
                        let dx = locCanvas.x - centerCanvas.x
                        let dy = locCanvas.y - centerCanvas.y
                        let angle = atan2(dy, dx)

                        if isPivotLockedForSweep {
                            if !isSweepingArc {
                                isSweepingArc = true
                                sweepStartAngle = angle
                                lastDragAngle = angle
                                sweepAccumulatedRadians = 0
                            } else {
                                var delta = angle - lastDragAngle
                                while delta > .pi { delta -= 2 * .pi }
                                while delta < -.pi { delta += 2 * .pi }
                                sweepAccumulatedRadians += delta
                                if sweepAccumulatedRadians > 2 * .pi { sweepAccumulatedRadians = 2 * .pi }
                                if sweepAccumulatedRadians < -2 * .pi { sweepAccumulatedRadians = -2 * .pi }
                                lastDragAngle = angle
                            }
                            handleAngle = angle
                        } else {
                            let newR = max(24.0, min(1200.0, hypot(dx, dy)))
                            radiusCanvas = newR
                            handleAngle = angle
                        }
                    }
                    .onEnded { _ in
                        if isPivotLockedForSweep && isSweepingArc {
                            commitSweptArcStroke()
                        }
                        isSweepingArc = false
                        sweepAccumulatedRadians = 0
                    }
            )
        }
        .alert("Set Radius", isPresented: $showRadiusInputAlert) {
            TextField("Radius", text: $radiusInputDraft)
                .keyboardType(.numberPad)
            Button("Cancel", role: .cancel) {}
            Button("OK") {
                if let val = Double(radiusInputDraft.trimmingCharacters(in: .whitespacesAndNewlines)), val >= 18 {
                    radiusCanvas = min(1200.0, val)
                }
            }
        } message: {
            Text("Enter compass radius in points.")
        }
    }

    private func arcPath(center: CGPoint, radius: CGFloat, start: Double, delta: Double) -> Path {
        var p = Path()
        p.addArc(
            center: center,
            radius: radius,
            startAngle: .radians(start),
            endAngle: .radians(start + delta),
            clockwise: delta < 0
        )
        return p
    }

    private func commitSweptArcStroke() {
        let total = sweepAccumulatedRadians
        guard abs(total) > 0.04 else { return }
        let clampedTotal = total >= 0 ? min(total, 2 * .pi) : max(total, -2 * .pi)
        let steps = max(8, Int((abs(clampedTotal) / (.pi / 16.0)).rounded()))
        let dt = clampedTotal / Double(steps)
        let k = (4.0 / 3.0) * tan(dt * 0.25)

        var segs: [CubicInkSegment] = []
        let w = max(1.0, strokeWidth)
        for i in 0..<steps {
            let a0 = sweepStartAngle + Double(i) * dt
            let a1 = a0 + dt
            let p0 = Vec2(centerCanvas.x + radiusCanvas * cos(a0), centerCanvas.y + radiusCanvas * sin(a0))
            let p1 = Vec2(centerCanvas.x + radiusCanvas * cos(a1), centerCanvas.y + radiusCanvas * sin(a1))
            let cp1 = Vec2(p0.x - k * radiusCanvas * sin(a0), p0.y + k * radiusCanvas * cos(a0))
            let cp2 = Vec2(p1.x + k * radiusCanvas * sin(a1), p1.y - k * radiusCanvas * cos(a1))
            segs.append(CubicInkSegment(p0: p0, cp1: cp1, cp2: cp2, p1: p1, width0: w, width1: w))
        }
        let toolToCommit: InkToolKind = (strokeTool == .highlighter || strokeTool == .pencil || strokeTool == .fountain || strokeTool == .pen) ? strokeTool : .pen
        let stroke = InkStroke(
            tool: toolToCommit,
            dashPattern: dashPattern,
            color: strokeColor,
            baseWidth: w,
            segments: segs,
            pageIndex: pageIndex
        )
        onCommitArcStroke(stroke)
    }
}
