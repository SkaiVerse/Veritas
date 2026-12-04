import SwiftUI
import DocumentModel

/// Procedural Notability-matched paper background renderer (Dot, College/Narrow/Wide Rule, Grid, Cornell, Isometric),
/// template preview thumbnails, geometric shapes (with centered text labels), patterned active-recall tape strips,
/// and search match bounding box highlights.
public struct PaperCanvasUnderlayView: View {
    public let document: VeritasDocument
    public let palette: VeritasThemePalette
    public let viewport: CanvasViewportTransform
    public let contentMatchesTheme: Bool
    public let highlightedHitRect: (pageIndex: Int, normRect: RectD)?

    public init(
        document: VeritasDocument,
        palette: VeritasThemePalette,
        viewport: CanvasViewportTransform,
        contentMatchesTheme: Bool = true,
        highlightedHitRect: (pageIndex: Int, normRect: RectD)?
    ) {
        self.document = document
        self.palette = palette
        self.viewport = viewport
        self.contentMatchesTheme = contentMatchesTheme
        self.highlightedHitRect = highlightedHitRect
    }

    private var effectivePaperBackground: Color {
        if palette.isDark {
            return Color(rgba: palette.defaultPaperBackground)
        }
        return Color(rgba: document.paperColor.lightColor)
    }

    private var effectivePatternColor: Color {
        if palette.isDark {
            return Color(rgba: palette.defaultPaperPatternInk)
        }
        if document.paperColor == .dark {
            return Color.white.opacity(0.28)
        }
        return Color(red: 0.72, green: 0.75, blue: 0.80, opacity: 0.65)
    }

    public var body: some View {
        Canvas { ctx, size in
            // 1. Paged template pattern lines/dots (opaque paper sheet fills live beneath PDFBackgroundCanvasLayer)
            if document.layoutMode == .whiteboard {
                Self.drawInfiniteDotOrPattern(
                    in: &ctx,
                    size: size,
                    pattern: document.paperPattern,
                    viewport: viewport,
                    patternColor: effectivePatternColor,
                    isDark: palette.isDark,
                    narrowMargins: document.narrowMargins
                )
            } else {
                var cumulativeY = 0.0
                for (idx, page) in document.pages.enumerated() {
                    let screenOrigin = viewport.canvasToView(Vec2(0, cumulativeY))
                    let screenW = CGFloat(page.width) * viewport.zoom
                    let screenH = CGFloat(page.height) * viewport.zoom
                    let pageRect = CGRect(x: screenOrigin.x, y: screenOrigin.y, width: screenW, height: screenH)

                    if pageRect.intersects(CGRect(origin: .zero, size: size)) {
                        // Draw page border & pattern lines (skip opaque fill when PDF page is present underneath)
                        if page.pdfAssetFilename == nil {
                            Self.drawPagePattern(
                                in: &ctx,
                                rect: pageRect,
                                pattern: document.paperPattern,
                                zoom: viewport.zoom,
                                patternColor: effectivePatternColor,
                                isDark: palette.isDark,
                                marginNarrow: document.narrowMargins
                            )
                        }
                        ctx.stroke(Path(pageRect), with: .color(palette.cardBorder), lineWidth: 1.0)
                    }

                    // Search match bounding-box highlight
                    if let hit = highlightedHitRect, hit.pageIndex == idx {
                        let highlightRect = CGRect(
                            x: pageRect.minX + CGFloat(hit.normRect.x) * pageRect.width,
                            y: pageRect.minY + CGFloat(hit.normRect.y) * pageRect.height,
                            width: max(20, CGFloat(hit.normRect.width) * pageRect.width),
                            height: max(14, CGFloat(hit.normRect.height) * pageRect.height)
                        )
                        ctx.fill(Path(roundedRect: highlightRect, cornerRadius: 4), with: .color(Color.yellow.opacity(0.45)))
                        ctx.stroke(Path(roundedRect: highlightRect, cornerRadius: 4), with: .color(Color.orange), lineWidth: 2.0)
                    }

                    cumulativeY += page.height + 16.0
                }
            }

            // 2. Geometric Shapes + centered labels
            drawShapes(in: &ctx)

            // 3. Patterned Active-Recall Tape Strips
            drawTapes(in: &ctx)
        }
        .allowsHitTesting(false)
    }

    // MARK: - Reusable Pattern Renderers (Also Used for Template Thumbnails!)

    public static func drawThumbnailPattern(
        in ctx: inout GraphicsContext,
        rect: CGRect,
        pattern: PaperTemplatePattern,
        isDark: Bool
    ) {
        let color = isDark ? Color.white.opacity(0.24) : Color(red: 0.68, green: 0.72, blue: 0.78, opacity: 0.65)
        drawPagePattern(
            in: &ctx,
            rect: rect,
            pattern: pattern,
            zoom: 0.35,
            patternColor: color,
            isDark: isDark,
            marginNarrow: false
        )
    }

    private static func drawInfiniteDotOrPattern(
        in ctx: inout GraphicsContext,
        size: CGSize,
        pattern: PaperTemplatePattern,
        viewport: CanvasViewportTransform,
        patternColor: Color,
        isDark: Bool,
        narrowMargins: Bool
    ) {
        let spacingCanvas: CGFloat = (pattern == .dotsSmall || pattern == .gridSmall) ? 18.0 : 28.0
        let screenStep = spacingCanvas * viewport.zoom
        guard screenStep > 5.0 else { return }

        let startX = viewport.offset.x.truncatingRemainder(dividingBy: screenStep)
        let startY = viewport.offset.y.truncatingRemainder(dividingBy: screenStep)

        if pattern == .dotsSmall || pattern == .dotsMedium {
            let r = max(0.9, min(2.0, 1.15 * viewport.zoom))
            var x = startX
            while x < size.width {
                var y = startY
                while y < size.height {
                    let dotRect = CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)
                    ctx.fill(Path(ellipseIn: dotRect), with: .color(patternColor))
                    y += screenStep
                }
                x += screenStep
            }
        } else {
            drawPagePattern(
                in: &ctx,
                rect: CGRect(origin: .zero, size: size),
                pattern: pattern,
                zoom: viewport.zoom,
                patternColor: patternColor,
                isDark: isDark,
                marginNarrow: narrowMargins
            )
        }
    }

    public static func drawPagePattern(
        in ctx: inout GraphicsContext,
        rect: CGRect,
        pattern: PaperTemplatePattern,
        zoom: CGFloat,
        patternColor: Color,
        isDark: Bool,
        marginNarrow: Bool
    ) {
        guard pattern != .blank else { return }

        var gridPath = Path()
        switch pattern {
        case .blank:
            break
        case .dotsSmall, .dotsMedium:
            let step = max(5.0, (pattern == .dotsSmall ? 18.0 : 26.0) * zoom)
            let r = max(0.8, min(1.8, 1.1 * zoom))
            var x = rect.minX + step * 0.5
            while x < rect.maxX {
                var y = rect.minY + step * 0.5
                while y < rect.maxY {
                    ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)), with: .color(patternColor))
                    y += step
                }
                x += step
            }
        case .linesNarrow, .linesCollege, .linesWide, .cornell:
            let baseStep: CGFloat
            switch pattern {
            case .linesNarrow: baseStep = 20.0
            case .linesWide: baseStep = 32.0
            default: baseStep = 25.0
            }
            let step = max(6.0, baseStep * zoom)
            var y = rect.minY + (pattern == .cornell ? 96.0 : 64.0) * zoom
            while y < rect.maxY - 12 * zoom {
                gridPath.move(to: CGPoint(x: rect.minX, y: y))
                gridPath.addLine(to: CGPoint(x: rect.maxX, y: y))
                y += step
            }
            ctx.stroke(gridPath, with: .color(patternColor), lineWidth: max(0.6, 0.8 * zoom))

            let marginX = rect.minX + (pattern == .cornell ? 150.0 : (marginNarrow ? 28.0 : 54.0)) * zoom
            if marginX < rect.maxX {
                var marginPath = Path()
                marginPath.move(to: CGPoint(x: marginX, y: rect.minY))
                marginPath.addLine(to: CGPoint(x: marginX, y: rect.maxY))
                ctx.stroke(marginPath, with: .color(Color.red.opacity(isDark ? 0.42 : 0.35)), lineWidth: max(0.8, 1.0 * zoom))
            }

        case .gridSmall, .gridEngineering, .isometric:
            let step = max(6.0, (pattern == .gridSmall ? 18.0 : 25.0) * zoom)
            var x = rect.minX
            while x <= rect.maxX {
                gridPath.move(to: CGPoint(x: x, y: rect.minY))
                gridPath.addLine(to: CGPoint(x: x, y: rect.maxY))
                x += step
            }
            var y = rect.minY
            while y <= rect.maxY {
                gridPath.move(to: CGPoint(x: rect.minX, y: y))
                gridPath.addLine(to: CGPoint(x: rect.maxX, y: y))
                y += step
            }
            ctx.stroke(gridPath, with: .color(patternColor), lineWidth: max(0.5, 0.75 * zoom))
        }
    }

    // MARK: - Shapes & Labels

    private func drawShapes(in ctx: inout GraphicsContext) {
        for shape in document.shapes {
            if shape.kind == .connector {
                let p1 = viewport.canvasToView(Vec2(shape.rect.x, shape.rect.y))
                let p2 = viewport.canvasToView(Vec2(shape.rect.x + shape.rect.width, shape.rect.y + shape.rect.height))
                var conn = Path()
                conn.move(to: p1)
                conn.addLine(to: p2)
                let col = (palette.isDark && contentMatchesTheme) ? shape.strokeColor.invertedForDarkPaper() : shape.strokeColor
                ctx.stroke(
                    conn,
                    with: .color(Color(rgba: col)),
                    style: StrokeStyle(
                        lineWidth: max(1.5, CGFloat(shape.strokeWidth) * viewport.zoom),
                        lineCap: .round,
                        dash: shape.dashPattern == .dashed ? [8 * viewport.zoom, 6 * viewport.zoom] : (shape.dashPattern == .dotted ? [2 * viewport.zoom, 5 * viewport.zoom] : [])
                    )
                )
                continue
            }

            let tl = viewport.canvasToView(Vec2(shape.rect.x, shape.rect.y))
            let rect = CGRect(
                x: tl.x,
                y: tl.y,
                width: CGFloat(shape.rect.width) * viewport.zoom,
                height: CGFloat(shape.rect.height) * viewport.zoom
            )
            let path = Self.shapePath(for: shape.kind, in: rect)
            if let fill = shape.fillColor {
                ctx.fill(path, with: .color(Color(rgba: fill).opacity(0.36)))
            }
            if shape.strokeWidth > 0 {
                let strokeRGBA = (palette.isDark && contentMatchesTheme) ? shape.strokeColor.invertedForDarkPaper() : shape.strokeColor
                let style = StrokeStyle(
                    lineWidth: CGFloat(shape.strokeWidth) * viewport.zoom,
                    lineCap: .round,
                    lineJoin: .round,
                    dash: shape.dashPattern == .dashed ? [8 * viewport.zoom, 6 * viewport.zoom] : (shape.dashPattern == .dotted ? [2 * viewport.zoom, 5 * viewport.zoom] : [])
                )
                ctx.stroke(path, with: .color(Color(rgba: strokeRGBA)), style: style)
            }

            if let label = shape.labelText, !label.isEmpty {
                let textCol: Color = {
                    if let fill = shape.fillColor {
                        let lum = 0.2126 * fill.r + 0.7152 * fill.g + 0.0722 * fill.b
                        return lum > 0.52 ? .black : .white
                    }
                    return (palette.isDark && contentMatchesTheme) ? .white : .black
                }()
                let t = Text(label)
                    .font(.system(size: max(10, 14 * viewport.zoom), weight: .medium))
                    .foregroundStyle(textCol)
                ctx.draw(t, at: CGPoint(x: rect.midX, y: rect.midY), anchor: .center)
            }
        }
    }

    public static func shapePath(for kind: GeometricShapeKind, in rect: CGRect) -> Path {
        var path = Path()
        switch kind {
        case .rectangle:
            path.addRect(rect)
        case .circle:
            path.addEllipse(in: rect)
        case .triangle:
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
        case .diamond:
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
            path.closeSubpath()
        case .hexagon:
            let dx = rect.width * 0.25
            path.move(to: CGPoint(x: rect.minX + dx, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX - dx, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX - dx, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX + dx, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
            path.closeSubpath()
        case .star:
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let outerR = min(rect.width, rect.height) * 0.5
            let innerR = outerR * 0.42
            for i in 0..<10 {
                let r = (i % 2 == 0) ? outerR : innerR
                let angle = (Double(i) * .pi / 5.0) - (.pi * 0.5)
                let pt = CGPoint(x: center.x + CGFloat(cos(angle)) * r, y: center.y + CGFloat(sin(angle)) * r)
                if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
            }
            path.closeSubpath()
        case .connector:
            path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        }
        return path
    }

    // MARK: - Patterned Active-Recall Tape Strips

    private func drawTapes(in ctx: inout GraphicsContext) {
        for tape in document.tapes {
            let pts = tape.pathPoints.map { viewport.canvasToView($0) }
            guard pts.count >= 2 else { continue }
            let thickness = CGFloat(tape.thickness) * viewport.zoom

            var path = Path()
            path.move(to: pts[0])
            if pts.count == 2 {
                path.addLine(to: pts[1])
            } else {
                for i in 1..<(pts.count - 1) {
                    let mid = CGPoint(x: (pts[i].x + pts[i + 1].x) * 0.5, y: (pts[i].y + pts[i + 1].y) * 0.5)
                    path.addQuadCurve(to: mid, control: pts[i])
                }
                if let last = pts.last { path.addLine(to: last) }
            }

            if tape.isRevealed {
                ctx.stroke(
                    path,
                    with: .color(Color(rgba: tape.color).opacity(0.18)),
                    style: StrokeStyle(lineWidth: thickness, lineCap: .round, lineJoin: .round, dash: [6 * viewport.zoom, 5 * viewport.zoom])
                )
                continue
            }

            // Opaque primary tape brush stroke body
            ctx.stroke(
                path,
                with: .color(Color(rgba: tape.color)),
                style: StrokeStyle(lineWidth: thickness, lineCap: .round, lineJoin: .round)
            )

            // Pattern accent overlay matching Notability Study Tape
            switch tape.pattern {
            case .solid:
                break
            case .diagonalStripes:
                ctx.stroke(
                    path,
                    with: .color(Color.white.opacity(0.28)),
                    style: StrokeStyle(lineWidth: thickness * 0.72, lineCap: .butt, lineJoin: .round, dash: [6 * viewport.zoom, 6 * viewport.zoom])
                )
            case .checkerboard:
                ctx.stroke(
                    path,
                    with: .color(Color.black.opacity(0.22)),
                    style: StrokeStyle(lineWidth: thickness * 0.5, lineCap: .butt, lineJoin: .round, dash: [thickness * 0.5, thickness * 0.5])
                )
            case .dots:
                ctx.stroke(
                    path,
                    with: .color(Color.white.opacity(0.45)),
                    style: StrokeStyle(lineWidth: max(2, thickness * 0.25), lineCap: .round, lineJoin: .round, dash: [1, max(8, thickness * 0.55)])
                )
            case .crosshatch:
                ctx.stroke(
                    path,
                    with: .color(Color.white.opacity(0.32)),
                    style: StrokeStyle(lineWidth: thickness * 0.85, lineCap: .butt, lineJoin: .round, dash: [2 * viewport.zoom, 6 * viewport.zoom])
                )
            }
        }
    }
}

/// Separate opaque paper backing layer placed BEHIND imported PDF pages so PDFs are never covered.
public struct PaperBackgroundFillLayer: View {
    public let document: VeritasDocument
    public let palette: VeritasThemePalette
    public let viewport: CanvasViewportTransform

    public init(document: VeritasDocument, palette: VeritasThemePalette, viewport: CanvasViewportTransform) {
        self.document = document
        self.palette = palette
        self.viewport = viewport
    }

    private var effectivePaperBackground: Color {
        if palette.isDark {
            return Color(rgba: palette.defaultPaperBackground)
        }
        return Color(rgba: document.paperColor.lightColor)
    }

    public var body: some View {
        Canvas { ctx, size in
            ctx.fill(
                Path(CGRect(origin: .zero, size: size)),
                with: .color(document.layoutMode == .whiteboard ? effectivePaperBackground : palette.libraryBackground)
            )
            if document.layoutMode != .whiteboard {
                var cumulativeY = 0.0
                for page in document.pages {
                    let screenOrigin = viewport.canvasToView(Vec2(0, cumulativeY))
                    let screenW = CGFloat(page.width) * viewport.zoom
                    let screenH = CGFloat(page.height) * viewport.zoom
                    let pageRect = CGRect(x: screenOrigin.x, y: screenOrigin.y, width: screenW, height: screenH)
                    if pageRect.intersects(CGRect(origin: .zero, size: size)) {
                        ctx.fill(Path(pageRect), with: .color(effectivePaperBackground))
                    }
                    cumulativeY += page.height + 16.0
                }
            }
        }
        .allowsHitTesting(false)
    }
}
