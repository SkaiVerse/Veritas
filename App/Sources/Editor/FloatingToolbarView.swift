import SwiftUI
import UIKit
import DocumentModel
import InkEngineMath

public struct ToolbarToolStyleState {
    public var penStyle: InkToolKind = .fountain
    public var penColor: ColorRGBA = .black
    public var penWidth: Double = 3.1875
    public var pencilColor: ColorRGBA = ColorRGBA(hex: "#2C2F36")
    public var pencilWidth: Double = 2.390625
    public var highlighterColor: ColorRGBA = .highlighterYellow
    public var highlighterWidth: Double = 15.9375
    public var dashPattern: InkDashPattern = .solid
    public var penPressureSensitive: Bool = false
    public var pencilPressureSensitive: Bool = true
    public var calligraphyAngleDegrees: Double = 45.0

    // Shapes
    public var activeShapeKind: GeometricShapeKind = .rectangle
    public var shapeHasStroke: Bool = true
    public var shapeStrokeWidth: Double = 3.1875
    public var shapeFillOpacity: Double = 1.0
    public var shapeFillColor: ColorRGBA? = nil
    public var shapeFilled: Bool {
        get { shapeFillColor != nil }
        set {
            shapeFillColor = newValue
                ? ColorRGBA(r: penColor.r, g: penColor.g, b: penColor.b, a: shapeFillOpacity)
                : nil
        }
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
        .black,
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
    public let isDarkPaper: Bool
    public let contentMatchesTheme: Bool
    public let containerSize: CGSize
    public let isRecordingAudio: Bool
    public let onTogglePageManager: () -> Void
    public let onInsertAction: () -> Void
    public let onToggleAudioRecording: () -> Void
    public let onOpenEditorSettings: () -> Void
    public let onOpenCalibrationHUD: () -> Void
    public let onColorPickCustom: (Color) -> Void
    public let onClearAllTapes: () -> Void
    public let onDragDockStateChanged: ((ToolbarDockEdge?) -> Void)?

    @State private var showPenPopover = false
    @State private var showStyleStabilizationPopover = false
    @State private var showAllWidths = false
    @State private var showAllEraserWidths = false
    @State private var showAllTapeWidths = false
    @State private var showAllPointerWidths = false
    @State private var showShapeStrokePopover = false
    @State private var showShapeFillPopover = false
    @State private var showTapePatternPopover = false
    @State private var showInkColorPopover = false
    @State private var showTapeColorPopover = false
    @State private var customColor: Color = .blue
    @State private var tapeCustomColor: Color = .yellow
    @State private var shapeFillCustomColor: Color = .blue
    @State private var shapeStrokeCustomColor: Color = .black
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
        isDarkPaper: Bool = false,
        contentMatchesTheme: Bool = true,
        containerSize: CGSize = CGSize(width: 1024, height: 768),
        isRecordingAudio: Bool,
        onTogglePageManager: @escaping () -> Void,
        onInsertAction: @escaping () -> Void,
        onToggleAudioRecording: @escaping () -> Void,
        onOpenEditorSettings: @escaping () -> Void,
        onOpenCalibrationHUD: @escaping () -> Void,
        onColorPickCustom: @escaping (Color) -> Void,
        onClearAllTapes: @escaping () -> Void = {},
        onDragDockStateChanged: ((ToolbarDockEdge?) -> Void)? = nil
    ) {
        self._activeTool = activeTool
        self._isRulerVisible = isRulerVisible
        self._eraserMode = eraserMode
        self._eraserRadius = eraserRadius
        self._styleState = styleState
        self._calibrationPreset = calibrationPreset
        self._dockEdge = dockEdge
        self.palette = palette
        self.isDarkPaper = isDarkPaper
        self.contentMatchesTheme = contentMatchesTheme
        self.containerSize = containerSize
        self.isRecordingAudio = isRecordingAudio
        self.onTogglePageManager = onTogglePageManager
        self.onInsertAction = onInsertAction
        self.onToggleAudioRecording = onToggleAudioRecording
        self.onOpenEditorSettings = onOpenEditorSettings
        self.onOpenCalibrationHUD = onOpenCalibrationHUD
        self.onColorPickCustom = onColorPickCustom
        self.onClearAllTapes = onClearAllTapes
        self.onDragDockStateChanged = onDragDockStateChanged
    }

    private var isVerticalDock: Bool {
        dockEdge == .left || dockEdge == .right
    }

    private func nearestDockEdge(forGlobalPoint loc: CGPoint) -> ToolbarDockEdge {
        let w = max(containerSize.width, 320)
        let h = max(containerSize.height, 320)
        let dLeft = loc.x
        let dRight = w - loc.x
        let dTop = loc.y
        let dBottom = h - loc.y
        let minD = min(min(dLeft, dRight), min(dTop, dBottom))
        if minD == dLeft { return .left }
        if minD == dRight { return .right }
        if minD == dBottom { return .bottom }
        return .top
    }

    private var dockDragGesture: some Gesture {
        DragGesture(minimumDistance: 14, coordinateSpace: .global)
            .onChanged { value in
                dockDragTranslation = value.translation
                onDragDockStateChanged?(nearestDockEdge(forGlobalPoint: value.location))
            }
            .onEnded { value in
                let target = nearestDockEdge(forGlobalPoint: value.location)
                onDragDockStateChanged?(nil)
                withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                    dockDragTranslation = .zero
                    dockEdge = target
                }
            }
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
        .background(palette.pillBackground, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(palette.pillBorder, lineWidth: 1)
        )
        .shadow(color: .black.opacity(palette.isDark ? 0.42 : 0.12), radius: 10, y: 4)
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .gesture(dockDragGesture)
        .simultaneousGesture(
            DragGesture(minimumDistance: 20, coordinateSpace: .global)
                .onChanged { value in
                    let dx = abs(value.translation.width)
                    let dy = abs(value.translation.height)
                    // Pulling perpendicular out of the docked edge undocks cleanly from anywhere on the bar
                    let isPerp = isVerticalDock ? (dx > dy * 1.25) : (dy > dx * 1.25)
                    if isPerp {
                        dockDragTranslation = value.translation
                        onDragDockStateChanged?(nearestDockEdge(forGlobalPoint: value.location))
                    }
                }
                .onEnded { value in
                    let dx = abs(value.translation.width)
                    let dy = abs(value.translation.height)
                    let isPerp = isVerticalDock ? (dx > dy * 1.25) : (dy > dx * 1.25)
                    guard isPerp || dockDragTranslation != .zero else { return }
                    let target = nearestDockEdge(forGlobalPoint: value.location)
                    onDragDockStateChanged?(nil)
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                        dockDragTranslation = .zero
                        dockEdge = target
                    }
                }
        )
        .offset(dockDragTranslation)
    }

    @ViewBuilder
    private var primaryToolsContainer: some View {
        if isVerticalDock {
            VStack(spacing: 6) {
                dragDockGrip(vertical: false)
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 8) {
                        primaryToolButtons
                    }
                    .padding(.vertical, 4)
                }
                .frame(maxHeight: max(240, containerSize.height - 170))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
            .background(Color.white.opacity(0.001).contentShape(Rectangle()).gesture(dockDragGesture))
        } else {
            HStack(spacing: 6) {
                dragDockGrip(vertical: true)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        primaryToolButtons
                    }
                    .padding(.horizontal, 4)
                }
                .frame(maxWidth: max(320, min(690, containerSize.width - 180)))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.white.opacity(0.001).contentShape(Rectangle()).gesture(dockDragGesture))
        }
    }

    private func dragDockGrip(vertical: Bool) -> some View {
        Capsule()
            .fill(palette.secondaryText.opacity(0.55))
            .frame(width: vertical ? 4.5 : 26, height: vertical ? 24 : 4.5)
            .frame(width: vertical ? 26 : 44, height: vertical ? 40 : 24)
            .contentShape(Rectangle())
            .gesture(dockDragGesture)
            .help("Drag handle to dock Top, Bottom, Left, or Right")
    }

    @ViewBuilder
    private var primaryToolButtons: some View {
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
            Divider().frame(width: 22).overlay(palette.pillBorder).padding(.vertical, 2)
        } else {
            Rectangle().fill(palette.pillBorder).frame(width: 1, height: 22).padding(.horizontal, 2)
        }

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
            onOpenEditorSettings()
        }

        Menu {
            Button("Dock Top") { dockEdge = .top }
            Button("Dock Bottom") { dockEdge = .bottom }
            Button("Dock Left") { dockEdge = .left }
            Button("Dock Right") { dockEdge = .right }
            Divider()
            Button("App Settings") { onOpenEditorSettings() }
            Button("Ink Calibration HUD") { onOpenCalibrationHUD() }
        } label: {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(palette.pillIcon)
                .frame(width: 42, height: 40)
                .contentShape(Rectangle())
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

    private func adaptiveStack<Content: View>(spacing: CGFloat = 10, @ViewBuilder content: () -> Content) -> some View {
        Group {
            if isVerticalDock {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: max(8, spacing)) { content() }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 8)
                }
                .frame(maxHeight: max(200, containerSize.height - 200))
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: max(10, spacing)) { content() }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                }
                .frame(maxWidth: max(300, min(680, containerSize.width - 140)))
            }
        }
    }

    private func rainbowColorButton(
        activeColor: ColorRGBA,
        selection: Binding<Color>,
        isPresented: Binding<Bool>,
        alphaOverride: Double,
        onSelectRGBA: @escaping (ColorRGBA) -> Void,
        onPickCustom: @escaping (Color) -> Void
    ) -> some View {
        let isPresetColor: Bool = {
            if activeTool == .tape {
                return styleState.quickTapeColors.contains { colorsMatch($0, activeColor) }
            } else if activeTool == .highlighter {
                return styleState.quickHighlighterColors.contains { colorsMatch($0, activeColor) }
            }
            return styleState.quickPenColors.contains { colorsMatch($0, activeColor) }
        }()
        return Button {
            selection.wrappedValue = Color(rgba: displaySwatchColor(activeColor))
            isPresented.wrappedValue.toggle()
        } label: {
            ZStack {
                Circle()
                    .strokeBorder(
                        AngularGradient(
                            gradient: Gradient(colors: [.red, .orange, .yellow, .green, .cyan, .blue, .purple, .pink, .red]),
                            center: .center
                        ),
                        lineWidth: isPresetColor ? 2.5 : 3.5
                    )
                    .frame(width: 28, height: 28)

                Circle()
                    .fill(Color(rgba: displaySwatchColor(activeColor)))
                    .frame(width: 19, height: 19)
            }
            .frame(width: 36, height: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: isPresented) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Colors")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Done") {
                        isPresented.wrappedValue = false
                    }
                    .font(.caption.weight(.semibold))
                }

                LazyVGrid(columns: Array(repeating: GridItem(.fixed(26), spacing: 8), count: 6), spacing: 8) {
                    ForEach(ToolbarToolStyleState.palette24Hex, id: \.self) { hex in
                        let base = ColorRGBA(hex: hex, alpha: alphaOverride)
                        let disp = displaySwatchColor(base)
                        let isSel = colorsMatch(base, activeColor)
                        Button {
                            onSelectRGBA(base)
                            selection.wrappedValue = Color(rgba: disp)
                        } label: {
                            Circle()
                                .fill(Color(rgba: disp))
                                .frame(width: 22, height: 22)
                                .overlay(
                                    Circle().stroke(isSel ? palette.accentBlue : Color.primary.opacity(0.25), lineWidth: isSel ? 2.2 : 1)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }

                Divider()

                ColorPicker("Custom Color", selection: selection, supportsOpacity: false)
                    .font(.caption)
                    .onChange(of: selection.wrappedValue) { _, newColor in
                        onPickCustom(newColor)
                    }
            }
            .padding(14)
            .frame(width: 248)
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
                        ZStack {
                            if isSelected {
                                Circle()
                                    .stroke(palette.accentBlue, lineWidth: 2.2)
                                    .frame(width: 28, height: 28)
                            } else {
                                Circle()
                                    .stroke(palette.pillBorder, lineWidth: 1)
                                    .frame(width: 24, height: 24)
                            }
                            Circle()
                                .fill(Color(rgba: display))
                                .frame(width: 22, height: 22)
                        }
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                rainbowColorButton(
                    activeColor: selectedColor.wrappedValue,
                    selection: $customColor,
                    isPresented: $showInkColorPopover,
                    alphaOverride: activeTool == .highlighter ? 0.42 : 1.0,
                    onSelectRGBA: { pickedRGBA in
                        selectedColor.wrappedValue = pickedRGBA
                    },
                    onPickCustom: { newColor in
                        let resolved = UIColor(newColor)
                        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
                        resolved.getRed(&r, green: &g, blue: &b, alpha: &a)
                        selectedColor.wrappedValue = ColorRGBA(r: Double(r), g: Double(g), b: Double(b), a: activeTool == .highlighter ? 0.42 : 1.0)
                        onColorPickCustom(newColor)
                    }
                )
            }

            if isVerticalDock {
                Divider().frame(width: 22).overlay(palette.pillBorder)
            } else {
                Divider().frame(height: 22).overlay(palette.pillBorder)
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
                    ZStack {
                        if isSelected {
                            Circle()
                                .stroke(Color(rgba: displaySwatchColor(selectedColor.wrappedValue)), lineWidth: 2)
                                .frame(width: 26, height: 26)
                        }
                        Circle()
                            .fill(palette.pillIcon)
                            .frame(width: dotDiameter, height: dotDiameter)
                    }
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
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
                    Divider().frame(width: 22).overlay(palette.pillBorder)
                } else {
                    Divider().frame(height: 22).overlay(palette.pillBorder)
                }

                Button {
                    showStyleStabilizationPopover.toggle()
                } label: {
                    Canvas { ctx, size in
                        var wave = Path()
                        wave.move(to: CGPoint(x: 3, y: size.height * 0.72))
                        wave.addLine(to: CGPoint(x: size.width * 0.28, y: size.height * 0.28))
                        wave.addLine(to: CGPoint(x: size.width * 0.50, y: size.height * 0.72))
                        wave.addLine(to: CGPoint(x: size.width * 0.72, y: size.height * 0.30))
                        wave.addLine(to: CGPoint(x: size.width - 3, y: size.height * 0.64))
                        ctx.stroke(wave, with: .foreground, style: StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round))
                    }
                    .frame(width: 22, height: 20)
                    .foregroundStyle(palette.pillIcon)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showStyleStabilizationPopover) {
                    styleAndStabilizationPopover
                }
            }
        }
    }

    private var eraserSubTray: some View {
        adaptiveStack(spacing: 8) {
            ForEach(Array([8.0, 14.0, 24.0].enumerated()), id: \.offset) { idx, radius in
                let isSelected = abs(eraserRadius - radius) < 1.5
                let dotDiameter = CGFloat(6 + idx * 5)
                Button {
                    if isSelected {
                        showAllEraserWidths.toggle()
                    } else {
                        eraserRadius = radius
                    }
                } label: {
                    ZStack {
                        if isSelected {
                            Circle()
                                .stroke(palette.accentBlue, lineWidth: 2)
                                .frame(width: 26, height: 26)
                        }
                        Circle()
                            .fill(palette.pillIcon)
                            .frame(width: dotDiameter, height: dotDiameter)
                    }
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .popover(isPresented: Binding(
                    get: { showAllEraserWidths && isSelected },
                    set: { if !$0 { showAllEraserWidths = false } }
                )) {
                    twelveSizeStripPopover(
                        sizes: InkCalibrationPreset.notabilityEraserRadii,
                        selectedValue: $eraserRadius,
                        onClose: { showAllEraserWidths = false }
                    )
                }
            }

            if !([8.0, 14.0, 24.0].contains { abs($0 - eraserRadius) < 1.5 }) {
                Button {
                    showAllEraserWidths.toggle()
                } label: {
                    Text("\(Int(eraserRadius.rounded()))")
                        .font(.caption2.monospacedDigit().weight(.bold))
                        .foregroundStyle(palette.accentBlue)
                        .frame(width: 30, height: 30)
                        .background(Circle().stroke(palette.accentBlue, lineWidth: 2))
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showAllEraserWidths) {
                    twelveSizeStripPopover(
                        sizes: InkCalibrationPreset.notabilityEraserRadii,
                        selectedValue: $eraserRadius,
                        onClose: { showAllEraserWidths = false }
                    )
                }
            }

            if isVerticalDock {
                Divider().frame(width: 22).overlay(palette.pillBorder)
            } else {
                Divider().frame(height: 22).overlay(palette.pillBorder)
            }

            Button {
                eraserMode = .whole
            } label: {
                Label(isVerticalDock ? "" : "Whole", systemImage: "scribble")
                    .font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, isVerticalDock ? 10 : 14)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(eraserMode == .whole ? palette.accentBlue.opacity(0.22) : palette.cardBackground))
                    .overlay(Capsule().stroke(eraserMode == .whole ? palette.accentBlue : palette.pillBorder, lineWidth: 1))
                    .frame(minWidth: 36, minHeight: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                eraserMode = .partial
            } label: {
                Label(isVerticalDock ? "" : "Partial", systemImage: "line.diagonal")
                    .font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, isVerticalDock ? 10 : 14)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(eraserMode == .partial ? palette.accentBlue.opacity(0.22) : palette.cardBackground))
                    .overlay(Capsule().stroke(eraserMode == .partial ? palette.accentBlue : palette.pillBorder, lineWidth: 1))
                    .frame(minWidth: 36, minHeight: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(palette.pillIcon)
    }

    private var lassoSubTray: some View {
        adaptiveStack(spacing: 10) {
            Button {
                styleState.lassoBoxMode = false
            } label: {
                Label(isVerticalDock ? "" : "Freeform", systemImage: "lasso")
                    .font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, isVerticalDock ? 10 : 14)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(!styleState.lassoBoxMode ? palette.accentBlue.opacity(0.22) : palette.cardBackground))
                    .overlay(Capsule().stroke(!styleState.lassoBoxMode ? palette.accentBlue : palette.pillBorder, lineWidth: 1))
                    .frame(minWidth: 36, minHeight: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                styleState.lassoBoxMode = true
            } label: {
                Label(isVerticalDock ? "" : "Box", systemImage: "rectangle.dashed")
                    .font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, isVerticalDock ? 10 : 14)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(styleState.lassoBoxMode ? palette.accentBlue.opacity(0.22) : palette.cardBackground))
                    .overlay(Capsule().stroke(styleState.lassoBoxMode ? palette.accentBlue : palette.pillBorder, lineWidth: 1))
                    .frame(minWidth: 36, minHeight: 36)
                    .contentShape(Rectangle())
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
                    case .connector: return "line.diagonal"
                    case .arrow: return "arrow.up.right"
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
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(palette.pillIcon)
                        .frame(width: 36, height: 36)
                        .background(RoundedRectangle(cornerRadius: 8).fill(styleState.activeShapeKind == kind ? palette.accentBlue.opacity(0.22) : Color.clear))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(styleState.activeShapeKind == kind ? palette.accentBlue : Color.clear, lineWidth: 1.5))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            if isVerticalDock {
                Divider().frame(width: 22).overlay(palette.pillBorder)
            } else {
                Divider().frame(height: 22).overlay(palette.pillBorder)
            }

            // Fill Color button (24-color palette + No Fill, Tools.mp4 1:21)
            Button {
                showShapeFillPopover.toggle()
            } label: {
                ZStack {
                    Circle()
                        .fill(styleState.shapeFillColor.map { Color(rgba: $0) } ?? Color.clear)
                        .frame(width: 22, height: 22)
                        .overlay(
                            Circle()
                                .stroke(styleState.shapeFillColor != nil ? palette.accentBlue : palette.pillIcon, lineWidth: 1.8)
                        )
                    if styleState.shapeFillColor == nil {
                        Rectangle()
                            .fill(Color.red)
                            .frame(width: 19, height: 1.8)
                            .rotationEffect(.degrees(-45))
                    }
                }
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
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
                    .stroke(styleState.shapeHasStroke ? Color(rgba: displaySwatchColor(styleState.penColor)) : Color.red, lineWidth: 2.6)
                    .frame(width: 22, height: 22)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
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
                    ZStack {
                        if isSelected {
                            Circle()
                                .stroke(palette.accentBlue, lineWidth: 2.2)
                                .frame(width: 28, height: 28)
                        } else {
                            Circle()
                                .stroke(palette.pillBorder, lineWidth: 1)
                                .frame(width: 24, height: 24)
                        }
                        Circle()
                            .fill(Color(rgba: c))
                            .frame(width: 22, height: 22)
                    }
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            rainbowColorButton(
                activeColor: styleState.tapeColor,
                selection: $tapeCustomColor,
                isPresented: $showTapeColorPopover,
                alphaOverride: 1.0,
                onSelectRGBA: { pickedRGBA in
                    styleState.tapeColor = pickedRGBA
                },
                onPickCustom: { picked in
                    let ui = UIColor(picked)
                    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
                    ui.getRed(&r, green: &g, blue: &b, alpha: &a)
                    styleState.tapeColor = ColorRGBA(r: Double(r), g: Double(g), b: Double(b), a: 1.0)
                }
            )

            // Live tile pattern selector matching Tape tool video (0:19)
            Button {
                showTapePatternPopover.toggle()
            } label: {
                let tileImg = PaperCanvasUnderlayView.makeTapeTileImage(pattern: styleState.tapePattern, baseColor: styleState.tapeColor)
                Image(uiImage: tileImg)
                    .resizable(resizingMode: .tile)
                    .frame(width: 30, height: 22)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(palette.accentBlue, lineWidth: 1.6))
                    .frame(width: 40, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showTapePatternPopover) {
                tapePatternPopover
            }

            if isVerticalDock {
                Divider().frame(width: 20).overlay(palette.pillBorder)
            } else {
                Divider().frame(height: 20).overlay(palette.pillBorder)
            }

            ForEach(Array([14.0, 24.0, 36.0].enumerated()), id: \.offset) { idx, thick in
                let isSelected = abs(styleState.tapeThickness - thick) < 1.8
                let dotD = CGFloat(7 + idx * 5)
                Button {
                    if isSelected {
                        showAllTapeWidths.toggle()
                    } else {
                        styleState.tapeThickness = thick
                    }
                } label: {
                    ZStack {
                        if isSelected {
                            Circle()
                                .stroke(palette.accentBlue, lineWidth: 2)
                                .frame(width: 28, height: 28)
                        }
                        Circle()
                            .fill(palette.pillIcon)
                            .frame(width: dotD, height: dotD)
                    }
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .popover(isPresented: Binding(
                    get: { showAllTapeWidths && isSelected },
                    set: { if !$0 { showAllTapeWidths = false } }
                )) {
                    twelveSizeStripPopover(
                        sizes: InkCalibrationPreset.notabilityTapeWidths,
                        selectedValue: $styleState.tapeThickness,
                        onClose: { showAllTapeWidths = false }
                    )
                }
            }

            if !([14.0, 24.0, 36.0].contains { abs($0 - styleState.tapeThickness) < 1.8 }) {
                Button {
                    showAllTapeWidths.toggle()
                } label: {
                    Text("\(Int(styleState.tapeThickness.rounded()))")
                        .font(.caption2.monospacedDigit().weight(.bold))
                        .foregroundStyle(palette.accentBlue)
                        .frame(width: 30, height: 30)
                        .background(Circle().stroke(palette.accentBlue, lineWidth: 2))
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showAllTapeWidths) {
                    twelveSizeStripPopover(
                        sizes: InkCalibrationPreset.notabilityTapeWidths,
                        selectedValue: $styleState.tapeThickness,
                        onClose: { showAllTapeWidths = false }
                    )
                }
            }

            if isVerticalDock {
                Divider().frame(width: 20).overlay(palette.pillBorder)
            } else {
                Divider().frame(height: 20).overlay(palette.pillBorder)
            }

            Button {
                onClearAllTapes()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "trash")
                        .font(.system(size: 14, weight: .semibold))
                    if !isVerticalDock {
                        Text("Remove All")
                            .font(.system(size: 12, weight: .semibold))
                    }
                }
                .foregroundStyle(.red)
                .padding(.horizontal, isVerticalDock ? 8 : 10)
                .padding(.vertical, 6)
                .background(Capsule().fill(Color.red.opacity(0.12)))
                .overlay(Capsule().stroke(Color.red.opacity(0.32), lineWidth: 1))
                .frame(minWidth: 38, minHeight: 38)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Remove all tapes from note")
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

            if isVerticalDock {
                Divider().frame(width: 20).overlay(palette.pillBorder)
            } else {
                Divider().frame(height: 20).overlay(palette.pillBorder)
            }

            ForEach(Array([3.5, 5.5, 10.0].enumerated()), id: \.offset) { idx, pw in
                let isSelected = abs(styleState.pointerWidth - pw) < 1.0
                let dotD = CGFloat(6 + idx * 4)
                Button {
                    if isSelected {
                        showAllPointerWidths.toggle()
                    } else {
                        styleState.pointerWidth = pw
                    }
                } label: {
                    ZStack {
                        if isSelected {
                            Circle().stroke(palette.accentBlue, lineWidth: 2).frame(width: 26, height: 26)
                        }
                        Circle().fill(Color(rgba: styleState.pointerColor)).frame(width: dotD, height: dotD)
                    }
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .popover(isPresented: Binding(
                    get: { showAllPointerWidths && isSelected },
                    set: { if !$0 { showAllPointerWidths = false } }
                )) {
                    twelveSizeStripPopover(
                        sizes: InkCalibrationPreset.notabilityPointerWidths,
                        selectedValue: $styleState.pointerWidth,
                        onClose: { showAllPointerWidths = false }
                    )
                }
            }
        }
        .foregroundStyle(palette.pillIcon)
    }

    // MARK: - Popovers Matching Tools.mp4 & Tape Video

    private var styleAndStabilizationPopover: some View {
        let isPencilTool = (activeTool == .pencil)
        let supportsPressure = (activeTool != .highlighter && activeTool != .shapes)
        let currentPressure = isPencilTool ? styleState.pencilPressureSensitive : styleState.penPressureSensitive

        return VStack(alignment: .leading, spacing: 12) {
            Text("Style")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            if supportsPressure {
                HStack(spacing: 8) {
                    styleLineModeChip(isPressure: false, pattern: .solid, active: styleState.dashPattern == .solid && !currentPressure) {
                        styleState.dashPattern = .solid
                        if isPencilTool { styleState.pencilPressureSensitive = false } else { styleState.penPressureSensitive = false }
                    }
                    styleLineModeChip(isPressure: true, pattern: .solid, active: styleState.dashPattern == .solid && currentPressure) {
                        styleState.dashPattern = .solid
                        if isPencilTool { styleState.pencilPressureSensitive = true } else { styleState.penPressureSensitive = true }
                    }
                    dashStyleChip(.dashed, title: "Dashed")
                    dashStyleChip(.dotted, title: "Dotted")
                }
            } else {
                HStack(spacing: 8) {
                    dashStyleChip(.solid, title: "Solid")
                    dashStyleChip(.dashed, title: "Dashed")
                    dashStyleChip(.dotted, title: "Dotted")
                }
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
        .frame(width: 280)
    }

    private func styleLineModeChip(isPressure: Bool, pattern: InkDashPattern, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Canvas { ctx, sz in
                    let cy = sz.height * 0.5
                    if isPressure {
                        var p = Path()
                        p.move(to: CGPoint(x: 4, y: cy))
                        p.addCurve(to: CGPoint(x: sz.width - 4, y: cy), control1: CGPoint(x: sz.width * 0.33, y: 4), control2: CGPoint(x: sz.width * 0.66, y: sz.height - 4))
                        ctx.stroke(p, with: .foreground, style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
                    } else {
                        var p = Path()
                        p.move(to: CGPoint(x: 4, y: sz.height - 5))
                        p.addLine(to: CGPoint(x: sz.width - 4, y: 5))
                        ctx.stroke(p, with: .foreground, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                    }
                }
                .frame(width: 34, height: 18)
                Text(isPressure ? "Pressure" : "Solid")
                    .font(.caption2.weight(.medium))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(active ? Color.blue.opacity(0.20) : Color.secondary.opacity(0.12)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(active ? Color.blue : Color.clear, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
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
        twelveSizeStripPopover(
            sizes: InkCalibrationPreset.notabilityPenWidths,
            selectedValue: selectedWidth,
            onClose: { showAllWidths = false }
        )
    }

    private func twelveSizeStripPopover(
        sizes: [Double],
        selectedValue: Binding<Double>,
        onClose: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 6) {
            ForEach(Array(sizes.enumerated()), id: \.offset) { idx, w in
                let isSelected = abs(selectedValue.wrappedValue - w) < 0.45
                let dotDiameter = CGFloat(3.5 + Double(idx) * 1.65)
                Button {
                    selectedValue.wrappedValue = w
                    onClose()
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

    private var shapeStrokePopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Shape Stroke")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Done") { showShapeStrokePopover = false }
                    .font(.caption.weight(.semibold))
            }
            HStack {
                Text("Width")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Slider(value: $styleState.shapeStrokeWidth, in: 1.0...20.0)
                Text("\(Int(styleState.shapeStrokeWidth.rounded()))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                dashStyleChip(.solid, title: "Solid")
                dashStyleChip(.dashed, title: "Dashed")
                dashStyleChip(.dotted, title: "Dotted")
            }

            LazyVGrid(columns: Array(repeating: GridItem(.fixed(26), spacing: 8), count: 6), spacing: 8) {
                ForEach(ToolbarToolStyleState.palette24Hex, id: \.self) { hex in
                    let col = ColorRGBA(hex: hex)
                    let isSel = colorsMatch(col, styleState.penColor) && styleState.shapeHasStroke
                    Button {
                        styleState.shapeHasStroke = true
                        styleState.penColor = col
                    } label: {
                        Circle()
                            .fill(Color(rgba: col))
                            .frame(width: 22, height: 22)
                            .overlay(Circle().stroke(isSel ? palette.accentBlue : Color.primary.opacity(0.25), lineWidth: isSel ? 2.2 : 1))
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack {
                ColorPicker("Custom Color", selection: $shapeStrokeCustomColor, supportsOpacity: false)
                    .font(.caption)
                    .onChange(of: shapeStrokeCustomColor) { _, picked in
                        let ui = UIColor(picked)
                        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
                        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
                        styleState.shapeHasStroke = true
                        styleState.penColor = ColorRGBA(r: Double(r), g: Double(g), b: Double(b), a: 1.0)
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
        .frame(width: 248)
    }

    private var shapeFillPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Colors")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Done") { showShapeFillPopover = false }
                    .font(.caption.weight(.semibold))
            }

            LazyVGrid(columns: Array(repeating: GridItem(.fixed(26), spacing: 8), count: 6), spacing: 8) {
                ForEach(ToolbarToolStyleState.palette24Hex, id: \.self) { hex in
                    let col = ColorRGBA(hex: hex)
                    let isSel = styleState.shapeFillColor.map { colorsMatch(col, $0) } ?? false
                    Button {
                        styleState.shapeFillColor = ColorRGBA(r: col.r, g: col.g, b: col.b, a: styleState.shapeFillOpacity)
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
                    Text("\(Int(round((styleState.shapeFillColor?.a ?? styleState.shapeFillOpacity) * 100)))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(
                    value: Binding(
                        get: { styleState.shapeFillColor?.a ?? styleState.shapeFillOpacity },
                        set: { newAlpha in
                            let clamped = max(0.05, min(1.0, newAlpha))
                            styleState.shapeFillOpacity = clamped
                            if let cur = styleState.shapeFillColor {
                                styleState.shapeFillColor = ColorRGBA(r: cur.r, g: cur.g, b: cur.b, a: clamped)
                            } else {
                                let ui = UIColor(shapeFillCustomColor)
                                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
                                ui.getRed(&r, green: &g, blue: &b, alpha: &a)
                                styleState.shapeFillColor = ColorRGBA(r: Double(r), g: Double(g), b: Double(b), a: clamped)
                            }
                        }
                    ),
                    in: 0.05...1.0
                )
            }

            ColorPicker("Custom Fill", selection: $shapeFillCustomColor, supportsOpacity: false)
                .font(.caption)
                .onChange(of: shapeFillCustomColor) { _, picked in
                    let ui = UIColor(picked)
                    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
                    ui.getRed(&r, green: &g, blue: &b, alpha: &a)
                    styleState.shapeFillColor = ColorRGBA(r: Double(r), g: Double(g), b: Double(b), a: styleState.shapeFillOpacity)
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
        .frame(width: 248)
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
        if isDarkPaper && contentMatchesTheme && activeTool != .highlighter {
            return color.invertedForDarkPaper()
        }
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
            VStack(spacing: 3) {
                icon
                    .foregroundStyle(palette.pillIcon)
                    .frame(width: 32, height: 27)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(isActive ? underline : Color.clear)
                    .frame(width: 21, height: 2.8)
            }
            .frame(minWidth: 42, minHeight: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func actionButton(icon: ToolbarVectorIcon, isActive: Bool, tintOverride: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                icon
                    .foregroundStyle(tintOverride ?? palette.pillIcon)
                    .frame(width: 32, height: 27)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(isActive ? (tintOverride ?? palette.accentBlue) : Color.clear)
                    .frame(width: 21, height: 2.8)
            }
            .frame(minWidth: 42, minHeight: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
