import XCTest
import DocumentModel
@testable import InkEngineMath

final class InkPhysicsTests: XCTestCase {

    func testOneEuroFilterReducesJitterWhilePreservingDirection() {
        var filter = StrokePointFilter2D(minCutoff: 3.2, beta: 0.025)
        var t = 100.0
        var lastX = -1.0
        for step in 0..<40 {
            let jitter = (step % 2 == 0) ? 0.6 : -0.6
            let sample = StrokeInputSample(
                position: Vec2(Double(step) * 4.0, 50.0 + jitter),
                timestamp: t,
                force: 1.0
            )
            let out = filter.filter(sample: sample, stabilizationStrength: 0.5)
            XCTAssertGreaterThan(out.position.x, lastX)
            if step >= 1 {
                XCTAssertLessThan(abs(out.position.y - 50.0), 0.55)
            }
            if step >= 5 {
                XCTAssertLessThan(abs(out.position.y - 50.0), 0.40)
            }
            lastX = out.position.x
            t += 1.0 / 240.0
        }
    }

    func testNotabilityFountainPenVelocityThinningCurve() {
        let preset = InkCalibrationPreset.notabilityDefault
        let slowW = InkWidthPhysics.computeWidth(
            tool: .fountain,
            baseWidth: 3.1875,
            velocity: 10.0,
            force: 1.0,
            altitude: .pi / 2,
            azimuth: 0,
            tangentAngle: 0,
            nibAngle: .pi / 4,
            preset: preset
        )
        let fastW = InkWidthPhysics.computeWidth(
            tool: .fountain,
            baseWidth: 3.1875,
            velocity: 700.0,
            force: 1.0,
            altitude: .pi / 2,
            azimuth: 0,
            tangentAngle: 0,
            nibAngle: .pi / 4,
            preset: preset
        )
        XCTAssertGreaterThan(slowW, fastW)
        XCTAssertGreaterThan(fastW, 0.5)
    }

    func testBallpointUniformAndLiftOffTaper() {
        let builder = LiveInkStrokeBuilder(
            tool: .pen,
            color: .black,
            baseWidth: 3.1875,
            preset: .notabilityDefault
        )
        var t = 0.0
        var samples: [StrokeInputSample] = []
        for i in 0..<25 {
            samples.append(StrokeInputSample(position: Vec2(Double(i) * 5.0, 20.0), timestamp: t, force: 1.0))
            t += 1.0 / 240.0
        }
        builder.appendCoalesced(samples)
        let stroke = builder.finalizeStroke()

        XCTAssertGreaterThan(stroke.segments.count, 5)
        // Pen stays blunt & rounded at ends (no needle-sharp tip), while maintaining mid width
        let midW = stroke.segments[stroke.segments.count / 2].width0
        let endW = stroke.segments.last!.width1
        XCTAssertEqual(midW, 3.1875, accuracy: 0.05)
        XCTAssertGreaterThanOrEqual(endW, midW * 0.85)
        XCTAssertLessThanOrEqual(endW, midW)

        // Fountain pen keeps a stronger gentle lift-off taper (floor ~0.78)
        let fountainBuilder = LiveInkStrokeBuilder(
            tool: .fountain,
            color: .black,
            baseWidth: 3.1875,
            preset: .notabilityDefault
        )
        fountainBuilder.appendCoalesced(samples)
        let fountainStroke = fountainBuilder.finalizeStroke()
        let fMidW = fountainStroke.segments[fountainStroke.segments.count / 2].width0
        let fEndW = fountainStroke.segments.last!.width1
        XCTAssertLessThan(fEndW, fMidW * 0.88)
        XCTAssertGreaterThanOrEqual(fEndW, fMidW * 0.70)
    }

    func testQuadTreePartialEraserSplitsStroke() {
        let index = SpatialStrokeIndex()
        let segs = (0..<10).map { i in
            let x0 = Double(i) * 20.0
            let x1 = x0 + 20.0
            return CubicInkSegment(
                p0: Vec2(x0, 50), cp1: Vec2(x0 + 6, 50), cp2: Vec2(x1 - 6, 50), p1: Vec2(x1, 50),
                width0: 3.0, width1: 3.0
            )
        }
        let stroke = InkStroke(tool: .pen, color: .black, baseWidth: 3.0, pageIndex: 0, segments: segs)
        index.insert(stroke)

        // Erase right through the middle at x=100, y=50
        let res = index.erasePartial(from: Vec2(100, 40), to: Vec2(100, 60), radius: 8.0, pageIndex: 0)
        XCTAssertEqual(res.removedStrokeIDs, [stroke.id])
        XCTAssertEqual(res.replacementStrokes.count, 2)
    }

    func testEllipseAndRightAngleTrianglePreservedInHoldToSnap() {
        // 1. Wide ellipse (200x80 -> aspect 0.4 < 0.84) must snap to .ellipse, not circle
        var ellipseSegs: [CubicInkSegment] = []
        let count = 36
        for i in 0..<count {
            let a0 = (Double(i) / Double(count)) * .pi * 2.0
            let a1 = (Double(i + 1) / Double(count)) * .pi * 2.0
            let p0 = Vec2(200 + cos(a0) * 100.0, 200 + sin(a0) * 40.0)
            let p1 = Vec2(200 + cos(a1) * 100.0, 200 + sin(a1) * 40.0)
            ellipseSegs.append(CubicInkSegment(p0: p0, cp1: p0, cp2: p1, p1: p1, width0: 3, width1: 3))
        }
        let ellipseStroke = InkStroke(tool: .pen, color: .black, baseWidth: 3, pageIndex: 0, segments: ellipseSegs)
        let ellipseResult = HoldToSnapRecognizer.recognize(stroke: ellipseStroke)
        if case .ellipse(let rect) = ellipseResult {
            XCTAssertGreaterThan(rect.width / rect.height, 1.8)
        } else {
            XCTFail("Expected .ellipse for wide oval stroke, got \(String(describing: ellipseResult))")
        }

        // 2. Right-angle triangle (bottom-left (100,300) -> top-left (100,140) -> bottom-right (260,300) -> closed)
        let triPts = [
            Vec2(100, 300), Vec2(100, 240), Vec2(100, 180), Vec2(100, 140),
            Vec2(140, 180), Vec2(200, 240), Vec2(260, 300),
            Vec2(200, 300), Vec2(150, 300), Vec2(101, 300)
        ]
        var triSegs: [CubicInkSegment] = []
        for i in 0..<(triPts.count - 1) {
            triSegs.append(CubicInkSegment(p0: triPts[i], cp1: triPts[i], cp2: triPts[i + 1], p1: triPts[i + 1], width0: 3, width1: 3))
        }
        let triStroke = InkStroke(tool: .pen, color: .black, baseWidth: 3, pageIndex: 0, segments: triSegs)
        let triResult = HoldToSnapRecognizer.recognize(stroke: triStroke)
        if case .triangle(let verts) = triResult {
            XCTAssertEqual(verts.count, 3)
        } else {
            XCTFail("Expected .triangle for right-angle stroke, got \(String(describing: triResult))")
        }
    }

    func testNewPagedDocumentStartsWithTwoPages() {
        let pagedDoc = VeritasDocument(title: "Two Page Note", layoutMode: .seamless)
        XCTAssertEqual(pagedDoc.pages.count, 2)
        let whiteboardDoc = VeritasDocument(title: "WB", layoutMode: .whiteboard, paperSize: .whiteboard)
        XCTAssertEqual(whiteboardDoc.pages.count, 1)
    }

    func testPartialEraserSplitsSingleLongSegmentViaDeCasteljau() {
        let index = SpatialStrokeIndex()
        let longSeg = CubicInkSegment(
            p0: Vec2(0, 100), cp1: Vec2(66, 100), cp2: Vec2(133, 100), p1: Vec2(200, 100),
            width0: 3.0, width1: 3.0
        )
        let stroke = InkStroke(tool: .pen, color: .black, baseWidth: 3.0, pageIndex: 0, segments: [longSeg])
        index.insert(stroke)

        let res = index.erasePartial(from: Vec2(100, 90), to: Vec2(100, 110), radius: 8.0, pageIndex: 0)
        XCTAssertEqual(res.removedStrokeIDs, [stroke.id])
        XCTAssertEqual(res.replacementStrokes.count, 2)
    }

    func testLegacyShapeAndTextBoxJSONDecodeWithoutNewFields() throws {
        let legacyShapeJSON = """
        {
          "id": "11111111-1111-1111-1111-111111111111",
          "kind": "hexagon",
          "rect": { "x": 10, "y": 20, "width": 100, "height": 80 },
          "rotation": 0,
          "strokeColor": { "r": 0, "g": 0, "b": 0, "a": 1 },
          "strokeWidth": 3.0,
          "dashPattern": "solid",
          "pageIndex": 0
        }
        """
        let shapeData = Data(legacyShapeJSON.utf8)
        let decodedShape = try JSONDecoder().decode(ShapeObject.self, from: shapeData)
        XCTAssertEqual(decodedShape.cornerRadius, 0)
        XCTAssertEqual(decodedShape.isLocked, false)
        XCTAssertNil(decodedShape.polygonSides)
        XCTAssertTrue(decodedShape.erasedPaths.isEmpty)
        XCTAssertNil(decodedShape.lineStart)
    }

    func testHoldToSnapRecognizesSingleStrokeArrow() {
        var pts: [Vec2] = []
        for i in 0...16 {
            pts.append(Vec2(20.0 + Double(i) * 10.0, 100.0))
        }
        pts.append(Vec2(165.0, 86.0))
        pts.append(Vec2(150.0, 74.0))

        var segs: [CubicInkSegment] = []
        for i in 0..<(pts.count - 1) {
            segs.append(CubicInkSegment(
                p0: pts[i], cp1: pts[i], cp2: pts[i + 1], p1: pts[i + 1],
                width0: 3.1875, width1: 3.1875
            ))
        }
        let stroke = InkStroke(tool: .pen, segments: segs)
        let snap = HoldToSnapRecognizer.recognize(stroke: stroke)
        if case .arrow(let start, let end) = snap {
            XCTAssertEqual(start.x, 20.0, accuracy: 1.0)
            XCTAssertEqual(end.x, 180.0, accuracy: 2.0)
        } else {
            XCTFail("Expected arrow recognition, got \(String(describing: snap))")
        }
    }

    func testBluntPenCapDoesNotPinchToNeedle() {
        var segs: [CubicInkSegment] = []
        for i in 0..<10 {
            segs.append(CubicInkSegment(
                p0: Vec2(Double(i) * 10.0, 50.0),
                cp1: Vec2(Double(i) * 10.0 + 3.0, 50.0),
                cp2: Vec2(Double(i) * 10.0 + 7.0, 50.0),
                p1: Vec2(Double(i + 1) * 10.0, 50.0),
                width0: 4.0,
                width1: 4.0
            ))
        }
        InkWidthPhysics.applyTaper(to: &segs, tool: .pen, startTaperLength: 2.0, endTaperLength: 4.2)
        XCTAssertGreaterThanOrEqual(segs.first!.width0, 3.5)
        XCTAssertGreaterThanOrEqual(segs.last!.width1, 3.5)
    }

    func testVeritasDocumentExtendedCodableDefaults() throws {
        let doc = VeritasDocument(
            title: "Media & Stickers Test",
            shapes: [
                ShapeObject(
                    kind: .arrow,
                    rect: RectD(x: 10, y: 20, width: 100, height: 40),
                    strokeColor: .black,
                    lineStart: Vec2(10, 60),
                    lineEnd: Vec2(110, 20),
                    erasedPaths: [ErasedMaskPath(points: [Vec2(40, 40)], radius: 10)]
                )
            ],
            stickers: [StickerObject(stickerKind: "noteYellow", rect: RectD(x: 50, y: 50, width: 200, height: 200))],
            mediaEmbeds: [MediaEmbedObject(kind: .webArticle, title: "Docs", urlString: "https://apple.com", rect: RectD(x: 60, y: 280, width: 300, height: 80))]
        )
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        let data = try enc.encode(doc)
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let decoded = try dec.decode(VeritasDocument.self, from: data)
        XCTAssertEqual(decoded.stickers.count, 1)
        XCTAssertEqual(decoded.mediaEmbeds.count, 1)
        XCTAssertEqual(decoded.shapes.first?.kind, .arrow)
        XCTAssertEqual(decoded.shapes.first?.erasedPaths.count, 1)
        XCTAssertEqual(decoded.shapes.first?.lineStart, Vec2(10, 60))
    }
}
