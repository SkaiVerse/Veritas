import Foundation
import UIKit
import PDFKit
import DocumentModel

/// Handles importing PDFs onto document pages and exporting crisp vector PDFs & JSON notes.
public enum PDFAndExportManager {
    public static func appendPDFPages(
        pdfURL: URL,
        to document: inout VeritasDocument,
        assetDirectory: URL
    ) throws {
        try FileManager.default.createDirectory(at: assetDirectory, withIntermediateDirectories: true)
        let filename = pdfURL.lastPathComponent
        let dest = assetDirectory.appendingPathComponent(filename)
        if !FileManager.default.fileExists(atPath: dest.path) {
            try FileManager.default.copyItem(at: pdfURL, to: dest)
        }

        guard let pdf = PDFDocument(url: dest) else {
            throw NSError(domain: "VeritasDocumentIO", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid PDF document"])
        }

        for pageIdx in 0..<pdf.pageCount {
            guard let pdfPage = pdf.page(at: pageIdx) else { continue }
            let crop = pdfPage.bounds(for: .cropBox)
            let isRotated = (pdfPage.rotation % 180 != 0)
            let uprightW = isRotated ? crop.height : crop.width
            let uprightH = isRotated ? crop.width : crop.height
            let targetWidth = 612.0
            let aspect = uprightH / max(uprightW, 1)
            let scaledHeight = targetWidth * aspect
            document.pages.append(VeritasPage(
                index: document.pages.count,
                width: targetWidth,
                height: scaledHeight,
                pdfAssetFilename: filename,
                pdfPageIndex: pageIdx
            ))
        }
    }

    private struct VeritasPortableBundle: Codable {
        var formatVersion: Int
        var document: VeritasDocument
        var assets: [String: Data]
    }

    /// Exports a portable `.veritas` archive containing the document + referenced assets (PDFs, images, audio, videos).
    public static func exportVeritasArchive(document: VeritasDocument, assetDirectory: URL? = nil) throws -> Data {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601

        if let assetDirectory, FileManager.default.fileExists(atPath: assetDirectory.path) {
            var bundledAssets: [String: Data] = [:]
            let files = (try? FileManager.default.contentsOfDirectory(at: assetDirectory, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.isFileURL {
                if let data = try? Data(contentsOf: file) {
                    bundledAssets[file.lastPathComponent] = data
                }
            }
            let bundle = VeritasPortableBundle(formatVersion: 2, document: document, assets: bundledAssets)
            let raw = try enc.encode(bundle)
            if let compressed = try? (raw as NSData).compressed(using: .zlib) {
                return compressed as Data
            }
            return raw
        }
        return try enc.encode(document)
    }

    /// Imports `.veritas` files created by any Veritas version (compressed v2 portable bundle OR legacy plain JSON).
    public static func importVeritasArchive(from rawData: Data) throws -> (document: VeritasDocument, assets: [String: Data]) {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601

        let payloadData: Data
        if let decompressed = try? (rawData as NSData).decompressed(using: .zlib) {
            payloadData = decompressed as Data
        } else {
            payloadData = rawData
        }

        if let bundle = try? dec.decode(VeritasPortableBundle.self, from: payloadData) {
            return (bundle.document, bundle.assets)
        }
        let doc = try dec.decode(VeritasDocument.self, from: payloadData)
        return (doc, [:])
    }

    /// Deletes redundant copies left inside the app's `Documents/Inbox` folder by "Open in..." so Files app shows no duplicate PDF.
    public static func cleanupInboxDuplicateIfNeeded(url: URL) {
        let stdPath = url.standardizedFileURL.path
        if stdPath.contains("/Documents/Inbox/") || stdPath.contains("\\Documents\\Inbox\\") {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Exports an entire note (PDF backgrounds, templates, shapes, highlights, foreground ink, tapes, text) into a vector PDF.
    public static func exportVectorPDF(
        document: VeritasDocument,
        assetDirectory: URL
    ) -> Data {
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792))
        return renderer.pdfData { ctx in
            var cumulativeY = 0.0
            for (idx, page) in document.pages.enumerated() {
                let pageRect = CGRect(x: 0, y: 0, width: page.width, height: page.height)
                ctx.beginPage(withBounds: pageRect, pageInfo: [:])
                let cg = ctx.cgContext

                // 1. Background color + template pattern OR imported PDF page
                cg.setFillColor(UIColor(rgba: document.paperColor.lightColor).cgColor)
                cg.fill(pageRect)

                if let pdfName = page.pdfAssetFilename,
                   let pdfIdx = page.pdfPageIndex,
                   let pdf = PDFDocument(url: assetDirectory.appendingPathComponent(pdfName)),
                   let pdfPage = pdf.page(at: pdfIdx) {
                    cg.saveGState()
                    let crop = pdfPage.bounds(for: .cropBox)
                    let isRotated = (pdfPage.rotation % 180 != 0)
                    let uprightW = max(1, isRotated ? crop.height : crop.width)
                    let uprightH = max(1, isRotated ? crop.width : crop.height)
                    let scaleX = pageRect.width / uprightW
                    let scaleY = pageRect.height / uprightH
                    cg.translateBy(x: 0, y: pageRect.height)
                    cg.scaleBy(x: scaleX, y: -scaleY)
                    pdfPage.draw(with: .cropBox, to: cg)
                    cg.restoreGState()
                } else {
                    drawTemplatePattern(
                        in: cg,
                        rect: pageRect,
                        pattern: document.paperPattern,
                        isDark: document.paperColor == .dark,
                        narrowMargins: document.narrowMargins
                    )
                }

                let yShift = -cumulativeY

                // 1b. Embedded Photos & Scanned Document Images
                for imgObj in document.images where imgObj.pageIndex == idx {
                    let imgURL = assetDirectory.appendingPathComponent(imgObj.assetFilename)
                    if let uiImg = UIImage(contentsOfFile: imgURL.path), let cgImg = uiImg.cgImage {
                        let target = CGRect(x: imgObj.rect.x, y: imgObj.rect.y + yShift, width: imgObj.rect.width, height: imgObj.rect.height)
                        cg.saveGState()
                        if abs(imgObj.rotation) > 1e-4 {
                            cg.translateBy(x: target.midX, y: target.midY)
                            cg.rotate(by: CGFloat(imgObj.rotation))
                            cg.translateBy(x: -target.midX, y: -target.midY)
                        }
                        cg.translateBy(x: 0, y: target.maxY + target.minY)
                        cg.scaleBy(x: 1, y: -1)
                        cg.draw(cgImg, in: target)
                        cg.restoreGState()
                    }
                }

                let pageStrokes = document.strokes.filter { $0.pageIndex == idx }

                // 2. Highlighters first (behind foreground ink)
                cg.saveGState()
                cg.beginTransparencyLayer(auxiliaryInfo: nil)
                for stroke in pageStrokes where stroke.tool == .highlighter {
                    drawStroke(stroke, yShift: yShift, in: cg)
                }
                cg.endTransparencyLayer()
                cg.restoreGState()

                // 3. Shapes + centered labels
                for shape in document.shapes where shape.pageIndex == idx {
                    drawShape(shape, yShift: yShift, in: cg)
                }

                // 4. Foreground vector ink
                for stroke in pageStrokes where stroke.tool != .highlighter {
                    drawStroke(stroke, yShift: yShift, in: cg)
                }

                // 5. Seamless Tileable Active-Recall Tape strips
                for tape in document.tapes where tape.pageIndex == idx {
                    let pts = tape.pathPoints
                    guard pts.count >= 2 else { continue }
                    cg.saveGState()
                    cg.setLineCap(.round)
                    cg.setLineJoin(.round)
                    cg.setLineWidth(CGFloat(tape.thickness))
                    if tape.isRevealed || tape.pattern == .solid {
                        let alpha = tape.isRevealed ? 0.20 : max(0.88, tape.color.a)
                        cg.setStrokeColor(UIColor(rgba: tape.color.withAlpha(alpha)).cgColor)
                    } else {
                        let tile = PaperCanvasUnderlayView.makeTapeTileImage(pattern: tape.pattern, baseColor: tape.color)
                        cg.setStrokeColor(UIColor(patternImage: tile).cgColor)
                    }
                    cg.move(to: CGPoint(x: pts[0].x, y: pts[0].y + yShift))
                    for pt in pts.dropFirst() {
                        cg.addLine(to: CGPoint(x: pt.x, y: pt.y + yShift))
                    }
                    cg.strokePath()
                    cg.restoreGState()
                }

                // 6. Styled text boxes
                for box in document.textBoxes where box.pageIndex == idx {
                    let baseFont = UIFont(name: box.fontFamily, size: CGFloat(box.fontSize))
                        ?? UIFont.systemFont(ofSize: CGFloat(box.fontSize))
                    var traits: UIFontDescriptor.SymbolicTraits = []
                    if box.isBold { traits.insert(.traitBold) }
                    if box.isItalic { traits.insert(.traitItalic) }
                    let finalFont: UIFont
                    if let desc = baseFont.fontDescriptor.withSymbolicTraits(traits) {
                        finalFont = UIFont(descriptor: desc, size: CGFloat(box.fontSize))
                    } else {
                        finalFont = baseFont
                    }

                    let para = NSMutableParagraphStyle()
                    switch box.textAlignmentRaw {
                    case 1: para.alignment = .center
                    case 2: para.alignment = .right
                    default: para.alignment = box.isRTL ? .right : .left
                    }

                    var attrs: [NSAttributedString.Key: Any] = [
                        .font: finalFont,
                        .foregroundColor: UIColor(rgba: box.color),
                        .paragraphStyle: para
                    ]
                    if box.isUnderline {
                        attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                    }
                    let drawRect = CGRect(x: box.rect.x, y: box.rect.y + yShift, width: box.rect.width, height: box.rect.height)
                    (box.text as NSString).draw(in: drawRect, withAttributes: attrs)
                }

                cumulativeY += page.height + 16.0
            }
        }
    }

    private static func drawTemplatePattern(
        in cg: CGContext,
        rect: CGRect,
        pattern: PaperTemplatePattern,
        isDark: Bool,
        narrowMargins: Bool
    ) {
        guard pattern != .blank else { return }
        let lineColor = isDark
            ? UIColor(white: 1.0, alpha: 0.24)
            : UIColor(red: 0.72, green: 0.75, blue: 0.80, alpha: 0.65)
        cg.saveGState()

        switch pattern {
        case .blank:
            break
        case .dotsSmall, .dotsMedium:
            let step: CGFloat = pattern == .dotsSmall ? 18.0 : 26.0
            let r: CGFloat = 1.1
            cg.setFillColor(lineColor.cgColor)
            var x = rect.minX + step * 0.5
            while x < rect.maxX {
                var y = rect.minY + step * 0.5
                while y < rect.maxY {
                    cg.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
                    y += step
                }
                x += step
            }
        case .linesNarrow, .linesCollege, .linesWide, .cornell:
            let step: CGFloat = pattern == .linesNarrow ? 20.0 : (pattern == .linesWide ? 32.0 : 25.0)
            cg.setStrokeColor(lineColor.cgColor)
            cg.setLineWidth(0.8)
            var y = rect.minY + (pattern == .cornell ? 96.0 : 64.0)
            while y < rect.maxY - 12 {
                cg.move(to: CGPoint(x: rect.minX, y: y))
                cg.addLine(to: CGPoint(x: rect.maxX, y: y))
                y += step
            }
            cg.strokePath()

            let marginX = rect.minX + (pattern == .cornell ? 150.0 : (narrowMargins ? 28.0 : 54.0))
            if marginX < rect.maxX {
                cg.setStrokeColor(UIColor.systemRed.withAlphaComponent(isDark ? 0.42 : 0.35).cgColor)
                cg.setLineWidth(1.0)
                cg.move(to: CGPoint(x: marginX, y: rect.minY))
                cg.addLine(to: CGPoint(x: marginX, y: rect.maxY))
                cg.strokePath()
            }
        case .gridSmall, .gridEngineering, .isometric:
            let step: CGFloat = pattern == .gridSmall ? 18.0 : 25.0
            cg.setStrokeColor(lineColor.cgColor)
            cg.setLineWidth(0.75)
            var x = rect.minX
            while x <= rect.maxX {
                cg.move(to: CGPoint(x: x, y: rect.minY))
                cg.addLine(to: CGPoint(x: x, y: rect.maxY))
                x += step
            }
            var y = rect.minY
            while y <= rect.maxY {
                cg.move(to: CGPoint(x: rect.minX, y: y))
                cg.addLine(to: CGPoint(x: rect.maxX, y: y))
                y += step
            }
            cg.strokePath()
        }

        cg.restoreGState()
    }

    private static func drawShape(_ shape: ShapeObject, yShift: Double, in cg: CGContext) {
        let r = CGRect(x: shape.rect.x, y: shape.rect.y + yShift, width: shape.rect.width, height: shape.rect.height)
        cg.saveGState()
        if shape.kind != .connector && shape.kind != .arrow && abs(shape.rotation) > 1e-4 {
            cg.translateBy(x: r.midX, y: r.midY)
            cg.rotate(by: CGFloat(shape.rotation))
            cg.translateBy(x: -r.midX, y: -r.midY)
        }

        let path = CGMutablePath()
        if let verts = shape.customVertices, verts.count >= 3 {
            path.move(to: CGPoint(x: r.minX + verts[0].x * r.width, y: r.minY + verts[0].y * r.height))
            for v in verts.dropFirst() {
                path.addLine(to: CGPoint(x: r.minX + v.x * r.width, y: r.minY + v.y * r.height))
            }
            path.closeSubpath()
        } else {
            switch shape.kind {
            case .rectangle:
                if shape.cornerRadius > 0.5 {
                    let cr = min(min(r.width, r.height) * 0.45, CGFloat(shape.cornerRadius))
                    path.addPath(CGPath(roundedRect: r, cornerWidth: cr, cornerHeight: cr, transform: nil))
                } else {
                    path.addRect(r)
                }
            case .circle:
                path.addEllipse(in: r)
            case .connector, .arrow:
                let sPt = shape.lineStart ?? Vec2(shape.rect.x, shape.rect.y)
                let ePt = shape.lineEnd ?? Vec2(shape.rect.x + shape.rect.width, shape.rect.y + shape.rect.height)
                let p1 = CGPoint(x: sPt.x, y: sPt.y + yShift)
                let p2 = CGPoint(x: ePt.x, y: ePt.y + yShift)
                let pCtrl = shape.controlPoint.map { CGPoint(x: $0.x, y: $0.y + yShift) }
                path.move(to: p1)
                if let cp = pCtrl {
                    path.addQuadCurve(to: p2, control: cp)
                } else {
                    path.addLine(to: p2)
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
                        let headLen = min(max(12.0, CGFloat(shape.strokeWidth) * 3.8), chordLen * 0.45)
                        path.move(to: CGPoint(x: p2.x - headLen * cos(ang - 0.52), y: p2.y - headLen * sin(ang - 0.52)))
                        path.addLine(to: p2)
                        path.addLine(to: CGPoint(x: p2.x - headLen * cos(ang + 0.52), y: p2.y - headLen * sin(ang + 0.52)))
                    }
                }
            case .triangle:
                path.move(to: CGPoint(x: r.midX, y: r.minY))
                path.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
                path.addLine(to: CGPoint(x: r.minX, y: r.maxY))
                path.closeSubpath()
            case .diamond:
                path.move(to: CGPoint(x: r.midX, y: r.minY))
                path.addLine(to: CGPoint(x: r.maxX, y: r.midY))
                path.addLine(to: CGPoint(x: r.midX, y: r.maxY))
                path.addLine(to: CGPoint(x: r.minX, y: r.midY))
                path.closeSubpath()
            case .hexagon:
                let dx = r.width * 0.25
                path.move(to: CGPoint(x: r.minX + dx, y: r.minY))
                path.addLine(to: CGPoint(x: r.maxX - dx, y: r.minY))
                path.addLine(to: CGPoint(x: r.maxX, y: r.midY))
                path.addLine(to: CGPoint(x: r.maxX - dx, y: r.maxY))
                path.addLine(to: CGPoint(x: r.minX + dx, y: r.maxY))
                path.addLine(to: CGPoint(x: r.minX, y: r.midY))
                path.closeSubpath()
            case .star:
                let center = CGPoint(x: r.midX, y: r.midY)
                let outerR = min(r.width, r.height) * 0.5
                let innerR = outerR * 0.42
                for i in 0..<10 {
                    let rad = (i % 2 == 0) ? outerR : innerR
                    let angle = -CGFloat.pi / 2 + CGFloat(i) * (.pi / 5)
                    let pt = CGPoint(x: center.x + cos(angle) * rad, y: center.y + sin(angle) * rad)
                    if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
                }
                path.closeSubpath()
            }
        }

        if !shape.erasedPaths.isEmpty {
            cg.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        if let fill = shape.fillColor, shape.kind != .connector && shape.kind != .arrow {
            cg.addPath(path)
            cg.setFillColor(UIColor(rgba: fill).withAlphaComponent(0.36).cgColor)
            cg.fillPath()
        }
        if shape.strokeWidth > 0 {
            cg.addPath(path)
            cg.setStrokeColor(UIColor(rgba: shape.strokeColor).cgColor)
            let sw = CGFloat(shape.strokeWidth)
            cg.setLineWidth(sw)
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            if shape.dashPattern == .dashed {
                cg.setLineDash(phase: 0, lengths: [max(sw * 2.6, 5.2), max(sw * 2.2, 5.0)])
            } else if shape.dashPattern == .dotted {
                cg.setLineDash(phase: 0, lengths: [0.001, max(sw * 2.6, 5.5)])
            }
            cg.strokePath()
        }
        if !shape.erasedPaths.isEmpty {
            cg.setBlendMode(.clear)
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            for ep in shape.erasedPaths where !ep.points.isEmpty {
                cg.setLineWidth(CGFloat(ep.radius * 2.0))
                cg.beginPath()
                cg.move(to: CGPoint(x: ep.points[0].x, y: ep.points[0].y + yShift))
                for pt in ep.points.dropFirst() {
                    cg.addLine(to: CGPoint(x: pt.x, y: pt.y + yShift))
                }
                if ep.points.count == 1 {
                    cg.addLine(to: CGPoint(x: ep.points[0].x + 0.5, y: ep.points[0].y + yShift + 0.5))
                }
                cg.strokePath()
            }
            cg.endTransparencyLayer()
        }

        if let label = shape.labelText, !label.isEmpty {
            let para = NSMutableParagraphStyle()
            para.alignment = .center
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 14.0, weight: .medium),
                .foregroundColor: UIColor(rgba: shape.strokeColor),
                .paragraphStyle: para
            ]
            let textRect = r.insetBy(dx: 8, dy: max(4, (r.height - 22) * 0.5))
            (label as NSString).draw(in: textRect, withAttributes: attrs)
        }

        cg.restoreGState()
    }

    private static func drawStroke(_ stroke: InkStroke, yShift: Double, in cg: CGContext) {
        cg.setLineCap(.round)
        cg.setLineJoin(.round)
        cg.setStrokeColor(UIColor(rgba: stroke.color).cgColor)
        for seg in stroke.segments {
            cg.beginPath()
            cg.move(to: CGPoint(x: seg.p0.x, y: seg.p0.y + yShift))
            cg.addCurve(
                to: CGPoint(x: seg.p1.x, y: seg.p1.y + yShift),
                control1: CGPoint(x: seg.cp1.x, y: seg.cp1.y + yShift),
                control2: CGPoint(x: seg.cp2.x, y: seg.cp2.y + yShift)
            )
            cg.setLineWidth(CGFloat((seg.width0 + seg.width1) * 0.5))
            cg.strokePath()
        }
    }
}
