import Foundation
import UIKit
import Vision
import DocumentModel
import SearchCore
import InkEngineMath

/// Runs incremental on-device Vision OCR on a low-priority background queue whenever strokes pause or a note closes,
/// populating the SQLite FTS5 spatial bounding-box index with zero impact on 240Hz drawing latency.
public final class VisionOCRIndexer {
    private let ftsIndex: SQLiteFTS5Index?
    private let queue = DispatchQueue(label: "com.veritas.ocr.background", qos: .utility)
    private var pendingDebounceWork: DispatchWorkItem?

    public init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dbURL = appSupport.appendingPathComponent("VeritasLibrary/search_fts5.sqlite3")
        do {
            self.ftsIndex = try SQLiteFTS5Index(databaseURL: dbURL)
        } catch {
            self.ftsIndex = nil
            AppLogManager.shared.log(.error, category: "OCR", "Failed opening SQLite FTS5 index: \(error.localizedDescription)")
        }
    }

    public func scheduleIncrementalIndex(document: VeritasDocument, pageIndex: Int, delay: TimeInterval = 1.4) {
        pendingDebounceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.indexPageNow(document: document, pageIndex: pageIndex)
        }
        pendingDebounceWork = work
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    public func indexEntireDocument(_ document: VeritasDocument) {
        queue.async { [weak self] in
            for idx in 0..<document.pages.count {
                self?.indexPageNow(document: document, pageIndex: idx)
            }
        }
    }

    public func search(query: String, noteID: UUID? = nil) -> [HandwritingSearchHit] {
        (try? ftsIndex?.search(query: query, noteIDFilter: noteID, limit: 60)) ?? []
    }

    public func removeNoteIndex(noteID: UUID) {
        queue.async { [weak self] in
            try? self?.ftsIndex?.removeNote(noteID: noteID)
        }
    }

    private func indexPageNow(document: VeritasDocument, pageIndex: Int) {
        guard let ftsIndex, pageIndex >= 0, pageIndex < document.pages.count else { return }
        let page = document.pages[pageIndex]
        let pageStrokes = document.strokes.filter { $0.pageIndex == pageIndex }
        let pageTexts = document.textBoxes.filter { $0.pageIndex == pageIndex }

        var snippets: [RecognizedPageSnippet] = []

        // 1. Index typed text boxes directly with exact normalized boxes
        for box in pageTexts where !box.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let nr = RectD(
                x: box.rect.x / max(page.width, 1),
                y: box.rect.y / max(page.height, 1),
                width: box.rect.width / max(page.width, 1),
                height: box.rect.height / max(page.height, 1)
            )
            snippets.append(RecognizedPageSnippet(text: box.text, normalizedRect: nr, sourceType: "typed"))
        }

        // 2. Render handwritten ink to offscreen high-contrast monochrome bitmap & run VNRecognizeTextRequest
        if !pageStrokes.isEmpty, let cgImage = renderStrokesForOCR(pageStrokes, pageSize: CGSize(width: page.width, height: page.height)) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.recognitionLanguages = [document.handwritingLanguage.replacingOccurrences(of: "_", with: "-")]

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            if (try? handler.perform([request])) != nil, let observations = request.results {
                for obs in observations {
                    guard let top = obs.topCandidates(1).first else { continue }
                    // Convert Vision bottom-left origin -> top-left normalized coordinates
                    let box = obs.boundingBox
                    let topLeftY = 1.0 - box.origin.y - box.size.height
                    let nr = RectD(
                        x: Double(box.origin.x),
                        y: Double(topLeftY),
                        width: Double(box.size.width),
                        height: Double(box.size.height)
                    )
                    snippets.append(RecognizedPageSnippet(text: top.string, normalizedRect: nr, sourceType: "handwriting"))
                }
            }
        }

        try? ftsIndex.replacePageIndex(
            noteID: document.id,
            noteTitle: document.title,
            pageIndex: pageIndex,
            snippets: snippets
        )
    }

    private func renderStrokesForOCR(_ strokes: [InkStroke], pageSize: CGSize) -> CGImage? {
        // Compute tight ink bounds in whiteboard or paged mode so OCR works smoothly on huge canvases too
        let unionRect = strokes.dropFirst().reduce(strokes[0].bounds) { $0.union($1.bounds) }
        let drawBounds = pageSize.width > 1600
            ? CGRect(x: unionRect.x, y: unionRect.y, width: max(unionRect.width, 100), height: max(unionRect.height, 100))
            : CGRect(origin: .zero, size: pageSize)

        let targetW = min(max(Int(drawBounds.width * 1.5), 512), 2400)
        let scale = CGFloat(targetW) / max(drawBounds.width, 1)
        let targetH = max(256, min(3200, Int(drawBounds.height * scale)))

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: targetW, height: targetH), format: format)
        let image = renderer.image { ctx in
            let cg = ctx.cgContext
            cg.setFillColor(UIColor.white.cgColor)
            cg.fill(CGRect(x: 0, y: 0, width: targetW, height: targetH))

            cg.scaleBy(x: scale, y: scale)
            cg.translateBy(x: -drawBounds.origin.x, y: -drawBounds.origin.y)
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            cg.setStrokeColor(UIColor.black.cgColor)

            for stroke in strokes where stroke.tool != .highlighter {
                for seg in stroke.segments {
                    let path = UIBezierPath()
                    path.move(to: CGPoint(x: seg.p0.x, y: seg.p0.y))
                    path.addCurve(
                        to: CGPoint(x: seg.p1.x, y: seg.p1.y),
                        controlPoint1: CGPoint(x: seg.cp1.x, y: seg.cp1.y),
                        controlPoint2: CGPoint(x: seg.cp2.x, y: seg.cp2.y)
                    )
                    cg.addPath(path.cgPath)
                    cg.setLineWidth(CGFloat(max(1.5, (seg.width0 + seg.width1) * 0.5)))
                    cg.strokePath()
                }
            }
        }
        return image.cgImage
    }
}
