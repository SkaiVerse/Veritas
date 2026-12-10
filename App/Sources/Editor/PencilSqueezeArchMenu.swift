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
    public let isDarkPaper: Bool
    public let contentMatchesTheme: Bool
    public let anchorPoint: CGPoint
    public let containerSize: CGSize
    public let canUndo: Bool
    public let onUndo: () -> Void
    public let onColorPickCustom: (Color) -> Void
    public let onSqueezeToggle: () -> Void
    public let onDismiss: () -> Void

    private enum ArchMode {
        case tools
        case colors
        case sizes
        case eraserModes
    }

    @State private var archMode: ArchMode = .tools
    @State private var customColor: Color = .blue
    @State private var showFullColorSwatchPopover = false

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
        isDarkPaper: Bool = false,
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
        self.isDarkPaper = isDarkPaper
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
        let scale = min(1.0, max(0.72, (containerSize.width - 32.0) / 400.0))
        let effectiveStart = (archMode == .sizes || archMode == .colors) ? -172.0 : startAngleDeg
        let effectiveEnd = (archMode == .sizes || archMode == .colors) ? -42.0 : endAngleDeg
        let radius = baseRadius * scale
        let halfBand = baseHalfBand * scale
        let arcCenter = clampedArcCenter(radius: radius, halfBand: halfBand, startAngleDeg: effectiveStart, endAngleDeg: effectiveEnd)

        let archShape = ArchCapsuleBandShape(
            center: arcCenter,
            radius: radius,
            halfBand: halfBand,
            startAngleDeg: effectiveStart,
            endAngleDeg: effectiveEnd
        )

        ZStack(alignment: .topLeading) {
            // Transparent outside tap catcher so tapping away cleanly closes Colors panel first or dismisses the arch menu
            Color.black.opacity(0.001)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture {
                    if showFullColorSwatchPopover {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            showFullColorSwatchPopover = false
                        }
                    } else {
                        onDismiss()
                    }
                }

            // Curved translucent pill band
            archShape
                .fill(.ultraThinMaterial)
                .overlay(archShape.fill(palette.pillBackground.opacity(palette.isDark ? 0.72 : 0.80)))
                .overlay(archShape.stroke(palette.pillBorder, lineWidth: 1.0))
                .shadow(color: Color.black.opacity(palette.isDark ? 0.55 : 0.16), radius: 14, y: 6)
                .allowsHitTesting(false)

            if archMode == .tools {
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
                    onUndo()
                } icon: {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 19 * scale, weight: .light))
                        .frame(width: 24 * scale, height: 24 * scale)
                        .foregroundStyle(canUndo ? palette.pillIcon : palette.secondaryText.opacity(0.45))
                }
                .disabled(!canUndo)

                // Slot 1: Pen (re-tapping active Pen brings in-place Sizes arc)
                archToolSlot(angleDeg: penAngle, center: arcCenter, radius: radius, scale: scale, isActive: isPenActive) {
                    if isPenActive {
                        withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) { archMode = .sizes }
                    } else {
                        selectPen()
                    }
                } icon: {
                    ToolbarVectorIcon.pen
                        .scaleEffect(scale)
                        .foregroundStyle(isPenActive ? palette.accentBlue : palette.pillIcon)
                }

                // Slot 2: Pencil (re-tapping active Pencil brings in-place Sizes arc)
                archToolSlot(angleDeg: pencilAngle, center: arcCenter, radius: radius, scale: scale, isActive: activeTool == .pencil) {
                    if activeTool == .pencil {
                        withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) { archMode = .sizes }
                    } else {
                        activeTool = .pencil
                    }
                } icon: {
                    ToolbarVectorIcon.pencil
                        .scaleEffect(scale)
                        .foregroundStyle(activeTool == .pencil ? palette.accentBlue : palette.pillIcon)
                }

                // Slot 3: Highlighter (re-tapping active Highlighter brings in-place Sizes arc)
                archToolSlot(angleDeg: highlighterAngle, center: arcCenter, radius: radius, scale: scale, isActive: activeTool == .highlighter) {
                    if activeTool == .highlighter {
                        withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) { archMode = .sizes }
                    } else {
                        activeTool = .highlighter
                    }
                } icon: {
                    ToolbarVectorIcon.highlighter
                        .scaleEffect(scale)
                        .foregroundStyle(activeTool == .highlighter ? palette.accentBlue : palette.pillIcon)
                }

                // Slot 4: Eraser (re-tapping active Eraser brings in-place Eraser Sizes arc)
                archToolSlot(angleDeg: eraserAngle, center: arcCenter, radius: radius, scale: scale, isActive: activeTool == .eraser) {
                    if activeTool == .eraser {
                        withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) { archMode = .sizes }
                    } else {
                        activeTool = .eraser
                    }
                } icon: {
                    ToolbarVectorIcon.eraser
                        .scaleEffect(scale)
                        .foregroundStyle(activeTool == .eraser ? palette.accentBlue : palette.pillIcon)
                }

                // Slot 5: Lasso
                archToolSlot(angleDeg: lassoAngle, center: arcCenter, radius: radius, scale: scale, isActive: activeTool == .lasso) {
                    activeTool = .lasso
                } icon: {
                    ToolbarVectorIcon.lasso
                        .scaleEffect(scale)
                        .foregroundStyle(activeTool == .lasso ? palette.accentBlue : palette.pillIcon)
                }

                contextualOptionSlot1(angleDeg: option1Angle, center: arcCenter, radius: radius, scale: scale)
                contextualOptionSlot2(angleDeg: option2Angle, center: arcCenter, radius: radius, scale: scale)
            } else if archMode == .colors {
                inPlaceColorsArc(center: arcCenter, radius: radius, halfBand: halfBand, scale: scale, startDeg: effectiveStart, endDeg: effectiveEnd)
            } else if archMode == .sizes {
                inPlaceSizesArc(center: arcCenter, radius: radius, halfBand: halfBand, scale: scale, startDeg: effectiveStart, endDeg: effectiveEnd)
            } else if archMode == .eraserModes {
                inPlaceEraserModesArc(center: arcCenter, radius: radius, halfBand: halfBand, scale: scale)
            }

            if archMode == .colors && showFullColorSwatchPopover {
                let rainbowPt = slotPosition(angleDeg: effectiveEnd, center: arcCenter, radius: radius)
                let panelW: CGFloat = min(312, max(260, containerSize.width - 28))
                let panelH: CGFloat = min(430, max(240, containerSize.height - 28))
                let desiredX = rainbowPt.x - panelW * 0.45
                let minCenterX = panelW * 0.5 + 14
                let maxCenterX = max(minCenterX, containerSize.width - panelW * 0.5 - 14)
                let clampedX = min(max(desiredX + panelW * 0.5, minCenterX), maxCenterX)
                let belowY = rainbowPt.y + 34 + panelH * 0.5
                let fitsBelow = (belowY + panelH * 0.5 + 14) <= containerSize.height
                let desiredCenterY = fitsBelow ? belowY : (rainbowPt.y - 34 - panelH * 0.5)
                let minCenterY = panelH * 0.5 + 14
                let maxCenterY = max(minCenterY, containerSize.height - panelH * 0.5 - 14)
                let clampedY = min(max(desiredCenterY, minCenterY), maxCenterY)

                VeritasArchColorsPanelView(
                    selectedRGBA: activeColorBinding,
                    defaultAlpha: activeTool == .highlighter ? 0.42 : 1.0,
                    palette: palette,
                    maxHeight: panelH,
                    displaySwatchColor: { displaySwatchColor($0) },
                    onPickedCustomColor: { onColorPickCustom($0) },
                    onClose: {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            showFullColorSwatchPopover = false
                        }
                    }
                )
                .frame(width: panelW)
                .frame(maxHeight: panelH)
                .position(x: clampedX, y: clampedY)
                .transition(.scale(scale: 0.94).combined(with: .opacity))
            }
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
                withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) { archMode = .eraserModes }
            } label: {
                ZStack {
                    Circle()
                        .fill(palette.accentBlue.opacity(0.18))
                        .overlay(Circle().stroke(palette.accentBlue.opacity(0.9), lineWidth: 1.5))
                        .frame(width: d, height: d)
                    Image(systemName: eraserMode == .whole ? "scribble" : "line.diagonal")
                        .font(.system(size: 15 * scale, weight: .light))
                        .foregroundStyle(palette.pillIcon)
                }
                .frame(width: 40 * scale, height: 40 * scale)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .position(x: pt.x, y: pt.y)
        } else if activeTool == .lasso {
            // Lasso Option 1: Freeform circle
            Button {
                styleState.lassoBoxMode = false
            } label: {
                ZStack {
                    Circle()
                        .fill(!styleState.lassoBoxMode ? palette.accentBlue.opacity(0.24) : (palette.isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.07)))
                        .overlay(Circle().stroke(!styleState.lassoBoxMode ? palette.accentBlue : palette.pillBorder, lineWidth: 1.5))
                        .frame(width: d, height: d)
                    Image(systemName: "lasso")
                        .font(.system(size: 15 * scale, weight: .light))
                        .foregroundStyle(!styleState.lassoBoxMode ? palette.accentBlue : palette.pillIcon)
                }
                .frame(width: 40 * scale, height: 40 * scale)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .position(x: pt.x, y: pt.y)
        } else {
            // Ink Tools (Pen / Pencil / Highlighter): Color Palette circle (opens in-place swatches arc!)
            let swatch = displaySwatchColor(activeColorBinding.wrappedValue)
            Button {
                customColor = Color(rgba: swatch)
                withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) { archMode = .colors }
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
            } label: {
                ZStack {
                    Circle()
                        .fill(styleState.lassoBoxMode ? palette.accentBlue.opacity(0.24) : (palette.isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.07)))
                        .overlay(Circle().stroke(styleState.lassoBoxMode ? palette.accentBlue : palette.pillBorder, lineWidth: 1.5))
                        .frame(width: d, height: d)
                    Image(systemName: "rectangle.dashed")
                        .font(.system(size: 15 * scale, weight: .light))
                        .foregroundStyle(styleState.lassoBoxMode ? palette.accentBlue : palette.pillIcon)
                }
                .frame(width: 40 * scale, height: 40 * scale)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .position(x: pt.x, y: pt.y)
        } else {
            // Ink / Eraser Size circle (opens in-place 12-option Sizes arc!)
            let dotDiameter = currentSizeDotDiameter(scale: scale)
            Button {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) { archMode = .sizes }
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
        }
    }

    // MARK: - In-Place Sub-Arc Views (Apple Pencil Pro Video Behavior)

    @ViewBuilder
    private func inPlaceSizesArc(
        center: CGPoint,
        radius: CGFloat,
        halfBand: CGFloat,
        scale: CGFloat,
        startDeg: Double,
        endDeg: Double
    ) -> some View {
        let sizes = activeTool == .eraser
            ? InkCalibrationPreset.veritasEraserRadii
            : InkCalibrationPreset.veritasPenWidths
        let binding = activeTool == .eraser ? $eraserRadius : activeWidthBinding
        let totalSlots = sizes.count + 1 // Active tool / back button + 12 sizes along the curved arch
        let stepDeg = (endDeg - startDeg) / Double(max(1, totalSlots - 1))

        ArchRadialDividerShape(
            center: center,
            radius: radius,
            halfBand: halfBand,
            anglesDeg: [startDeg + stepDeg * 0.58]
        )
        .stroke(palette.pillBorder.opacity(0.9), lineWidth: 1.0)
        .allowsHitTesting(false)

        // Leftmost back slot shows return arrow; re-tapping returns to all tools
        let backPt = slotPosition(angleDeg: startDeg, center: center, radius: radius)
        Button {
            withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) { archMode = .tools }
        } label: {
            ZStack {
                Circle()
                    .fill(palette.accentBlue.opacity(0.20))
                    .overlay(Circle().stroke(palette.accentBlue.opacity(0.85), lineWidth: 1.4))
                    .frame(width: 30 * scale, height: 30 * scale)
                Image(systemName: "chevron.left")
                    .font(.system(size: 14.5 * scale, weight: .semibold))
                    .foregroundStyle(palette.accentBlue)
            }
            .frame(width: 34 * scale, height: 34 * scale)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .position(x: backPt.x, y: backPt.y)

        ForEach(Array(sizes.enumerated()), id: \.offset) { idx, w in
            let ang = startDeg + stepDeg * Double(idx + 1)
            let pt = slotPosition(angleDeg: ang, center: center, radius: radius)
            let isSelected = abs(binding.wrappedValue - w) < (activeTool == .eraser ? 1.0 : 0.45)
            let dotDiameter = CGFloat(3.2 + Double(idx) * 1.45) * scale
            Button {
                binding.wrappedValue = w
                withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) { archMode = .tools }
            } label: {
                ZStack {
                    if isSelected {
                        Circle()
                            .stroke(palette.accentBlue, lineWidth: 2.0)
                            .frame(width: 24 * scale, height: 24 * scale)
                    }
                    Circle()
                        .fill(palette.pillIcon)
                        .frame(width: dotDiameter, height: dotDiameter)
                }
                .frame(width: 28 * scale, height: 28 * scale)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .position(x: pt.x, y: pt.y)
        }
    }

    @ViewBuilder
    private func inPlaceColorsArc(
        center: CGPoint,
        radius: CGFloat,
        halfBand: CGFloat,
        scale: CGFloat,
        startDeg: Double,
        endDeg: Double
    ) -> some View {
        let colorBinding = activeColorBinding
        let arcColors: [ColorRGBA] = activeTool == .highlighter
            ? styleState.quickHighlighterColors + [
                ColorRGBA(hex: "#FF9F0A", alpha: 0.42),
                ColorRGBA(hex: "#AF52DE", alpha: 0.42),
                ColorRGBA(hex: "#32ADE6", alpha: 0.42),
                ColorRGBA(hex: "#FF375F", alpha: 0.42)
            ]
            : styleState.quickPenColors + [
                ColorRGBA(hex: "#FF9F0A"),
                ColorRGBA(hex: "#AF52DE"),
                ColorRGBA(hex: "#32ADE6"),
                ColorRGBA(hex: "#8E8E93")
            ]
        // Slots: [< Back] + [arcColors] + [Rainbow ColorPicker right on the arch end]
        let totalSlots = arcColors.count + 2
        let stepDeg = (endDeg - startDeg) / Double(max(1, totalSlots - 1))

        ArchRadialDividerShape(
            center: center,
            radius: radius,
            halfBand: halfBand,
            anglesDeg: [startDeg + stepDeg * 0.58]
        )
        .stroke(palette.pillBorder.opacity(0.9), lineWidth: 1.0)
        .allowsHitTesting(false)

        let backPt = slotPosition(angleDeg: startDeg, center: center, radius: radius)
        Button {
            showFullColorSwatchPopover = false
            withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) { archMode = .tools }
        } label: {
            ZStack {
                Circle()
                    .fill(palette.accentBlue.opacity(0.20))
                    .overlay(Circle().stroke(palette.accentBlue.opacity(0.85), lineWidth: 1.4))
                    .frame(width: 30 * scale, height: 30 * scale)
                Image(systemName: "chevron.left")
                    .font(.system(size: 14.5 * scale, weight: .semibold))
                    .foregroundStyle(palette.accentBlue)
            }
            .frame(width: 34 * scale, height: 34 * scale)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .position(x: backPt.x, y: backPt.y)

        ForEach(Array(arcColors.enumerated()), id: \.offset) { idx, raw in
            let ang = startDeg + stepDeg * Double(idx + 1)
            let pt = slotPosition(angleDeg: ang, center: center, radius: radius)
            let isSel = colorsMatch(raw, colorBinding.wrappedValue)
            let disp = displaySwatchColor(raw)
            Button {
                colorBinding.wrappedValue = raw
                showFullColorSwatchPopover = false
                withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) { archMode = .tools }
            } label: {
                Circle()
                    .fill(Color(rgba: disp))
                    .frame(width: 24 * scale, height: 24 * scale)
                    .overlay(
                        Circle()
                            .stroke(isSel ? palette.accentBlue : (palette.isDark ? Color.white.opacity(0.45) : Color.black.opacity(0.22)), lineWidth: isSel ? 2.4 : 1.0)
                    )
                    .frame(width: 30 * scale, height: 30 * scale)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .position(x: pt.x, y: pt.y)
        }

        // Rainbow Swatch Button anchored at the rightmost slot ON the curved arch -> opens Apple Notes Colors floating panel
        let rainbowPt = slotPosition(angleDeg: endDeg, center: center, radius: radius)
        let currentSwatch = colorBinding.wrappedValue
        Button {
            customColor = Color(rgba: displaySwatchColor(currentSwatch))
            withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
                showFullColorSwatchPopover.toggle()
            }
        } label: {
            ZStack {
                Circle()
                    .strokeBorder(
                        AngularGradient(
                            gradient: Gradient(colors: [.red, .orange, .yellow, .green, .cyan, .blue, .purple, .pink, .red]),
                            center: .center
                        ),
                        lineWidth: showFullColorSwatchPopover ? 3.2 : 2.8
                    )
                    .frame(width: 25 * scale, height: 25 * scale)
                Circle()
                    .fill(Color(rgba: displaySwatchColor(currentSwatch)))
                    .frame(width: 15 * scale, height: 15 * scale)
            }
            .frame(width: 34 * scale, height: 34 * scale)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .position(x: rainbowPt.x, y: rainbowPt.y)
    }

    @ViewBuilder
    private func inPlaceEraserModesArc(center: CGPoint, radius: CGFloat, halfBand: CGFloat, scale: CGFloat) -> some View {
        let backPt = slotPosition(angleDeg: undoAngle, center: center, radius: radius)
        Button {
            withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) { archMode = .tools }
        } label: {
            ZStack {
                Circle()
                    .fill(palette.accentBlue.opacity(0.20))
                    .overlay(Circle().stroke(palette.accentBlue.opacity(0.85), lineWidth: 1.4))
                    .frame(width: 30 * scale, height: 30 * scale)
                Image(systemName: "chevron.left")
                    .font(.system(size: 14.5 * scale, weight: .semibold))
                    .foregroundStyle(palette.accentBlue)
            }
            .frame(width: 34 * scale, height: 34 * scale)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .position(x: backPt.x, y: backPt.y)

        let d = 32.0 * scale
        let wholePt = slotPosition(angleDeg: option1Angle, center: center, radius: radius)
        Button {
            eraserMode = .whole
            withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) { archMode = .tools }
        } label: {
            ZStack {
                Circle()
                    .fill(eraserMode == .whole ? palette.accentBlue.opacity(0.24) : palette.cardBackground)
                    .overlay(Circle().stroke(eraserMode == .whole ? palette.accentBlue : palette.pillBorder, lineWidth: 1.6))
                    .frame(width: d, height: d)
                Image(systemName: "scribble")
                    .font(.system(size: 15 * scale, weight: .light))
                    .foregroundStyle(eraserMode == .whole ? palette.accentBlue : palette.pillIcon)
            }
        }
        .buttonStyle(.plain)
        .position(x: wholePt.x, y: wholePt.y)

        let partialPt = slotPosition(angleDeg: option2Angle, center: center, radius: radius)
        Button {
            eraserMode = .partial
            withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) { archMode = .tools }
        } label: {
            ZStack {
                Circle()
                    .fill(eraserMode == .partial ? palette.accentBlue.opacity(0.24) : palette.cardBackground)
                    .overlay(Circle().stroke(eraserMode == .partial ? palette.accentBlue : palette.pillBorder, lineWidth: 1.6))
                    .frame(width: d, height: d)
                Image(systemName: "line.diagonal")
                    .font(.system(size: 15 * scale, weight: .light))
                    .foregroundStyle(eraserMode == .partial ? palette.accentBlue : palette.pillIcon)
            }
        }
        .buttonStyle(.plain)
        .position(x: partialPt.x, y: partialPt.y)
    }

    // MARK: - Synced Tool State Helpers

    private var isPenActive: Bool {
        activeTool == .pen || activeTool == .fountain || activeTool == .calligraphy
    }

    private func selectPen() {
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
        if isDarkPaper && contentMatchesTheme && activeTool != .highlighter {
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

    private func clampedArcCenter(radius: CGFloat, halfBand: CGFloat, startAngleDeg: Double, endAngleDeg: Double) -> CGPoint {
        // Position arc center so the hovering Pencil nib lands symmetrically under the crest between left Undo and right Size
        let desiredCx = anchorPoint.x + 37.0 * (radius / baseRadius)
        let desiredCy = anchorPoint.y + radius * 0.66

        let startCos = abs(cos(CGFloat(startAngleDeg * .pi / 180.0)))
        let endCos = max(0, cos(CGFloat(endAngleDeg * .pi / 180.0)))
        let minCx = radius * startCos + halfBand + 14.0
        let maxCx = max(minCx, containerSize.width - (radius * endCos + halfBand + 14.0))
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

/// Floating Colors panel (`Grid | Spectrum | Sliders` + Opacity + Quick Swatches) anchored cleanly inside screen bounds.
private struct VeritasArchColorsPanelView: View {
    enum TabMode: String, CaseIterable {
        case grid = "Grid"
        case spectrum = "Spectrum"
        case sliders = "Sliders"
    }

    @Binding var selectedRGBA: ColorRGBA
    let defaultAlpha: Double
    let palette: VeritasThemePalette
    let maxHeight: CGFloat
    let displaySwatchColor: (ColorRGBA) -> ColorRGBA
    let onPickedCustomColor: (Color) -> Void
    let onClose: () -> Void

    @State private var activeTab: TabMode = .grid
    @State private var hue: Double = 0.6
    @State private var saturation: Double = 0.85
    @State private var brightness: Double = 0.9
    @State private var alphaValue: Double = 1.0
    @State private var hexInput: String = "007AFF"
    @State private var initialized = false

    private static let footerSwatchesHex: [String] = [
        "#000000", "#8E8E93", "#FFFFFF", "#FF3B30", "#FF9500", "#FFCC00",
        "#34C759", "#00C7BE", "#32ADE6", "#007AFF", "#AF52DE", "#FF2D55"
    ]

    var body: some View {
        Group {
            if maxHeight < 420 {
                ScrollView(.vertical, showsIndicators: false) {
                    panelContent
                }
            } else {
                panelContent
            }
        }
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .background(palette.pillBackground.opacity(palette.isDark ? 0.80 : 0.86), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(palette.pillBorder, lineWidth: 1.0))
        .shadow(color: Color.black.opacity(palette.isDark ? 0.55 : 0.22), radius: 18, y: 8)
        .onAppear {
            if !initialized {
                syncFromSelectedRGBA()
                initialized = true
            }
        }
    }

    private var panelContent: some View {
        let disp = displaySwatchColor(selectedRGBA)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Circle()
                    .fill(Color(rgba: disp))
                    .frame(width: 22, height: 22)
                    .overlay(Circle().stroke(palette.pillBorder, lineWidth: 1))

                Spacer()

                Text("Colors")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.primaryText)

                Spacer()

                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(palette.secondaryText)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Done")
            }

            Picker("Mode", selection: $activeTab) {
                ForEach(TabMode.allCases, id: \.self) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)

            Group {
                switch activeTab {
                case .grid:
                    colorMatrixGrid
                case .spectrum:
                    colorSpectrumPad
                case .sliders:
                    rgbHexSliders
                }
            }
            .frame(height: 178)

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("OPACITY")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(palette.secondaryText)
                    Spacer()
                    Text("\(Int((alphaValue * 100.0).rounded()))%")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(palette.cardBackground.opacity(0.8), in: RoundedRectangle(cornerRadius: 6))
                }

                GeometryReader { geo in
                    let w = max(40, geo.size.width)
                    let norm = min(max((alphaValue - 0.10) / 0.90, 0.0), 1.0)
                    let baseColor = Color(hue: hue, saturation: saturation, brightness: brightness)
                    ZStack(alignment: .leading) {
                        checkerboardStrip
                            .clipShape(Capsule())
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [baseColor.opacity(0.08), baseColor.opacity(1.0)],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                        Circle()
                            .fill(baseColor.opacity(alphaValue))
                            .overlay(Circle().stroke(Color.white, lineWidth: 2.5))
                            .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                            .frame(width: 24, height: 24)
                            .position(x: max(12, min(w - 12, CGFloat(norm) * (w - 24) + 12)), y: 13)
                    }
                    .frame(height: 26)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { val in
                                let u = min(max(Double((val.location.x - 12) / max(w - 24, 1)), 0.0), 1.0)
                                alphaValue = 0.10 + u * 0.90
                                commitHSBToSelected()
                            }
                    )
                }
                .frame(height: 26)
            }

            Divider().overlay(palette.pillBorder)

            HStack(spacing: 12) {
                ZStack {
                    checkerboardStrip
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color(rgba: disp))
                }
                .frame(width: 46, height: 46)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(palette.pillBorder, lineWidth: 1))

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 7), count: 6), spacing: 7) {
                    ForEach(Self.footerSwatchesHex, id: \.self) { hex in
                        let col = ColorRGBA(hex: hex, alpha: alphaValue)
                        let sDisp = displaySwatchColor(col)
                        let isSel = colorApproxEqual(col, selectedRGBA)
                        Button {
                            applyRGBAChange(col)
                        } label: {
                            Circle()
                                .fill(Color(rgba: sDisp))
                                .frame(width: 20, height: 20)
                                .overlay(
                                    Circle().stroke(isSel ? Color.white : palette.pillBorder, lineWidth: isSel ? 2.2 : 0.8)
                                )
                                .overlay(
                                    Circle().stroke(isSel ? palette.accentBlue : Color.clear, lineWidth: 1.0).padding(-1.5)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(14)
    }

    private var colorMatrixGrid: some View {
        let rows = 10
        let cols = 12
        return GeometryReader { geo in
            let cellW = geo.size.width / CGFloat(cols)
            let cellH = geo.size.height / CGFloat(rows)
            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in
                    for r in 0..<rows {
                        for c in 0..<cols {
                            let rgba = matrixColor(row: r, col: c)
                            let rect = CGRect(x: CGFloat(c) * cellW, y: CGFloat(r) * cellH, width: cellW + 0.5, height: cellH + 0.5)
                            ctx.fill(Path(rect), with: .color(Color(rgba: rgba)))
                            if colorApproxEqual(rgba, selectedRGBA) {
                                ctx.stroke(Path(rect.insetBy(dx: 1, dy: 1)), with: .color(.white), lineWidth: 2)
                            }
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(palette.pillBorder, lineWidth: 0.8))
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { val in
                            let c = min(max(Int(val.location.x / max(cellW, 1)), 0), cols - 1)
                            let r = min(max(Int(val.location.y / max(cellH, 1)), 0), rows - 1)
                            let picked = matrixColor(row: r, col: c)
                            applyRGBAChange(ColorRGBA(r: picked.r, g: picked.g, b: picked.b, a: alphaValue))
                        }
                )
            }
        }
    }

    private var colorSpectrumPad: some View {
        GeometryReader { geo in
            let w = max(60, geo.size.width)
            let h = max(60, geo.size.height)
            let thumbX = CGFloat(hue) * w
            let normY: CGFloat = saturation < 0.999
                ? CGFloat(saturation * 0.5)
                : CGFloat(0.5 + (1.0 - brightness) * 0.5)
            let thumbY = min(max(normY * h, 10), h - 10)

            ZStack {
                LinearGradient(
                    colors: [
                        Color(hue: 0.0, saturation: 1, brightness: 1),
                        Color(hue: 0.17, saturation: 1, brightness: 1),
                        Color(hue: 0.33, saturation: 1, brightness: 1),
                        Color(hue: 0.50, saturation: 1, brightness: 1),
                        Color(hue: 0.67, saturation: 1, brightness: 1),
                        Color(hue: 0.83, saturation: 1, brightness: 1),
                        Color(hue: 1.0, saturation: 1, brightness: 1)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                LinearGradient(
                    stops: [
                        .init(color: .white, location: 0.0),
                        .init(color: .clear, location: 0.5),
                        .init(color: .black, location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )

                Circle()
                    .fill(Color(hue: hue, saturation: saturation, brightness: brightness))
                    .overlay(Circle().stroke(Color.white, lineWidth: 2.5))
                    .shadow(color: .black.opacity(0.4), radius: 2, y: 1)
                    .frame(width: 22, height: 22)
                    .position(x: min(max(thumbX, 11), w - 11), y: thumbY)
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(palette.pillBorder, lineWidth: 0.8))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { val in
                        let u = min(max(Double(val.location.x / w), 0.0), 1.0)
                        let v = min(max(Double(val.location.y / h), 0.0), 1.0)
                        hue = u
                        if v <= 0.5 {
                            saturation = v * 2.0
                            brightness = 1.0
                        } else {
                            saturation = 1.0
                            brightness = max(0.02, 1.0 - (v - 0.5) * 2.0)
                        }
                        commitHSBToSelected()
                    }
            )
        }
    }

    private var rgbHexSliders: some View {
        let cur = selectedRGBA
        return VStack(spacing: 8) {
            channelSlider(label: "RED", value: selectedRGBA.r, left: Color(red: 0, green: selectedRGBA.g, blue: selectedRGBA.b), right: Color(red: 1, green: selectedRGBA.g, blue: selectedRGBA.b)) { nr in
                applyRGBAChange(ColorRGBA(r: nr, g: cur.g, b: cur.b, a: alphaValue))
            }
            channelSlider(label: "GREEN", value: selectedRGBA.g, left: Color(red: selectedRGBA.r, green: 0, blue: selectedRGBA.b), right: Color(red: selectedRGBA.r, green: 1, blue: selectedRGBA.b)) { ng in
                applyRGBAChange(ColorRGBA(r: cur.r, g: ng, b: cur.b, a: alphaValue))
            }
            channelSlider(label: "BLUE", value: selectedRGBA.b, left: Color(red: selectedRGBA.r, green: selectedRGBA.g, blue: 0), right: Color(red: selectedRGBA.r, green: selectedRGBA.g, blue: 1)) { nb in
                applyRGBAChange(ColorRGBA(r: cur.r, g: cur.g, b: nb, a: alphaValue))
            }
            HStack {
                Text("sRGB Hex Color #")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(palette.accentBlue)
                Spacer()
                TextField("007AFF", text: $hexInput)
                    .font(.caption.monospaced().weight(.semibold))
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .frame(width: 78)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(palette.cardBackground.opacity(0.85), in: RoundedRectangle(cornerRadius: 6))
                    .onChange(of: hexInput) { _, val in
                        let clean = val.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
                        if clean.count == 6 {
                            let parsed = ColorRGBA(hex: clean, alpha: alphaValue)
                            applyRGBAChange(parsed, keepHexText: true)
                        }
                    }
            }
        }
    }

    private func channelSlider(label: String, value: Double, left: Color, right: Color, onChange: @escaping (Double) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(palette.secondaryText)
                Spacer()
                Text("\(Int((value * 255.0).rounded()))")
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(palette.primaryText)
            }
            GeometryReader { geo in
                let w = max(40, geo.size.width)
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(LinearGradient(colors: [left, right], startPoint: .leading, endPoint: .trailing))
                        .frame(height: 18)
                    Circle()
                        .fill(Color.white)
                        .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                        .frame(width: 20, height: 20)
                        .position(x: max(10, min(w - 10, CGFloat(value) * (w - 20) + 10)), y: 10)
                }
                .frame(height: 20)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { val in
                            let u = min(max(Double((val.location.x - 10) / max(w - 20, 1)), 0.0), 1.0)
                            onChange(u)
                        }
                )
            }
            .frame(height: 20)
        }
    }

    private var checkerboardStrip: some View {
        Canvas { ctx, size in
            let s: CGFloat = 6
            var y: CGFloat = 0
            var row = 0
            while y < size.height {
                var x: CGFloat = 0
                var col = 0
                while x < size.width {
                    let light = (row + col) % 2 == 0
                    ctx.fill(Path(CGRect(x: x, y: y, width: s, height: s)), with: .color(light ? Color.white : Color.gray.opacity(0.45)))
                    x += s
                    col += 1
                }
                y += s
                row += 1
            }
        }
    }

    private func matrixColor(row: Int, col: Int) -> ColorRGBA {
        if row == 0 {
            let v = 1.0 - (Double(col) / 11.0)
            return ColorRGBA(r: v, g: v, b: v, a: 1.0)
        }
        // 12 crisp hues arranged across the columns (cyan/blue -> purple -> red -> orange -> yellow -> green)
        let hueDegs: [Double] = [196, 212, 238, 268, 304, 336, 4, 24, 42, 54, 78, 128]
        let h = hueDegs[col] / 360.0
        let t = Double(row - 1) / 8.0 // 0 = deep dark, 0.5 = vivid primary, 1.0 = light pastel
        let sat: Double
        let bri: Double
        if t < 0.45 {
            let k = t / 0.45
            sat = 0.92 + 0.08 * (1.0 - k)
            bri = 0.24 + 0.72 * k
        } else {
            let k = (t - 0.45) / 0.55
            sat = max(0.14, 0.96 - 0.78 * k)
            bri = 0.96 + 0.04 * k
        }
        let ui = UIColor(hue: CGFloat(h), saturation: CGFloat(sat), brightness: CGFloat(bri), alpha: 1.0)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        return ColorRGBA(r: Double(r), g: Double(g), b: Double(b), a: 1.0)
    }

    private func syncFromSelectedRGBA() {
        let ui = UIColor(rgba: selectedRGBA)
        var h: CGFloat = 0, s: CGFloat = 0, br: CGFloat = 0, a: CGFloat = 1
        ui.getHue(&h, saturation: &s, brightness: &br, alpha: &a)
        hue = Double(h)
        saturation = Double(s)
        brightness = Double(br)
        alphaValue = max(0.10, selectedRGBA.a > 0.01 ? selectedRGBA.a : defaultAlpha)
        hexInput = String(format: "%02X%02X%02X", Int((selectedRGBA.r * 255).rounded()), Int((selectedRGBA.g * 255).rounded()), Int((selectedRGBA.b * 255).rounded()))
    }

    private func commitHSBToSelected() {
        let ui = UIColor(hue: CGFloat(hue), saturation: CGFloat(saturation), brightness: CGFloat(brightness), alpha: CGFloat(alphaValue))
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        let rgba = ColorRGBA(r: Double(r), g: Double(g), b: Double(b), a: alphaValue)
        selectedRGBA = rgba
        hexInput = String(format: "%02X%02X%02X", Int((rgba.r * 255).rounded()), Int((rgba.g * 255).rounded()), Int((rgba.b * 255).rounded()))
        onPickedCustomColor(Color(rgba: rgba))
    }

    private func applyRGBAChange(_ rgba: ColorRGBA, keepHexText: Bool = false) {
        let clamped = ColorRGBA(r: rgba.r, g: rgba.g, b: rgba.b, a: alphaValue)
        selectedRGBA = clamped
        let ui = UIColor(rgba: clamped)
        var h: CGFloat = 0, s: CGFloat = 0, br: CGFloat = 0, a: CGFloat = 1
        ui.getHue(&h, saturation: &s, brightness: &br, alpha: &a)
        hue = Double(h)
        saturation = Double(s)
        brightness = Double(br)
        if !keepHexText {
            hexInput = String(format: "%02X%02X%02X", Int((clamped.r * 255).rounded()), Int((clamped.g * 255).rounded()), Int((clamped.b * 255).rounded()))
        }
        onPickedCustomColor(Color(rgba: clamped))
    }

    private func colorApproxEqual(_ a: ColorRGBA, _ b: ColorRGBA) -> Bool {
        abs(a.r - b.r) < 0.04 && abs(a.g - b.g) < 0.04 && abs(a.b - b.b) < 0.04
    }
}
