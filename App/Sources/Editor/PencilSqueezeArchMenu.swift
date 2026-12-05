import SwiftUI
import UIKit
import DocumentModel
import InkEngineMath

/// Curved arch palette triggered near Apple Pencil hover via Apple Pencil Pro squeeze.
/// Mirrors the exact arc curvature, divider placement, and slot angles of the Pencil Pro squeeze palette
/// while using Veritas icons, 12-dot size strips, color swatches, and synced toolbar state.
public struct PencilSqueezeArchMenu: View {
    @Binding public var activeTool: ActiveEditorTool
    @Binding public var styleState: ToolbarToolStyleState
    @Binding public var eraserMode: EraserMode
    @Binding public var eraserRadius: Double

    public let palette: VeritasThemePalette
    public let contentMatchesTheme: Bool
    public let anchorPoint: CGPoint
    public let containerSize: CGSize
    public let canUndo: Bool
    public let onUndo: () -> Void
    public let onColorPickCustom: (Color) -> Void
    public let onSqueezeToggle: () -> Void
    public let onDismiss: () -> Void

    private enum ArchPopover {
        case colorPalette
        case sizePicker
        case eraserModePicker
    }

    @State private var activePopover: ArchPopover?
    @State private var customColor: Color = .blue

    // Exact arc geometry fitted to reference screenshot:
    // Centerline radius R = 192pt, tube half-width = 27pt (54pt capsule), start = -168 deg, end = -53.5 deg
    private let baseRadius: CGFloat = 192
    private let baseHalfBand: CGFloat = 27
    private let startAngleDeg: Double = -168.0
    private let endAngleDeg: Double = -53.5

    // Slot angles along the circular arc (degrees in UI top-left coordinate system)
    private let undoAngle: Double = -168.0
    private let penAngle: Double = -151.0
    private let pencilAngle: Double = -135.5
    private let highlighterAngle: Double = -119.0
    private let eraserAngle: Double = -102.0
    private let lassoAngle: Double = -86.0
    private let option1Angle: Double = -67.5
    private let option2Angle: Double = -53.5
    private let divider1Angle: Double = -159.5
    private let divider2Angle: Double = -77.0

    public init(
        activeTool: Binding<ActiveEditorTool>,
        styleState: Binding<ToolbarToolStyleState>,
        eraserMode: Binding<EraserMode>,
        eraserRadius: Binding<Double>,
        palette: VeritasThemePalette,
        contentMatchesTheme: Bool,
        anchorPoint: CGPoint,
        containerSize: CGSize,
        canUndo: Bool,
        onUndo: @escaping () -> Void,
        onColorPickCustom: @escaping (Color) -> Void,
        onSqueezeToggle: @escaping () -> Void = {},
        onDismiss: @escaping () -> Void
    ) {
        self._activeTool = activeTool
        self._styleState = styleState
        self._eraserMode = eraserMode
        self._eraserRadius = eraserRadius
        self.palette = palette
        self.contentMatchesTheme = contentMatchesTheme
        self.anchorPoint = anchorPoint
        self.containerSize = containerSize
        self.canUndo = canUndo
        self.onUndo = onUndo
        self.onColorPickCustom = onColorPickCustom
        self.onSqueezeToggle = onSqueezeToggle
        self.onDismiss = onDismiss
    }

    public var body: some View {
        let scale = min(1.0, max(0.74, (containerSize.width - 32.0) / 380.0))
        let radius = baseRadius * scale
        let halfBand = baseHalfBand * scale
        let arcCenter = clampedArcCenter(radius: radius, halfBand: halfBand)

        let archShape = ArchCapsuleBandShape(
            center: arcCenter,
            radius: radius,
            halfBand: halfBand,
            startAngleDeg: startAngleDeg,
            endAngleDeg: endAngleDeg
        )

        ZStack(alignment: .topLeading) {
            // Transparent outside tap catcher so tapping away cleanly closes any popover or the arch menu
            Color.black.opacity(0.001)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture {
                    if activePopover != nil {
                        activePopover = nil
                    } else {
                        onDismiss()
                    }
                }

            // Curved translucent pill band + subtle radial dividers
            archShape
                .fill(.ultraThinMaterial)
                .overlay(archShape.fill(palette.pillBackground.opacity(palette.isDark ? 0.72 : 0.80)))
                .overlay(archShape.stroke(palette.pillBorder, lineWidth: 1.0))
                .shadow(color: Color.black.opacity(palette.isDark ? 0.55 : 0.16), radius: 14, y: 6)
                .allowsHitTesting(false)

            // Dividers: [Undo] | [Pen, Pencil, Highlighter, Eraser, Lasso] | [Option1, Option2]
            ArchRadialDividerShape(
                center: arcCenter,
                radius: radius,
                halfBand: halfBand,
                anglesDeg: [divider1Angle, divider2Angle]
            )
            .stroke(palette.pillBorder.opacity(0.9), lineWidth: 1.0)
            .allowsHitTesting(false)

            // Slot 0: Undo
            archToolSlot(angleDeg: undoAngle, center: arcCenter, radius: radius, scale: scale, isActive: false) {
                activePopover = nil
                onUndo()
            } icon: {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 18 * scale, weight: .semibold))
                    .foregroundStyle(canUndo ? palette.pillIcon : palette.secondaryText.opacity(0.45))
            }
            .disabled(!canUndo)

            // Slot 1: Pen
            archToolSlot(angleDeg: penAngle, center: arcCenter, radius: radius, scale: scale, isActive: isPenActive) {
                selectPen()
            } icon: {
                ToolbarVectorIcon.pen
                    .rotationEffect(.degrees(-135))
                    .scaleEffect(scale * 0.96)
                    .foregroundStyle(isPenActive ? palette.accentBlue : palette.pillIcon)
            }

            // Slot 2: Pencil
            archToolSlot(angleDeg: pencilAngle, center: arcCenter, radius: radius, scale: scale, isActive: activeTool == .pencil) {
                activePopover = nil
                activeTool = .pencil
            } icon: {
                ToolbarVectorIcon.pencil
                    .scaleEffect(scale * 0.96)
                    .foregroundStyle(activeTool == .pencil ? palette.accentBlue : palette.pillIcon)
            }

            // Slot 3: Highlighter
            archToolSlot(angleDeg: highlighterAngle, center: arcCenter, radius: radius, scale: scale, isActive: activeTool == .highlighter) {
                activePopover = nil
                activeTool = .highlighter
            } icon: {
                ToolbarVectorIcon.highlighter
                    .scaleEffect(scale * 0.96)
                    .foregroundStyle(activeTool == .highlighter ? palette.accentBlue : palette.pillIcon)
            }

            // Slot 4: Eraser
            archToolSlot(angleDeg: eraserAngle, center: arcCenter, radius: radius, scale: scale, isActive: activeTool == .eraser) {
                activePopover = nil
                activeTool = .eraser
            } icon: {
                ToolbarVectorIcon.eraser
                    .scaleEffect(scale * 0.96)
                    .foregroundStyle(activeTool == .eraser ? palette.accentBlue : palette.pillIcon)
            }

            // Slot 5: Lasso
            archToolSlot(angleDeg: lassoAngle, center: arcCenter, radius: radius, scale: scale, isActive: activeTool == .lasso) {
                activePopover = nil
                activeTool = .lasso
            } icon: {
                ToolbarVectorIcon.lasso
                    .scaleEffect(scale * 0.96)
                    .foregroundStyle(activeTool == .lasso ? palette.accentBlue : palette.pillIcon)
            }

            // Contextual Slots 6 & 7 (Circles)
            contextualOptionSlot1(angleDeg: option1Angle, center: arcCenter, radius: radius, scale: scale)
            contextualOptionSlot2(angleDeg: option2Angle, center: arcCenter, radius: radius, scale: scale)
        }
        .frame(width: containerSize.width, height: containerSize.height, alignment: .topLeading)
        .modifier(PencilSqueezeToggleFallbackModifier(onSqueezeEnded: onSqueezeToggle))
    }

    // MARK: - Slot Builders

    private func slotPosition(angleDeg: Double, center: CGPoint, radius: CGFloat) -> CGPoint {
        let rad = CGFloat(angleDeg * .pi / 180.0)
        return CGPoint(x: center.x + radius * cos(rad), y: center.y + radius * sin(rad))
    }

    private func archToolSlot<Icon: View>(
        angleDeg: Double,
        center: CGPoint,
        radius: CGFloat,
        scale: CGFloat,
        isActive: Bool,
        action: @escaping () -> Void,
        @ViewBuilder icon: () -> Icon
    ) -> some View {
        let pt = slotPosition(angleDeg: angleDeg, center: center, radius: radius)
        let d = 38.0 * scale
        return Button(action: action) {
            ZStack {
                if isActive {
                    Circle()
                        .fill(palette.accentBlue.opacity(0.20))
                        .overlay(Circle().stroke(palette.accentBlue.opacity(0.85), lineWidth: 1.4))
                        .frame(width: d, height: d)
                }
                icon()
            }
            .frame(width: 42 * scale, height: 42 * scale)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .position(x: pt.x, y: pt.y)
    }

    @ViewBuilder
    private func contextualOptionSlot1(angleDeg: Double, center: CGPoint, radius: CGFloat, scale: CGFloat) -> some View {
        let pt = slotPosition(angleDeg: angleDeg, center: center, radius: radius)
        let d = 30.0 * scale

        if activeTool == .eraser {
            // Eraser: Partial / Whole chooser in pure round circles
            Button {
                activePopover = (activePopover == .eraserModePicker) ? nil : .eraserModePicker
            } label: {
                ZStack {
                    Circle()
                        .fill(palette.accentBlue.opacity(0.18))
                        .overlay(Circle().stroke(palette.accentBlue.opacity(0.9), lineWidth: 1.5))
                        .frame(width: d, height: d)
                    Image(systemName: eraserMode == .whole ? "scribble" : "line.diagonal")
                        .font(.system(size: 13.5 * scale, weight: .semibold))
                        .foregroundStyle(palette.pillIcon)
                }
                .frame(width: 40 * scale, height: 40 * scale)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .position(x: pt.x, y: pt.y)
            .popover(isPresented: Binding(
                get: { activePopover == .eraserModePicker },
                set: { if !$0 { activePopover = nil } }
            )) {
                eraserModeCirclesPopover
            }
        } else if activeTool == .lasso {
            // Lasso Option 1: Freeform circle
            Button {
                styleState.lassoBoxMode = false
                activePopover = nil
            } label: {
                ZStack {
                    Circle()
                        .fill(!styleState.lassoBoxMode ? palette.accentBlue.opacity(0.24) : (palette.isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.07)))
                        .overlay(Circle().stroke(!styleState.lassoBoxMode ? palette.accentBlue : palette.pillBorder, lineWidth: 1.5))
                        .frame(width: d, height: d)
                    Image(systemName: "lasso")
                        .font(.system(size: 14 * scale, weight: .semibold))
                        .foregroundStyle(!styleState.lassoBoxMode ? palette.accentBlue : palette.pillIcon)
                }
                .frame(width: 40 * scale, height: 40 * scale)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .position(x: pt.x, y: pt.y)
        } else {
            // Ink Tools (Pen / Pencil / Highlighter): Color Palette circle
            let swatch = displaySwatchColor(activeColorBinding.wrappedValue)
            Button {
                customColor = Color(rgba: swatch)
                activePopover = (activePopover == .colorPalette) ? nil : .colorPalette
            } label: {
                ZStack {
                    Circle()
                        .fill(Color(rgba: swatch))
                        .frame(width: d, height: d)
                        .overlay(
                            Circle()
                                .stroke(palette.isDark ? Color.white.opacity(0.60) : Color.black.opacity(0.22), lineWidth: 1.2)
                        )
                }
                .frame(width: 40 * scale, height: 40 * scale)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .position(x: pt.x, y: pt.y)
            .popover(isPresented: Binding(
                get: { activePopover == .colorPalette },
                set: { if !$0 { activePopover = nil } }
            )) {
                colorPalettePopover
            }
        }
    }

    @ViewBuilder
    private func contextualOptionSlot2(angleDeg: Double, center: CGPoint, radius: CGFloat, scale: CGFloat) -> some View {
        let pt = slotPosition(angleDeg: angleDeg, center: center, radius: radius)
        let d = 30.0 * scale

        if activeTool == .lasso {
            // Lasso Option 2: Box circle
            Button {
                styleState.lassoBoxMode = true
                activePopover = nil
            } label: {
                ZStack {
                    Circle()
                        .fill(styleState.lassoBoxMode ? palette.accentBlue.opacity(0.24) : (palette.isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.07)))
                        .overlay(Circle().stroke(styleState.lassoBoxMode ? palette.accentBlue : palette.pillBorder, lineWidth: 1.5))
                        .frame(width: d, height: d)
                    Image(systemName: "rectangle.dashed")
                        .font(.system(size: 13.5 * scale, weight: .semibold))
                        .foregroundStyle(styleState.lassoBoxMode ? palette.accentBlue : palette.pillIcon)
                }
                .frame(width: 40 * scale, height: 40 * scale)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .position(x: pt.x, y: pt.y)
        } else {
            // Ink / Eraser Size circle (12 Notability presets)
            let dotDiameter = currentSizeDotDiameter(scale: scale)
            Button {
                activePopover = (activePopover == .sizePicker) ? nil : .sizePicker
            } label: {
                ZStack {
                    Circle()
                        .fill(palette.isDark ? Color.white.opacity(0.18) : Color.black.opacity(0.08))
                        .frame(width: d, height: d)
                        .overlay(
                            Circle()
                                .stroke(palette.isDark ? Color.white.opacity(0.45) : Color.black.opacity(0.22), lineWidth: 1.1)
                        )
                    Circle()
                        .fill(palette.pillIcon)
                        .frame(width: dotDiameter, height: dotDiameter)
                }
                .frame(width: 40 * scale, height: 40 * scale)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .position(x: pt.x, y: pt.y)
            .popover(isPresented: Binding(
                get: { activePopover == .sizePicker },
                set: { if !$0 { activePopover = nil } }
            )) {
                twelveSizePopover
            }
        }
    }

    // MARK: - Popovers

    private var eraserModeCirclesPopover: some View {
        HStack(spacing: 12) {
            Button {
                eraserMode = .whole
                activePopover = nil
            } label: {
                ZStack {
                    Circle()
                        .fill(eraserMode == .whole ? palette.accentBlue.opacity(0.24) : palette.cardBackground)
                        .overlay(Circle().stroke(eraserMode == .whole ? palette.accentBlue : palette.pillBorder, lineWidth: 1.6))
                        .frame(width: 40, height: 40)
                    Image(systemName: "scribble")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(eraserMode == .whole ? palette.accentBlue : palette.pillIcon)
                }
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Whole Eraser")

            Button {
                eraserMode = .partial
                activePopover = nil
            } label: {
                ZStack {
                    Circle()
                        .fill(eraserMode == .partial ? palette.accentBlue.opacity(0.24) : palette.cardBackground)
                        .overlay(Circle().stroke(eraserMode == .partial ? palette.accentBlue : palette.pillBorder, lineWidth: 1.6))
                        .frame(width: 40, height: 40)
                    Image(systemName: "line.diagonal")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(eraserMode == .partial ? palette.accentBlue : palette.pillIcon)
                }
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Partial Eraser")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var twelveSizePopover: some View {
        let sizes = activeTool == .eraser
            ? InkCalibrationPreset.notabilityEraserRadii
            : InkCalibrationPreset.notabilityPenWidths
        let binding = activeTool == .eraser ? $eraserRadius : activeWidthBinding

        return HStack(spacing: 6) {
            ForEach(Array(sizes.enumerated()), id: \.offset) { idx, w in
                let isSelected = abs(binding.wrappedValue - w) < (activeTool == .eraser ? 1.0 : 0.45)
                let dotDiameter = CGFloat(3.5 + Double(idx) * 1.65)
                Button {
                    binding.wrappedValue = w
                    activePopover = nil
                } label: {
                    Circle()
                        .fill(Color.primary)
                        .frame(width: dotDiameter, height: dotDiameter)
                        .frame(width: 28, height: 28)
                        .background(Circle().stroke(isSelected ? Color.blue : Color.clear, lineWidth: 2))
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var colorPalettePopover: some View {
        let colorBinding = activeColorBinding
        let quickColors = activeTool == .highlighter ? styleState.quickHighlighterColors : styleState.quickPenColors
        let columns = Array(repeating: GridItem(.fixed(30), spacing: 10), count: 6)

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ForEach(quickColors, id: \.self) { c in
                    let isSel = colorsMatch(c, colorBinding.wrappedValue)
                    let disp = displaySwatchColor(c)
                    Button {
                        colorBinding.wrappedValue = c
                        activePopover = nil
                    } label: {
                        Circle()
                            .fill(Color(rgba: disp))
                            .frame(width: 26, height: 26)
                            .overlay(
                                Circle()
                                    .stroke(isSel ? palette.accentBlue : Color.primary.opacity(0.22), lineWidth: isSel ? 2.5 : 1)
                            )
                    }
                    .buttonStyle(.plain)
                }

                Spacer(minLength: 4)

                ZStack {
                    Circle()
                        .strokeBorder(
                            AngularGradient(
                                gradient: Gradient(colors: [.red, .orange, .yellow, .green, .cyan, .blue, .purple, .pink, .red]),
                                center: .center
                            ),
                            lineWidth: 2.5
                        )
                        .frame(width: 26, height: 26)
                    ColorPicker("", selection: $customColor, supportsOpacity: false)
                        .labelsHidden()
                        .opacity(0.015)
                        .frame(width: 30, height: 30)
                        .onChange(of: customColor) { _, picked in
                            let ui = UIColor(picked)
                            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
                            ui.getRed(&r, green: &g, blue: &b, alpha: &a)
                            colorBinding.wrappedValue = ColorRGBA(
                                r: Double(r),
                                g: Double(g),
                                b: Double(b),
                                a: activeTool == .highlighter ? 0.42 : 1.0
                            )
                            onColorPickCustom(picked)
                        }
                }
            }

            Divider()

            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(ToolbarToolStyleState.palette24Hex, id: \.self) { hex in
                    let raw = activeTool == .highlighter
                        ? ColorRGBA(hex: hex, alpha: 0.42)
                        : ColorRGBA(hex: hex)
                    let isSel = colorsMatch(raw, colorBinding.wrappedValue)
                    let disp = displaySwatchColor(raw)
                    Button {
                        colorBinding.wrappedValue = raw
                        activePopover = nil
                    } label: {
                        Circle()
                            .fill(Color(rgba: disp))
                            .frame(width: 26, height: 26)
                            .overlay(
                                Circle()
                                    .stroke(isSel ? palette.accentBlue : Color.primary.opacity(0.22), lineWidth: isSel ? 2.5 : 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .frame(width: 260)
    }

    // MARK: - Synced Tool State Helpers

    private var isPenActive: Bool {
        activeTool == .pen || activeTool == .fountain || activeTool == .calligraphy
    }

    private func selectPen() {
        activePopover = nil
        switch styleState.penStyle {
        case .fountain: activeTool = .fountain
        case .calligraphy: activeTool = .calligraphy
        default: activeTool = .pen
        }
    }

    private var activeColorBinding: Binding<ColorRGBA> {
        switch activeTool {
        case .pencil: return $styleState.pencilColor
        case .highlighter: return $styleState.highlighterColor
        default: return $styleState.penColor
        }
    }

    private var activeWidthBinding: Binding<Double> {
        switch activeTool {
        case .pencil: return $styleState.pencilWidth
        case .highlighter: return $styleState.highlighterWidth
        default: return $styleState.penWidth
        }
    }

    private func displaySwatchColor(_ color: ColorRGBA) -> ColorRGBA {
        if palette.isDark && contentMatchesTheme && activeTool != .highlighter {
            return color.invertedForDarkPaper()
        }
        return color
    }

    private func colorsMatch(_ a: ColorRGBA, _ b: ColorRGBA) -> Bool {
        abs(a.r - b.r) < 0.04 && abs(a.g - b.g) < 0.04 && abs(a.b - b.b) < 0.04
    }

    private func currentSizeDotDiameter(scale: CGFloat) -> CGFloat {
        if activeTool == .eraser {
            let norm = min(max((eraserRadius - 4.0) / 42.0, 0.0), 1.0)
            return CGFloat(7.0 + norm * 11.0) * scale
        }
        let w = activeWidthBinding.wrappedValue
        let norm = min(max((w - 1.1) / 22.8, 0.0), 1.0)
        return CGFloat(6.5 + norm * 11.5) * scale
    }

    private func clampedArcCenter(radius: CGFloat, halfBand: CGFloat) -> CGPoint {
        // Position arc center so the hovering Pencil nib lands symmetrically under the crest between left Undo and right Size
        let desiredCx = anchorPoint.x + 37.0 * (radius / baseRadius)
        let desiredCy = anchorPoint.y + radius * 0.66

        let minCx = radius + halfBand + 14.0
        let maxCx = max(minCx, containerSize.width - (radius * cos(CGFloat(53.5 * .pi / 180.0)) + halfBand + 14.0))
        let minCy = radius + halfBand + 16.0
        let maxCy = max(minCy, containerSize.height - 20.0)

        return CGPoint(
            x: min(max(desiredCx, minCx), maxCx),
            y: min(max(desiredCy, minCy), maxCy)
        )
    }
}

/// Enables squeezing Apple Pencil Pro a second time to dismiss the Arch Menu even when the SwiftUI overlay is frontmost.
private struct PencilSqueezeToggleFallbackModifier: ViewModifier {
    let onSqueezeEnded: () -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 17.5, *) {
            content.onPencilSqueeze { phase in
                if case .ended = phase {
                    onSqueezeEnded()
                }
            }
        } else {
            content
        }
    }
}

/// Parametric curved capsule band so SwiftUI angle orientation is always exact.
private struct ArchCapsuleBandShape: Shape {
    let center: CGPoint
    let radius: CGFloat
    let halfBand: CGFloat
    let startAngleDeg: Double
    let endAngleDeg: Double

    func path(in rect: CGRect) -> Path {
        let s = startAngleDeg * .pi / 180.0
        let e = endAngleDeg * .pi / 180.0
        let outerR = radius + halfBand
        let innerR = radius - halfBand

        var path = Path()
        let arcSteps = 44
        let capSteps = 16

        for i in 0...arcSteps {
            let t = Double(i) / Double(arcSteps)
            let ang = s + (e - s) * t
            let pt = CGPoint(x: center.x + outerR * CGFloat(cos(ang)), y: center.y + outerR * CGFloat(sin(ang)))
            if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
        }

        let endCapCenter = CGPoint(x: center.x + radius * CGFloat(cos(e)), y: center.y + radius * CGFloat(sin(e)))
        for i in 1...capSteps {
            let t = Double(i) / Double(capSteps)
            let ang = e + .pi * t
            path.addLine(to: CGPoint(x: endCapCenter.x + halfBand * CGFloat(cos(ang)), y: endCapCenter.y + halfBand * CGFloat(sin(ang))))
        }

        for i in 0...arcSteps {
            let t = Double(i) / Double(arcSteps)
            let ang = e - (e - s) * t
            path.addLine(to: CGPoint(x: center.x + innerR * CGFloat(cos(ang)), y: center.y + innerR * CGFloat(sin(ang))))
        }

        let startCapCenter = CGPoint(x: center.x + radius * CGFloat(cos(s)), y: center.y + radius * CGFloat(sin(s)))
        for i in 1..<capSteps {
            let t = Double(i) / Double(capSteps)
            let ang = (s - .pi) + .pi * t
            path.addLine(to: CGPoint(x: startCapCenter.x + halfBand * CGFloat(cos(ang)), y: startCapCenter.y + halfBand * CGFloat(sin(ang))))
        }

        path.closeSubpath()
        return path
    }
}

/// Radial divider lines separating [Undo | Tools | Contextual Options].
private struct ArchRadialDividerShape: Shape {
    let center: CGPoint
    let radius: CGFloat
    let halfBand: CGFloat
    let anglesDeg: [Double]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let r0 = radius - halfBand * 0.62
        let r1 = radius + halfBand * 0.62
        for deg in anglesDeg {
            let ang = deg * .pi / 180.0
            let c = CGFloat(cos(ang))
            let s = CGFloat(sin(ang))
            path.move(to: CGPoint(x: center.x + r0 * c, y: center.y + r0 * s))
            path.addLine(to: CGPoint(x: center.x + r1 * c, y: center.y + r1 * s))
        }
        return path
    }
}
