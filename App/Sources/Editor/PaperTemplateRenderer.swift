import SwiftUI
import PDFKit
import DocumentModel
import InkEngineMath

/// Procedural Notability-matched paper background renderer (Dot, College/Narrow/Wide Rule, Grid, Cornell, Isometric, PDF underlay).
public struct PaperCanvasUnderlayView: View {
    public let document: VeritasDocument
    public let palette: VeritasThemePalette
    public let viewport: CanvasViewportTransform
    public let assetDirectory: URL
    public let highlightedHitRect: (pageIndex: Int, normRect: RectD)?

    public init(
        document: VeritasDocument,
        palette: VeritasThemePalette,
        viewport: CanvasViewportTransform,
        assetDirectory: URL,
        highlightedHitRect: (pageIndex: Int, normRect: RectD)?
    ) {
        self.document = document
        self.palette = palette
        self.viewport = viewport
        self.assetDirectory = assetDirectory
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
        return Color(red: 0.72, green: 0.75, blue: 0.80, opacity: 0.55)
    }

    public var body: some View {
        Canvas { ctx, size in
            // 1. Canvas gutter fill
            ctx.fill(
                Path(CGRect(origin: .zero, size: size)),
                with: .color(document.layoutMode == .whiteboard ? effectivePaperBackground : palette.libraryBackground)
            )

            // 2. Whiteboard infinite pattern or paged sheets
            if document.layoutMode == .whiteboard {
                drawInfiniteDotOrPattern(in: &ctx, size: size, pattern: document.paperPattern)
            } else {
                var cumulativeY = 0.0
                for (idx, page) in document.pages.enumerated() {
                    let screenOrigin = viewport.canvasToView(Vec2(0, cumulativeY))
                    let screenW = CGFloat(page.width) * viewport.zoom
                    let screenH = CGFloat(page.height) * viewport.zoom
                    let pageRect = CGRect(x: screenOrigin.x, y: screenOrigin.y, width: screenW, height: screenH)

                    if pageRect.intersects(CGRect(origin: .zero, size: size)) {
                        ctx.fill(Path(pageRect), with: .color(effectivePaperBackground))
                        ctx.stroke(Path(pageRect), with: .color(palette.cardBorder), lineWidth: 1.0)
                        drawPagePattern(in: &ctx, rect: pageRect, pattern: document.paperPattern, marginNarrow: document.narrowMargins)
                    }

                    // Search match bounding-box highlight
                    if let hit = highlightedHitRect, hit.pageIndex == idx {
                        let highlightRect = CGRect(
                            x: pageRect.minX + CGFloat(hit.normRect.x) * pageRect.width,
                            y: pageRect.minY + CGFloat(hit.normRect.y) * pageRect.height,
                            width: max(20, CGFloat(hit.normRect.width) * pageRect.width),
                            height: max(14, CGFloat(hit.normRect.height) * pageRect.height)
                        )
                        ctx.fill(
                            Path(roundedRect: highlightRect, cornerRadius: 4),
                            with: .color(Color.yellow.opacity(0.45))
                        )
                        ctx.stroke(
                            Path(roundedRect: highlightRect, cornerRadius: 4),
                            with: .color(Color.orange),
                            lineWidth: 2.0
                        )
                    }

                    cumulativeY += page.height + 16.0
                }
            }

            // 3. Geometric Shapes & Tapes rendered directly on canvas transform
            drawShapes(in: &ctx)
            drawTapes(in: &ctx)
        }
        .allowsHitTesting(false)
    }

    private func drawInfiniteDotOrPattern(in ctx: inout GraphicsContext, size: CGSize, pattern: PaperTemplatePattern) {
        let spacingCanvas: CGFloat = (pattern == .dotsSmall || pattern == .gridSmall) ? 18.0 : 28.0
        let screenStep = spacingCanvas * viewport.zoom
        guard screenStep > 5.0 else { return }

        let startX = viewport.offset.x.truncatingRemainder(dividingBy: screenStep)
        let startY = viewport.offset.y.truncatingRemainder(dividingBy: screenStep)
        let color = effectivePatternColor

        if pattern == .dotsSmall || pattern == .dotsMedium {
            let r = max(0.9, min(2.0, 1.15 * viewport.zoom))
            var x = startX
            while x < size.width {
                var y = startY
                while y < size.height {
                    let dotRect = CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)
                    ctx.fill(Path(ellipseIn: dotRect), with: .color(color))
                    y += screenStep
                }
                x += screenStep
            }
        } else {
            drawPagePattern(in: &ctx, rect: CGRect(origin: .zero, size: size), pattern: pattern, marginNarrow: document.narrowMargins)
        }
    }

    private func drawPagePattern(in ctx: inout GraphicsContext, rect: CGRect, pattern: PaperTemplatePattern, marginNarrow: Bool) {
        let color = effectivePatternColor
        let z = viewport.zoom
        guard pattern != .blank else { return }

        var gridPath = Path()
        switch pattern {
        case .blank:
            break
        case .dotsSmall, .dotsMedium:
            let step = (pattern == .dotsSmall ? 18.0 : 26.0) * z
            guard step >= 4.0 else { return }
            let r = max(0.8, min(1.8, 1.1 * z))
            var x = rect.minX + step * 0.5
            while x < rect.maxX {
                var y = rect.minY + step * 0.5
                while y < rect.maxY {
                    ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)), with: .color(color))
                    y += step
                }
                x += step
            }
        case .linesNarrow, .linesCollege, .linesWide, .cornell:
            let step: CGFloat
            switch pattern {
            case .linesNarrow: step = 20.0 * z
            case .linesWide: step = 32.0 * z
            default: step = 25.0 * z
            }
            var y = rect.minY + (pattern == .cornell ? 96.0 * z : 64.0 * z)
            while y < rect.maxY - 24 * z {
                gridPath.move(to: CGPoint(x: rect.minX, y: y))
                gridPath.addLine(to: CGPoint(x: rect.maxX, y: y))
                y += step
            }
            ctx.stroke(gridPath, with: .color(color), lineWidth: max(0.6, 0.8 * z))

            // Vertical margin rule
            let marginX = rect.minX + (pattern == .cornell ? 150.0 : (marginNarrow ? 28.0 : 54.0)) * z
            var marginPath = Path()
            marginPath.move(to: CGPoint(x: marginX, y: rect.minY))
            marginPath.addLine(to: CGPoint(x: marginX, y: rect.maxY))
            ctx.stroke(marginPath, with: .color(Color.red.opacity(palette.isDark ? 0.40 : 0.32)), lineWidth: max(0.8, 1.0 * z))

        case .gridSmall, .gridEngineering, .isometric:
            let step = (pattern == .gridSmall ? 18.0 : 25.0) * z
            guard step >= 4.0 else { return }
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
            ctx.stroke(gridPath, with: .color(color), lineWidth: max(0.5, 0.75 * z))
        }
    }

    private func drawShapes(in ctx: inout GraphicsContext) {
        for shape in document.shapes {
            let tl = viewport.canvasToView(Vec2(shape.rect.x, shape.rect.y))
            let rect = CGRect(
                x: tl.x,
                y: tl.y,
                width: CGFloat(shape.rect.width) * viewport.zoom,
                height: CGFloat(shape.rect.height) * viewport.zoom
            )
            let path = shapePath(for: shape.kind, in: rect)
            if let fill = shape.fillColor {
                let c = (palette.isDark && !shape.strokeColor.r.isNaN) ? fill : fill
                ctx.fill(path, with: .color(Color(rgba: c)))
            }
            let strokeRGBA = (palette.isDark) ? shape.strokeColor.invertedForDarkPaper() : shape.strokeColor
            let style = StrokeStyle(
                lineWidth: CGFloat(shape.strokeWidth) * viewport.zoom,
                lineCap: .round,
                lineJoin: .round,
                dash: shape.dashPattern == .dashed ? [8 * viewport.zoom, 6 * viewport.zoom] : (shape.dashPattern == .dotted ? [2 * viewport.zoom, 5 * viewport.zoom] : [])
            )
            ctx.stroke(path, with: .color(Color(rgba: strokeRGBA)), style: style)
        }
    }

    private func shapePath(for kind: GeometricShapeKind, in rect: CGRect) -> Path {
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
            path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        }
        return path
    }

    private func drawTapes(in ctx: inout GraphicsContext) {
        for tape in document.tapes where !tape.isRevealed {
            let p1 = viewport.canvasToView(tape.start)
            let p2 = viewport.canvasToView(tape.end)
            var path = Path()
            path.move(to: p1)
            path.addLine(to: p2)
            ctx.stroke(
                path,
                with: .color(Color(rgba: tape.color)),
                style: StrokeStyle(lineWidth: CGFloat(tape.thickness) * viewport.zoom, lineCap: .butt)
            )
            // Subtle diagonal active-recall hatch texture
            ctx.stroke(
                path,
                with: .color(Color.white.opacity(0.24)),
                style: StrokeStyle(
                    lineWidth: CGFloat(tape.thickness * 0.72) * viewport.zoom,
                    lineCap: .butt,
                    dash: [6 * viewport.zoom, 6 * viewport.zoom]
                )
            )
        }
    }
}
