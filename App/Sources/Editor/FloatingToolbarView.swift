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
    public var activeShapeKind: GeometricShapeKind = .rectangle
    public var shapeFilled: Bool = false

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

    public init() {}
}

/// Dual-tier floating pill toolbar matching Notability 16.15 screenshots (`IMG_0248`–`IMG_0254`).
public struct FloatingToolbarView: View {
    @Binding public var activeTool: ActiveEditorTool
    @Binding public var eraserMode: EraserMode
    @Binding public var eraserRadius: Double
    @Binding public var styleState: ToolbarToolStyleState
    @Binding public var calibrationPreset: InkCalibrationPreset
    @Binding public var dockEdge: ToolbarDockEdge

    public let palette: VeritasThemePalette
    public let isRecordingAudio: Bool
    public let onTogglePageManager: () -> Void
    public let onInsertAction: () -> Void
    public let onToggleAudioRecording: () -> Void
    public let onOpenEditorSettings: () -> Void
    public let onOpenCalibrationHUD: () -> Void
    public let onColorPickCustom: (Color) -> Void

    @State private var showSecondaryTools = false
    @State private var showPenPopover = false
    @State private var showAllWidths = false
    @State private var customColor: Color = .blue

    public init(
        activeTool: Binding<ActiveEditorTool>,
        eraserMode: Binding<EraserMode>,
        eraserRadius: Binding<Double>,
        styleState: Binding<ToolbarToolStyleState>,
        calibrationPreset: Binding<InkCalibrationPreset>,
        dockEdge: Binding<ToolbarDockEdge>,
        palette: VeritasThemePalette,
        isRecordingAudio: Bool,
        onTogglePageManager: @escaping () -> Void,
        onInsertAction: @escaping () -> Void,
        onToggleAudioRecording: @escaping () -> Void,
        onOpenEditorSettings: @escaping () -> Void,
        onOpenCalibrationHUD: @escaping () -> Void,
        onColorPickCustom: @escaping (Color) -> Void
    ) {
        self._activeTool = activeTool
        self._eraserMode = eraserMode
        self._eraserRadius = eraserRadius
        self._styleState = styleState
        self._calibrationPreset = calibrationPreset
        self._dockEdge = dockEdge
        self.palette = palette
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
        let content = VStack(spacing: 0) {
            primaryToolRow
            if hasSubTray {
                Divider().overlay(palette.pillBorder)
                contextSubTray
            }
        }
        .background(palette.pillBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(palette.pillBorder, lineWidth: 1)
        )
        .shadow(color: .black.opacity(palette.isDark ? 0.45 : 0.14), radius: 14, y: 6)

        return content
    }

    private var primaryToolRow: some View {
        HStack(spacing: 4) {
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

                toolButton(.ruler, icon: .ruler, underline: palette.accentBlue, isActive: activeTool == .ruler) {
                    activeTool = (activeTool == .ruler) ? .pen : .ruler
                }

                Rectangle()
                    .fill(palette.pillBorder)
                    .frame(width: 1, height: 20)
                    .padding(.horizontal, 2)

                toolButton(.pointer, icon: .pointer, underline: .red, isActive: activeTool == .pointer) {
                    activeTool = .pointer
                }

                Button {
                    withAnimation(.spring(response: 0.25)) {
                        showSecondaryTools = true
                    }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.pillIcon)
                        .frame(width: 28, height: 34)
                }
            } else {
                toolButton(.pointer, icon: .pointer, underline: .red, isActive: activeTool == .pointer) {
                    activeTool = .pointer
                }
                toolButton(.tape, icon: .tape, underline: .orange, isActive: activeTool == .tape) {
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
                    Button("Dock Left") { dockEdge = .left }
                    Button("Dock Right") { dockEdge = .right }
                    Divider()
                    Button("Ink Calibration HUD") { onOpenCalibrationHUD() }
                    Button("Editor Settings") { onOpenEditorSettings() }
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(palette.pillIcon)
                        .frame(width: 30, height: 34)
                }

                Button {
                    withAnimation(.spring(response: 0.25)) {
                        showSecondaryTools = false
                    }
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.pillIcon)
                        .frame(width: 28, height: 34)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var hasSubTray: Bool {
        switch activeTool {
        case .pen, .fountain, .calligraphy, .pencil, .highlighter, .eraser, .shapes:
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
                showStyleSelector: false
            )
        case .highlighter:
            inkSubTray(
                colors: styleState.quickHighlighterColors,
                selectedColor: $styleState.highlighterColor,
                selectedWidth: $styleState.highlighterWidth,
                sizes: InkCalibrationPreset.quickHighlighterSizes,
                showStyleSelector: false
            )
        case .eraser:
            eraserSubTray
        case .shapes:
            shapesSubTray
        default:
            EmptyView()
        }
    }

    private func inkSubTray(
        colors: [ColorRGBA],
        selectedColor: Binding<ColorRGBA>,
        selectedWidth: Binding<Double>,
        sizes: [Double],
        showStyleSelector: Bool
    ) -> some View {
        HStack(spacing: 10) {
            // Color Swatches + (+)
            HStack(spacing: 8) {
                ForEach(colors, id: \.self) { c in
                    let isSelected = colorsMatch(c, selectedColor.wrappedValue)
                    let display = displaySwatchColor(c)
                    Button {
                        selectedColor.wrappedValue = c
                    } label: {
                        Circle()
                            .fill(Color(rgba: display))
                            .frame(width: 22, height: 22)
                            .overlay(
                                Circle()
                                    .stroke(isSelected ? palette.accentBlue : palette.pillBorder, lineWidth: isSelected ? 2.5 : 1)
                                    .padding(-3)
                            )
                    }
                    .buttonStyle(.plain)
                }

                ColorPicker("", selection: $customColor, supportsOpacity: false)
                    .labelsHidden()
                    .frame(width: 24, height: 24)
                    .onChange(of: customColor) { _, newColor in
                        let resolved = UIColor(newColor)
                        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
                        resolved.getRed(&r, green: &g, blue: &b, alpha: &a)
                        selectedColor.wrappedValue = ColorRGBA(r: Double(r), g: Double(g), b: Double(b), a: activeTool == .highlighter ? 0.42 : 1.0)
                        onColorPickCustom(newColor)
                    }
            }

            Divider().frame(height: 20).overlay(palette.pillBorder)

            // 3 Quick Nib Size Dots + 12-preset width popover
            HStack(spacing: 10) {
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
                            .background(
                                Circle()
                                    .stroke(isSelected ? palette.accentBlue : Color.clear, lineWidth: 2)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .popover(isPresented: $showAllWidths) {
                allWidthsPopover(selectedWidth: selectedWidth)
            }

            if showStyleSelector {
                Divider().frame(height: 20).overlay(palette.pillBorder)

                Menu {
                    Button("Uniform Ballpoint") {
                        styleState.penStyle = .pen
                        styleState.dashPattern = .solid
                        activeTool = .pen
                    }
                    Button("Velocity Fountain Pen") {
                        styleState.penStyle = .fountain
                        styleState.dashPattern = .solid
                        activeTool = .fountain
                    }
                    Button("Calligraphy Nib") {
                        styleState.penStyle = .calligraphy
                        styleState.dashPattern = .solid
                        activeTool = .calligraphy
                    }
                    Divider()
                    Button("Solid Line") { styleState.dashPattern = .solid }
                    Button("Dashed Line") { styleState.dashPattern = .dashed }
                    Button("Dotted Line") { styleState.dashPattern = .dotted }
                } label: {
                    Image(systemName: "scribble.variable")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(palette.pillIcon)
                        .frame(width: 30, height: 24)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
    }

    private var eraserSubTray: some View {
        HStack(spacing: 10) {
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

            Divider().frame(height: 20).overlay(palette.pillBorder)

            Button {
                eraserMode = .whole
            } label: {
                Label("Whole", systemImage: "scribble")
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(eraserMode == .whole ? palette.accentBlue.opacity(0.22) : palette.cardBackground))
                    .overlay(Capsule().stroke(eraserMode == .whole ? palette.accentBlue : palette.pillBorder, lineWidth: 1))
            }
            .buttonStyle(.plain)

            Button {
                eraserMode = .partial
            } label: {
                Label("Partial", systemImage: "line.diagonal")
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(eraserMode == .partial ? palette.accentBlue.opacity(0.22) : palette.cardBackground))
                    .overlay(Capsule().stroke(eraserMode == .partial ? palette.accentBlue : palette.pillBorder, lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(palette.pillIcon)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
    }

    private var shapesSubTray: some View {
        HStack(spacing: 10) {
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
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(styleState.activeShapeKind == kind ? palette.accentBlue.opacity(0.25) : Color.clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(styleState.activeShapeKind == kind ? palette.accentBlue : Color.clear, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
            }

            Divider().frame(height: 20).overlay(palette.pillBorder)

            Button {
                styleState.shapeFilled.toggle()
            } label: {
                Image(systemName: styleState.shapeFilled ? "circle.inset.filled" : "circle.slash")
                    .font(.system(size: 16))
                    .foregroundStyle(styleState.shapeFilled ? palette.accentBlue : palette.pillIcon)
            }
            .buttonStyle(.plain)

            Button {
                styleState.dashPattern = (styleState.dashPattern == .solid) ? .dashed : .solid
            } label: {
                Image(systemName: styleState.dashPattern == .dashed ? "line.3.horizontal.decrease" : "line.3.horizontal")
                    .font(.system(size: 16))
                    .foregroundStyle(palette.pillIcon)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
    }

    private var penAdvancedPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Pen Physics & Stabilization")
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

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Ink Stabilization")
                    Spacer()
                    Text("\(Int(calibrationPreset.stabilizationStrength * 100))%")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .font(.caption)
                Slider(value: $calibrationPreset.stabilizationStrength, in: 0.0...1.0)
            }

            if styleState.penStyle == .calligraphy {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Calligraphy Nib Angle")
                        Spacer()
                        Text("\(Int(styleState.calligraphyAngleDegrees))°")
                            .monospacedDigit()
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

    private func allWidthsPopover(selectedWidth: Binding<Double>) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Stroke Widths (Notability Scale)")
                .font(.subheadline.weight(.semibold))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 48))], spacing: 10) {
                ForEach(InkCalibrationPreset.notabilityPenWidths, id: \.self) { w in
                    let isSelected = abs(selectedWidth.wrappedValue - w) < 0.15
                    Button {
                        selectedWidth.wrappedValue = w
                        showAllWidths = false
                    } label: {
                        VStack(spacing: 4) {
                            Circle()
                                .fill(Color.primary)
                                .frame(width: CGFloat(min(max(w, 2.0), 22.0)), height: CGFloat(min(max(w, 2.0), 22.0)))
                                .frame(width: 28, height: 28)
                            Text(String(format: "%.1f", w))
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        .padding(6)
                        .background(RoundedRectangle(cornerRadius: 8).stroke(isSelected ? Color.blue : Color.clear, lineWidth: 2))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .frame(width: 270)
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
            VStack(spacing: 2) {
                icon
                    .foregroundStyle(palette.pillIcon)
                    .frame(width: 34, height: 28)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(isActive ? underline : Color.clear)
                    .frame(width: 20, height: 2.5)
            }
        }
        .buttonStyle(.plain)
    }

    private func actionButton(icon: ToolbarVectorIcon, isActive: Bool, tintOverride: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                icon
                    .foregroundStyle(tintOverride ?? palette.pillIcon)
                    .frame(width: 34, height: 28)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(isActive ? (tintOverride ?? palette.accentBlue) : Color.clear)
                    .frame(width: 20, height: 2.5)
            }
        }
        .buttonStyle(.plain)
    }
}
