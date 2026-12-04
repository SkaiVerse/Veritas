import SwiftUI
import UIKit
import DocumentModel
import InkEngineMath

public struct ToolbarToolStyleState {
    public var penStyle: InkToolKind = .fountain
    public var penColor: ColorRGBA = .white
    public var penWidth: Double = 3.1875
    public var pencilColor: ColorRGBA = ColorRGBA(hex: "#E5E7EC")
    public var pencilWidth: Double = 3.984375
    public var highlighterColor: ColorRGBA = .highlighterYellow
    public var highlighterWidth: Double = 15.9375
    public var dashPattern: InkDashPattern = .solid
    public var calligraphyAngleDegrees: Double = 45.0

    // Shapes
    public var activeShapeKind: GeometricShapeKind = .rectangle
    public var shapeHasStroke: Bool = true
    public var shapeStrokeWidth: Double = 3.1875
    public var shapeFillColor: ColorRGBA? = nil
    public var shapeFilled: Bool {
        get { shapeFillColor != nil }
        set { shapeFillColor = newValue ? penColor : nil }
    }

    // Lasso
    public var lassoBoxMode: Bool = false

    // Tape
    public var tapeColor: ColorRGBA = ColorRGBA(hex: "#F6C33D")
    public var tapeThickness: Double = 24.0
    public var tapePattern: TapePatternStyle = .diagonalStripes

    // Pointer
    public var pointerColor: ColorRGBA = .notabilityRed
    public var pointerWidth: Double = 5.0
    public var pointerHasTail: Bool = true

    public var quickPenColors: [ColorRGBA] = [
        .white,
        .notabilityBlue,
        .notabilityRed,
        .notabilityGreen
    ]

    public var quickHighlighterColors: [ColorRGBA] = [
        ColorRGBA(hex: "#FFFF00", alpha: 0.42),
        ColorRGBA(hex: "#00FFFF", alpha: 0.42),
        ColorRGBA(hex: "#60BA46", alpha: 0.42),
        ColorRGBA(hex: "#FF6FB5", alpha: 0.42)
    ]

    public var quickTapeColors: [ColorRGBA] = [
        ColorRGBA(hex: "#F6C33D"),
        ColorRGBA(hex: "#8E63F4"),
        ColorRGBA(hex: "#3DBCC8"),
        ColorRGBA(hex: "#F39C12"),
        ColorRGBA(hex: "#414754"),
        ColorRGBA(hex: "#FF6FB5")
    ]

    public var quickPointerColors: [ColorRGBA] = [
        .notabilityRed,
        ColorRGBA(hex: "#F5A623"),
        .notabilityGreen,
        .notabilityBlue
    ]

    public static let palette24Hex: [String] = [
        "#FFD60A", "#FF9F0A", "#FF375F", "#FF2D55", "#AF52DE", "#5E5CE6", "#006FFF", "#32ADE6",
        "#64D2FF", "#30D158", "#60BA46", "#A2845E", "#FFFFFF", "#D1D1D6", "#8E8E93", "#48484A",
        "#2C2C2E", "#000000", "#8B572A", "#D0021B", "#7ED321", "#417505", "#9013FE", "#009688"
    ]

    public init() {}
}

/// Dual-tier floating pill toolbar matching Notability 16.15 (`Tools.mp4` + `Tape tool in Veritas and Notability.mp4`),
/// supporting 4-edge docking (Top/Bottom/Left/Right) with automatic horizontal/vertical orientation flip.
public struct FloatingToolbarView: View {
    @Binding public var activeTool: ActiveEditorTool
    @Binding public var isRulerVisible: Bool
    @Binding public var eraserMode: EraserMode
    @Binding public var eraserRadius: Double
    @Binding public var styleState: ToolbarToolStyleState
    @Binding public var calibrationPreset: InkCalibrationPreset
    @Binding public var dockEdge: ToolbarDockEdge

    public let palette: VeritasThemePalette
    public let containerSize: CGSize
    public let isRecordingAudio: Bool
    public let onTogglePageManager: () -> Void
    public let onInsertAction: () -> Void
    public let onToggleAudioRecording: () -> Void
    public let onOpenEditorSettings: () -> Void
    public let onOpenCalibrationHUD: () -> Void
    public let onColorPickCustom: (Color) -> Void

    @State private var showSecondaryTools = false
    @State private var showPenPopover = false
    @State private var showStyleStabilizationPopover = false
    @State private var showAllWidths = false
    @State private var showShapeStrokePopover = false
    @State private var showShapeFillPopover = false
    @State private var showTapePatternPopover = false
    @State private var customColor: Color = .blue
    @State private var tapeCustomColor: Color = .yellow
    @State private var dockDragTranslation: CGSize = .zero

    public init(
        activeTool: Binding<ActiveEditorTool>,
        isRulerVisible: Binding<Bool>,
        eraserMode: Binding<EraserMode>,
        eraserRadius: Binding<Double>,
        styleState: Binding<ToolbarToolStyleState>,
        calibrationPreset: Binding<InkCalibrationPreset>,
        dockEdge: Binding<ToolbarDockEdge>,
        palette: VeritasThemePalette,
        containerSize: CGSize = CGSize(width: 1024, height: 768),
        isRecordingAudio: Bool,
        onTogglePageManager: @escaping () -> Void,
        onInsertAction: @escaping () -> Void,
        onToggleAudioRecording: @escaping () -> Void,
        onOpenEditorSettings: @escaping () -> Void,
        onOpenCalibrationHUD: @escaping () -> Void,
        onColorPickCustom: @escaping (Color) -> Void
    ) {
        self._activeTool = activeTool
        self._isRulerVisible = isRulerVisible
        self._eraserMode = eraserMode
        self._eraserRadius = eraserRadius
        self._styleState = styleState
        self._calibrationPreset = calibrationPreset
        self._dockEdge = dockEdge
        self.palette = palette
        self.containerSize = containerSize
        self.isRecordingAudio = isRecordingAudio
        self.onTogglePageManager = onTogglePageManager
        self.onInsertAction = onInsertAction
        self.onToggleAudioRecording = onToggleAudioRecording
        self.onOpenEditorSettings = onOpenEditorSettings
        self.onOpenCalibrationHUD = onOpenCalibrationHUD
        self.onColorPickCustom = onColorPickCustom
    }

    private var isVerticalDock: Bool {
        dockEdge == .left || dockEdge == .right
    }

    public var body: some View {
        Group {
            if isVerticalDock {
                HStack(spacing: 0) {
                    if dockEdge == .right && hasSubTray {
                        contextSubTray
                        Divider().frame(width: 1).overlay(palette.pillBorder)
                    }
                    primaryToolsContainer
                    if dockEdge == .left && hasSubTray {
                        Divider().frame(width: 1).overlay(palette.pillBorder)
                        contextSubTray
                    }
                }
            } else {
                VStack(spacing: 0) {
                    if dockEdge == .bottom && hasSubTray {
                        contextSubTray
                        Divider().overlay(palette.pillBorder)
                    }
                    primaryToolsContainer
                    if dockEdge == .top && hasSubTray {
                        Divider().overlay(palette.pillBorder)
                        contextSubTray
                    }
                }
            }
        }
        .background(palette.pillBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(palette.pillBorder, lineWidth: 1)
        )
        .shadow(color: .black.opacity(palette.isDark ? 0.42 : 0.12), radius: 10, y: 4)
        .offset(dockDragTranslation)
    }

    @ViewBuilder
    private var primaryToolsContainer: some View {
        if isVerticalDock {
            VStack(spacing: 2) {
                dragDockGrip(vertical: false)
                primaryToolButtons
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 6)
        } else {
            HStack(spacing: 3) {
                dragDockGrip(vertical: true)
                primaryToolButtons
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
        }
    }

    private func dragDockGrip(vertical: Bool) -> some View {
        Capsule()
            .fill(palette.secondaryText.opacity(0.42))
            .frame(width: vertical ? 4 : 20, height: vertical ? 18 : 4)
            .padding(4)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(coordinateSpace: .global)
                    .onChanged { value in
                        dockDragTranslation = value.translation
                    }
                    .onEnded { value in
                        let loc = value.location
                        let w = max(containerSize.width, 320)
                        let h = max(containerSize.height, 320)
                        let dLeft = loc.x
                        let dRight = w - loc.x
                        let dTop = loc.y
                        let dBottom = h - loc.y
                        let minD = min(min(dLeft, dRight), min(dTop, dBottom))
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                            dockDragTranslation = .zero
                            if minD == dLeft { dockEdge = .left }
                            else if minD == dRight { dockEdge = .right }
                            else if minD == dBottom { dockEdge = .bottom }
                            else { dockEdge = .top }
                        }
                    }
            )
            .help("Drag to dock toolbar to Top, Left, Right, or Bottom edge")
    }

    @ViewBuilder
    private var primaryToolButtons: some View {
        if !showSecondaryTools {
            toolButton(.pen, icon: .pen, underline: Color(rgba: displaySwatchColor(styleState.penColor)), isActive: isPenActive) {
                if isPenActive {
                    showPenPopover.toggle()
                } else {
                    activeTool = styleState.penStyle == .fountain ? .fountain : (styleState.penStyle == .calligraphy ? .calligraphy : .pen)
                }
            }
            .popover(isPresented: $showPenPopover) {
                penAdvancedPopover
            }

            toolButton(.pencil, icon: .pencil, underline: Color(rgba: displaySwatchColor(styleState.pencilColor)), isActive: activeTool == .pencil) {
                activeTool = .pencil
            }

            toolButton(.highlighter, icon: .highlighter, underline: Color(rgba: styleState.highlighterColor), isActive: activeTool == .highlighter) {
                activeTool = .highlighter
            }

            toolButton(.eraser, icon: .eraser, underline: Color.pink, isActive: activeTool == .eraser) {
                activeTool = .eraser
            }

            toolButton(.lasso, icon: .lasso, underline: palette.accentBlue, isActive: activeTool == .lasso) {
                activeTool = .lasso
            }

            toolButton(.shapes, icon: .shapes, underline: palette.accentBlue, isActive: activeTool == .shapes) {
                activeTool = .shapes
            }

            actionButton(icon: .pageManager, isActive: false) {
                onTogglePageManager()
            }

            toolButton(.textBox, icon: .textBox, underline: palette.accentBlue, isActive: activeTool == .textBox) {
                activeTool = .textBox
            }

            actionButton(icon: .insertMedia, isActive: false) {
                onInsertAction()
            }

            toolButton(.ruler, icon: .ruler, underline: palette.accentBlue, isActive: isRulerVisible) {
                withAnimation(.easeInOut(duration: 0.16)) {
                    isRulerVisible.toggle()
                }
            }

            if isVerticalDock {
                Divider().frame(width: 20).overlay(palette.pillBorder).padding(.vertical, 2)
            } else {
                Rectangle().fill(palette.pillBorder).frame(width: 1, height: 20).padding(.horizontal, 2)
            }

            toolButton(.pointer, icon: .pointer, underline: Color(rgba: styleState.pointerColor), isActive: activeTool == .pointer) {
                activeTool = .pointer
            }

            toolButton(.tape, icon: .tape, underline: Color(rgba: styleState.tapeColor), isActive: activeTool == .tape) {
                activeTool = .tape
            }

            Button {
                withAnimation(.spring(response: 0.25)) {
                    showSecondaryTools = true
                }
            } label: {
                Image(systemName: isVerticalDock ? "chevron.down" : "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.pillIcon)
                    .frame(width: 28, height: 32)
            }
        } else {
            toolButton(.pointer, icon: .pointer, underline: Color(rgba: styleState.pointerColor), isActive: activeTool == .pointer) {
                activeTool = .pointer
            }
            toolButton(.tape, icon: .tape, underline: Color(rgba: styleState.tapeColor), isActive: activeTool == .tape) {
                activeTool = .tape
            }
            toolButton(.pan, icon: .panHand, underline: palette.accentBlue, isActive: activeTool == .pan) {
                activeTool = .pan
            }
            actionButton(icon: .audioMic, isActive: isRecordingAudio, tintOverride: isRecordingAudio ? .red : nil) {
                onToggleAudioRecording()
            }
            actionButton(icon: .settingsGear, isActive: false) {
                onOpenCalibrationHUD()
            }

            Menu {
                Button("Dock Top") { dockEdge = .top }
                Button("Dock Bottom") { dockEdge = .bottom }
                Button("Dock Left") { dockEdge = .left }
                Button("Dock Right") { dockEdge = .right }
                Divider()
                Button("Ink Calibration HUD") { onOpenCalibrationHUD() }
                Button("Editor Settings") { onOpenEditorSettings() }
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(palette.pillIcon)
                    .frame(width: 30, height: 32)
            }

            Button {
                withAnimation(.spring(response: 0.25)) {
                    showSecondaryTools = false
                }
            } label: {
                Image(systemName: isVerticalDock ? "chevron.up" : "chevron.left")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.pillIcon)
                    .frame(width: 28, height: 32)
            }
        }
    }

    private var hasSubTray: Bool {
        switch activeTool {
        case .pen, .fountain, .calligraphy, .pencil, .highlighter, .eraser, .shapes, .lasso, .tape, .pointer:
            return true
        default:
            return false
        }
    }

    @ViewBuilder
    private var contextSubTray: some View {
        switch activeTool {
        case .pen, .fountain, .calligraphy:
            inkSubTray(
                colors: styleState.quickPenColors,
                selectedColor: $styleState.penColor,
                selectedWidth: $styleState.penWidth,
                sizes: InkCalibrationPreset.quickPenSizes,
                showStyleSelector: true
            )
        case .pencil:
            inkSubTray(
                colors: styleState.quickPenColors,
                selectedColor: $styleState.pencilColor,
                selectedWidth: $styleState.pencilWidth,
                sizes: InkCalibrationPreset.quickPenSizes,
                showStyleSelector: true
            )
        case .highlighter:
            inkSubTray(
                colors: styleState.quickHighlighterColors,
                selectedColor: $styleState.highlighterColor,
                selectedWidth: $styleState.highlighterWidth,
                sizes: InkCalibrationPreset.quickHighlighterSizes,
                showStyleSelector: true
            )
        case .eraser:
            eraserSubTray
        case .lasso:
            lassoSubTray
        case .shapes:
            shapesSubTray
        case .tape:
            tapeSubTray
        case .pointer:
            pointerSubTray
        default:
            EmptyView()
        }
    }

    private func adaptiveStack<Content: View>(spacing: CGFloat = 8, @ViewBuilder content: () -> Content) -> some View {
        Group {
            if isVerticalDock {
                VStack(spacing: max(5, spacing - 2)) { content() }
                    .padding(.horizontal, 5)
                    .padding(.vertical, 6)
            } else {
                HStack(spacing: spacing) { content() }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
            }
        }
    }

    private func inkSubTray(
        colors: [ColorRGBA],
        selectedColor: Binding<ColorRGBA>,
        selectedWidth: Binding<Double>,
        sizes: [Double],
        showStyleSelector: Bool
    ) -> some View {
        adaptiveStack(spacing: 8) {
            Group {
                ForEach(colors, id: \.self) { c in
                    let isSelected = colorsMatch(c, selectedColor.wrappedValue)
                    let display = displaySwatchColor(c)
                    Button {
                        selectedColor.wrappedValue = c
                    } label: {
                        Circle()
                            .fill(Color(rgba: display))
                            .frame(width: 18, height: 18)
                            .overlay(
                                Circle()
                                    .stroke(isSelected ? palette.accentBlue : palette.pillBorder, lineWidth: isSelected ? 2 : 1)
                                    .padding(-2.5)
                            )
                    }
                    .buttonStyle(.plain)
                }

                ColorPicker("", selection: $customColor, supportsOpacity: false)
                    .labelsHidden()
                    .frame(width: 20, height: 20)
                    .onChange(of: customColor) { _, newColor in
                        let resolved = UIColor(newColor)
                        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
                        resolved.getRed(&r, green: &g, blue: &b, alpha: &a)
                        selectedColor.wrappedValue = ColorRGBA(r: Double(r), g: Double(g), b: Double(b), a: activeTool == .highlighter ? 0.42 : 1.0)
                        onColorPickCustom(newColor)
                    }
            }

            if isVerticalDock {
                Divider().frame(width: 20).overlay(palette.pillBorder)
            } else {
                Divider().frame(height: 20).overlay(palette.pillBorder)
            }

            // 3 Quick Nib Size Dots + tap selected dot for 12-dot Notability size strip (`Tools.mp4` 1:32)
            ForEach(Array(sizes.enumerated()), id: \.offset) { idx, w in
                let isSelected = abs(selectedWidth.wrappedValue - w) < 0.25
                let dotDiameter = CGFloat(6 + idx * 4)
                Button {
                    if isSelected {
                        showAllWidths.toggle()
                    } else {
                        selectedWidth.wrappedValue = w
                    }
                } label: {
                    Circle()
                        .fill(palette.pillIcon)
                        .frame(width: dotDiameter, height: dotDiameter)
                        .frame(width: 24, height: 24)
                        .background(Circle().stroke(isSelected ? palette.accentBlue : Color.clear, lineWidth: 2))
                }
                .buttonStyle(.plain)
                .popover(isPresented: Binding(
                    get: { showAllWidths && isSelected },
                    set: { if !$0 { showAllWidths = false } }
                )) {
                    twelveDotWidthStripPopover(selectedWidth: selectedWidth)
                }
            }

            if showStyleSelector {
                if isVerticalDock {
                    Divider().frame(width: 20).overlay(palette.pillBorder)
                } else {
                    Divider().frame(height: 20).overlay(palette.pillBorder)
                }

                Button {
                    showStyleStabilizationPopover.toggle()
                } label: {
                    Image(systemName: "scribble.variable")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(palette.pillIcon)
                        .frame(width: 28, height: 24)
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showStyleStabilizationPopover) {
                    styleAndStabilizationPopover
                }
            }
        }
    }

    private var eraserSubTray: some View {
        adaptiveStack(spacing: 10) {
            ForEach([8.0, 14.0, 24.0], id: \.self) { radius in
                let isSelected = abs(eraserRadius - radius) < 1.0
                let dotDiameter = CGFloat(radius * 0.75)
                Button {
                    eraserRadius = radius
                } label: {
                    Circle()
                        .fill(palette.pillIcon)
                        .frame(width: dotDiameter, height: dotDiameter)
                        .frame(width: 24, height: 24)
                        .background(Circle().stroke(isSelected ? palette.accentBlue : Color.clear, lineWidth: 2))
                }
                .buttonStyle(.plain)
            }

            if isVerticalDock {
                Divider().frame(width: 20).overlay(palette.pillBorder)
            } else {
                Divider().frame(height: 20).overlay(palette.pillBorder)
            }

            Button {
                eraserMode = .whole
            } label: {
                Label(isVerticalDock ? "" : "Whole", systemImage: "scribble")
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, isVerticalDock ? 8 : 12)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(eraserMode == .whole ? palette.accentBlue.opacity(0.22) : palette.cardBackground))
                    .overlay(Capsule().stroke(eraserMode == .whole ? palette.accentBlue : palette.pillBorder, lineWidth: 1))
            }
            .buttonStyle(.plain)

            Button {
                eraserMode = .partial
            } label: {
                Label(isVerticalDock ? "" : "Partial", systemImage: "line.diagonal")
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, isVerticalDock ? 8 : 12)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(eraserMode == .partial ? palette.accentBlue.opacity(0.22) : palette.cardBackground))
                    .overlay(Capsule().stroke(eraserMode == .partial ? palette.accentBlue : palette.pillBorder, lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(palette.pillIcon)
    }

    private var lassoSubTray: some View {
        adaptiveStack(spacing: 8) {
            Button {
                styleState.lassoBoxMode = false
            } label: {
                Label(isVerticalDock ? "" : "Freeform", systemImage: "lasso")
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, isVerticalDock ? 8 : 12)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(!styleState.lassoBoxMode ? palette.accentBlue.opacity(0.22) : palette.cardBackground))
                    .overlay(Capsule().stroke(!styleState.lassoBoxMode ? palette.accentBlue : palette.pillBorder, lineWidth: 1))
            }
            .buttonStyle(.plain)

            Button {
                styleState.lassoBoxMode = true
            } label: {
                Label(isVerticalDock ? "" : "Box", systemImage: "rectangle.dashed")
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, isVerticalDock ? 8 : 12)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(styleState.lassoBoxMode ? palette.accentBlue.opacity(0.22) : palette.cardBackground))
                    .overlay(Capsule().stroke(styleState.lassoBoxMode ? palette.accentBlue : palette.pillBorder, lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(palette.pillIcon)
    }

    private var shapesSubTray: some View {
        adaptiveStack(spacing: 8) {
            ForEach(GeometricShapeKind.allCases, id: \.self) { kind in
                let symbol: String = {
                    switch kind {
                    case .connector: return "arrow.up.right"
                    case .rectangle: return "square"
                    case .circle: return "circle"
                    case .triangle: return "triangle"
                    case .star: return "star"
                    case .diamond: return "diamond"
                    case .hexagon: return "hexagon"
                    }
                }()
                Button {
                    styleState.activeShapeKind = kind
                } label: {
                    Image(systemName: symbol)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(palette.pillIcon)
                        .frame(width: 28, height: 28)
                        .background(RoundedRectangle(cornerRadius: 6).fill(styleState.activeShapeKind == kind ? palette.accentBlue.opacity(0.25) : Color.clear))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(styleState.activeShapeKind == kind ? palette.accentBlue : Color.clear, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }

            if isVerticalDock {
                Divider().frame(width: 20).overlay(palette.pillBorder)
            } else {
                Divider().frame(height: 20).overlay(palette.pillBorder)
            }

            // Fill Color button (24-color palette + No Fill, Tools.mp4 1:21)
            Button {
                showShapeFillPopover.toggle()
            } label: {
                Circle()
                    .fill(styleState.shapeFillColor.map { Color(rgba: $0) } ?? Color.clear)
                    .frame(width: 20, height: 20)
                    .overlay(
                        Circle()
                            .stroke(styleState.shapeFillColor != nil ? palette.accentBlue : palette.pillIcon, lineWidth: 1.8)
                    )
                    .overlay(
                        Group {
                            if styleState.shapeFillColor == nil {
                                Rectangle()
                                    .fill(Color.red)
                                    .frame(width: 18, height: 1.6)
                                    .rotationEffect(.degrees(-45))
                            }
                        }
                    )
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showShapeFillPopover) {
                shapeFillPopover
            }

            // Stroke Color/Width/Style button (Tools.mp4 1:17)
            Button {
                showShapeStrokePopover.toggle()
            } label: {
                Circle()
                    .stroke(styleState.shapeHasStroke ? Color(rgba: displaySwatchColor(styleState.penColor)) : Color.red, lineWidth: 2.5)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showShapeStrokePopover) {
                shapeStrokePopover
            }
        }
    }

    private var tapeSubTray: some View {
        adaptiveStack(spacing: 8) {
            ForEach(styleState.quickTapeColors, id: \.self) { c in
                let isSelected = colorsMatch(c, styleState.tapeColor)
                Button {
                    styleState.tapeColor = c
                } label: {
                    Circle()
                        .fill(Color(rgba: c))
                        .frame(width: 18, height: 18)
                        .overlay(
                            Circle()
                                .stroke(isSelected ? palette.accentBlue : palette.pillBorder, lineWidth: isSelected ? 2 : 1)
                                .padding(-2.5)
                        )
                }
                .buttonStyle(.plain)
            }

            ColorPicker("", selection: $tapeCustomColor, supportsOpacity: false)
                .labelsHidden()
                .frame(width: 20, height: 20)
                .onChange(of: tapeCustomColor) { _, picked in
                    let ui = UIColor(picked)
                    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
                    ui.getRed(&r, green: &g, blue: &b, alpha: &a)
                    styleState.tapeColor = ColorRGBA(r: Double(r), g: Double(g), b: Double(b), a: 1.0)
                }

            // Tape pattern selector matching Tape tool video (0:19)
            Button {
                showTapePatternPopover.toggle()
            } label: {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color(rgba: styleState.tapeColor).opacity(0.42))
                    .frame(width: 24, height: 18)
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(palette.accentBlue, lineWidth: 1.3))
                    .overlay(Image(systemName: "line.3.horizontal").font(.system(size: 9)).foregroundStyle(palette.pillIcon))
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showTapePatternPopover) {
                tapePatternPopover
            }

            if isVerticalDock {
                Divider().frame(width: 18).overlay(palette.pillBorder)
            } else {
                Divider().frame(height: 18).overlay(palette.pillBorder)
            }

            ForEach([14.0, 24.0, 36.0], id: \.self) { thick in
                let isSelected = abs(styleState.tapeThickness - thick) < 2.0
                Button {
                    styleState.tapeThickness = thick
                } label: {
                    Circle()
                        .fill(palette.pillIcon)
                        .frame(width: CGFloat(thick * 0.38), height: CGFloat(thick * 0.38))
                        .frame(width: 20, height: 20)
                        .background(Circle().stroke(isSelected ? palette.accentBlue : Color.clear, lineWidth: 1.8))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var pointerSubTray: some View {
        adaptiveStack(spacing: 10) {
            ForEach(styleState.quickPointerColors, id: \.self) { c in
                let isSelected = colorsMatch(c, styleState.pointerColor)
                Button {
                    styleState.pointerColor = c
                } label: {
                    Circle()
                        .fill(Color(rgba: c))
                        .frame(width: 22, height: 22)
                        .overlay(
                            Circle()
                                .stroke(isSelected ? palette.accentBlue : palette.pillBorder, lineWidth: isSelected ? 2.5 : 1)
                                .padding(-3)
                        )
                }
                .buttonStyle(.plain)
            }

            if isVerticalDock {
                Divider().frame(width: 20).overlay(palette.pillBorder)
            } else {
                Divider().frame(height: 20).overlay(palette.pillBorder)
            }

            Button {
                styleState.pointerHasTail = true
            } label: {
                Label(isVerticalDock ? "" : "Tail", systemImage: "scribble")
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, isVerticalDock ? 8 : 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(styleState.pointerHasTail ? palette.accentBlue.opacity(0.22) : palette.cardBackground))
                    .overlay(Capsule().stroke(styleState.pointerHasTail ? palette.accentBlue : palette.pillBorder, lineWidth: 1))
            }
            .buttonStyle(.plain)

            Button {
                styleState.pointerHasTail = false
            } label: {
                Label(isVerticalDock ? "" : "No Tail", systemImage: "smallcircle.filled.circle")
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, isVerticalDock ? 8 : 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(!styleState.pointerHasTail ? palette.accentBlue.opacity(0.22) : palette.cardBackground))
                    .overlay(Capsule().stroke(!styleState.pointerHasTail ? palette.accentBlue : palette.pillBorder, lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(palette.pillIcon)
    }

    // MARK: - Popovers Matching Tools.mp4 & Tape Video

    private var styleAndStabilizationPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Style")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                dashStyleChip(.solid, title: "Solid")
                dashStyleChip(.dashed, title: "Dashed")
                dashStyleChip(.dotted, title: "Dotted")
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Stabilization")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Int(calibrationPreset.stabilizationStrength * 100))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 8) {
                    Text("Low").font(.caption2).foregroundStyle(.secondary)
                    Slider(value: $calibrationPreset.stabilizationStrength, in: 0.0...1.0)
                    Text("High").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .frame(width: 265)
    }

    private func dashStyleChip(_ pattern: InkDashPattern, title: String) -> some View {
        let active = styleState.dashPattern == pattern
        return Button {
            styleState.dashPattern = pattern
        } label: {
            Text(title)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule().fill(active ? Color.blue.opacity(0.2) : Color.secondary.opacity(0.12)))
                .overlay(Capsule().stroke(active ? Color.blue : Color.clear, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
    }

    private var penAdvancedPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Pen Physics & Calibration")
                .font(.headline)

            Picker("Nib Style", selection: $styleState.penStyle) {
                Text("Ballpoint").tag(InkToolKind.pen)
                Text("Fountain").tag(InkToolKind.fountain)
                Text("Calligraphy").tag(InkToolKind.calligraphy)
            }
            .pickerStyle(.segmented)
            .onChange(of: styleState.penStyle) { _, newKind in
                switch newKind {
                case .pen: activeTool = .pen
                case .fountain: activeTool = .fountain
                case .calligraphy: activeTool = .calligraphy
                default: break
                }
            }

            if styleState.penStyle == .calligraphy {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Calligraphy Nib Angle")
                        Spacer()
                        Text("\(Int(styleState.calligraphyAngleDegrees))°").monospacedDigit()
                    }
                    .font(.caption)
                    Slider(value: $styleState.calligraphyAngleDegrees, in: 0...90)
                }
            }

            Button("Open Ink Calibration HUD") {
                showPenPopover = false
                onOpenCalibrationHUD()
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(16)
        .frame(width: 280)
    }

    private func twelveDotWidthStripPopover(selectedWidth: Binding<Double>) -> some View {
        HStack(spacing: 8) {
            ForEach(Array(InkCalibrationPreset.notabilityPenWidths.enumerated()), id: \.offset) { idx, w in
                let isSelected = abs(selectedWidth.wrappedValue - w) < 0.20
                let dotDiameter = CGFloat(3.5 + Double(idx) * 1.65)
                Button {
                    selectedWidth.wrappedValue = w
                    showAllWidths = false
                } label: {
                    Circle()
                        .fill(Color.primary)
                        .frame(width: dotDiameter, height: dotDiameter)
                        .frame(width: 24, height: 24)
                        .background(Circle().stroke(isSelected ? Color.blue : Color.clear, lineWidth: 2))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var shapeStrokePopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Width")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Slider(value: $styleState.shapeStrokeWidth, in: 1.0...18.0)
            }

            HStack(spacing: 8) {
                dashStyleChip(.solid, title: "Solid")
                dashStyleChip(.dashed, title: "Dashed")
                dashStyleChip(.dotted, title: "Dotted")
            }

            LazyVGrid(columns: Array(repeating: GridItem(.fixed(26), spacing: 8), count: 6), spacing: 8) {
                ForEach(ToolbarToolStyleState.palette24Hex, id: \.self) { hex in
                    let col = ColorRGBA(hex: hex)
                    Button {
                        styleState.shapeHasStroke = true
                        styleState.penColor = col
                    } label: {
                        Circle()
                            .fill(Color(rgba: col))
                            .frame(width: 22, height: 22)
                            .overlay(Circle().stroke(Color.primary.opacity(0.25), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }

            Button {
                styleState.shapeHasStroke = false
                showShapeStrokePopover = false
            } label: {
                Text("No stroke")
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.15)))
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .frame(width: 240)
    }

    private var shapeFillPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Colors")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            LazyVGrid(columns: Array(repeating: GridItem(.fixed(26), spacing: 8), count: 6), spacing: 8) {
                ForEach(ToolbarToolStyleState.palette24Hex, id: \.self) { hex in
                    let col = ColorRGBA(hex: hex)
                    Button {
                        styleState.shapeFillColor = col
                        showShapeFillPopover = false
                    } label: {
                        Circle()
                            .fill(Color(rgba: col))
                            .frame(width: 22, height: 22)
                            .overlay(Circle().stroke(Color.primary.opacity(0.25), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }

            Button {
                styleState.shapeFillColor = nil
                showShapeFillPopover = false
            } label: {
                Text("No fill")
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.15)))
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .frame(width: 240)
    }

    private var tapePatternPopover: some View {
        VStack(spacing: 8) {
            ForEach(TapePatternStyle.allCases, id: \.self) { pat in
                let isSelected = styleState.tapePattern == pat
                Button {
                    styleState.tapePattern = pat
                    showTapePatternPopover = false
                } label: {
                    Canvas { ctx, size in
                        let rect = CGRect(origin: .zero, size: size)
                        ctx.fill(Path(roundedRect: rect, cornerRadius: 8), with: .color(Color(rgba: styleState.tapeColor).opacity(0.85)))
                        switch pat {
                        case .solid:
                            break
                        case .diagonalStripes:
                            var p = Path()
                            var x: CGFloat = -size.height
                            while x < size.width + size.height {
                                p.move(to: CGPoint(x: x, y: size.height))
                                p.addLine(to: CGPoint(x: x + size.height, y: 0))
                                x += 8
                            }
                            ctx.stroke(p, with: .color(.white.opacity(0.35)), lineWidth: 2.5)
                        case .checkerboard:
                            let s: CGFloat = 6
                            var x: CGFloat = 0
                            while x < size.width {
                                var y: CGFloat = 0
                                while y < size.height {
                                    if (Int(x / s) + Int(y / s)) % 2 == 0 {
                                        ctx.fill(Path(CGRect(x: x, y: y, width: s, height: s)), with: .color(.black.opacity(0.22)))
                                    }
                                    y += s
                                }
                                x += s
                            }
                        case .dots:
                            var x: CGFloat = 4
                            while x < size.width {
                                var y: CGFloat = 4
                                while y < size.height {
                                    ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 3, height: 3)), with: .color(.white.opacity(0.4)))
                                    y += 8
                                }
                                x += 8
                            }
                        case .crosshatch:
                            var p = Path()
                            var x: CGFloat = 0
                            while x < size.width {
                                p.move(to: CGPoint(x: x, y: 0))
                                p.addLine(to: CGPoint(x: x, y: size.height))
                                x += 8
                            }
                            ctx.stroke(p, with: .color(.white.opacity(0.32)), lineWidth: 1.5)
                        }
                    }
                    .frame(width: 72, height: 26)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(isSelected ? Color.blue : Color.primary.opacity(0.2), lineWidth: isSelected ? 2 : 1))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(10)
    }

    private var isPenActive: Bool {
        activeTool == .pen || activeTool == .fountain || activeTool == .calligraphy
    }

    private func displaySwatchColor(_ color: ColorRGBA) -> ColorRGBA {
        if !palette.isDark && color == .white { return .black }
        return color
    }

    private func colorsMatch(_ a: ColorRGBA, _ b: ColorRGBA) -> Bool {
        abs(a.r - b.r) < 0.04 && abs(a.g - b.g) < 0.04 && abs(a.b - b.b) < 0.04
    }

    private func toolButton(
        _ tool: ActiveEditorTool,
        icon: ToolbarVectorIcon,
        underline: Color,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 1.5) {
                icon
                    .foregroundStyle(palette.pillIcon)
                    .frame(width: 28, height: 23)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(isActive ? underline : Color.clear)
                    .frame(width: 17, height: 2.2)
            }
        }
        .buttonStyle(.plain)
    }

    private func actionButton(icon: ToolbarVectorIcon, isActive: Bool, tintOverride: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 1.5) {
                icon
                    .foregroundStyle(tintOverride ?? palette.pillIcon)
                    .frame(width: 28, height: 23)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(isActive ? (tintOverride ?? palette.accentBlue) : Color.clear)
                    .frame(width: 17, height: 2.2)
            }
        }
        .buttonStyle(.plain)
    }
}
