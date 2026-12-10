import SwiftUI
import UIKit
import DocumentModel

/// Procedural paper background renderer (Dot, College/Narrow/Wide Rule, Grid, Cornell, Isometric),
/// template preview thumbnails, geometric shapes (with centered wrapped text labels), tileable patterned tape strips,
/// embedded images/scans, and search match bounding box highlights.
public struct PaperCanvasUnderlayView: View {
    public let document: VeritasDocument
    public let palette: VeritasThemePalette
    public let viewport: CanvasViewportTransform
    public let contentMatchesTheme: Bool
    public let highlightedHitRect: (pageIndex: Int, normRect: RectD)?
    public let assetDirectory: URL?
    public let stickersDirectory: URL?
    public let liveShapeOverride: (id: UUID, rect: RectD, rotation: Double)?
    public let liveArrowOverride: (id: UUID, start: Vec2, end: Vec2, control: Vec2?)?
    public let liveStickerOverride: (id: UUID, rect: RectD)?
    public let lassoShiftedShapeIDs: Set<UUID>
    public let lassoShiftedStickerIDs: Set<UUID>
    public let lassoShiftedTapeIDs: Set<UUID>
    public let lassoDragTranslation: Vec2
    public let committedShapeOverrides: [UUID: ShapeObject]
    public let committedStickerOverrides: [UUID: RectD]
    public let filterElementsAboveInk: Bool?
    public let includePattern: Bool
    public let includeElements: Bool
    public let onlyItemID: UUID?
    public let filterExactZOrder: Double?
    public let editingShapeLabelID: UUID?

    public init(
        document: VeritasDocument,
        palette: VeritasThemePalette,
        viewport: CanvasViewportTransform,
        contentMatchesTheme: Bool = true,
        highlightedHitRect: (pageIndex: Int, normRect: RectD)?,
        assetDirectory: URL? = nil,
        stickersDirectory: URL? = nil,
        liveShapeOverride: (id: UUID, rect: RectD, rotation: Double)? = nil,
        liveArrowOverride: (id: UUID, start: Vec2, end: Vec2, control: Vec2?)? = nil,
        liveStickerOverride: (id: UUID, rect: RectD)? = nil,
        lassoShiftedShapeIDs: Set<UUID> = [],
        lassoShiftedStickerIDs: Set<UUID> = [],
        lassoShiftedTapeIDs: Set<UUID> = [],
        lassoDragTranslation: Vec2 = .zero,
        committedShapeOverrides: [UUID: ShapeObject] = [:],
        committedStickerOverrides: [UUID: RectD] = [:],
        filterElementsAboveInk: Bool? = false,
        includePattern: Bool = true,
        includeElements: Bool = true,
        onlyItemID: UUID? = nil,
        filterExactZOrder: Double? = nil,
        editingShapeLabelID: UUID? = nil
    ) {
        self.document = document
        self.palette = palette
        self.viewport = viewport
        self.contentMatchesTheme = contentMatchesTheme
        self.highlightedHitRect = highlightedHitRect
        self.assetDirectory = assetDirectory
        self.stickersDirectory = stickersDirectory
        self.liveShapeOverride = liveShapeOverride
        self.liveArrowOverride = liveArrowOverride
        self.liveStickerOverride = liveStickerOverride
        self.lassoShiftedShapeIDs = lassoShiftedShapeIDs
        self.lassoShiftedStickerIDs = lassoShiftedStickerIDs
        self.lassoShiftedTapeIDs = lassoShiftedTapeIDs
        self.lassoDragTranslation = lassoDragTranslation
        self.committedShapeOverrides = committedShapeOverrides
        self.committedStickerOverrides = committedStickerOverrides
        self.filterElementsAboveInk = filterElementsAboveInk
        self.includePattern = includePattern
        self.includeElements = includeElements
        self.onlyItemID = onlyItemID
        self.filterExactZOrder = filterExactZOrder
        self.editingShapeLabelID = editingShapeLabelID
    }

    private var isPaperDark: Bool {
        document.paperColor.isDarkPaper
    }

    private var effectivePaperBackground: Color {
        Color(rgba: document.paperColor.lightColor)
    }

    private var effectivePatternColor: Color {
        Color(rgba: document.paperColor.patternColor)
    }

    public var body: some View {
        Canvas { ctx, size in
            // Background paper grid/lines/dots only when drawing the base underlay (or unfiltered)
            if includePattern && onlyItemID == nil && filterElementsAboveInk != true {
                if document.layoutMode == .whiteboard {
                    Self.drawInfiniteDotOrPattern(
                        in: &ctx,
                        size: size,
                        pattern: document.paperPattern,
                        viewport: viewport,
                        patternColor: effectivePatternColor,
                        isDark: isPaperDark,
                        narrowMargins: document.narrowMargins
                    )
                    if let hit = highlightedHitRect {
                        let highlightRect: CGRect
                        if document.pages.indices.contains(hit.pageIndex),
                           document.pages[hit.pageIndex].pdfAssetFilename != nil,
                           let ox = document.pages[hit.pageIndex].originX,
                           let oy = document.pages[hit.pageIndex].originY {
                            let p = document.pages[hit.pageIndex]
                            let tl = viewport.canvasToView(Vec2(ox + hit.normRect.x * p.width, oy + hit.normRect.y * p.height))
                            let hw = max(24, CGFloat(hit.normRect.width * p.width) * viewport.zoom)
                            let hh = max(16, CGFloat(hit.normRect.height * p.height) * viewport.zoom)
                            highlightRect = CGRect(x: tl.x, y: tl.y, width: hw, height: hh)
                        } else {
                            let wbW = max(1.0, document.pages.first?.width ?? 4096.0)
                            let wbH = max(1.0, document.pages.first?.height ?? 4096.0)
                            let tl = viewport.canvasToView(Vec2(hit.normRect.x * wbW, hit.normRect.y * wbH))
                            let hw = max(24, CGFloat(hit.normRect.width * wbW) * viewport.zoom)
                            let hh = max(16, CGFloat(hit.normRect.height * wbH) * viewport.zoom)
                            highlightRect = CGRect(x: tl.x, y: tl.y, width: hw, height: hh)
                        }
                        ctx.fill(Path(roundedRect: highlightRect, cornerRadius: 4), with: .color(Color.yellow.opacity(0.45)))
                        ctx.stroke(Path(roundedRect: highlightRect, cornerRadius: 4), with: .color(Color.orange), lineWidth: 2.0)
                    }
                } else {
                    var cumulativeY = 0.0
                    for (idx, page) in document.pages.enumerated() {
                        let screenOrigin = viewport.canvasToView(Vec2(0, cumulativeY))
                        let screenW = CGFloat(page.width) * viewport.zoom
                        let screenH = CGFloat(page.height) * viewport.zoom
                        let pageRect = CGRect(x: screenOrigin.x, y: screenOrigin.y, width: screenW, height: screenH)

                        if pageRect.intersects(CGRect(origin: .zero, size: size)) {
                            if page.pdfAssetFilename == nil {
                                Self.drawPagePattern(
                                    in: &ctx,
                                    rect: pageRect,
                                    pattern: document.paperPattern,
                                    zoom: viewport.zoom,
                                    patternColor: effectivePatternColor,
                                    isDark: isPaperDark,
                                    marginNarrow: document.narrowMargins
                                )
                            }
                            ctx.stroke(Path(pageRect), with: .color(palette.cardBorder), lineWidth: 1.0)
                        }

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
            }

            // Interleaved Elements sorted by unified zOrder (Images, Stickers, Shapes)
            if includeElements {
                drawOrderedElements(in: &ctx)
            }
        }
        .allowsHitTesting(false)
        .transaction { $0.animation = nil }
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

        case .music:
            let m = rect.width * 0.085
            let left = rect.minX + m
            let right = rect.maxX - m
            let lineSpacing = max(3.5, 6.2 * zoom)
            let staffGap = max(18.0, 32.0 * zoom)
            let staffSpan = lineSpacing * 4.0 + staffGap
            var topY = rect.minY + max(28.0, 56.0 * zoom)
            while topY + lineSpacing * 4.0 < rect.maxY - 24.0 * zoom {
                for line in 0..<5 {
                    let y = topY + CGFloat(line) * lineSpacing
                    gridPath.move(to: CGPoint(x: left, y: y))
                    gridPath.addLine(to: CGPoint(x: right, y: y))
                }
                topY += staffSpan
            }
            ctx.stroke(gridPath, with: .color(patternColor), lineWidth: max(0.55, 0.75 * zoom))

        case .checklist:
            let m = rect.width * (marginNarrow ? 0.05 : 0.085)
            let left = rect.minX + m
            let right = rect.maxX - m
            let step = max(14.0, 28.0 * zoom)
            let boxSize = step * 0.48
            var y = rect.minY + max(32.0, 64.0 * zoom)
            var boxes = Path()
            while y < rect.maxY - 20.0 * zoom {
                gridPath.move(to: CGPoint(x: left + boxSize + 10 * zoom, y: y))
                gridPath.addLine(to: CGPoint(x: right, y: y))
                let bx = left
                let by = y - boxSize * 0.85
                boxes.addRoundedRect(in: CGRect(x: bx, y: by, width: boxSize, height: boxSize), cornerSize: CGSize(width: 2.5 * zoom, height: 2.5 * zoom))
                y += step
            }
            ctx.stroke(gridPath, with: .color(patternColor), lineWidth: max(0.55, 0.75 * zoom))
            ctx.stroke(boxes, with: .color(patternColor.opacity(0.95)), lineWidth: max(0.7, 1.0 * zoom))

        case .penmanship:
            let m = rect.width * 0.075
            let left = rect.minX + m
            let right = rect.maxX - m
            let row = max(24.0, 48.0 * zoom)
            var midDashed = Path()
            var y = rect.minY + max(28.0, 56.0 * zoom)
            while y + row < rect.maxY - 18.0 * zoom {
                let top = y
                let mid = y + row * 0.42
                let base = y + row * 0.84
                gridPath.move(to: CGPoint(x: left, y: top))
                gridPath.addLine(to: CGPoint(x: right, y: top))
                gridPath.move(to: CGPoint(x: left, y: base))
                gridPath.addLine(to: CGPoint(x: right, y: base))
                midDashed.move(to: CGPoint(x: left, y: mid))
                midDashed.addLine(to: CGPoint(x: right, y: mid))
                y += row + max(10.0, 20.0 * zoom)
            }
            ctx.stroke(gridPath, with: .color(patternColor), lineWidth: max(0.6, 0.85 * zoom))
            ctx.stroke(midDashed, with: .color(patternColor.opacity(0.85)), style: StrokeStyle(lineWidth: max(0.5, 0.7 * zoom), dash: [4 * zoom, 4 * zoom]))

        case .dayPlanner:
            let m = rect.width * 0.075
            let left = rect.minX + m
            let right = rect.maxX - m
            let top = rect.minY + max(28.0, 56.0 * zoom)
            let bottom = rect.maxY - max(24.0, 44.0 * zoom)
            let gutter = left + (right - left) * 0.56
            let row = max(14.0, (bottom - top) / 14.0)
            var y = top
            while y <= bottom + 1 {
                gridPath.move(to: CGPoint(x: left, y: y))
                gridPath.addLine(to: CGPoint(x: right, y: y))
                y += row
            }
            var divPath = Path()
            divPath.move(to: CGPoint(x: gutter, y: top))
            divPath.addLine(to: CGPoint(x: gutter, y: bottom))
            ctx.stroke(gridPath, with: .color(patternColor), lineWidth: max(0.55, 0.75 * zoom))
            ctx.stroke(divPath, with: .color(Color.red.opacity(isDark ? 0.42 : 0.35)), lineWidth: max(0.8, 1.0 * zoom))

        case .weekPlanner:
            let m = rect.width * 0.07
            let area = CGRect(x: rect.minX + m, y: rect.minY + max(28.0, 56.0 * zoom), width: max(40, rect.width - m * 2), height: max(40, rect.height - max(48, 96 * zoom)))
            let cols = 2
            let rows = 4
            let cw = area.width / CGFloat(cols)
            let ch = area.height / CGFloat(rows)
            for c in 0..<cols {
                for r in 0..<rows {
                    let cell = CGRect(x: area.minX + CGFloat(c) * cw + 4 * zoom, y: area.minY + CGFloat(r) * ch + 4 * zoom, width: max(8, cw - 8 * zoom), height: max(8, ch - 8 * zoom))
                    gridPath.addRoundedRect(in: cell, cornerSize: CGSize(width: 4 * zoom, height: 4 * zoom))
                    let hdr = cell.minY + min(cell.height * 0.28, 18 * zoom)
                    gridPath.move(to: CGPoint(x: cell.minX, y: hdr))
                    gridPath.addLine(to: CGPoint(x: cell.maxX, y: hdr))
                }
            }
            ctx.stroke(gridPath, with: .color(patternColor), lineWidth: max(0.6, 0.85 * zoom))

        case .storyboard:
            let m = rect.width * 0.08
            let area = CGRect(x: rect.minX + m, y: rect.minY + max(28.0, 56.0 * zoom), width: max(40, rect.width - m * 2), height: max(40, rect.height - max(48, 96 * zoom)))
            let cols = 2
            let rows = 3
            let cw = area.width / CGFloat(cols)
            let ch = area.height / CGFloat(rows)
            for c in 0..<cols {
                for r in 0..<rows {
                    let frameW = max(12, cw - 12 * zoom)
                    let frameH = max(10, (ch - 20 * zoom) * 0.72)
                    let fx = area.minX + CGFloat(c) * cw + 6 * zoom
                    let fy = area.minY + CGFloat(r) * ch + 6 * zoom
                    gridPath.addRect(CGRect(x: fx, y: fy, width: frameW, height: frameH))
                    let lineY = fy + frameH + 8 * zoom
                    if lineY < area.minY + CGFloat(r + 1) * ch {
                        gridPath.move(to: CGPoint(x: fx, y: lineY))
                        gridPath.addLine(to: CGPoint(x: fx + frameW, y: lineY))
                    }
                }
            }
            ctx.stroke(gridPath, with: .color(patternColor), lineWidth: max(0.65, 0.9 * zoom))
        }
    }

    private func drawOrderedElements(in ctx: inout GraphicsContext) {
        enum OrderedKind {
            case image(VeritasImageObject)
            case sticker(StickerObject)
            case shape(ShapeObject)
            var zOrder: Double {
                switch self {
                case .image(let img): return img.zOrder
                case .sticker(let st): return st.zOrder
                case .shape(let sh): return sh.zOrder
                }
            }
        }
        var items: [OrderedKind] = []
        items.reserveCapacity(document.images.count + document.stickers.count + document.shapes.count)
        let inkZ = document.inkZOrder
        for img in document.images {
            if let only = onlyItemID {
                if img.id != only { continue }
            } else if let exactZ = filterExactZOrder {
                if abs(img.zOrder - exactZ) > 0.001 { continue }
            } else if let above = filterElementsAboveInk, (img.zOrder > inkZ) != above {
                continue
            }
            items.append(.image(img))
        }
        for st in document.stickers {
            if let only = onlyItemID {
                if st.id != only { continue }
            } else if let exactZ = filterExactZOrder {
                if abs(st.zOrder - exactZ) > 0.001 { continue }
            } else if let above = filterElementsAboveInk, (st.zOrder > inkZ) != above {
                continue
            }
            items.append(.sticker(st))
        }
        for sh in document.shapes {
            if let only = onlyItemID {
                if sh.id != only { continue }
            } else if let exactZ = filterExactZOrder {
                if abs(sh.zOrder - exactZ) > 0.001 { continue }
            } else if let above = filterElementsAboveInk, (sh.zOrder > inkZ) != above {
                continue
            }
            items.append(.shape(sh))
        }
        items.sort { $0.zOrder < $1.zOrder }
        for item in items {
            switch item {
            case .image(let img):
                drawSingleEmbeddedImage(img, in: &ctx)
            case .sticker(let st):
                drawSingleSticker(st, in: &ctx)
            case .shape(let sh):
                drawSingleShape(sh, in: &ctx)
            }
        }
    }

    // MARK: - Embedded Photos & Scanned Document Images

    private static let imageCache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 96
        return c
    }()

    private func drawEmbeddedImages(in ctx: inout GraphicsContext) {
        guard !document.images.isEmpty else { return }
        for imgObj in document.images {
            drawSingleEmbeddedImage(imgObj, in: &ctx)
        }
    }

    private func drawSingleEmbeddedImage(_ imgObj: VeritasImageObject, in ctx: inout GraphicsContext) {
        guard let assetDirectory else { return }
        let fileURL = assetDirectory.appendingPathComponent(imgObj.assetFilename)
        let cacheKey = fileURL.path as NSString
        let uiImage: UIImage?
        if let cached = Self.imageCache.object(forKey: cacheKey) {
            uiImage = cached
        } else if let loaded = UIImage(contentsOfFile: fileURL.path) {
            Self.imageCache.setObject(loaded, forKey: cacheKey)
            uiImage = loaded
        } else {
            uiImage = nil
        }
        guard let uiImage else { return }

        let tl = viewport.canvasToView(Vec2(imgObj.rect.x, imgObj.rect.y))
        let rect = CGRect(
            x: tl.x,
            y: tl.y,
            width: CGFloat(imgObj.rect.width) * viewport.zoom,
            height: CGFloat(imgObj.rect.height) * viewport.zoom
        )
        ctx.drawLayer { layer in
            if abs(imgObj.rotation) > 1e-4 {
                layer.translateBy(x: rect.midX, y: rect.midY)
                layer.rotate(by: .radians(imgObj.rotation))
                layer.translateBy(x: -rect.midX, y: -rect.midY)
            }
            layer.draw(Image(uiImage: uiImage), in: rect)
        }
    }

    private func drawStickers(in ctx: inout GraphicsContext) {
        guard !document.stickers.isEmpty else { return }
        for sticker in document.stickers {
            drawSingleSticker(sticker, in: &ctx)
        }
    }

    private func drawSingleSticker(_ sticker: StickerObject, in ctx: inout GraphicsContext) {
        let committedRect = committedStickerOverrides[sticker.id]
        var effRect = committedRect ?? sticker.rect
        if let live = liveStickerOverride, live.id == sticker.id {
            effRect = live.rect
        } else if committedRect == nil, lassoShiftedStickerIDs.contains(sticker.id), !sticker.isLocked {
            effRect.x += lassoDragTranslation.x
            effRect.y += lassoDragTranslation.y
        }
        let tl = viewport.canvasToView(Vec2(effRect.x, effRect.y))
        let rect = CGRect(
            x: tl.x,
            y: tl.y,
            width: CGFloat(effRect.width) * viewport.zoom,
            height: CGFloat(effRect.height) * viewport.zoom
        )

        let uiImage: UIImage?
        if let customFile = sticker.customAssetFilename {
            let candidateDirs = [assetDirectory, stickersDirectory].compactMap { $0 }
            var found: UIImage?
            for dir in candidateDirs {
                let url = dir.appendingPathComponent(customFile)
                let key = url.path as NSString
                if let cached = Self.imageCache.object(forKey: key) {
                    found = cached; break
                } else if let loaded = UIImage(contentsOfFile: url.path) {
                    Self.imageCache.setObject(loaded, forKey: key)
                    found = loaded; break
                }
            }
            uiImage = found
        } else if let builtIn = VeritasBuiltInSticker(rawValue: sticker.stickerKind) {
            let targetRenderW = max(120, min(640, rect.width))
            let bucket = Int((targetRenderW / 80.0).rounded()) * 80
            let key = "builtin_\(builtIn.rawValue)_\(bucket)" as NSString
            if let cached = Self.imageCache.object(forKey: key) {
                uiImage = cached
            } else {
                let rendered = builtIn.image(width: CGFloat(max(120, bucket)), scale: 2.0)
                Self.imageCache.setObject(rendered, forKey: key)
                uiImage = rendered
            }
        } else {
            uiImage = nil
        }

        guard let uiImage else { return }
        ctx.drawLayer { layer in
            if abs(sticker.rotation) > 1e-4 {
                layer.translateBy(x: rect.midX, y: rect.midY)
                layer.rotate(by: .radians(sticker.rotation))
                layer.translateBy(x: -rect.midX, y: -rect.midY)
            }
            layer.draw(Image(uiImage: uiImage), in: rect)
        }
    }

    // MARK: - Shapes, Active Tool Texture & Non-Overlapping Highlighters

    private static let pencilTileCache = NSCache<NSString, UIImage>()

    public static func makePencilTileImage(baseColor: ColorRGBA) -> UIImage {
        let key = "pen_\(Int(baseColor.r * 255))-\(Int(baseColor.g * 255))-\(Int(baseColor.b * 255))" as NSString
        if let cached = pencilTileCache.object(forKey: key) {
            return cached
        }
        let tileSide: CGFloat = 32.0
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2.0
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: tileSide, height: tileSide), format: format)
        let img = renderer.image { ctx in
            let cg = ctx.cgContext
            var seed: UInt64 = 0x5A17_9921_3F0B_44D1
            func rnd() -> Double {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                return Double((seed >> 33) & 0xFFFF) / 65535.0
            }
            for _ in 0..<380 {
                let px = rnd() * Double(tileSide)
                let py = rnd() * Double(tileSide)
                let a = 0.26 + 0.58 * rnd()
                let rad = 0.28 + 0.46 * rnd()
                cg.setFillColor(UIColor(red: CGFloat(baseColor.r), green: CGFloat(baseColor.g), blue: CGFloat(baseColor.b), alpha: CGFloat(a)).cgColor)
                cg.fillEllipse(in: CGRect(x: px - rad, y: py - rad, width: rad * 2, height: rad * 2))
            }
        }
        pencilTileCache.setObject(img, forKey: key)
        return img
    }

    private func drawShapes(in ctx: inout GraphicsContext) {
        for rawShape in document.shapes {
            drawSingleShape(rawShape, in: &ctx)
        }
    }

    private func drawSingleShape(_ inputShape: ShapeObject, in ctx: inout GraphicsContext) {
        let rawShape = committedShapeOverrides[inputShape.id] ?? inputShape
        var shape = rawShape
        if let ov = liveShapeOverride, ov.id == shape.id {
            if !shape.erasedPaths.isEmpty {
                shape.erasedPaths = Self.transformErasedPaths(
                    shape.erasedPaths,
                    fromRect: rawShape.rect,
                    fromRotation: rawShape.rotation,
                    toRect: ov.rect,
                    toRotation: ov.rotation
                )
            }
            shape.rect = ov.rect
            shape.rotation = ov.rotation
        } else if let aov = liveArrowOverride, aov.id == shape.id {
            let oldStart = rawShape.lineStart ?? Vec2(rawShape.rect.x, rawShape.rect.y)
            let delta = aov.start - oldStart
            if !shape.erasedPaths.isEmpty && (aov.end - (rawShape.lineEnd ?? oldStart)).distance(to: delta) < 1e-3 {
                for idx in shape.erasedPaths.indices {
                    shape.erasedPaths[idx].points = shape.erasedPaths[idx].points.map { $0 + delta }
                }
            }
            shape.lineStart = aov.start
            shape.lineEnd = aov.end
            shape.controlPoint = aov.control
        } else if lassoShiftedShapeIDs.contains(shape.id) && !shape.isLocked && committedShapeOverrides[inputShape.id] == nil {
            shape.rect.x += lassoDragTranslation.x
            shape.rect.y += lassoDragTranslation.y
            if let ls = shape.lineStart, let le = shape.lineEnd {
                shape.lineStart = ls + lassoDragTranslation
                shape.lineEnd = le + lassoDragTranslation
            }
            if let cp = shape.controlPoint {
                shape.controlPoint = cp + lassoDragTranslation
            }
            for idx in shape.erasedPaths.indices {
                shape.erasedPaths[idx].points = shape.erasedPaths[idx].points.map { $0 + lassoDragTranslation }
            }
        }

        let lw = max(1.5, CGFloat(shape.strokeWidth) * viewport.zoom)
        let dashArr: [CGFloat] = {
            switch shape.dashPattern {
            case .solid: return []
            case .dashed: return [max(lw * 2.6, 5.2 * viewport.zoom), max(lw * 2.2, 5.0 * viewport.zoom)]
            case .dotted: return [0.001, max(lw * 2.6, 5.5 * viewport.zoom)]
            }
        }()

        let isHighlighterShape = (shape.toolKind == .highlighter || shape.strokeColor.a < 0.92)
        let isPencilShape = (shape.toolKind == .pencil)
        let resolvedStrokeRGBA = (isPaperDark && contentMatchesTheme && shape.toolKind != .highlighter)
            ? shape.strokeColor.invertedForDarkPaper()
            : shape.strokeColor

        @inline(__always)
        func applyEraserMask(on layer: inout GraphicsContext) {
            guard !shape.erasedPaths.isEmpty else { return }
            layer.blendMode = .destinationOut
            for ep in shape.erasedPaths where !ep.points.isEmpty {
                var ePath = Path()
                ePath.move(to: viewport.canvasToView(ep.points[0]))
                for pt in ep.points.dropFirst() {
                    ePath.addLine(to: viewport.canvasToView(pt))
                }
                if ep.points.count == 1 {
                    let p = viewport.canvasToView(ep.points[0])
                    ePath.addLine(to: CGPoint(x: p.x + 0.5, y: p.y + 0.5))
                }
                layer.stroke(ePath, with: .color(.black), style: StrokeStyle(lineWidth: CGFloat(ep.radius * 2.0) * viewport.zoom, lineCap: .round, lineJoin: .round))
            }
        }

        if shape.kind == .connector || shape.kind == .arrow {
            let sPt = shape.lineStart ?? Vec2(shape.rect.x, shape.rect.y)
            let ePt = shape.lineEnd ?? Vec2(shape.rect.x + shape.rect.width, shape.rect.y + shape.rect.height)
            let p1 = viewport.canvasToView(sPt)
            let p2 = viewport.canvasToView(ePt)
            let pCtrl = shape.controlPoint.map { viewport.canvasToView($0) }
            var combined = Path()
            combined.move(to: p1)
            if let cp = pCtrl {
                combined.addQuadCurve(to: p2, control: cp)
            } else {
                combined.addLine(to: p2)
            }
            if shape.kind == .arrow {
                let ref = pCtrl ?? p1
                var dx = p2.x - ref.x
                var dy = p2.y - ref.y
                if hypot(dx, dy) < 2.0 {
                    dx = p2.x - p1.x
                    dy = p2.y - p1.y
                }
                let chordLen = hypot(p2.x - p1.x, p2.y - p1.y)
                let tanLen = hypot(dx, dy)
                if tanLen > 2.0 && chordLen > 4.0 {
                    let ang = atan2(dy, dx)
                    let headLen = min(max(12.0 * viewport.zoom, lw * 3.8), chordLen * 0.45)
                    combined.move(to: CGPoint(x: p2.x - headLen * cos(ang - 0.52), y: p2.y - headLen * sin(ang - 0.52)))
                    combined.addLine(to: p2)
                    combined.addLine(to: CGPoint(x: p2.x - headLen * cos(ang + 0.52), y: p2.y - headLen * sin(ang + 0.52)))
                }
            }

            let style = StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round, dash: dashArr)
            if isHighlighterShape {
                ctx.drawLayer { layer in
                    layer.opacity = resolvedStrokeRGBA.a
                    let opaque = ColorRGBA(r: resolvedStrokeRGBA.r, g: resolvedStrokeRGBA.g, b: resolvedStrokeRGBA.b, a: 1.0)
                    layer.stroke(combined, with: .color(Color(rgba: opaque)), style: style)
                    applyEraserMask(on: &layer)
                }
            } else if isPencilShape {
                ctx.drawLayer { layer in
                    let pencilTile = Self.makePencilTileImage(baseColor: resolvedStrokeRGBA)
                    layer.stroke(
                        combined,
                        with: .tiledImage(Image(uiImage: pencilTile), origin: viewport.offset, scale: max(0.35, viewport.zoom * 0.5)),
                        style: style
                    )
                    layer.stroke(combined, with: .color(Color(rgba: resolvedStrokeRGBA).opacity(0.12)), style: StrokeStyle(lineWidth: max(1.0, lw * 0.45), lineCap: .round, lineJoin: .round, dash: dashArr))
                    applyEraserMask(on: &layer)
                }
            } else {
                ctx.drawLayer { layer in
                    layer.stroke(combined, with: .color(Color(rgba: resolvedStrokeRGBA)), style: style)
                    applyEraserMask(on: &layer)
                }
            }
            return
        }

        let tl = viewport.canvasToView(Vec2(shape.rect.x, shape.rect.y))
        let rect = CGRect(
            x: tl.x,
            y: tl.y,
            width: CGFloat(shape.rect.width) * viewport.zoom,
            height: CGFloat(shape.rect.height) * viewport.zoom
        )
        let localRect = CGRect(origin: .zero, size: rect.size)
        let path = Self.shapePath(for: shape, in: localRect, zoom: viewport.zoom)

        ctx.drawLayer { shapeLayer in
            shapeLayer.drawLayer { inner in
                inner.translateBy(x: rect.midX, y: rect.midY)
                if abs(shape.rotation) > 1e-4 {
                    inner.rotate(by: .radians(shape.rotation))
                }
                inner.translateBy(x: -rect.width * 0.5, y: -rect.height * 0.5)

                if let fill = shape.fillColor {
                    inner.fill(path, with: .color(Color(rgba: fill)))
                }
                if shape.strokeWidth > 0 {
                    let style = StrokeStyle(
                        lineWidth: CGFloat(shape.strokeWidth) * viewport.zoom,
                        lineCap: .round,
                        lineJoin: .round,
                        dash: dashArr
                    )
                    if isPencilShape {
                        let pencilTile = Self.makePencilTileImage(baseColor: resolvedStrokeRGBA)
                        inner.stroke(path, with: .tiledImage(Image(uiImage: pencilTile), origin: .zero, scale: max(0.35, viewport.zoom * 0.5)), style: style)
                        inner.stroke(path, with: .color(Color(rgba: resolvedStrokeRGBA).opacity(0.12)), style: StrokeStyle(lineWidth: max(1.0, style.lineWidth * 0.45), lineCap: .round, lineJoin: .round, dash: dashArr))
                    } else if isHighlighterShape {
                        inner.drawLayer { hiInner in
                            hiInner.opacity = resolvedStrokeRGBA.a
                            let opaque = ColorRGBA(r: resolvedStrokeRGBA.r, g: resolvedStrokeRGBA.g, b: resolvedStrokeRGBA.b, a: 1.0)
                            hiInner.stroke(path, with: .color(Color(rgba: opaque)), style: style)
                        }
                    } else {
                        inner.stroke(path, with: .color(Color(rgba: resolvedStrokeRGBA)), style: style)
                    }
                }

                if let label = shape.labelText, !label.isEmpty, shape.id != editingShapeLabelID {
                    let textCol: Color = {
                        if let fill = shape.fillColor {
                            let lum = 0.2126 * fill.r + 0.7152 * fill.g + 0.0722 * fill.b
                            return lum > 0.52 ? .black : .white
                        }
                        return (isPaperDark && contentMatchesTheme) ? .white : .black
                    }()
                    let inset = min(localRect.width * 0.16, 10 * viewport.zoom)
                    let textRect = localRect.insetBy(dx: inset, dy: max(4, inset * 0.8))
                    if textRect.width > 8 && textRect.height > 8 {
                        inner.clip(to: path)
                        let styledText = Text(label)
                            .font(.system(size: max(9, 14 * viewport.zoom), weight: .medium))
                            .foregroundColor(textCol)
                        let resolved = inner.resolve(styledText)
                        let measured = resolved.measure(in: textRect.size)
                        let boxW = min(textRect.width, measured.width + 2)
                        let boxH = min(textRect.height, measured.height + 2)
                        let centeredRect = CGRect(
                            x: textRect.minX + max(0, (textRect.width - boxW) * 0.5),
                            y: textRect.minY + max(0, (textRect.height - boxH) * 0.5),
                            width: boxW,
                            height: boxH
                        )
                        inner.draw(resolved, in: centeredRect)
                    }
                }
            }
            applyEraserMask(on: &shapeLayer)
        }
    }

    /// Maps erased-mask stroke points from an old shape box/rotation into a transformed box/rotation.
    public static func transformErasedPaths(
        _ paths: [ErasedMaskPath],
        fromRect: RectD,
        fromRotation: Double,
        toRect: RectD,
        toRotation: Double
    ) -> [ErasedMaskPath] {
        guard !paths.isEmpty else { return paths }
        let oldCenter = Vec2(fromRect.midX, fromRect.midY)
        let newCenter = Vec2(toRect.midX, toRect.midY)
        let sameSize = abs(fromRect.width - toRect.width) < 1e-4 && abs(fromRect.height - toRect.height) < 1e-4
        let sameRot = abs(fromRotation - toRotation) < 1e-4
        if sameSize && sameRot {
            let delta = newCenter - oldCenter
            return paths.map { ep in
                var copy = ep
                copy.points = ep.points.map { $0 + delta }
                return copy
            }
        }
        let oldW = max(1e-3, fromRect.width)
        let oldH = max(1e-3, fromRect.height)
        let sx = toRect.width / oldW
        let sy = toRect.height / oldH
        let scaleAvg = max(0.2, (sx + sy) * 0.5)
        let c0 = cos(-fromRotation), s0 = sin(-fromRotation)
        let c1 = cos(toRotation), s1 = sin(toRotation)
        return paths.map { ep in
            var copy = ep
            copy.radius = ep.radius * scaleAvg
            copy.points = ep.points.map { pt in
                let d = pt - oldCenter
                let lx = d.x * c0 - d.y * s0
                let ly = d.x * s0 + d.y * c0
                let scaledX = lx * sx
                let scaledY = ly * sy
                let wx = scaledX * c1 - scaledY * s1 + newCenter.x
                let wy = scaledX * s1 + scaledY * c1 + newCenter.y
                return Vec2(wx, wy)
            }
            return copy
        }
    }

    public static func shapePath(for shape: ShapeObject, in rect: CGRect, zoom: CGFloat = 1.0) -> Path {
        if let verts = shape.customVertices, verts.count >= 3 {
            var poly = Path()
            poly.move(to: CGPoint(x: rect.minX + verts[0].x * rect.width, y: rect.minY + verts[0].y * rect.height))
            for v in verts.dropFirst() {
                poly.addLine(to: CGPoint(x: rect.minX + v.x * rect.width, y: rect.minY + v.y * rect.height))
            }
            poly.closeSubpath()
            return poly
        }
        if shape.kind == .rectangle, shape.cornerRadius > 0.5 {
            let cr = min(min(rect.width, rect.height) * 0.45, CGFloat(shape.cornerRadius) * zoom)
            return Path(roundedRect: rect, cornerRadius: cr)
        }
        if shape.kind == .hexagon, let sides = shape.polygonSides, (5...8).contains(sides) {
            return regularPolygonPath(sides: sides, in: rect)
        }
        return shapePath(for: shape.kind, in: rect)
    }

    public static func regularPolygonPath(sides: Int, in rect: CGRect) -> Path {
        var path = Path()
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let rx = rect.width * 0.5
        let ry = rect.height * 0.5
        for i in 0..<sides {
            let angle = (Double(i) * 2.0 * .pi / Double(sides)) - (.pi * 0.5)
            let pt = CGPoint(x: center.x + CGFloat(cos(angle)) * rx, y: center.y + CGFloat(sin(angle)) * ry)
            if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
        }
        path.closeSubpath()
        return path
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
        case .arrow:
            let p1 = CGPoint(x: rect.minX, y: rect.midY)
            let p2 = CGPoint(x: rect.maxX, y: rect.midY)
            path.move(to: p1)
            path.addLine(to: p2)
            let headLen = max(10, min(22, rect.width * 0.25))
            path.move(to: CGPoint(x: p2.x - headLen * cos(-0.52), y: p2.y - headLen * sin(-0.52)))
            path.addLine(to: p2)
            path.addLine(to: CGPoint(x: p2.x - headLen * cos(0.52), y: p2.y - headLen * sin(0.52)))
        }
        return path
    }

    // MARK: - Seamless Tileable Patterned Active-Recall Tape Strips

    private static let tapeTileCache = NSCache<NSString, UIImage>()

    public static func makeTapeTileImage(pattern: TapePatternStyle, baseColor: ColorRGBA) -> UIImage {
        let key = "\(pattern.rawValue)-\(Int(baseColor.r * 255))-\(Int(baseColor.g * 255))-\(Int(baseColor.b * 255))" as NSString
        if let cached = tapeTileCache.object(forKey: key) {
            return cached
        }

        let tileSide: CGFloat = 24.0
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2.0
        format.opaque = true

        let lum = 0.2126 * baseColor.r + 0.7152 * baseColor.g + 0.0722 * baseColor.b
        let accentUIColor = (lum > 0.58)
            ? UIColor(white: 0.0, alpha: 0.20)
            : UIColor(white: 1.0, alpha: 0.28)
        let baseUIColor = UIColor(rgba: ColorRGBA(r: baseColor.r, g: baseColor.g, b: baseColor.b, a: 1.0))

        let renderer = UIGraphicsImageRenderer(size: CGSize(width: tileSide, height: tileSide), format: format)
        let img = renderer.image { ctx in
            let cg = ctx.cgContext
            cg.setFillColor(baseUIColor.cgColor)
            cg.fill(CGRect(x: 0, y: 0, width: tileSide, height: tileSide))

            switch pattern {
            case .solid:
                break

            case .diagonalStripes:
                cg.setStrokeColor(accentUIColor.cgColor)
                cg.setLineWidth(4.5)
                cg.setLineCap(.square)
                // Draw wrapped 45-degree stripes across neighbors so tile borders join cleanly
                for offset in stride(from: -tileSide * 2, through: tileSide * 2, by: 12.0) {
                    cg.move(to: CGPoint(x: offset, y: tileSide + 4))
                    cg.addLine(to: CGPoint(x: offset + tileSide + 8, y: -4))
                }
                cg.strokePath()

            case .checkerboard:
                cg.setFillColor(accentUIColor.cgColor)
                let half = tileSide * 0.5
                cg.fill(CGRect(x: 0, y: 0, width: half, height: half))
                cg.fill(CGRect(x: half, y: half, width: half, height: half))

            case .dots:
                cg.setFillColor(accentUIColor.cgColor)
                let r: CGFloat = 2.8
                let pts = [
                    CGPoint(x: 6, y: 6),
                    CGPoint(x: 18, y: 18),
                    CGPoint(x: 18, y: 6),
                    CGPoint(x: 6, y: 18)
                ]
                for pt in pts {
                    cg.fillEllipse(in: CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2))
                }

            case .crosshatch:
                cg.setStrokeColor(accentUIColor.cgColor)
                cg.setLineWidth(1.6)
                let step = tileSide * 0.5
                for pos in [step * 0.5, step * 1.5] {
                    cg.move(to: CGPoint(x: pos, y: 0))
                    cg.addLine(to: CGPoint(x: pos, y: tileSide))
                    cg.move(to: CGPoint(x: 0, y: pos))
                    cg.addLine(to: CGPoint(x: tileSide, y: pos))
                }
                cg.strokePath()
            }
        }
        tapeTileCache.setObject(img, forKey: key)
        return img
    }

    private func drawTapes(in ctx: inout GraphicsContext) {
        for tape in document.tapes {
            let shift = lassoShiftedTapeIDs.contains(tape.id) ? lassoDragTranslation : .zero
            let pts = tape.pathPoints.map { viewport.canvasToView($0 + shift) }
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

            if tape.pattern == .solid {
                ctx.stroke(
                    path,
                    with: .color(Color(rgba: tape.color)),
                    style: StrokeStyle(lineWidth: thickness, lineCap: .round, lineJoin: .round)
                )
            } else {
                let tileImg = Self.makeTapeTileImage(pattern: tape.pattern, baseColor: tape.color)
                ctx.stroke(
                    path,
                    with: .tiledImage(
                        Image(uiImage: tileImg),
                        origin: viewport.offset,
                        scale: max(0.25, viewport.zoom)
                    ),
                    style: StrokeStyle(lineWidth: thickness, lineCap: .round, lineJoin: .round)
                )
            }
        }
    }
}

public struct TapeCanvasOverlayView: View {
    public let document: VeritasDocument
    public let viewport: CanvasViewportTransform
    public let lassoShiftedTapeIDs: Set<UUID>
    public let lassoDragTranslation: Vec2

    public init(
        document: VeritasDocument,
        viewport: CanvasViewportTransform,
        lassoShiftedTapeIDs: Set<UUID> = [],
        lassoDragTranslation: Vec2 = .zero
    ) {
        self.document = document
        self.viewport = viewport
        self.lassoShiftedTapeIDs = lassoShiftedTapeIDs
        self.lassoDragTranslation = lassoDragTranslation
    }

    public var body: some View {
        Canvas { ctx, _ in
            for tape in document.tapes {
                let shift = lassoShiftedTapeIDs.contains(tape.id) ? lassoDragTranslation : .zero
                let pts = tape.pathPoints.map { viewport.canvasToView($0 + shift) }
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

                if tape.pattern == .solid {
                    ctx.stroke(
                        path,
                        with: .color(Color(rgba: tape.color)),
                        style: StrokeStyle(lineWidth: thickness, lineCap: .round, lineJoin: .round)
                    )
                } else {
                    let tileImg = PaperCanvasUnderlayView.makeTapeTileImage(pattern: tape.pattern, baseColor: tape.color)
                    ctx.stroke(
                        path,
                        with: .tiledImage(
                            Image(uiImage: tileImg),
                            origin: viewport.offset,
                            scale: max(0.25, viewport.zoom)
                        ),
                        style: StrokeStyle(lineWidth: thickness, lineCap: .round, lineJoin: .round)
                    )
                }
            }
        }
        .allowsHitTesting(false)
        .transaction { $0.animation = nil }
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
        Color(rgba: document.paperColor.lightColor)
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
