import SwiftUI
import DocumentModel

public enum RulerUnit: String, CaseIterable {
    case cm
    case mm
    case inch
    case pt

    /// Points per unit at standard 72 pt/in.
    public var pointsPerUnit: Double {
        switch self {
        case .pt: return 1.0
        case .inch: return 72.0
        case .cm: return 72.0 / 2.54
        case .mm: return 72.0 / 25.4
        }
    }
}

public struct ActiveRulerGeometry: Equatable {
    public var edgeAStart: Vec2
    public var edgeAEnd: Vec2
    public var edgeBStart: Vec2
    public var edgeBEnd: Vec2
    public var snapThresholdCanvas: Double

    public init(
        edgeAStart: Vec2,
        edgeAEnd: Vec2,
        edgeBStart: Vec2,
        edgeBEnd: Vec2,
        snapThresholdCanvas: Double
    ) {
        self.edgeAStart = edgeAStart
        self.edgeAEnd = edgeAEnd
        self.edgeBStart = edgeBStart
        self.edgeBEnd = edgeBEnd
        self.snapThresholdCanvas = snapThresholdCanvas
    }
}

/// Full-screen draggable & compass-rotatable precision ruler.
/// Touches outside the rotated ruler bar pass straight through to the canvas for uninterrupted pan/zoom/drawing,
/// and bringing a pen/pencil/highlighter within threshold of either straight edge snaps into a clean line.
public struct RulerOverlayView: View {
    @Binding public var isPresented: Bool
    @Binding public var center: CGPoint
    @Binding public var angleDegrees: Double
    @Binding public var unit: RulerUnit
    public let viewport: CanvasViewportTransform
    public let containerSize: CGSize
    public let palette: VeritasThemePalette

    @State private var dragStartCenter: CGPoint?
    @State private var compassBaseAngle: Double?
    @State private var showAngleEditor = false
    @State private var angleInputText = ""

    public init(
        isPresented: Binding<Bool>,
        center: Binding<CGPoint>,
        angleDegrees: Binding<Double>,
        unit: Binding<RulerUnit>,
        viewport: CanvasViewportTransform,
        containerSize: CGSize,
        palette: VeritasThemePalette
    ) {
        self._isPresented = isPresented
        self._center = center
        self._angleDegrees = angleDegrees
        self._unit = unit
        self.viewport = viewport
        self.containerSize = containerSize
        self.palette = palette
    }

    /// Shrinks thickness slightly as you zoom in and expands when zooming out (`Tools.mp4` + user spec).
    public static func visualHeight(forZoom zoom: CGFloat) -> CGFloat {
        let scaled = 78.0 / pow(max(zoom, 0.15), 0.32)
        return min(max(scaled, 46.0), 116.0)
    }

    public static func edgeGeometry(
        center: CGPoint,
        angleDegrees: Double,
        viewport: CanvasViewportTransform,
        containerSize: CGSize
    ) -> ActiveRulerGeometry {
        let halfLen = max(containerSize.width, containerSize.height) * 0.9
        let halfH = visualHeight(forZoom: viewport.zoom) * 0.5
        let rad = angleDegrees * .pi / 180.0
        let cosA = CGFloat(cos(rad))
        let sinA = CGFloat(sin(rad))

        func viewPoint(localX: CGFloat, localY: CGFloat) -> Vec2 {
            let vx = center.x + localX * cosA - localY * sinA
            let vy = center.y + localX * sinA + localY * cosA
            return viewport.viewToCanvas(CGPoint(x: vx, y: vy))
        }

        return ActiveRulerGeometry(
            edgeAStart: viewPoint(localX: -halfLen, localY: -halfH),
            edgeAEnd: viewPoint(localX: halfLen, localY: -halfH),
            edgeBStart: viewPoint(localX: -halfLen, localY: halfH),
            edgeBEnd: viewPoint(localX: halfLen, localY: halfH),
            snapThresholdCanvas: 26.0 / max(Double(viewport.zoom), 0.1)
        )
    }

    private var rulerLength: CGFloat {
        max(containerSize.width, containerSize.height) * 1.8
    }

    private var rulerHeight: CGFloat {
        Self.visualHeight(forZoom: viewport.zoom)
    }

    public var body: some View {
        ZStack {
            // 1. Floating top unit selector pill (positioned without full-screen wrapper so canvas hits never block)
            HStack(spacing: 8) {
                Text("Ruler")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.primaryText)

                Picker("", selection: $unit) {
                    ForEach(RulerUnit.allCases, id: \.self) { u in
                        Text(u.rawValue).tag(u)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 155)
                .controlSize(.mini)

                Button("0°") {
                    withAnimation(.easeOut(duration: 0.18)) {
                        angleDegrees = 0
                    }
                }
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .buttonStyle(.bordered)
                .controlSize(.mini)

                Button {
                    isPresented = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(palette.pillBackground, in: Capsule())
            .overlay(Capsule().stroke(palette.pillBorder, lineWidth: 1))
            .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
            .position(x: containerSize.width * 0.5, y: 128)

            // 2. Full-span translucent ruler bar (hits outside rotated frame fall cleanly through to InkCanvasView)
            rulerBar
                .frame(width: rulerLength, height: rulerHeight)
                .rotationEffect(.degrees(angleDegrees))
                .position(center)
        }
        .alert("Set Ruler Angle", isPresented: $showAngleEditor) {
            TextField("Angle in degrees (e.g. 45)", text: $angleInputText)
                .keyboardType(.numbersAndPunctuation)
            Button("Apply") {
                let cleaned = angleInputText
                    .replacingOccurrences(of: "°", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if let val = Double(cleaned), val.isFinite {
                    var deg = val.truncatingRemainder(dividingBy: 360)
                    if deg < 0 { deg += 360 }
                    if deg > 180 { deg -= 360 }
                    withAnimation(.easeOut(duration: 0.16)) {
                        angleDegrees = deg
                    }
                }
            }
            Button("0°") {
                withAnimation(.easeOut(duration: 0.16)) { angleDegrees = 0 }
            }
            Button("45°") {
                withAnimation(.easeOut(duration: 0.16)) { angleDegrees = 45 }
            }
            Button("90°") {
                withAnimation(.easeOut(duration: 0.16)) { angleDegrees = 90 }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Enter a custom ruler angle in degrees.")
        }
    }

    private var rulerBar: some View {
        let bg = palette.isDark ? Color(hex: "#191C22").opacity(0.84) : Color(hex: "#252932").opacity(0.84)
        let normalizedDeg = Int((angleDegrees.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360).rounded()) % 360

        return ZStack {
            Rectangle()
                .fill(bg)
                .overlay(
                    Rectangle()
                        .stroke(Color.white.opacity(0.32), lineWidth: 1)
                )

            // Graduated millimeter / major tick marks & canvas-scaled numbers along both edges
            Canvas { ctx, size in
                let minorCanvasPts = unit == .mm ? unit.pointsPerUnit : (unit.pointsPerUnit / 5.0)
                let minorScreenStep = max(4.5, CGFloat(minorCanvasPts) * viewport.zoom)
                let majorEvery = (unit == .inch) ? 4 : 5
                let midX = size.width * 0.5

                // Draw symmetrically outward from center so compass stays at "0"
                var ticks = Path()
                let halfCount = Int(ceil(midX / minorScreenStep))
                for step in -halfCount...halfCount {
                    let x = midX + CGFloat(step) * minorScreenStep
                    guard x >= 8 && x <= size.width - 8 else { continue }
                    let isMajor = (abs(step) % majorEvery == 0)
                    let isMidMajor = (abs(step) % (majorEvery * 2) == 0)
                    let len: CGFloat = isMidMajor ? 16 : (isMajor ? 12 : 6.5)

                    ticks.move(to: CGPoint(x: x, y: 0))
                    ticks.addLine(to: CGPoint(x: x, y: len))
                    ticks.move(to: CGPoint(x: x, y: size.height))
                    ticks.addLine(to: CGPoint(x: x, y: size.height - len))

                    if isMajor && abs(step) > 0 && abs(x - midX) > 36 {
                        let majorStepNum = abs(step) / majorEvery
                        let showLabel = minorScreenStep * CGFloat(majorEvery) >= 24.0 || majorStepNum % 5 == 0
                        if showLabel {
                            let labelStr = "\(majorStepNum)"
                            let text = Text(labelStr)
                                .font(.system(size: 10, weight: .medium, design: .monospaced))
                                .foregroundStyle(Color.white.opacity(0.85))
                            ctx.draw(text, at: CGPoint(x: x, y: 22), anchor: .center)
                        }
                    }
                }
                ctx.stroke(ticks, with: .color(Color.white.opacity(0.75)), lineWidth: 1.0)
            }
            .allowsHitTesting(false)

            // Drag handle overlay for translating the ruler across canvas
            Color.clear
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(coordinateSpace: .global)
                        .onChanged { value in
                            if dragStartCenter == nil { dragStartCenter = center }
                            if let start = dragStartCenter {
                                center = CGPoint(x: start.x + value.translation.width, y: start.y + value.translation.height)
                            }
                        }
                        .onEnded { _ in dragStartCenter = nil }
                )

            // Center Circular Degree Compass Handle (`Tools.mp4` 0:31–0:43: drag compass to rotate smoothly!)
            ZStack {
                Circle()
                    .fill(Color.black.opacity(0.45))
                    .frame(width: min(56, rulerHeight * 0.82), height: min(56, rulerHeight * 0.82))
                    .overlay(
                        Circle()
                            .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [2.5, 2.5]))
                            .foregroundStyle(Color.white.opacity(0.75))
                    )
                Text("\(normalizedDeg)°")
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
            }
            .contentShape(Circle())
            .onTapGesture {
                angleInputText = "\(normalizedDeg)"
                showAngleEditor = true
            }
            .gesture(
                DragGesture(minimumDistance: 6, coordinateSpace: .global)
                    .onChanged { value in
                        let vStart = CGPoint(x: value.startLocation.x - center.x, y: value.startLocation.y - center.y)
                        let vCur = CGPoint(x: value.location.x - center.x, y: value.location.y - center.y)
                        if hypot(vCur.x, vCur.y) > 8 && hypot(vStart.x, vStart.y) > 8 {
                            let startRad = atan2(vStart.y, vStart.x)
                            let curRad = atan2(vCur.y, vCur.x)
                            if compassBaseAngle == nil { compassBaseAngle = angleDegrees }
                            if let base = compassBaseAngle {
                                let deltaDeg = Double(curRad - startRad) * 180.0 / .pi
                                angleDegrees = base + deltaDeg
                            }
                        }
                    }
                    .onEnded { _ in compassBaseAngle = nil }
            )
        }
        .shadow(color: .black.opacity(0.32), radius: 12, y: 4)
        .simultaneousGesture(
            RotationGesture()
                .onChanged { delta in
                    if compassBaseAngle == nil { compassBaseAngle = angleDegrees }
                    if let base = compassBaseAngle {
                        angleDegrees = base + delta.degrees
                    }
                }
                .onEnded { _ in compassBaseAngle = nil }
        )
    }
}
