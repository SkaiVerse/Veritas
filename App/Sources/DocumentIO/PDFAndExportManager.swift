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

    /// Exports an entire note (PDF backgrounds, templates, shapes, highlights, foreground ink, text) into a vector PDF.
    public static func exportVectorPDF(
        document: VeritasDocument,
        assetDirectory: URL
    ) -> Data {
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792))
        return renderer.pdfData { ctx in
            for (idx, page) in document.pages.enumerated() {
                let pageRect = CGRect(x: 0, y: 0, width: page.width, height: page.height)
                ctx.beginPage(withBounds: pageRect, pageInfo: [:])
                let cg = ctx.cgContext

                // 1. Background color or imported PDF page
                cg.setFillColor(UIColor(rgba: document.paperColor.lightColor).cgColor)
                cg.fill(pageRect)

                if let pdfName = page.pdfAssetFilename,
                   let pdfIdx = page.pdfPageIndex,
                   let pdf = PDFDocument(url: assetDirectory.appendingPathComponent(pdfName)),
                   let pdfPage = pdf.page(at: pdfIdx) {
                    cg.saveGState()
                    let media = pdfPage.bounds(for: .mediaBox)
                    let scaleX = pageRect.width / max(media.width, 1)
                    let scaleY = pageRect.height / max(media.height, 1)
                    cg.translateBy(x: 0, y: pageRect.height)
                    cg.scaleBy(x: scaleX, y: -scaleY)
                    pdfPage.draw(with: .mediaBox, to: cg)
                    cg.restoreGState()
                }

                let pageYOrigin = Double(idx) * page.height
                let pageStrokes = document.strokes.filter { $0.pageIndex == idx }

                // 2. Highlighters first (behind foreground ink)
                cg.saveGState()
                cg.beginTransparencyLayer(auxiliaryInfo: nil)
                for stroke in pageStrokes where stroke.tool == .highlighter {
                    drawStroke(stroke, yShift: -pageYOrigin, in: cg)
                }
                cg.endTransparencyLayer()
                cg.restoreGState()

                // 3. Shapes
                for shape in document.shapes where shape.pageIndex == idx {
                    cg.saveGState()
                    let r = CGRect(x: shape.rect.x, y: shape.rect.y - pageYOrigin, width: shape.rect.width, height: shape.rect.height)
                    if let fill = shape.fillColor {
                        cg.setFillColor(UIColor(rgba: fill).cgColor)
                        cg.fill(r)
                    }
                    cg.setStrokeColor(UIColor(rgba: shape.strokeColor).cgColor)
                    cg.setLineWidth(CGFloat(shape.strokeWidth))
                    if shape.kind == .circle {
                        cg.strokeEllipse(in: r)
                    } else {
                        cg.stroke(r)
                    }
                    cg.restoreGState()
                }

                // 4. Foreground vector ink
                for stroke in pageStrokes where stroke.tool != .highlighter {
                    drawStroke(stroke, yShift: -pageYOrigin, in: cg)
                }

                // 5. Typed text boxes
                for box in document.textBoxes where box.pageIndex == idx {
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: UIFont.systemFont(ofSize: CGFloat(box.fontSize)),
                        .foregroundColor: UIColor(rgba: box.color)
                    ]
                    let drawRect = CGRect(x: box.rect.x, y: box.rect.y - pageYOrigin, width: box.rect.width, height: box.rect.height)
                    (box.text as NSString).draw(in: drawRect, withAttributes: attrs)
                }
            }
        }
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
