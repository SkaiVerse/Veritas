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

        // Size 12 (legacy 30pt -> 23.90625pt) must stay strictly within 0.60..1.00 and reach 0.60 by 700..900 pt/s
        let size12 = InkCalibrationPreset.notabilityPenWidths[11]
        let s12Slow = InkWidthPhysics.computeWidth(
            tool: .fountain, baseWidth: size12, velocity: 0.0, force: 1.0,
            altitude: .pi / 2, azimuth: 0, tangentAngle: 0, nibAngle: .pi / 4, preset: preset
        )
        let s12Fast = InkWidthPhysics.computeWidth(
            tool: .fountain, baseWidth: size12, velocity: 780.0, force: 1.0,
            altitude: .pi / 2, azimuth: 0, tangentAngle: 0, nibAngle: .pi / 4, preset: preset
        )
        let s12HardPress = InkWidthPhysics.computeWidth(
            tool: .fountain, baseWidth: size12, velocity: 0.0, force: 2.2,
            altitude: .pi / 2, azimuth: 0, tangentAngle: 0, nibAngle: .pi / 4, preset: preset
        )
        XCTAssertEqual(s12Slow / size12, 1.00, accuracy: 0.005)
        XCTAssertEqual(s12Fast / size12, 0.60, accuracy: 0.005)
        XCTAssertEqual(s12Slow, s12HardPress, accuracy: 0.001)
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
        let liveStartW = builder.currentCommittedSegments().first!.width0
        let stroke = builder.finalizeStroke()

        XCTAssertGreaterThan(stroke.segments.count, 5)
        // Ballpoint stays uniform mid-stroke while tapering smoothly at start (~0.85) and end (~0.75) over 0.5x/1.0x width
        let startW = stroke.segments.first!.width0
        let midW = stroke.segments[stroke.segments.count / 2].width0
        let endW = stroke.segments.last!.width1
        XCTAssertEqual(midW, 3.1875, accuracy: 0.05)
        XCTAssertEqual(startW, midW * 0.85, accuracy: 0.06)
        XCTAssertEqual(liveStartW, startW, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(endW, midW * 0.74)
        XCTAssertLessThan(endW, midW * 0.80)

        // Size 12 Ballpoint tapers gradually over 1.0x width (~24pt) instead of a 1pt step
        let size12 = InkCalibrationPreset.notabilityPenWidths[11]
        let s12Builder = LiveInkStrokeBuilder(tool: .pen, color: .black, baseWidth: size12, preset: .notabilityDefault)
        var s12Samples: [StrokeInputSample] = []
        for i in 0..<40 {
            s12Samples.append(StrokeInputSample(position: Vec2(Double(i) * 3.0, 20.0), timestamp: Double(i) / 240.0, force: 1.0))
        }
        s12Builder.appendCoalesced(s12Samples)
        let s12Stroke = s12Builder.finalizeStroke()
        let s12Mid = s12Stroke.segments[s12Stroke.segments.count / 2].width0
        XCTAssertEqual(s12Mid, size12, accuracy: 0.05)
        XCTAssertEqual(s12Stroke.segments.first!.width0 / s12Mid, 0.85, accuracy: 0.03)
        XCTAssertEqual(s12Stroke.segments.last!.width1 / s12Mid, 0.75, accuracy: 0.03)
        // Verify gradual transition 6pt before tip (not 1.0 -> 0.75 in one final segment)
        XCTAssertLessThan(s12Stroke.segments[s12Stroke.segments.count - 5].width0, s12Mid * 0.96)

        // Fountain pen uses speed-sensitive lift-off taper (floor ~0.65 at fast flick, ~0.85 slow stop)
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
        XCTAssertGreaterThanOrEqual(fEndW, fMidW * 0.62)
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
        if case .ellipse(let rect, _) = ellipseResult {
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
        if case .arrow(let start, let end, let controlPoint) = snap {
            XCTAssertEqual(start.x, 20.0, accuracy: 1.0)
            XCTAssertEqual(end.x, 180.0, accuracy: 2.0)
            XCTAssertNil(controlPoint)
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
        InkWidthPhysics.applyTaper(to: &segs, tool: .pen, startTaperLength: 0.5, endTaperLength: 1.0)
        XCTAssertGreaterThanOrEqual(segs.first!.width0, 4.0 * 0.85 - 0.01)
        XCTAssertGreaterThanOrEqual(segs.last!.width1, 4.0 * 0.75 - 0.01)
        XCTAssertLessThan(segs.first!.width0, 3.55)
        XCTAssertLessThan(segs.last!.width1, 3.15)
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
                    controlPoint: Vec2(60, 10),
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
        XCTAssertEqual(decoded.shapes.first?.controlPoint, Vec2(60, 10))
    }

    func testPencilTiltSignificantlyBroadensWidth() {
        let upright = InkWidthPhysics.computeWidth(
            tool: .pencil,
            baseWidth: 3.2,
            velocity: 120,
            force: 1.0,
            altitude: 1.45,
            azimuth: 0,
            tangentAngle: 0,
            nibAngle: 0,
            preset: .notabilityDefault
        )
        let tilted = InkWidthPhysics.computeWidth(
            tool: .pencil,
            baseWidth: 3.2,
            velocity: 120,
            force: 1.0,
            altitude: 0.35,
            azimuth: 0,
            tangentAngle: 0,
            nibAngle: 0,
            preset: .notabilityDefault
        )
        XCTAssertGreaterThan(tilted / upright, 3.0)
    }

    func testRoundedCapsAndZigZagCornersProduceValidSmoothGeometry() {
        let seg1 = CubicInkSegment(p0: Vec2(0, 0), cp1: Vec2(15, 0), cp2: Vec2(30, 0), p1: Vec2(45, 0), width0: 8, width1: 8)
        let seg2 = CubicInkSegment(p0: Vec2(45, 0), cp1: Vec2(30, 10), cp2: Vec2(15, 20), p1: Vec2(0, 30), width0: 8, width1: 8)
        let verts = StrokeTessellator.tessellateRibbon(segments: [seg1, seg2], zoomScale: 1.0)
        // High-resolution 16-segment start & end caps + smooth outer fan
        XCTAssertGreaterThan(verts.count, 120)
        for v in verts {
            XCTAssertTrue(v.x.isFinite && v.y.isFinite && v.halfWidth > 0)
        }
    }

    func testLowStabilizationCircleFairingPreservesRadius() {
        var preset = InkCalibrationPreset.notabilityDefault
        preset.stabilizationStrength = 0.0
        let builder = LiveInkStrokeBuilder(tool: .pen, color: .black, baseWidth: 3.2, preset: preset)
        let center = Vec2(200, 200)
        let radius = 60.0
        var samples: [StrokeInputSample] = []
        for i in 0...72 {
            let th = (Double(i) / 72.0) * .pi * 2.0
            let wobble = (i % 2 == 0) ? 0.9 : -0.9
            samples.append(StrokeInputSample(
                position: Vec2(center.x + cos(th) * (radius + wobble), center.y + sin(th) * (radius - wobble)),
                timestamp: Double(i) * (1.0 / 120.0),
                force: 1.0
            ))
        }
        builder.appendCoalesced(samples)
        let stroke = builder.finalizeStroke()
        let radii = stroke.segments.map { $0.p0.distance(to: center) }
        let meanR = radii.reduce(0, +) / Double(max(1, radii.count))
        XCTAssertEqual(meanR, radius, accuracy: 2.5)
    }

    func testTiltedEllipseCurvedArrowAndMidEdgeTriangleHoldToSnap() {
        // 1. Diagonal 35 deg tilted ellipse must stay .ellipse with preserved tilt & aspect
        let rot = 0.61
        let c = cos(rot), s = sin(rot)
        var tiltSegs: [CubicInkSegment] = []
        let n = 40
        for i in 0..<n {
            let a0 = (Double(i) / Double(n)) * .pi * 2.0
            let a1 = (Double(i + 1) / Double(n)) * .pi * 2.0
            let lx0 = cos(a0) * 110.0, ly0 = sin(a0) * 42.0
            let lx1 = cos(a1) * 110.0, ly1 = sin(a1) * 42.0
            let p0 = Vec2(250 + lx0 * c - ly0 * s, 250 + lx0 * s + ly0 * c)
            let p1 = Vec2(250 + lx1 * c - ly1 * s, 250 + lx1 * s + ly1 * c)
            tiltSegs.append(CubicInkSegment(p0: p0, cp1: p0, cp2: p1, p1: p1, width0: 3, width1: 3))
        }
        let tiltResult = HoldToSnapRecognizer.recognize(stroke: InkStroke(tool: .pen, segments: tiltSegs))
        if case .ellipse(let rect, let estRot) = tiltResult {
            XCTAssertGreaterThan(max(rect.width, rect.height) / max(min(rect.width, rect.height), 1), 1.8)
            XCTAssertEqual(abs(estRot), rot, accuracy: 0.20)
        } else {
            XCTFail("Expected tilted .ellipse, got \(String(describing: tiltResult))")
        }

        // 2. Right-angle triangle starting mid-edge with tail overshoot
        let midStart = Vec2(100, 220)
        let vTop = Vec2(100, 120)
        let vRight = Vec2(260, 280)
        let vCorner = Vec2(100, 280)
        let triPts = [
            midStart, Vec2(100, 170), vTop,
            Vec2(140, 160), Vec2(180, 200), Vec2(220, 240), vRight,
            Vec2(200, 280), Vec2(150, 280), vCorner,
            Vec2(100, 240), Vec2(100, 215)
        ]
        let triSegs = zip(triPts, triPts.dropFirst()).map {
            CubicInkSegment(p0: $0.0, cp1: $0.0, cp2: $0.1, p1: $0.1, width0: 3, width1: 3)
        }
        let triResult = HoldToSnapRecognizer.recognize(stroke: InkStroke(tool: .pen, segments: triSegs))
        if case .triangle(let verts) = triResult {
            XCTAssertEqual(verts.count, 3)
        } else {
            XCTFail("Expected .triangle for mid-edge right-angle stroke, got \(String(describing: triResult))")
        }

        // 3. Curved single-stroke arrow must preserve quadratic bend controlPoint
        var arrowPts: [Vec2] = []
        let aStart = Vec2(40, 180), aEnd = Vec2(240, 180), aCtrl = Vec2(140, 80)
        for i in 0...20 {
            let t = Double(i) / 20.0
            let u = 1.0 - t
            arrowPts.append(Vec2(
                u * u * aStart.x + 2 * u * t * aCtrl.x + t * t * aEnd.x,
                u * u * aStart.y + 2 * u * t * aCtrl.y + t * t * aEnd.y
            ))
        }
        arrowPts.append(Vec2(226, 172))
        arrowPts.append(Vec2(215, 165))
        let curvedSegs = zip(arrowPts, arrowPts.dropFirst()).map {
            CubicInkSegment(p0: $0.0, cp1: $0.0, cp2: $0.1, p1: $0.1, width0: 3, width1: 3)
        }
        let curvedResult = HoldToSnapRecognizer.recognize(stroke: InkStroke(tool: .pen, segments: curvedSegs))
        if case .arrow(_, _, let ctrl) = curvedResult {
            XCTAssertNotNil(ctrl)
        } else {
            XCTFail("Expected curved .arrow with controlPoint, got \(String(describing: curvedResult))")
        }
    }

    func testRescaledStabilizationBaselineAndCeilingPreserveDirectionAndRoundEnds() {
        // Zero stabilization already starts at smooth Notability baseline without boxy caps;
        // full 100% stabilization flows further without distorting endpoint radii or throwing NaNs.
        for strength in [0.0, 0.5, 1.0] {
            var preset = InkCalibrationPreset.notabilityDefault
            preset.stabilizationStrength = strength
            let builder = LiveInkStrokeBuilder(tool: .pen, color: .black, baseWidth: 3.1875, preset: preset)
            var samples: [StrokeInputSample] = []
            for i in 0..<45 {
                let x = Double(i) * 4.5
                let y = 120.0 + sin(Double(i) * 0.45) * 3.5 + (i % 2 == 0 ? 1.8 : -1.8)
                samples.append(StrokeInputSample(position: Vec2(x, y), timestamp: Double(i) * (1.0 / 120.0), force: 1.0))
            }
            builder.appendCoalesced(samples)
            let stroke = builder.finalizeStroke()
            XCTAssertFalse(stroke.segments.isEmpty)
            let verts = StrokeTessellator.tessellateRibbon(segments: stroke.segments, zoomScale: 1.0)
            XCTAssertGreaterThan(verts.count, 40)
            XCTAssertFalse(verts.contains { $0.x.isNaN || $0.y.isNaN })
        }
    }

    func testCapJunctionContinuousTangentUnder3DegreesAndPredictedJoinNoStartCap() {
        var curvedSegs: [CubicInkSegment] = []
        let R = 45.0
        let w = InkCalibrationPreset.notabilityPenWidths[11]
        for i in 0..<12 {
            let a0 = Double(i) * 0.12
            let a1 = Double(i + 1) * 0.12
            let p0 = Vec2(R * cos(a0), R * sin(a0))
            let p1 = Vec2(R * cos(a1), R * sin(a1))
            let t0 = Vec2(-sin(a0), cos(a0)) * (R * (a1 - a0) / 3.0)
            let t1 = Vec2(-sin(a1), cos(a1)) * (R * (a1 - a0) / 3.0)
            curvedSegs.append(CubicInkSegment(
                p0: p0, cp1: p0 + t0, cp2: p1 - t1, p1: p1, width0: w, width1: w
            ))
        }
        let angles = StrokeTessellator.capJunctionAngleDegrees(segments: curvedSegs, zoomScale: 1.0)
        XCTAssertLessThan(angles.startDeg, 3.0)
        XCTAssertLessThan(angles.endDeg, 3.0)

        let withCaps = StrokeTessellator.tessellateRibbon(segments: curvedSegs, zoomScale: 1.0, includeStartCap: true)
        let withoutStartCap = StrokeTessellator.tessellateRibbon(segments: curvedSegs, zoomScale: 1.0, includeStartCap: false)
        XCTAssertGreaterThan(withCaps.count, withoutStartCap.count + 30)
        let expectedEdgeScale = Float(((w * 0.5) + 0.5) / (w * 0.5))
        XCTAssertEqual(abs(withoutStartCap[0].edgeSign), expectedEdgeScale, accuracy: 0.001)

        // Verify R = 45pt curved start edge direction (< 3 deg) and tapered cap radius for BOTH Ballpoint (.pen) and Fountain (.fountain)
        for tool in [InkToolKind.pen, InkToolKind.fountain] {
            var preset = InkCalibrationPreset.notabilityDefault
            preset.stabilizationStrength = 1.0
            let builder = LiveInkStrokeBuilder(tool: tool, color: .black, baseWidth: w, preset: preset)
            var samples: [StrokeInputSample] = []
            for k in 0..<60 {
                let a = Double(k) * 0.035 // ~1.575pt step along R=45pt circle
                samples.append(StrokeInputSample(
                    position: Vec2(100.0 + R * cos(a), 100.0 + R * sin(a)),
                    timestamp: Double(k) * (1.0 / 240.0),
                    force: 1.0
                ))
            }
            // Add tiny 0.45pt off-axis lift tremor to confirm end cap tangent resists sub-millimeter lift jitter
            let lastPos = samples.last!.position
            let lastAngle = 59.0 * 0.035
            let radial = Vec2(cos(lastAngle), sin(lastAngle))
            let fwd = Vec2(-sin(lastAngle), cos(lastAngle))
            samples.append(StrokeInputSample(
                position: lastPos + fwd * 0.35 + radial * 0.28,
                timestamp: 60.0 * (1.0 / 240.0),
                force: 0.8
            ))
            builder.appendCoalesced(samples)
            let builtStroke = builder.finalizeStroke()

            let builderAngles = StrokeTessellator.capJunctionAngleDegrees(segments: builtStroke.segments, zoomScale: 1.0)
            XCTAssertLessThan(builderAngles.startDeg, 3.0)
            XCTAssertLessThan(builderAngles.endDeg, 10.0)

            let builtVerts = StrokeTessellator.tessellateRibbon(segments: builtStroke.segments, zoomScale: 1.0, screenScale: 2.0)
            let expectedTipHalfW = Float(builtStroke.segments.last!.width1 * 0.5)
            XCTAssertLessThan(Double(expectedTipHalfW), w * 0.5 * 0.90)
            XCTAssertEqual(builtVerts.last!.halfWidth, expectedTipHalfW, accuracy: 0.01)
        }
    }

    func testFinalizeStrokeReusesFrozenSegmentsWithinTolerance() {
        var preset = InkCalibrationPreset.notabilityDefault
        preset.stabilizationStrength = 1.0
        let builder = LiveInkStrokeBuilder(
            tool: .fountain,
            color: .black,
            baseWidth: InkCalibrationPreset.notabilityPenWidths[11],
            preset: preset
        )

        var rawSamples: [StrokeInputSample] = []
        let radius = 55.0
        let count = 180
        for i in 0...count {
            let theta = (Double(i) / Double(count)) * (Double.pi * 1.9)
            let jitter = ((i % 2 == 0) ? 0.05 : -0.05)
            rawSamples.append(StrokeInputSample(
                position: Vec2(200.0 + (radius + jitter) * cos(theta), 200.0 + (radius + jitter) * sin(theta)),
                timestamp: Double(i) * (1.0 / 240.0),
                force: 1.0
            ))
        }

        // Stream 3 coalesced samples per frame just like 120/240Hz Apple Pencil input
        for start in stride(from: 0, to: rawSamples.count, by: 3) {
            let end = min(start + 3, rawSamples.count)
            builder.appendCoalesced(Array(rawSamples[start..<end]))
        }

        let liveCommitted = builder.currentCommittedSegments()
        let lookahead = builder.currentLookaheadCount
        XCTAssertGreaterThanOrEqual(lookahead, 14) // smoothing half-width 16pt + resample 1.25pt

        let finalStroke = builder.finalizeStroke()
        let frozenCompareCount = max(0, liveCommitted.count - (lookahead + 3))
        XCTAssertGreaterThan(frozenCompareCount, 20)
        XCTAssertLessThanOrEqual(frozenCompareCount, finalStroke.segments.count)

        // Every frozen segment must match live geometry within 0.1 pt (actually 0.000 pt)
        for i in 0..<frozenCompareCount {
            let a = liveCommitted[i]
            let b = finalStroke.segments[i]
            XCTAssertLessThan(a.p0.distance(to: b.p0), 0.1)
            XCTAssertLessThan(a.cp1.distance(to: b.cp1), 0.1)
            XCTAssertLessThan(a.cp2.distance(to: b.cp2), 0.1)
            XCTAssertLessThan(a.p1.distance(to: b.p1), 0.1)
        }

        // Join into unfrozen tail must be C1 continuous
        if frozenCompareCount > 0 && frozenCompareCount < finalStroke.segments.count {
            let lastFrozen = finalStroke.segments[frozenCompareCount - 1]
            let firstTail = finalStroke.segments[frozenCompareCount]
            XCTAssertLessThan(lastFrozen.p1.distance(to: firstTail.p0), 0.001)
            let t0 = (lastFrozen.p1 - lastFrozen.cp2).normalized()
            let t1 = (firstTail.cp1 - firstTail.p0).normalized()
            let cosAngle = min(max(t0.x * t1.x + t0.y * t1.y, -1.0), 1.0)
            XCTAssertLessThan(acos(cosAngle) * 180.0 / .pi, 2.0)
        }

        // Final circle shrinkage stays well under 2%
        let midLo = finalStroke.segments.count / 6
        let midHi = (finalStroke.segments.count * 5) / 6
        let radii = finalStroke.segments[midLo..<midHi].map { $0.p0.distance(to: Vec2(200.0, 200.0)) }
        let meanR = radii.reduce(0.0, +) / Double(max(radii.count, 1))
        let shrinkPct = abs(radius - meanR) / radius * 100.0
        XCTAssertLessThan(shrinkPct, 2.0)
    }

    func testSmallCircleR15ShrinkageUnderTwoPercentAndSharpCornersPreserved() {
        var preset = InkCalibrationPreset.notabilityDefault
        preset.stabilizationStrength = 1.0

        // Small circle R=15pt must stay under 2% shrinkage
        let r15 = 15.0
        let builder = LiveInkStrokeBuilder(tool: .fountain, color: .black, baseWidth: 3.1875, preset: preset)
        var s15: [StrokeInputSample] = []
        for i in 0...140 {
            let th = (Double(i) / 140.0) * (Double.pi * 1.9)
            s15.append(StrokeInputSample(
                position: Vec2(100.0 + r15 * cos(th), 100.0 + r15 * sin(th)),
                timestamp: Double(i) * (1.0 / 240.0),
                force: 1.0
            ))
        }
        builder.appendCoalesced(s15)
        let stroke15 = builder.finalizeStroke()
        let lo = stroke15.segments.count / 6
        let hi = (stroke15.segments.count * 5) / 6
        let meanR15 = stroke15.segments[lo..<hi].map { $0.p0.distance(to: Vec2(100.0, 100.0)) }.reduce(0.0, +) / Double(hi - lo)
        let shrink15 = (r15 - meanR15) / r15 * 100.0
        XCTAssertLessThan(shrink15, 2.0)

        // Sharp '7' corner must remain crisp (anchor apex near (20, 0))
        let b7 = LiveInkStrokeBuilder(tool: .fountain, color: .black, baseWidth: 3.1875, preset: preset)
        var s7: [StrokeInputSample] = []
        var t = 0.0
        for i in 0..<24 {
            s7.append(StrokeInputSample(position: Vec2(Double(i) * (20.0 / 24.0), 0.0), timestamp: t, force: 1.0))
            t += 1.0 / 240.0
        }
        for i in 0...32 {
            let u = Double(i) / 32.0
            s7.append(StrokeInputSample(position: Vec2(20.0 - 14.0 * u, 28.0 * u), timestamp: t, force: 1.0))
            t += 1.0 / 240.0
        }
        b7.appendCoalesced(s7)
        let stroke7 = b7.finalizeStroke()
        let minTipDist = stroke7.segments.map { $0.p0.distance(to: Vec2(20.0, 0.0)) }.min() ?? 99.0
        XCTAssertLessThan(minTipDist, 2.5)
    }

    func testOuterFeatherExpandsRibbonCapsAndCornersByOnePixel() {
        let seg1 = CubicInkSegment(
            p0: Vec2(0, 0), cp1: Vec2(10, 0), cp2: Vec2(20, 0), p1: Vec2(30, 0),
            width0: 10.0, width1: 10.0
        )
        let seg2 = CubicInkSegment(
            p0: Vec2(30, 0), cp1: Vec2(30, 10), cp2: Vec2(30, 20), p1: Vec2(30, 30),
            width0: 10.0, width1: 10.0
        )
        let zoom = 1.0
        let screenScale = 2.0
        let expectedFeather = 1.0 / (zoom * screenScale) // 0.5 pt
        let expectedHw: Float = 5.0
        let expectedEdgeScale = Float((5.0 + expectedFeather) / 5.0) // 1.1

        for dash in [InkDashPattern.solid, InkDashPattern.dashed, InkDashPattern.dotted] {
            let verts = StrokeTessellator.tessellateRibbon(
                segments: [seg1, seg2],
                zoomScale: zoom,
                screenScale: screenScale,
                dashPattern: dash,
                baseWidth: 10.0
            )
            XCTAssertGreaterThan(verts.count, 50)
            XCTAssertFalse(verts.contains { $0.x.isNaN || $0.y.isNaN })
            // True halfWidth preserved while outer edgeSign scaled > 1.0
            let outerVerts = verts.filter { abs($0.edgeSign) > 0.5 }
            XCTAssertFalse(outerVerts.isEmpty)
            for v in outerVerts {
                XCTAssertEqual(v.halfWidth, expectedHw, accuracy: 0.001)
                XCTAssertEqual(abs(v.edgeSign), expectedEdgeScale, accuracy: 0.001)
            }
            // Start cap back tip extends to -(halfWidth + feather) = -5.5
            let minX = outerVerts.map { Double($0.x) }.min() ?? 0
            XCTAssertEqual(minX, -(5.0 + expectedFeather), accuracy: 0.02)
        }
    }

    func testStartBackfillMonotonicClampAndLiveMatch() {
        var preset = InkCalibrationPreset.notabilityDefault
        preset.stabilizationStrength = 1.0
        let size12 = InkCalibrationPreset.notabilityPenWidths[11]
        let builder = LiveInkStrokeBuilder(tool: .fountain, color: .black, baseWidth: size12, preset: preset)

        // Simulate fast horizontal stroke (720 pt/s, 3pt per 1/240s) streamed frame by frame
        var samples: [StrokeInputSample] = []
        for i in 0..<40 {
            samples.append(StrokeInputSample(
                position: Vec2(Double(i) * 3.0, 100.0),
                timestamp: Double(i) * (1.0 / 240.0),
                force: 1.0
            ))
        }
        for start in stride(from: 0, to: samples.count, by: 3) {
            builder.appendCoalesced(Array(samples[start..<min(start + 3, samples.count)]))
        }

        let live = builder.currentCommittedSegments()
        let finalStroke = builder.finalizeStroke()
        XCTAssertGreaterThan(live.count, 10)

        // No velocity=0 full-width bubble at start (must start thinner than full baseWidth * 0.72)
        let startTip = live.first!.width0
        let midW = live[live.count / 2].width0
        XCTAssertLessThan(startTip, size12 * 0.72)
        XCTAssertEqual(startTip / midW, preset.fountainStartTaperFloor, accuracy: 0.05)

        // Monotonic non-decreasing widths over first ~0.5x width (12pt)
        var arc = 0.0
        var prevW = live[0].width0
        for seg in live {
            if arc > size12 * 0.5 { break }
            XCTAssertLessThanOrEqual(prevW, seg.width0 + 0.02)
            XCTAssertLessThanOrEqual(seg.width0, seg.width1 + 0.02)
            prevW = seg.width1
            arc += seg.p0.distance(to: seg.p1)
        }

        // Live start width matches final stroke start width identically
        XCTAssertEqual(live.first!.width0, finalStroke.segments.first!.width0, accuracy: 0.001)

        // Single-tap dot retains full baseWidth
        let dotBuilder = LiveInkStrokeBuilder(tool: .fountain, color: .black, baseWidth: size12, preset: preset)
        dotBuilder.appendCoalesced([StrokeInputSample(position: Vec2(50, 50), timestamp: 0.0, force: 1.0)])
        let dotStroke = dotBuilder.finalizeStroke()
        XCTAssertEqual(dotStroke.segments.count, 1)
        XCTAssertEqual(dotStroke.segments[0].width0, size12, accuracy: 0.01)
    }

    func testEndMonotonicClampAndSpeedBasedLiftOffTaper() {
        let size12 = InkCalibrationPreset.notabilityPenWidths[11]
        var preset = InkCalibrationPreset.notabilityDefault
        preset.stabilizationStrength = 0.0

        // 1. Fast body (700 pt/s) decelerating abruptly at lift-off must never re-thicken, and lifts at slow floor (~0.84)
        let decelBuilder = LiveInkStrokeBuilder(tool: .fountain, color: .black, baseWidth: size12, preset: preset)
        var t = 0.0
        var x = 0.0
        var decelSamples: [StrokeInputSample] = []
        for _ in 0..<30 {
            decelSamples.append(StrokeInputSample(position: Vec2(x, 100.0), timestamp: t, force: 1.0))
            x += 700.0 * (1.0 / 240.0)
            t += 1.0 / 240.0
        }
        // Decelerate to ~24 pt/s over final 70ms (17 samples)
        for k in 1...17 {
            let speed = 700.0 * max(0.03, 1.0 - Double(k) / 15.0)
            x += speed * (1.0 / 240.0)
            t += 1.0 / 240.0
            decelSamples.append(StrokeInputSample(position: Vec2(x, 100.0), timestamp: t, force: 1.0))
        }
        decelBuilder.appendCoalesced(decelSamples)
        let decelStroke = decelBuilder.finalizeStroke()
        let decelBodyW = decelStroke.segments[decelStroke.segments.count / 2].width0
        let decelEndW = decelStroke.segments.last!.width1
        // No bubble re-thickening near end
        for seg in decelStroke.segments.suffix(12) {
            XCTAssertLessThanOrEqual(seg.width1, seg.width0 + 0.02)
            XCTAssertLessThanOrEqual(seg.width0, decelBodyW + 0.05)
        }
        XCTAssertEqual(decelEndW / decelBodyW, 0.84, accuracy: 0.04)

        // 2. Fast constant-speed flick (780 pt/s) reaches fast Notability floor ~0.65
        let flickBuilder = LiveInkStrokeBuilder(tool: .fountain, color: .black, baseWidth: size12, preset: preset)
        var flickSamples: [StrokeInputSample] = []
        for i in 0..<40 {
            flickSamples.append(StrokeInputSample(
                position: Vec2(Double(i) * (780.0 / 240.0), 100.0),
                timestamp: Double(i) * (1.0 / 240.0),
                force: 1.0
            ))
        }
        flickBuilder.appendCoalesced(flickSamples)
        let flickStroke = flickBuilder.finalizeStroke()
        let flickBodyW = flickStroke.segments[flickStroke.segments.count / 2].width0
        XCTAssertEqual(flickStroke.segments.last!.width1 / flickBodyW, 0.65, accuracy: 0.03)

        // 3. Pushing endTaperSpeedGain = 2.5 narrows fast flick down toward ProDraft ~0.35 fine point
        var proDraftPreset = preset
        proDraftPreset.endTaperSpeedGain = 2.5
        let proDraftBuilder = LiveInkStrokeBuilder(tool: .fountain, color: .black, baseWidth: size12, preset: proDraftPreset)
        proDraftBuilder.appendCoalesced(flickSamples)
        let proDraftStroke = proDraftBuilder.finalizeStroke()
        let pdBodyW = proDraftStroke.segments[proDraftStroke.segments.count / 2].width0
        XCTAssertEqual(proDraftStroke.segments.last!.width1 / pdBodyW, 0.35, accuracy: 0.03)
    }

    func testTwentyStrokeAcceptanceCriteriaAndLiveHandoff() {
        let size12 = InkCalibrationPreset.notabilityPenWidths[11]
        var defaultPreset = InkCalibrationPreset.notabilityDefault
        defaultPreset.stabilizationStrength = 1.0
        var proDraftPreset = defaultPreset
        proDraftPreset.endTaperSpeedGain = 2.5

        func makeSCurve(lengthScale: Double = 1.0, speed: Double = 420.0, decelEnd: Bool = false) -> [StrokeInputSample] {
            var out: [StrokeInputSample] = []
            var t = 0.0
            let steps = 54
            var prevPos: Vec2? = nil
            for i in 0...steps {
                let u = Double(i) / Double(steps)
                let pos = Vec2((40.0 + sin(u * .pi * 2.0) * 18.0) * lengthScale, u * 90.0 * lengthScale)
                if let p = prevPos {
                    let v = decelEnd && u > 0.72 ? max(30.0, speed * (1.0 - (u - 0.72) / 0.30)) : speed
                    t += max(1.0 / 240.0, p.distance(to: pos) / v)
                }
                out.append(StrokeInputSample(position: pos, timestamp: t, force: 1.0))
                prevPos = pos
            }
            return out
        }

        func makeCircleO(radius: Double = 28.0, speed: Double = 400.0) -> [StrokeInputSample] {
            var out: [StrokeInputSample] = []
            let n = 60
            let stepArc = (2.0 * .pi * radius) / Double(n)
            let dt = max(1.0 / 240.0, stepArc / speed)
            for i in 0...n {
                let a = (Double(i) / Double(n)) * 2.0 * .pi
                out.append(StrokeInputSample(
                    position: Vec2(100.0 + radius * cos(a), 100.0 + radius * sin(a)),
                    timestamp: Double(i) * dt,
                    force: 1.0
                ))
            }
            return out
        }

        func makeAngularM(speed: Double = 420.0) -> [StrokeInputSample] {
            let vertices = [Vec2(10, 90), Vec2(25, 20), Vec2(45, 75), Vec2(65, 20), Vec2(80, 90)]
            var out: [StrokeInputSample] = []
            var t = 0.0
            for idx in 0..<(vertices.count - 1) {
                let a = vertices[idx]
                let b = vertices[idx + 1]
                let dist = a.distance(to: b)
                let steps = max(8, Int(dist / 2.0))
                let dt = max(1.0 / 240.0, (dist / Double(steps)) / speed)
                for s in 0..<steps {
                    let u = Double(s) / Double(steps)
                    out.append(StrokeInputSample(
                        position: Vec2(a.x + (b.x - a.x) * u, a.y + (b.y - a.y) * u),
                        timestamp: t,
                        force: 1.0
                    ))
                    t += dt
                }
            }
            out.append(StrokeInputSample(position: vertices.last!, timestamp: t, force: 1.0))
            return out
        }

        func makeLine(_ len: Double, speed: Double, decelTail: Bool = false) -> [StrokeInputSample] {
            let minStep = max(2.2, speed / 240.0)
            let steps = max(4, Int(len / minStep))
            var out: [StrokeInputSample] = []
            var t = 0.0
            for i in 0...steps {
                let u = Double(i) / Double(steps)
                let v = (decelTail && u > 0.72) ? max(28.0, speed * (1.0 - (u - 0.72) / 0.30)) : speed
                out.append(StrokeInputSample(position: Vec2(20.0 + u * len, 40.0), timestamp: t, force: 1.0))
                t += max(1.0 / 240.0, (len / Double(steps)) / v)
            }
            return out
        }

        enum StrokeKindSpec {
            case full(tool: InkToolKind, preset: InkCalibrationPreset, samples: [StrokeInputSample], fastFlick: Bool)
            case dash(tool: InkToolKind, preset: InkCalibrationPreset, samples: [StrokeInputSample])
            case dot(tool: InkToolKind, preset: InkCalibrationPreset)
        }

        let specs: [StrokeKindSpec] = [
            .full(tool: .pen, preset: defaultPreset, samples: makeSCurve(), fastFlick: false),
            .full(tool: .pen, preset: defaultPreset, samples: makeSCurve(decelEnd: true), fastFlick: false),
            .full(tool: .pen, preset: defaultPreset, samples: makeCircleO(), fastFlick: false),
            .full(tool: .pen, preset: defaultPreset, samples: makeCircleO(radius: 36.0), fastFlick: false),
            .full(tool: .pen, preset: defaultPreset, samples: makeLine(95.0, speed: 460.0), fastFlick: false),
            .full(tool: .pen, preset: defaultPreset, samples: makeAngularM(), fastFlick: false),
            .dash(tool: .pen, preset: defaultPreset, samples: makeLine(18.0, speed: 320.0)),
            .dash(tool: .pen, preset: defaultPreset, samples: makeLine(28.0, speed: 360.0)),
            .full(tool: .pen, preset: defaultPreset, samples: makeLine(110.0, speed: 780.0), fastFlick: false),
            .dot(tool: .pen, preset: defaultPreset),

            .full(tool: .fountain, preset: defaultPreset, samples: makeSCurve(), fastFlick: false),
            .full(tool: .fountain, preset: defaultPreset, samples: makeSCurve(speed: 240.0, decelEnd: true), fastFlick: false),
            .full(tool: .fountain, preset: defaultPreset, samples: makeCircleO(), fastFlick: false),
            .full(tool: .fountain, preset: defaultPreset, samples: makeCircleO(speed: 520.0), fastFlick: false),
            .full(tool: .fountain, preset: defaultPreset, samples: makeLine(100.0, speed: 620.0, decelTail: true), fastFlick: false),
            .full(tool: .fountain, preset: defaultPreset, samples: makeAngularM(), fastFlick: false),
            .dash(tool: .fountain, preset: defaultPreset, samples: makeLine(22.0, speed: 340.0)),
            .full(tool: .fountain, preset: defaultPreset, samples: makeLine(115.0, speed: 780.0), fastFlick: true),
            .full(tool: .fountain, preset: proDraftPreset, samples: makeLine(115.0, speed: 780.0), fastFlick: true),
            .dot(tool: .fountain, preset: defaultPreset)
        ]

        XCTAssertEqual(specs.count, 20)

        for spec in specs {
            switch spec {
            case .dot(let tool, let preset):
                let b = LiveInkStrokeBuilder(tool: tool, color: .black, baseWidth: size12, preset: preset)
                b.appendCoalesced([StrokeInputSample(position: Vec2(50, 50), timestamp: 0.0, force: 1.0)])
                let stroke = b.finalizeStroke()
                XCTAssertEqual(stroke.segments.count, 1)
                XCTAssertEqual(stroke.segments[0].width0, size12, accuracy: 0.01)
                XCTAssertEqual(stroke.segments[0].width1, size12, accuracy: 0.01)
                let verts = StrokeTessellator.tessellateRibbon(segments: stroke.segments, zoomScale: 1.0, screenScale: 2.0)
                XCTAssertGreaterThan(verts.count, 30)
                XCTAssertFalse(verts.contains { $0.x.isNaN || $0.y.isNaN })

            case .dash(let tool, let preset, let samples):
                let b = LiveInkStrokeBuilder(tool: tool, color: .black, baseWidth: size12, preset: preset)
                b.appendCoalesced(samples)
                let liveStart = b.currentCommittedSegments().first!.width0
                let stroke = b.finalizeStroke()
                XCTAssertGreaterThan(stroke.segments.count, 4)
                XCTAssertEqual(liveStart, stroke.segments.first!.width0, accuracy: 0.001)
                let capDeg = StrokeTessellator.capJunctionAngleDegrees(segments: stroke.segments, zoomScale: 1.0)
                XCTAssertLessThan(capDeg.startDeg, 3.0)
                XCTAssertLessThan(capDeg.endDeg, 3.0)

            case .full(let tool, let preset, let samples, let fastFlick):
                let b = LiveInkStrokeBuilder(tool: tool, color: .black, baseWidth: size12, preset: preset)
                for i in stride(from: 0, to: samples.count, by: 3) {
                    b.appendCoalesced(Array(samples[i..<min(i + 3, samples.count)]))
                }
                let liveStart = b.currentCommittedSegments().first!.width0
                let stroke = b.finalizeStroke()
                XCTAssertGreaterThan(stroke.segments.count, 10)
                XCTAssertEqual(liveStart, stroke.segments.first!.width0, accuracy: 0.001)

                let stats = InkWidthPhysics.widthMultiplierStats(for: stroke)
                let startRatio = stats.startTip / stats.median
                let endRatio = stats.endTip / stats.median
                XCTAssertGreaterThanOrEqual(startRatio, 0.78)
                XCTAssertLessThanOrEqual(startRatio, 0.91)

                if fastFlick && preset.endTaperSpeedGain > 2.0 {
                    XCTAssertLessThanOrEqual(endRatio, 0.42)
                } else if fastFlick {
                    XCTAssertLessThanOrEqual(endRatio, 0.70)
                } else if tool == .pen {
                    XCTAssertGreaterThanOrEqual(endRatio, 0.73)
                    XCTAssertLessThanOrEqual(endRatio, 0.78)
                } else {
                    XCTAssertGreaterThanOrEqual(endRatio, 0.68)
                    XCTAssertLessThanOrEqual(endRatio, 0.90)
                }

                let capDeg = StrokeTessellator.capJunctionAngleDegrees(segments: stroke.segments, zoomScale: 1.0)
                XCTAssertLessThan(capDeg.startDeg, 3.0)
                XCTAssertLessThan(capDeg.endDeg, 3.0)
            }
        }
    }

    func testSynthetic10HzTremorWobbleAndSmallCircleRetention() {
        var preset = InkCalibrationPreset.notabilityDefault
        // Verify One-Euro cutoff progression (~5-6 Hz at 0% -> ~2.5-3 Hz at 100%, beta in 0.005..0.01)
        preset.stabilizationStrength = 0.0
        XCTAssertGreaterThanOrEqual(preset.effectiveOneEuroMinCutoff, 5.0)
        XCTAssertLessThanOrEqual(preset.effectiveOneEuroMinCutoff, 6.0)
        preset.stabilizationStrength = 1.0
        XCTAssertGreaterThanOrEqual(preset.effectiveOneEuroMinCutoff, 2.5)
        XCTAssertLessThanOrEqual(preset.effectiveOneEuroMinCutoff, 3.0)
        XCTAssertGreaterThanOrEqual(preset.oneEuroBeta, 0.005)
        XCTAssertLessThanOrEqual(preset.oneEuroBeta, 0.01)

        // 1. Circle R = 14pt with synthetic 10 Hz tremor of 0.9pt -> wobble < 0.25pt, shrink < 5%, 0 corners
        let r14 = 14.0
        let arc14 = r14 * Double.pi * 1.9
        let n14 = Int(round((arc14 / 150.0) * 240.0))
        let c14 = Vec2(160.0, 160.0)
        var s14: [StrokeInputSample] = []
        for i in 0...n14 {
            let t = Double(i) * (1.0 / 240.0)
            let th = (Double(i) / Double(n14)) * (Double.pi * 1.9)
            let tremor = 0.9 * sin(2.0 * Double.pi * 10.0 * t)
            let rad = r14 + tremor
            s14.append(StrokeInputSample(
                position: Vec2(c14.x + rad * cos(th), c14.y + rad * sin(th)),
                timestamp: t,
                force: 1.0
            ))
        }
        let b14 = LiveInkStrokeBuilder(tool: .fountain, color: .black, baseWidth: 3.1875, preset: preset)
        for i in stride(from: 0, to: s14.count, by: 3) {
            b14.appendCoalesced(Array(s14[i..<min(i + 3, s14.count)]))
        }
        let stroke14 = b14.finalizeStroke()
        let stats14 = b14.wobbleStats()
        let lo14 = stroke14.segments.count / 6
        let hi14 = (stroke14.segments.count * 5) / 6
        let radii14 = stroke14.segments[lo14..<hi14].map { $0.p0.distance(to: c14) }
        let meanR14 = radii14.reduce(0.0, +) / Double(max(1, radii14.count))
        let maxWobble14 = radii14.map { abs($0 - meanR14) }.max() ?? 99.0
        let shrink14 = abs(r14 - meanR14) / r14 * 100.0
        XCTAssertLessThan(shrink14, 5.0)
        XCTAssertLessThan(maxWobble14, 0.25)
        XCTAssertEqual(stats14.cornerAnchorCount, 0)
        XCTAssertLessThan(stats14.finalWobbleMax, 0.25)

        // 2. Curve R = 120pt with synthetic 10 Hz tremor of 0.9pt -> wobble < 0.25pt, shrink < 2%, 0 corners
        let r120 = 120.0
        let arc120 = 200.0
        let n120 = Int(round((arc120 / 260.0) * 240.0))
        let c120 = Vec2(200.0, 260.0)
        var s120: [StrokeInputSample] = []
        for i in 0...n120 {
            let t = Double(i) * (1.0 / 240.0)
            let th = (Double(i) / Double(n120)) * (arc120 / r120)
            let tremor = 0.9 * sin(2.0 * Double.pi * 10.0 * t)
            let rad = r120 + tremor
            s120.append(StrokeInputSample(
                position: Vec2(c120.x + rad * cos(th), c120.y + rad * sin(th)),
                timestamp: t,
                force: 1.0
            ))
        }
        let b120 = LiveInkStrokeBuilder(tool: .fountain, color: .black, baseWidth: 3.1875, preset: preset)
        for i in stride(from: 0, to: s120.count, by: 3) {
            b120.appendCoalesced(Array(s120[i..<min(i + 3, s120.count)]))
        }
        let stroke120 = b120.finalizeStroke()
        let stats120 = b120.wobbleStats()
        let lo120 = stroke120.segments.count / 6
        let hi120 = (stroke120.segments.count * 5) / 6
        let radii120 = stroke120.segments[lo120..<hi120].map { $0.p0.distance(to: c120) }
        let meanR120 = radii120.reduce(0.0, +) / Double(max(1, radii120.count))
        let maxWobble120 = radii120.map { abs($0 - meanR120) }.max() ?? 99.0
        let shrink120 = abs(r120 - meanR120) / r120 * 100.0
        XCTAssertLessThan(shrink120, 2.0)
        XCTAssertLessThan(maxWobble120, 0.25)
        XCTAssertEqual(stats120.cornerAnchorCount, 0)
        XCTAssertLessThan(stats120.finalWobbleMax, 0.25)

        // 3. Cursive loops (e/l/hairpin) must never be fragmented by corner anchors
        let loopBuilder = LiveInkStrokeBuilder(tool: .pen, color: .black, baseWidth: 3.1875, preset: preset)
        var loopSamples: [StrokeInputSample] = []
        for i in 0..<96 {
            let u = Double(i) / 95.0
            let t = Double(i) * (1.0 / 240.0)
            let x = 50.0 + 7.5 * u - 4.2 * sin(u * 2.0 * Double.pi)
            let y = 80.0 - 22.0 * (0.5 - 0.5 * cos(u * 2.0 * Double.pi))
            loopSamples.append(StrokeInputSample(position: Vec2(x, y), timestamp: t, force: 1.0))
        }
        loopBuilder.appendCoalesced(loopSamples)
        _ = loopBuilder.finalizeStroke()
        XCTAssertEqual(loopBuilder.wobbleStats().cornerAnchorCount, 0)
    }
}
