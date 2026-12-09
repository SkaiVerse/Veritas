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

        // Size 12 (legacy 30pt -> 23.90625pt) calibrated to Notability: 0.75..1.00 across 0..1000 view pt/s (~0.92 median)
        let size12 = InkCalibrationPreset.notabilityPenWidths[11]
        let s12Slow = InkWidthPhysics.computeWidth(
            tool: .fountain, baseWidth: size12, velocity: 0.0, force: 1.0,
            altitude: .pi / 2, azimuth: 0, tangentAngle: 0, nibAngle: .pi / 4, preset: preset
        )
        let s12Normal = InkWidthPhysics.computeWidth(
            tool: .fountain, baseWidth: size12, velocity: 320.0, force: 1.0,
            altitude: .pi / 2, azimuth: 0, tangentAngle: 0, nibAngle: .pi / 4, preset: preset
        )
        let s12Fast = InkWidthPhysics.computeWidth(
            tool: .fountain, baseWidth: size12, velocity: 1000.0, force: 1.0,
            altitude: .pi / 2, azimuth: 0, tangentAngle: 0, nibAngle: .pi / 4, preset: preset
        )
        let s12HardPress = InkWidthPhysics.computeWidth(
            tool: .fountain, baseWidth: size12, velocity: 0.0, force: 2.2,
            altitude: .pi / 2, azimuth: 0, tangentAngle: 0, nibAngle: .pi / 4, preset: preset
        )
        XCTAssertEqual(s12Slow / size12, 1.00, accuracy: 0.005)
        XCTAssertEqual(s12Normal / size12, 0.92, accuracy: 0.02)
        XCTAssertEqual(s12Fast / size12, 0.75, accuracy: 0.005)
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

    func testCommitAZoomScreenSpeedStartEndAntiBubbleAndShortDots() {
        let size12 = InkCalibrationPreset.notabilityPenWidths[11]
        let preset = InkCalibrationPreset.notabilityDefault

        // 1. Same physical hand speed (~400 view pt/s) at 100% and 488% zoom gives matching body multiplier & knot spacing
        func buildAtZoom(_ z: Double) -> InkStroke {
            let b = LiveInkStrokeBuilder(tool: .fountain, color: .black, baseWidth: size12, preset: preset, zoomScale: z, screenScale: 2.0)
            var samples: [StrokeInputSample] = []
            let dt = 1.0 / 240.0
            let viewStep = 400.0 * dt
            let count = Int(90.0 * z)
            for i in 0..<count {
                let vx = Double(i) * viewStep
                samples.append(StrokeInputSample(position: Vec2(vx / z, 40.0 / z), timestamp: Double(i) * dt, force: 1.0))
            }
            b.appendCoalesced(samples)
            return b.finalizeStroke()
        }
        let s100 = buildAtZoom(1.0)
        let s488 = buildAtZoom(4.88)
        let mid100 = s100.segments[s100.segments.count / 2].width0 / size12
        let mid488 = s488.segments[s488.segments.count / 2].width0 / size12
        XCTAssertEqual(mid100, mid488, accuracy: 0.03)
        XCTAssertEqual(mid100, 0.90, accuracy: 0.04)
        XCTAssertGreaterThan(s488.segments.count, 50) // Zoom-scaled resampleStep preserves resolution at 488% zoom

        // 2. Deceleration end freeze + start backfill prevent start & end bubbles, and live matches final
        let bDecel = LiveInkStrokeBuilder(tool: .fountain, color: .black, baseWidth: size12, preset: preset, zoomScale: 1.0, screenScale: 2.0)
        var decelSamples: [StrokeInputSample] = []
        var t = 0.0
        var x = 0.0
        for i in 0..<45 {
            let spd = (i < 30) ? 450.0 : max(24.0, 450.0 * (1.0 - Double(i - 29) / 16.0))
            decelSamples.append(StrokeInputSample(position: Vec2(x, 100.0), timestamp: t, force: 1.0))
            x += spd / 240.0
            t += 1.0 / 240.0
        }
        for i in stride(from: 0, to: decelSamples.count, by: 3) {
            bDecel.appendCoalesced(Array(decelSamples[i..<min(i + 3, decelSamples.count)]))
        }
        let liveSegs = bDecel.currentCommittedSegments()
        let finStroke = bDecel.finalizeStroke()
        let bodyW = finStroke.segments[finStroke.segments.count / 2].width0
        XCTAssertLessThan(finStroke.segments.first!.width0 / bodyW, 0.92)
        XCTAssertLessThan(finStroke.segments.last!.width1 / bodyW, 0.85)
        for seg in finStroke.segments.suffix(8) {
            XCTAssertLessThanOrEqual(seg.width1, seg.width0 + 0.03)
        }
        XCTAssertEqual(liveSegs.first!.width0, finStroke.segments.first!.width0, accuracy: 0.03)
        XCTAssertEqual(liveSegs.last!.width1, finStroke.segments.last!.width1, accuracy: 0.03)

        let endZones = InkWidthPhysics.endZoneWidthMultipliers(for: finStroke, zoomScale: 1.0, screenScale: 2.0)
        XCTAssertLessThan(endZones.firstPx, 0.90)
        XCTAssertLessThan(endZones.lastPx, 0.80)

        // 3. Short dots (< 1.5x width) collapse to a single consistent disc/ellipse with clean tessellation
        let dotBuilder = LiveInkStrokeBuilder(tool: .fountain, color: .black, baseWidth: size12, preset: preset)
        dotBuilder.appendCoalesced([
            StrokeInputSample(position: Vec2(50, 50), timestamp: 0.0, force: 1.0),
            StrokeInputSample(position: Vec2(51.5, 50.8), timestamp: 0.008, force: 1.0),
            StrokeInputSample(position: Vec2(52.0, 51.0), timestamp: 0.016, force: 1.0),
        ])
        let dotStroke = dotBuilder.finalizeStroke()
        XCTAssertEqual(dotStroke.segments.count, 1)
        XCTAssertEqual(dotStroke.segments[0].width0, dotStroke.segments[0].width1, accuracy: 0.001)
        let discVerts = StrokeTessellator.tessellateRibbon(segments: dotStroke.segments, zoomScale: 1.0, screenScale: 2.0)
        XCTAssertGreaterThanOrEqual(discVerts.count, 60)
        XCTAssertFalse(discVerts.contains { $0.x.isNaN || $0.y.isNaN })
    }

    func testCommitBPredictedRibbonCutoffOnSharpTurnAndJoinWidth() {
        let size12 = InkCalibrationPreset.notabilityPenWidths[11]
        var preset = InkCalibrationPreset.notabilityDefault
        preset.enablePredictedTouches = true
        let b = LiveInkStrokeBuilder(tool: .fountain, color: .black, baseWidth: size12, preset: preset, zoomScale: 1.0, screenScale: 2.0)

        var real: [StrokeInputSample] = []
        for i in 0..<25 {
            real.append(StrokeInputSample(position: Vec2(Double(i) * 4.0, 100.0), timestamp: Double(i) * (1.0 / 240.0), force: 1.0))
        }
        b.appendCoalesced(real)
        let lastT = real.last!.timestamp
        let lastX = real.last!.position.x

        // 1. Straight ahead prediction joins seamlessly at committed end width and omits start cap when tessellated
        b.setPredicted([
            StrokeInputSample(position: Vec2(lastX + 6.0, 100.0), timestamp: lastT + 0.008, force: 1.0),
            StrokeInputSample(position: Vec2(lastX + 12.0, 100.0), timestamp: lastT + 0.016, force: 1.0),
        ])
        let committedEndW = b.currentCommittedSegments().last!.width1
        let pred = b.currentPredictedSegments()
        XCTAssertFalse(pred.isEmpty)
        XCTAssertEqual(pred.first!.width0, committedEndW, accuracy: 0.001)
        let predNoStartVerts = StrokeTessellator.tessellateRibbon(segments: pred, zoomScale: 1.0, includeStartCap: false, includeEndCap: true)
        let predWithStartVerts = StrokeTessellator.tessellateRibbon(segments: pred, zoomScale: 1.0, includeStartCap: true, includeEndCap: true)
        XCTAssertGreaterThan(predWithStartVerts.count, predNoStartVerts.count + 20)

        // 2. Sharp > 90-degree reversal prediction must be cut off with zero overhang spike
        b.setPredicted([
            StrokeInputSample(position: Vec2(lastX, 112.0), timestamp: lastT + 0.008, force: 1.0),
            StrokeInputSample(position: Vec2(lastX - 10.0, 124.0), timestamp: lastT + 0.016, force: 1.0),
        ])
        XCTAssertTrue(b.currentPredictedSegments().isEmpty)
    }

    func testCommitCWobbleSmootherToggleDefaultOffAndSpeedThresholds() {
        let defaultPreset = InkCalibrationPreset.notabilityDefault
        XCTAssertFalse(defaultPreset.enableWobbleSmoother)

        // 1. Slow trembling stroke (~15 view pt/s < speed_floor 25): wobble smoother dampens jitter significantly
        //    at both 100% and 488% zoom, across both 120Hz and 240Hz rates.
        func maxLateralDeviation(enableWobble: Bool, zoom: Double, hz: Double) -> Double {
            var smoother = TimeWindowWobbleSmoother()
            var maxDev = 0.0
            let steps = Int(hz * 0.4)
            let dt = 1.0 / hz
            let viewSpeed = 15.0
            for i in 0...steps {
                let t = Double(i) * dt
                let vx = Double(i) * (viewSpeed * dt)
                let jitterView = (i % 2 == 0 ? 1.4 : -1.4)
                let raw = Vec2(vx / zoom, (50.0 + jitterView) / zoom)
                let out = enableWobble ? smoother.update(
                    position: raw,
                    timestamp: t,
                    zoomScale: zoom,
                    timeout: defaultPreset.wobbleTimeoutSeconds,
                    speedFloor: defaultPreset.wobbleSpeedFloor,
                    speedCeiling: defaultPreset.wobbleSpeedCeiling
                ) : raw
                if i >= Int(hz * 0.08) {
                    maxDev = max(maxDev, abs(out.y * zoom - 50.0))
                }
            }
            return maxDev
        }

        let off100 = maxLateralDeviation(enableWobble: false, zoom: 1.0, hz: 240.0)
        let on100 = maxLateralDeviation(enableWobble: true, zoom: 1.0, hz: 240.0)
        let on488 = maxLateralDeviation(enableWobble: true, zoom: 4.88, hz: 240.0)
        let on120Hz = maxLateralDeviation(enableWobble: true, zoom: 1.0, hz: 120.0)
        XCTAssertGreaterThan(off100, 1.3)
        XCTAssertLessThan(on100, 0.10)
        XCTAssertEqual(on100, on488, accuracy: 0.05)
        XCTAssertLessThan(on120Hz, 0.10)

        // 2. Fast writing speed (~300 view pt/s >> speed_ceiling 145): zero lag, passes raw positions cleanly
        var fastSmoother = TimeWindowWobbleSmoother()
        for i in 0..<25 {
            let t = Double(i) * (1.0 / 240.0)
            let raw = Vec2(Double(i) * (300.0 / 240.0), 80.0 + sin(Double(i) * 0.3) * 4.0)
            let out = fastSmoother.update(
                position: raw,
                timestamp: t,
                zoomScale: 1.0,
                timeout: defaultPreset.wobbleTimeoutSeconds,
                speedFloor: defaultPreset.wobbleSpeedFloor,
                speedCeiling: defaultPreset.wobbleSpeedCeiling
            )
            if i >= 14 {
                XCTAssertEqual(out.distance(to: raw), 0.0, accuracy: 0.01)
            }
        }
    }

    func testPressureSensitivityProducesStrongWidthVariationAcrossToolsWhenEnabled() {
        let preset = InkCalibrationPreset.notabilityDefault
        let baseW = 6.0

        for tool in [InkToolKind.pen, InkToolKind.fountain, InkToolKind.calligraphy] {
            let lightBuilder = LiveInkStrokeBuilder(
                tool: tool,
                color: .black,
                baseWidth: baseW,
                preset: preset,
                usePressure: true
            )
            let heavyBuilder = LiveInkStrokeBuilder(
                tool: tool,
                color: .black,
                baseWidth: baseW,
                preset: preset,
                usePressure: true
            )
            var lightSamples: [StrokeInputSample] = []
            var heavySamples: [StrokeInputSample] = []
            for i in 0..<24 {
                let x = Double(i) * 4.0
                let y = 40.0 + sin(Double(i) * 0.2) * 8.0
                let t = Double(i) * (1.0 / 120.0)
                lightSamples.append(StrokeInputSample(position: Vec2(x, y), timestamp: t, force: 0.25))
                heavySamples.append(StrokeInputSample(position: Vec2(x, y), timestamp: t, force: 2.20))
            }
            lightBuilder.appendCoalesced(lightSamples)
            heavyBuilder.appendCoalesced(heavySamples)
            let lightMid = lightBuilder.finalizeStroke().segments[12].width0
            let heavyMid = heavyBuilder.finalizeStroke().segments[12].width0
            XCTAssertGreaterThan(heavyMid / max(lightMid, 0.01), 1.8, "Expected strong pressure ratio for \(tool)")

            // When disabled (false), heavy and light strokes remain uniform in force response
            let offLight = InkWidthPhysics.computeWidth(
                tool: tool, baseWidth: baseW, velocity: 350.0, force: 0.25,
                altitude: .pi * 0.5, azimuth: 0, tangentAngle: .pi * 0.25, nibAngle: 0,
                preset: preset, usePressure: false
            )
            let offHeavy = InkWidthPhysics.computeWidth(
                tool: tool, baseWidth: baseW, velocity: 350.0, force: 2.20,
                altitude: .pi * 0.5, azimuth: 0, tangentAngle: .pi * 0.25, nibAngle: 0,
                preset: preset, usePressure: false
            )
            XCTAssertEqual(offLight, offHeavy, accuracy: 0.001)
        }
    }
}
