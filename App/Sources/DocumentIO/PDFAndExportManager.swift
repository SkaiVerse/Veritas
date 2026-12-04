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
            let box = pdfPage.bounds(for: .mediaBox)
            let targetWidth = 612.0
            let aspect = box.height / max(box.width, 1)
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

    /// Exports a portable `.veritas` archive JSON payload compatible with "Open in Veritas".
    public static func exportVeritasArchive(document: VeritasDocument) throws -> Data {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        return try enc.encode(document)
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
                    let media = pdfPage.bounds(for: .cropBox)
                    let scaleX = pageRect.width / max(media.width, 1)
                    let scaleY = pageRect.height / max(media.height, 1)
                    cg.translateBy(x: 0, y: pageRect.height)
                    cg.scaleBy(x: scaleX, y: -scaleY)
                    cg.translateBy(x: -media.minX, y: -media.minY)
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
                path.addRect(r)
            case .circle:
                path.addEllipse(in: r)
            case .connector:
                path.move(to: CGPoint(x: r.minX, y: r.midY))
                path.addLine(to: CGPoint(x: r.maxX, y: r.midY))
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

        if let fill = shape.fillColor, shape.kind != .connector {
            cg.addPath(path)
            cg.setFillColor(UIColor(rgba: fill).cgColor)
            cg.fillPath()
        }
        if shape.strokeWidth > 0 {
            cg.addPath(path)
            cg.setStrokeColor(UIColor(rgba: shape.strokeColor).cgColor)
            cg.setLineWidth(CGFloat(shape.strokeWidth))
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            if shape.dashPattern == .dashed {
                cg.setLineDash(phase: 0, lengths: [8, 6])
            } else if shape.dashPattern == .dotted {
                cg.setLineDash(phase: 0, lengths: [2, 6])
            }
            cg.strokePath()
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
