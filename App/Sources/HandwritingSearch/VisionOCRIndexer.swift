import Foundation
import UIKit
import Vision
import PDFKit
import DocumentModel
import SearchCore
import InkEngineMath

/// Runs incremental on-device Vision OCR and PDFKit text extraction on a low-priority background queue
/// whenever strokes pause, PDFs are imported, or a note closes, populating the SQLite FTS5 spatial index.
public final class VisionOCRIndexer: @unchecked Sendable {
    private let ftsIndex: SQLiteFTS5Index?
    private let assetsRootDirectory: URL
    private let queue = DispatchQueue(label: "com.veritas.ocr.background", qos: .background)
    private var pendingDebounceWorkByPage: [Int: DispatchWorkItem] = [:]
    private var fullIndexGenerationByNote: [UUID: UUID] = [:]

    public init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        self.assetsRootDirectory = appSupport.appendingPathComponent("VeritasLibrary/Assets", isDirectory: true)
        let dbURL = appSupport.appendingPathComponent("VeritasLibrary/search_fts5.sqlite3")
        do {
            self.ftsIndex = try SQLiteFTS5Index(databaseURL: dbURL)
        } catch {
            self.ftsIndex = nil
            AppLogManager.shared.log(.error, category: "OCR", "Failed opening SQLite FTS5 index: \(error.localizedDescription)")
        }
    }

    public func scheduleIncrementalIndex(document: VeritasDocument, pageIndex: Int, delay: TimeInterval = 1.6) {
        let adaptiveDelay = document.strokes.count > 1200 ? max(delay, 3.5) : delay
        queue.async { [weak self] in
            guard let self else { return }
            self.pendingDebounceWorkByPage[pageIndex]?.cancel()
            let work = DispatchWorkItem { [weak self] in
                self?.indexPageNow(document: document, pageIndex: pageIndex, forcePDFReindex: false)
            }
            self.pendingDebounceWorkByPage[pageIndex] = work
            self.queue.asyncAfter(deadline: .now() + adaptiveDelay, execute: work)
        }
    }

    public func indexEntireDocument(_ document: VeritasDocument) {
        let token = UUID()
        queue.async { [weak self] in
            guard let self else { return }
            self.fullIndexGenerationByNote[document.id] = token
            let totalPages = document.pages.count
            for idx in 0..<totalPages {
                if self.fullIndexGenerationByNote[document.id] != token { return }
                self.indexPageNow(document: document, pageIndex: idx, forcePDFReindex: false)
                if totalPages > 12 {
                    Thread.sleep(forTimeInterval: 0.015)
                }
            }
        }
    }

    public func search(query: String, noteID: UUID? = nil, sourceTypes: Set<String>? = nil) -> [HandwritingSearchHit] {
        (try? ftsIndex?.search(query: query, noteIDFilter: noteID, sourceTypes: sourceTypes, limit: 60)) ?? []
    }

    public func removeNoteIndex(noteID: UUID) {
        queue.async { [weak self] in
            self?.fullIndexGenerationByNote.removeValue(forKey: noteID)
            try? self?.ftsIndex?.removeNote(noteID: noteID)
        }
    }

    private func indexPageNow(document: VeritasDocument, pageIndex: Int, forcePDFReindex: Bool) {
        guard let ftsIndex, pageIndex >= 0, pageIndex < document.pages.count else { return }
        let page = document.pages[pageIndex]
        let pageOriginY: Double = {
            guard document.layoutMode != .whiteboard, pageIndex > 0 else { return 0.0 }
            var y = 0.0
            for i in 0..<pageIndex {
                y += document.pages[i].height + 16.0
            }
            return y
        }()
        let pageStrokes = document.strokes.filter { $0.pageIndex == pageIndex }
        let pageTexts = document.textBoxes.filter { $0.pageIndex == pageIndex }

        var snippets: [RecognizedPageSnippet] = []

        // 1. Index typed text boxes with page-relative normalized coordinates
        for box in pageTexts where !box.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let localY = box.rect.y - pageOriginY
            let nx = max(0.0, min(0.98, box.rect.x / max(page.width, 1)))
            let ny = max(0.0, min(0.98, localY / max(page.height, 1)))
            let nw = max(0.02, min(1.0 - nx, box.rect.width / max(page.width, 1)))
            let nh = max(0.02, min(1.0 - ny, box.rect.height / max(page.height, 1)))
            snippets.append(RecognizedPageSnippet(text: box.text, normalizedRect: RectD(x: nx, y: ny, width: nw, height: nh), sourceType: "typed"))
        }

        // 1b. Index Text Document rich body, Tables, Mind Maps & Pins
        if pageIndex == 0 && document.layoutMode == .textDocument {
            let richBody = document.richBodyPlainText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !richBody.isEmpty {
                snippets.append(RecognizedPageSnippet(text: richBody, normalizedRect: RectD(x: 0.08, y: 0.08, width: 0.84, height: 0.84), sourceType: "typed"))
            }
        }
        for table in document.tables where table.pageIndex == pageIndex {
            let joined = table.cells.map { $0.text }.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.joined(separator: " ")
            if !joined.isEmpty {
                let nx = max(0.0, min(0.98, table.rect.x / max(page.width, 1)))
                let ny = max(0.0, min(0.98, (table.rect.y - pageOriginY) / max(page.height, 1)))
                let nw = max(0.05, min(1.0 - nx, table.rect.width / max(page.width, 1)))
                let nh = max(0.05, min(1.0 - ny, table.rect.height / max(page.height, 1)))
                snippets.append(RecognizedPageSnippet(text: joined, normalizedRect: RectD(x: nx, y: ny, width: nw, height: nh), sourceType: "typed"))
            }
        }
        for map in document.mindMaps where map.pageIndex == pageIndex {
            let joined = map.nodes.map { $0.text }.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.joined(separator: " ")
            if !joined.isEmpty {
                snippets.append(RecognizedPageSnippet(text: joined, normalizedRect: RectD(x: 0.1, y: 0.1, width: 0.8, height: 0.8), sourceType: "typed"))
            }
        }

        // 2. Index embedded PDF text layer OR run Vision OCR on scanned PDF pages (only when not yet indexed!)
        let shouldIndexPDF: Bool = {
            guard page.pdfAssetFilename != nil, page.pdfPageIndex != nil else { return false }
            if forcePDFReindex { return true }
            return !ftsIndex.hasIndexedSourceType(noteID: document.id, pageIndex: pageIndex, sourceType: "pdf")
        }()

        if shouldIndexPDF,
           let pdfName = page.pdfAssetFilename,
           let pdfIdx = page.pdfPageIndex {
            let pdfURL = assetsRootDirectory
                .appendingPathComponent(document.id.uuidString, isDirectory: true)
                .appendingPathComponent(pdfName)
            if let pdfDoc = PDFDocument(url: pdfURL),
               let pdfPage = pdfDoc.page(at: pdfIdx) {
                let crop = pdfPage.bounds(for: .cropBox)
                let isRotated = (pdfPage.rotation % 180 != 0)
                let uprightW = max(1.0, Double(isRotated ? crop.height : crop.width))
                let uprightH = max(1.0, Double(isRotated ? crop.width : crop.height))
                let pageTx = pdfPage.transform(for: .cropBox)
                let rawPDFText = pdfPage.string ?? ""
                let trimmedPDF = rawPDFText.trimmingCharacters(in: .whitespacesAndNewlines)

                if !trimmedPDF.isEmpty {
                    let nsText = rawPDFText as NSString
                    var cursor = 0
                    var validLineRects = 0
                    var lineSnippets: [RecognizedPageSnippet] = []
                    while cursor < nsText.length {
                        let lineRange = nsText.lineRange(for: NSRange(location: cursor, length: 0))
                        let lineStr = nsText.substring(with: lineRange).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !lineStr.isEmpty {
                            if let selection = pdfPage.selection(for: lineRange) {
                                let subLines = selection.selectionsByLine()
                                let pieces = subLines.isEmpty ? [selection] : subLines
                                var didAddSubLine = false
                                for sub in pieces {
                                    let sb = sub.bounds(for: pdfPage)
                                    let subText = (sub.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                                    if !sb.isEmpty, sb.width > 0.5, sb.height > 0.5 {
                                        let tb = sb.applying(pageTx)
                                        let nx = max(0.0, min(0.98, Double(tb.minX) / uprightW))
                                        let nw = max(0.02, min(1.0 - nx, Double(tb.width) / uprightW))
                                        let nh = max(0.015, min(1.0, Double(tb.height) / uprightH))
                                        let nyBottom = Double(tb.minY) / uprightH
                                        let nyTop = max(0.0, min(0.98, 1.0 - nyBottom - nh))
                                        let rect = RectD(x: nx, y: nyTop, width: nw, height: nh)
                                        lineSnippets.append(RecognizedPageSnippet(
                                            text: subText.isEmpty ? lineStr : subText,
                                            normalizedRect: rect,
                                            sourceType: "pdf"
                                        ))
                                        validLineRects += 1
                                        didAddSubLine = true
                                    }
                                }
                                // Also index word-level bounding boxes so single-word searches highlight exact words
                                let subStr = (subTextStringFallback(selection: selection) as NSString)
                                let fullRange = NSRange(location: 0, length: nsText.length)
                                _ = (subStr, fullRange)
                                nsText.enumerateSubstrings(in: lineRange, options: .byWords) { word, wRange, _, _ in
                                    guard let word, !word.isEmpty,
                                          let wSel = pdfPage.selection(for: wRange) else { return }
                                    let wb = wSel.bounds(for: pdfPage)
                                    guard !wb.isEmpty, wb.width > 0.5, wb.height > 0.5 else { return }
                                    let twb = wb.applying(pageTx)
                                    let wnx = max(0.0, min(0.99, Double(twb.minX) / uprightW))
                                    let wnw = max(0.008, min(1.0 - wnx, Double(twb.width) / uprightW))
                                    let wnh = max(0.01, min(1.0, Double(twb.height) / uprightH))
                                    let wny = max(0.0, min(0.99, 1.0 - (Double(twb.minY) / uprightH) - wnh))
                                    lineSnippets.append(RecognizedPageSnippet(
                                        text: word,
                                        normalizedRect: RectD(x: wnx, y: wny, width: wnw, height: wnh),
                                        sourceType: "pdf"
                                    ))
                                }
                                if !didAddSubLine {
                                    lineSnippets.append(RecognizedPageSnippet(
                                        text: lineStr,
                                        normalizedRect: RectD(x: 0.05, y: 0.05, width: 0.90, height: 0.05),
                                        sourceType: "pdf"
                                    ))
                                }
                            } else {
                                lineSnippets.append(RecognizedPageSnippet(
                                    text: lineStr,
                                    normalizedRect: RectD(x: 0.05, y: 0.05, width: 0.90, height: 0.05),
                                    sourceType: "pdf"
                                ))
                            }
                        }
                        let nextCursor = NSMaxRange(lineRange)
                        if nextCursor <= cursor { break }
                        cursor = nextCursor
                    }
                    // For rotated PDFs where PDFKit selection bounds fail or invert, Vision OCR on rendered upright image recovers accurate boxes
                    if pdfPage.rotation % 360 != 0 || validLineRects == 0,
                       let scannedCG = renderPDFPageForOCR(pdfPage) {
                        let ocrRects = performVisionOCR(
                            on: scannedCG,
                            languageCode: document.handwritingLanguage,
                            sourceType: "pdf",
                            drawRect: nil,
                            pageSize: CGSize(width: page.width, height: page.height)
                        )
                        if !ocrRects.isEmpty {
                            snippets.append(contentsOf: ocrRects)
                        } else {
                            snippets.append(contentsOf: lineSnippets)
                        }
                    } else {
                        snippets.append(contentsOf: lineSnippets)
                    }
                } else if let scannedCG = renderPDFPageForOCR(pdfPage) {
                    let pdfOCR = performVisionOCR(
                        on: scannedCG,
                        languageCode: document.handwritingLanguage,
                        sourceType: "pdf",
                        drawRect: nil,
                        pageSize: CGSize(width: page.width, height: page.height)
                    )
                    snippets.append(contentsOf: pdfOCR)
                }
                AppLogManager.shared.log(.info, category: "OCR", "Indexed PDF page \(pageIndex + 1) of '\(document.title)': \(snippets.count) snippets")
            }
        }

        // 2b. Index text inside embedded Images / Photos
        let pageImages = document.images.filter { $0.pageIndex == pageIndex }
        for imgObj in pageImages {
            let imgURL = assetsRootDirectory
                .appendingPathComponent(document.id.uuidString, isDirectory: true)
                .appendingPathComponent(imgObj.assetFilename)
            if let uiImg = UIImage(contentsOfFile: imgURL.path), let cgImg = uiImg.cgImage {
                let localImgRect = CGRect(
                    x: imgObj.rect.x,
                    y: imgObj.rect.y - pageOriginY,
                    width: max(20.0, imgObj.rect.width),
                    height: max(20.0, imgObj.rect.height)
                )
                let imgOCR = performVisionOCR(
                    on: cgImg,
                    languageCode: document.handwritingLanguage,
                    sourceType: "image",
                    drawRect: localImgRect,
                    pageSize: CGSize(width: page.width, height: page.height)
                )
                snippets.append(contentsOf: imgOCR)
            }
        }

        // 3. Render handwritten ink relative to this page's origin (fixes Page 2+ blank OCR images!)
        if !pageStrokes.isEmpty,
           let rendered = renderStrokesForOCR(pageStrokes, pageSize: CGSize(width: page.width, height: page.height), pageOriginY: pageOriginY) {
            let inkOCR = performVisionOCR(
                on: rendered.image,
                languageCode: document.handwritingLanguage,
                sourceType: "handwriting",
                drawRect: rendered.drawRect,
                pageSize: CGSize(width: page.width, height: page.height)
            )
            snippets.append(contentsOf: inkOCR)
        }

        let deleteFilter: Set<String>? = shouldIndexPDF ? nil : ["handwriting", "typed", "image"]
        try? ftsIndex.replacePageIndex(
            noteID: document.id,
            noteTitle: document.title,
            pageIndex: pageIndex,
            snippets: snippets,
            deletingOnlySourceTypes: deleteFilter
        )
    }

    private func performVisionOCR(
        on cgImage: CGImage,
        languageCode: String,
        sourceType: String,
        drawRect: CGRect?,
        pageSize: CGSize
    ) -> [RecognizedPageSnippet] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        let primaryLang = languageCode.replacingOccurrences(of: "_", with: "-")
        request.recognitionLanguages = primaryLang == "en-US" ? ["en-US"] : [primaryLang, "en-US"]

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        guard (try? handler.perform([request])) != nil,
              let observations = request.results else {
            return []
        }

        var out: [RecognizedPageSnippet] = []
        let hasValidDrawRect = (drawRect != nil && pageSize.width > 1 && pageSize.height > 1)

        @inline(__always)
        func toNormalizedPageRect(_ box: CGRect) -> RectD {
            let topLeftY = 1.0 - box.origin.y - box.size.height
            if hasValidDrawRect, let dr = drawRect {
                let absX = dr.origin.x + Double(box.origin.x) * Double(dr.width)
                let absY = dr.origin.y + Double(topLeftY) * Double(dr.height)
                let absW = Double(box.size.width) * Double(dr.width)
                let absH = Double(box.size.height) * Double(dr.height)
                let nx = max(0.0, min(0.99, absX / Double(pageSize.width)))
                let ny = max(0.0, min(0.99, absY / Double(pageSize.height)))
                let nw = max(0.008, min(1.0 - nx, absW / Double(pageSize.width)))
                let nh = max(0.008, min(1.0 - ny, absH / Double(pageSize.height)))
                return RectD(x: nx, y: ny, width: nw, height: nh)
            }
            return RectD(
                x: Double(box.origin.x),
                y: Double(topLeftY),
                width: Double(box.size.width),
                height: Double(box.size.height)
            )
        }

        for obs in observations {
            guard let top = obs.topCandidates(1).first else { continue }
            let str = top.string
            out.append(RecognizedPageSnippet(text: str, normalizedRect: toNormalizedPageRect(obs.boundingBox), sourceType: sourceType))
            // Also index individual words with exact sub-bounding boxes so single-word searches pinpoint cleanly
            let ns = str as NSString
            ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: .byWords) { word, wRange, _, _ in
                guard let word, !word.isEmpty,
                      let swiftRange = Range(wRange, in: str),
                      let wordObs = try? top.boundingBox(for: swiftRange) else { return }
                out.append(RecognizedPageSnippet(text: word, normalizedRect: toNormalizedPageRect(wordObs.boundingBox), sourceType: sourceType))
            }
        }
        return out
    }

    private func subTextStringFallback(selection: PDFSelection) -> String {
        selection.string ?? ""
    }

    private func renderPDFPageForOCR(_ pdfPage: PDFPage) -> CGImage? {
        let crop = pdfPage.bounds(for: .cropBox)
        let isRotated = (pdfPage.rotation % 180 != 0)
        let uprightW = isRotated ? crop.height : crop.width
        let uprightH = isRotated ? crop.width : crop.height
        guard uprightW > 1, uprightH > 1 else { return nil }
        let targetW = min(max(Int(uprightW * 2.5), 1100), 2600)
        let scale = CGFloat(targetW) / uprightW
        let targetH = max(64, min(3600, Int((uprightH * scale).rounded())))

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: targetW, height: targetH), format: format)
        let img = renderer.image { ctx in
            let cg = ctx.cgContext
            cg.setFillColor(UIColor.white.cgColor)
            cg.fill(CGRect(x: 0, y: 0, width: targetW, height: targetH))
            cg.translateBy(x: 0, y: CGFloat(targetH))
            cg.scaleBy(x: scale, y: -scale)
            pdfPage.draw(with: .cropBox, to: cg)
        }
        return img.cgImage
    }

    private func renderStrokesForOCR(_ strokes: [InkStroke], pageSize: CGSize, pageOriginY: Double) -> (image: CGImage, drawRect: CGRect)? {
        let margin: CGFloat = 36.0
        let unionRect = strokes.dropFirst().reduce(strokes[0].bounds) { $0.union($1.bounds) }
        let rawBounds = pageSize.width > 1600
            ? CGRect(x: unionRect.x, y: unionRect.y, width: max(unionRect.width, 100), height: max(unionRect.height, 100))
            : CGRect(origin: .zero, size: pageSize)
        let drawBounds = rawBounds.insetBy(dx: -margin, dy: -margin)

        let targetW = min(max(Int(drawBounds.width * 3.0), 1024), 3200)
        let scale = CGFloat(targetW) / max(drawBounds.width, 1)
        let targetH = max(64, min(4200, Int((drawBounds.height * scale).rounded())))
        let mappedDrawRect = CGRect(
            x: drawBounds.origin.x,
            y: drawBounds.origin.y,
            width: CGFloat(targetW) / scale,
            height: CGFloat(targetH) / scale
        )

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: targetW, height: targetH), format: format)
        let image = renderer.image { ctx in
            let cg = ctx.cgContext
            cg.setFillColor(UIColor.white.cgColor)
            cg.fill(CGRect(x: 0, y: 0, width: targetW, height: targetH))

            cg.scaleBy(x: scale, y: scale)
            cg.translateBy(x: -drawBounds.origin.x, y: -drawBounds.origin.y - CGFloat(pageOriginY))
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            cg.setStrokeColor(UIColor.black.cgColor)
            cg.setFillColor(UIColor.black.cgColor)

            let denseStride = strokes.count > 1500 ? 2 : 1
            for strokeIdx in stride(from: 0, to: strokes.count, by: denseStride) {
                let stroke = strokes[strokeIdx]
                guard stroke.tool != .highlighter else { continue }
                for seg in stroke.segments {
                    let w = CGFloat(max(2.4, (seg.width0 + seg.width1) * 0.65))
                    if seg.p0.distance(to: seg.p1) < 1.2 {
                        let r = w * 0.5
                        cg.fillEllipse(in: CGRect(x: seg.p0.x - r, y: seg.p0.y - r, width: w, height: w))
                    } else {
                        cg.beginPath()
                        cg.move(to: CGPoint(x: seg.p0.x, y: seg.p0.y))
                        cg.addCurve(
                            to: CGPoint(x: seg.p1.x, y: seg.p1.y),
                            control1: CGPoint(x: seg.cp1.x, y: seg.cp1.y),
                            control2: CGPoint(x: seg.cp2.x, y: seg.cp2.y)
                        )
                        cg.setLineWidth(w)
                        cg.strokePath()
                    }
                }
            }
        }
        guard let cgImg = image.cgImage else { return nil }
        return (cgImg, mappedDrawRect)
    }
}
