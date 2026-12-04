import Foundation
import DocumentModel

// MARK: - Notability-Calibrated Stroke Width Physics

public enum InkWidthPhysics {
    /// Computes stroke width in canvas points for a sample using exact Notability curves + calibration overrides.
    public static func computeWidth(
        tool: InkToolKind,
        baseWidth: Double,
        velocity: Double,
        force: Double,
        altitude: Double,
        azimuth: Double,
        tangentAngle: Double,
        nibAngle: Double,
        preset: InkCalibrationPreset
    ) -> Double {
        switch tool {
        case .pen:
            // Ballpoint: uniform line width
            return baseWidth

        case .highlighter:
            // Uniform translucent highlighter stroke
            return baseWidth

        case .fountain:
            // Matches Notability InkCurveBuilderClassic (sub_0x101041088) + optional force curve:
            // t = clamp((baseWidth - 1) / 29, 0, 1)
            let legacyWidth = baseWidth / max(preset.pageWidthScaleFactor, 0.2)
            let t = min(max((legacyWidth - 1.0) / 29.0, 0.0), 1.0)

            // Default Notability bounds blend across preset overrides
            let classicMinRatio = 0.27 + 0.33 * t
            let classicMaxScale = 1.30 - 0.30 * t
            let minR = classicMinRatio * (preset.minWidthRatio / 0.27)
            let maxS = classicMaxScale * (preset.maxWidthRatio / 1.30)

            let sens = preset.velocityInfluenceWeight
            let denomFactor = legacyWidth <= 20.0 ? (sens * 0.5 + 0.5) : ((sens + 2.5) / 5.0)
            let vNorm = min(max((velocity * denomFactor) / max(preset.velocityReferenceCeiling, 50.0), 0.0), 1.0)
            let velocityMultiplier = maxS * ((1.0 - vNorm) + vNorm * minR)

            // Non-linear Bezier/exponential force contribution from Apple Pencil
            let clampedForce = min(max(force, 0.05), 3.0)
            let normalizedForce = min(max(clampedForce / 1.5, 0.05), 1.5)
            let forceCurve = pow(normalizedForce, preset.pressureExponent)
            let forceBlend = 0.72 + 0.38 * forceCurve

            // Combine velocity and force cleanly using calibration weight (keep minimum >= 0.40x so fast fountain strokes stay bold & solid)
            let velWeight = min(max(sens, 0.0), 1.0)
            let combined = velocityMultiplier * velWeight + (velocityMultiplier * forceBlend) * (1.0 - velWeight * 0.35)
            return max(0.75, baseWidth * min(max(combined, 0.40), 1.70))

        case .pencil:
            // Matches GLMetalKit.PencilStroke.drawnWidthPath:
            // Tilt maps [pi/2 ... 0.2*pi] -> [0 ... 1] via (pi/2 - altitude) / (0.3*pi)
            let tiltNorm = min(max((Double.pi / 2.0 - altitude) / (0.3 * Double.pi), 0.0), 1.0)
            let tiltWeight = 1.0 - pow(tiltNorm, 5.0) // quintic ease

            let clampedForce = min(max(force, 0.0), 2.0)
            let forceEase = 1.0 - pow(1.0 - clampedForce * 0.5, 5.0)
            let factor = ((1.0 - tiltWeight) + forceEase * tiltWeight) * 0.5 + 0.5
            // Side shading tilts broaden graphite contact up to ~2.4x
            let tiltBroadening = 1.0 + tiltNorm * 1.4
            return max(0.6, baseWidth * factor * tiltBroadening)

        case .calligraphy:
            // Elliptical nib ribbon projection (GLInkKit minNibSquashScale = 0.05, default minFraction = 0.25)
            let sinDelta = abs(sin(tangentAngle - nibAngle))
            let squash = max(0.05, 0.25 + 0.75 * sinDelta)
            let clampedForce = min(max(force, 0.2), 2.5)
            let forceTerm = 0.75 + 0.30 * pow(min(clampedForce, 1.5), preset.pressureExponent)
            return max(0.4, baseWidth * squash * forceTerm)
        }
    }

    /// Computes clean lift-off / entry taper profile so fast flicks & 't' crossings never leave blobs.
    public static func applyTaper(
        to segments: inout [CubicInkSegment],
        tool: InkToolKind,
        startTaperLength: Double,
        endTaperLength: Double
    ) {
        guard tool == .fountain || tool == .calligraphy || tool == .pen else { return }
        guard !segments.isEmpty else { return }

        var cumulative = [Double](repeating: 0, count: segments.count + 1)
        for i in 0..<segments.count {
            let chord = segments[i].p0.distance(to: segments[i].p1)
            cumulative[i + 1] = cumulative[i] + max(chord, 0.001)
        }
        let totalLen = cumulative.last ?? 0
        guard totalLen > 1.0 else { return }

        for i in 0..<segments.count {
            let dStart0 = cumulative[i]
            let dStart1 = cumulative[i + 1]
            let dEnd0 = totalLen - dStart0
            let dEnd1 = totalLen - dStart1

            let sFactor0 = startTaperLength > 0 ? min(1.0, max(0.55, dStart0 / startTaperLength)) : 1.0
            let sFactor1 = startTaperLength > 0 ? min(1.0, max(0.55, dStart1 / startTaperLength)) : 1.0

            // Smooth cosine fade at lift-off tail down to 0.32x width
            let eFactor0: Double
            if endTaperLength > 0 && dEnd0 < endTaperLength && totalLen > 8.0 {
                let u = min(max(dEnd0 / endTaperLength, 0.0), 1.0)
                eFactor0 = 0.32 + 0.68 * (0.5 - 0.5 * cos(u * .pi))
            } else {
                eFactor0 = 1.0
            }
            let eFactor1: Double
            if endTaperLength > 0 && dEnd1 < endTaperLength && totalLen > 8.0 {
                let u = min(max(dEnd1 / endTaperLength, 0.0), 1.0)
                eFactor1 = 0.32 + 0.68 * (0.5 - 0.5 * cos(u * .pi))
            } else {
                eFactor1 = 1.0
            }

            segments[i].width0 *= min(sFactor0, eFactor0)
            segments[i].width1 *= min(sFactor1, eFactor1)
        }
    }
}

// MARK: - Real-Time Spline Builder (240Hz Coalesced + Predicted Touch Support)

public final class LiveInkStrokeBuilder {
    public let strokeID: UUID
    public let tool: InkToolKind
    public let dashPattern: InkDashPattern
    public let color: ColorRGBA
    public let baseWidth: Double
    public let nibAngle: Double
    public let pageIndex: Int
    public let audioOffsetSeconds: Double?
    public var preset: InkCalibrationPreset

    private var pointFilter: StrokePointFilter2D
    private var velocitySmoother = VelocitySmoother()
    private var committedSamples: [StrokeInputSample] = []
    private var committedWidths: [Double] = []
    private var predictedSamples: [StrokeInputSample] = []

    /// Number of trailing segments kept speculative (Notability uses ±5 lookahead window).
    private let speculativeLookahead = 5
    private var finalizedSegments: [CubicInkSegment] = []
    private var speculativeSegments: [CubicInkSegment] = []
    private var predictedSegments: [CubicInkSegment] = []

    public init(
        strokeID: UUID = UUID(),
        tool: InkToolKind,
        dashPattern: InkDashPattern = .solid,
        color: ColorRGBA,
        baseWidth: Double,
        nibAngle: Double = .pi / 4.0,
        pageIndex: Int = 0,
        audioOffsetSeconds: Double? = nil,
        preset: InkCalibrationPreset = .notabilityDefault
    ) {
        self.strokeID = strokeID
        self.tool = tool
        self.dashPattern = dashPattern
        self.color = color
        self.baseWidth = baseWidth
        self.nibAngle = nibAngle
        self.pageIndex = pageIndex
        self.audioOffsetSeconds = audioOffsetSeconds
        self.preset = preset
        self.pointFilter = StrokePointFilter2D(
            minCutoff: preset.oneEuroMinCutoff,
            beta: preset.oneEuroBeta,
            dCutoff: preset.oneEuroDerivativeCutoff
        )
    }

    public func appendCoalesced(_ samples: [StrokeInputSample]) {
        for raw in samples {
            let filtered = pointFilter.filter(sample: raw, stabilizationStrength: preset.stabilizationStrength)

            // Deduplicate sub-pixel 240Hz jitter samples so velocity derivatives never spike on slow strokes
            if let prev = committedSamples.last {
                let dist = filtered.position.distance(to: prev.position)
                let dt = max(filtered.timestamp - prev.timestamp, 0.002)
                if dist < 1.15 && dt < 0.03 {
                    continue
                }
                let speed = min(dist / dt, 900.0)
                let delta = filtered.position - prev.position
                let angle = atan2(delta.y, delta.x)
                let rawWidth = InkWidthPhysics.computeWidth(
                    tool: tool,
                    baseWidth: baseWidth,
                    velocity: speed,
                    force: filtered.force,
                    altitude: filtered.altitude,
                    azimuth: filtered.azimuth,
                    tangentAngle: angle,
                    nibAngle: nibAngle,
                    preset: preset
                )
                let w = tool == .fountain ? velocitySmoother.smooth(multiplier: rawWidth) : rawWidth
                committedSamples.append(filtered)
                committedWidths.append(w)
            } else {
                let initialW = InkWidthPhysics.computeWidth(
                    tool: tool,
                    baseWidth: baseWidth,
                    velocity: 0,
                    force: filtered.force,
                    altitude: filtered.altitude,
                    azimuth: filtered.azimuth,
                    tangentAngle: nibAngle,
                    nibAngle: nibAngle,
                    preset: preset
                )
                let w = tool == .fountain ? velocitySmoother.smooth(multiplier: initialW) : initialW
                committedSamples.append(filtered)
                committedWidths.append(w)
            }
        }
        rebuildTrailingCurves()
    }

    public func setPredicted(_ samples: [StrokeInputSample]) {
        guard preset.enablePredictedTouches else {
            predictedSamples.removeAll()
            predictedSegments.removeAll()
            return
        }
        predictedSamples = samples
        rebuildPredictedSuffix()
    }

    public func currentCommittedSegments() -> [CubicInkSegment] {
        finalizedSegments + speculativeSegments
    }

    public func currentPredictedSegments() -> [CubicInkSegment] {
        predictedSegments
    }

    public func finalizeStroke() -> InkStroke {
        predictedSamples.removeAll()
        predictedSegments.removeAll()

        // Single-tap dot becomes a tiny zero-length segment with rounded caps
        var all: [CubicInkSegment]
        if committedSamples.count == 1, let only = committedSamples.first {
            let w = committedWidths.first ?? baseWidth
            let dot = CubicInkSegment(
                p0: only.position,
                cp1: only.position,
                cp2: only.position,
                p1: Vec2(only.position.x + 0.01, only.position.y),
                width0: w,
                width1: w,
                force0: only.force,
                force1: only.force,
                altitude0: only.altitude,
                altitude1: only.altitude,
                azimuth0: only.azimuth,
                azimuth1: only.azimuth
            )
            all = [dot]
        } else {
            all = finalizedSegments + speculativeSegments
            InkWidthPhysics.applyTaper(
                to: &all,
                tool: tool,
                startTaperLength: preset.taperStartLength,
                endTaperLength: preset.taperEndLength
            )
        }

        return InkStroke(
            id: strokeID,
            tool: tool,
            dashPattern: dashPattern,
            color: color,
            baseWidth: baseWidth,
            nibAngle: nibAngle,
            pageIndex: pageIndex,
            audioOffsetSeconds: audioOffsetSeconds,
            segments: all
        )
    }

    private func rebuildTrailingCurves() {
        let n = committedSamples.count
        guard n >= 2 else {
            finalizedSegments.removeAll()
            speculativeSegments.removeAll()
            return
        }

        let frozenEndIndex = finalizedSegments.count
        let desiredFreezeIndex = max(0, n - 1 - speculativeLookahead)

        if desiredFreezeIndex > frozenEndIndex {
            for i in frozenEndIndex..<desiredFreezeIndex {
                finalizedSegments.append(fitCatmullRomSegment(samples: committedSamples, widths: committedWidths, index: i))
            }
        }

        speculativeSegments.removeAll(keepingCapacity: true)
        for i in finalizedSegments.count..<(n - 1) {
            speculativeSegments.append(fitCatmullRomSegment(samples: committedSamples, widths: committedWidths, index: i))
        }
    }

    private func rebuildPredictedSuffix() {
        predictedSegments.removeAll(keepingCapacity: true)
        guard !predictedSamples.isEmpty, let lastCommitted = committedSamples.last else { return }

        // Smooth predicted touches continuously from a copy of pointFilter so live pen-tip never kinks
        var tempFilter = pointFilter
        var smoothedPred: [StrokeInputSample] = []
        smoothedPred.reserveCapacity(predictedSamples.count)
        for p in predictedSamples {
            let f = tempFilter.filter(sample: p, stabilizationStrength: preset.stabilizationStrength)
            if f.position.distance(to: smoothedPred.last?.position ?? lastCommitted.position) >= 1.0 {
                smoothedPred.append(f)
            }
        }
        guard !smoothedPred.isEmpty else { return }

        let combined = [lastCommitted] + smoothedPred
        let lastWidth = committedWidths.last ?? baseWidth
        for i in 0..<(combined.count - 1) {
            let s0 = combined[i]
            let s1 = combined[i + 1]
            let delta = s1.position - s0.position
            let cp1 = s0.position + delta * 0.333
            let cp2 = s1.position - delta * 0.333
            predictedSegments.append(CubicInkSegment(
                p0: s0.position,
                cp1: cp1,
                cp2: cp2,
                p1: s1.position,
                width0: lastWidth,
                width1: lastWidth,
                force0: s0.force,
                force1: s1.force,
                altitude0: s0.altitude,
                altitude1: s1.altitude,
                azimuth0: s0.azimuth,
                azimuth1: s1.azimuth
            ))
        }
    }

    /// Catmull-Rom centripetal spline converted to exact Cubic Bezier with 0.333 handle scale (Notability InkCurveBuilder).
    private func fitCatmullRomSegment(samples: [StrokeInputSample], widths: [Double], index i: Int) -> CubicInkSegment {
        let p0 = samples[max(0, i - 1)].position
        let p1 = samples[i].position
        let p2 = samples[min(samples.count - 1, i + 1)].position
        let p3 = samples[min(samples.count - 1, i + 2)].position

        // Chord-scaled tangents clamped to prevent overshoot loops on sharp corners
        let d12 = max(p1.distance(to: p2), 0.001)
        let t1 = (p2 - p0).normalized() * min(d12 * 0.333, (p2 - p0).length * 0.1665)
        let t2 = (p3 - p1).normalized() * min(d12 * 0.333, (p3 - p1).length * 0.1665)

        let s1 = samples[i]
        let s2 = samples[i + 1]
        return CubicInkSegment(
            p0: p1,
            cp1: p1 + t1,
            cp2: p2 - t2,
            p1: p2,
            width0: widths[i],
            width1: widths[i + 1],
            force0: s1.force,
            force1: s2.force,
            altitude0: s1.altitude,
            altitude1: s2.altitude,
            azimuth0: s1.azimuth,
            azimuth1: s2.azimuth
        )
    }
}

// MARK: - Metal Triangle Strip Tessellation (Razor-Sharp at 1000% Zoom)

public struct InkVertexData: Sendable {
    public var x: Float
    public var y: Float
    public var edgeSign: Float // -1 or +1 side of ribbon
    public var arcLength: Float
    public var halfWidth: Float
    public var force: Float
    public var altitude: Float
    public var azimuth: Float

    public init(
        x: Float, y: Float, edgeSign: Float, arcLength: Float,
        halfWidth: Float, force: Float, altitude: Float, azimuth: Float
    ) {
        self.x = x; self.y = y; self.edgeSign = edgeSign; self.arcLength = arcLength
        self.halfWidth = halfWidth; self.force = force; self.altitude = altitude; self.azimuth = azimuth
    }
}

public enum StrokeTessellator {
    /// Flattens cubic Bezier segments adaptively using the current zoom scale so curves remain sharp at 1000% zoom.
    public static func tessellateRibbon(
        segments: [CubicInkSegment],
        zoomScale: Double,
        dashPattern: InkDashPattern = .solid,
        baseWidth: Double = 3.1875
    ) -> [InkVertexData] {
        guard !segments.isEmpty else { return [] }

        var samples: [(pos: Vec2, width: Double, force: Double, alt: Double, az: Double, arc: Double)] = []
        var totalArc: Double = 0

        for seg in segments {
            let chord = seg.p0.distance(to: seg.p1)
            let dev1 = seg.p0.distance(to: seg.cp1)
            let dev2 = seg.cp2.distance(to: seg.p1)
            let approxLen = max(chord, (chord + dev1 + dev2) * 0.65)
            // Higher zoom allocates finer subdivision
            let targetStep = max(0.35, min(2.5, 2.0 / max(zoomScale, 0.25)))
            let steps = max(2, min(48, Int(ceil(approxLen / targetStep))))

            for k in 0..<steps {
                let t = Double(k) / Double(steps)
                let pt = evalCubic(seg.p0, seg.cp1, seg.cp2, seg.p1, t: t)
                let w = seg.width0 + (seg.width1 - seg.width0) * t
                let f = seg.force0 + (seg.force1 - seg.force0) * t
                let alt = seg.altitude0 + (seg.altitude1 - seg.altitude0) * t
                let az = seg.azimuth0 + (seg.azimuth1 - seg.azimuth0) * t
                if let prev = samples.last {
                    totalArc += prev.pos.distance(to: pt)
                }
                samples.append((pt, w, f, alt, az, totalArc))
            }
        }
        if let lastSeg = segments.last {
            if let prev = samples.last {
                totalArc += prev.pos.distance(to: lastSeg.p1)
            }
            samples.append((lastSeg.p1, lastSeg.width1, lastSeg.force1, lastSeg.altitude1, lastSeg.azimuth1, totalArc))
        }

        // Convert centerline points to triangle-strip ribbon vertices with rounded endcaps
        var vertices: [InkVertexData] = []
        vertices.reserveCapacity(samples.count * 2 + 24)

        let count = samples.count
        guard count >= 2 else { return [] }

        // Start semi-circle rounded endcap
        let first = samples[0]
        let firstDir = (samples[1].pos - first.pos).normalized()
        let firstN = Vec2(-firstDir.y, firstDir.x)
        appendCap(
            center: first.pos,
            forward: Vec2(-firstDir.x, -firstDir.y),
            normal: firstN,
            radius: first.width * 0.5,
            arc: 0,
            force: first.force,
            alt: first.alt,
            az: first.az,
            into: &vertices
        )

        var prevTangent = firstDir
        for i in 0..<count {
            let cur = samples[i]
            let tangent: Vec2
            var isSharpTurn = false
            if i == 0 {
                tangent = (samples[1].pos - cur.pos).normalized()
            } else if i == count - 1 {
                tangent = (cur.pos - samples[i - 1].pos).normalized()
            } else {
                let dPrev = (cur.pos - samples[i - 1].pos).normalized()
                let dNext = (samples[i + 1].pos - cur.pos).normalized()
                let dotPN = dPrev.x * dNext.x + dPrev.y * dNext.y
                let avg = dPrev + dNext
                if dotPN < 0.25 || avg.lengthSquared <= 0.08 {
                    isSharpTurn = true
                    tangent = dNext
                } else {
                    tangent = avg.normalized()
                }
                if isSharpTurn {
                    // Emit a smooth circular joint pivot to eliminate bowtie ribbon twists on sharp corners
                    let rJoint = max(cur.width * 0.5, 0.45)
                    appendCap(
                        center: cur.pos,
                        forward: dPrev,
                        normal: Vec2(-dPrev.y, dPrev.x),
                        radius: rJoint,
                        arc: cur.arc,
                        force: cur.force,
                        alt: cur.alt,
                        az: cur.az,
                        into: &vertices
                    )
                }
            }
            prevTangent = tangent
            let normal = Vec2(-tangent.y, tangent.x)
            let hw = Float(max(cur.width * 0.5, 0.45))

            // Optional dashed / dotted visibility encoded via zero half-width gaps
            let gapVisible: Bool
            switch dashPattern {
            case .solid:
                gapVisible = true
            case .dashed:
                let period = max(baseWidth * 4.5, 8.0)
                gapVisible = cur.arc.truncatingRemainder(dividingBy: period) < (baseWidth * 2.5)
            case .dotted:
                let period = max(baseWidth * 2.4, 5.0)
                gapVisible = cur.arc.truncatingRemainder(dividingBy: period) < (baseWidth * 0.9)
            }
            let effectiveHW = gapVisible ? hw : 0.0

            let pLeft = Vec2(cur.pos.x + normal.x * Double(effectiveHW), cur.pos.y + normal.y * Double(effectiveHW))
            let pRight = Vec2(cur.pos.x - normal.x * Double(effectiveHW), cur.pos.y - normal.y * Double(effectiveHW))

            vertices.append(InkVertexData(
                x: Float(pLeft.x), y: Float(pLeft.y), edgeSign: 1,
                arcLength: Float(cur.arc), halfWidth: hw,
                force: Float(cur.force), altitude: Float(cur.alt), azimuth: Float(cur.az)
            ))
            vertices.append(InkVertexData(
                x: Float(pRight.x), y: Float(pRight.y), edgeSign: -1,
                arcLength: Float(cur.arc), halfWidth: hw,
                force: Float(cur.force), altitude: Float(cur.alt), azimuth: Float(cur.az)
            ))
        }

        // End semi-circle rounded endcap
        let last = samples[count - 1]
        let lastDir = (last.pos - samples[count - 2].pos).normalized()
        let lastN = Vec2(-lastDir.y, lastDir.x)
        appendCap(
            center: last.pos,
            forward: lastDir,
            normal: lastN,
            radius: last.width * 0.5,
            arc: last.arc,
            force: last.force,
            alt: last.alt,
            az: last.az,
            into: &vertices
        )

        return vertices
    }

    private static func appendCap(
        center: Vec2,
        forward: Vec2,
        normal: Vec2,
        radius: Double,
        arc: Double,
        force: Double,
        alt: Double,
        az: Double,
        into vertices: inout [InkVertexData]
    ) {
        let capSteps = 5
        let hw = Float(radius)
        for step in 0...capSteps {
            let theta = (Double(step) / Double(capSteps)) * .pi - (.pi * 0.5)
            let dir = Vec2(forward.x * cos(theta) + normal.x * sin(theta), forward.y * cos(theta) + normal.y * sin(theta))
            let edge = Vec2(center.x + dir.x * radius, center.y + dir.y * radius)
            vertices.append(InkVertexData(
                x: Float(center.x), y: Float(center.y), edgeSign: 0,
                arcLength: Float(arc), halfWidth: hw, force: Float(force), altitude: Float(alt), azimuth: Float(az)
            ))
            vertices.append(InkVertexData(
                x: Float(edge.x), y: Float(edge.y), edgeSign: 1,
                arcLength: Float(arc), halfWidth: hw, force: Float(force), altitude: Float(alt), azimuth: Float(az)
            ))
        }
    }

    public static func evalCubic(_ p0: Vec2, _ c1: Vec2, _ c2: Vec2, _ p1: Vec2, t: Double) -> Vec2 {
        let u = 1.0 - t
        let u2 = u * u
        let t2 = t * t
        let w0 = u2 * u
        let w1 = 3.0 * u2 * t
        let w2 = 3.0 * u * t2
        let w3 = t2 * t
        return Vec2(
            w0 * p0.x + w1 * c1.x + w2 * c2.x + w3 * p1.x,
            w0 * p0.y + w1 * c1.y + w2 * c2.y + w3 * p1.y
        )
    }
}

// MARK: - Hold-to-Snap Geometric Shape Recognizer

public enum HoldToSnapRecognizer {
    public enum RecognizedShape: Sendable {
        case line(start: Vec2, end: Vec2)
        case circle(center: Vec2, radius: Double)
        case rectangle(rect: RectD)
        case triangle(vertices: [Vec2])
    }

    /// Inspects a completed freehand stroke on pause-and-hold and snaps if it clearly forms a clean shape.
    public static func recognize(stroke: InkStroke) -> RecognizedShape? {
        let pts = stroke.segments.map { $0.p0 } + (stroke.segments.last.map { [$0.p1] } ?? [])
        guard pts.count >= 4, let first = pts.first, let last = pts.last else { return nil }

        let totalLen = zip(pts, pts.dropFirst()).reduce(0.0) { $0 + $1.0.distance(to: $1.1) }
        guard totalLen > 24.0 else { return nil }

        let endDist = first.distance(to: last)
        let bounds = RectD.bounding(points: pts)
        let diag = hypot(bounds.width, bounds.height)

        // 1. Open Straight Line check (end-to-end ratio >= 0.94)
        if endDist / max(totalLen, 1.0) >= 0.94 && endDist > 20.0 {
            return .line(start: first, end: last)
        }

        // Closed shape threshold: start and end reasonably close
        guard endDist <= max(28.0, diag * 0.28), bounds.width > 16, bounds.height > 16 else {
            return nil
        }

        // 2. Circle check: variance of radii from centroid
        let center = Vec2(bounds.midX, bounds.midY)
        let radii = pts.map { $0.distance(to: center) }
        let meanR = radii.reduce(0, +) / Double(radii.count)
        let maxDev = radii.map { abs($0 - meanR) }.max() ?? 0
        let aspect = min(bounds.width, bounds.height) / max(bounds.width, bounds.height)
        if meanR > 10 && maxDev / meanR < 0.22 && aspect > 0.72 {
            return .circle(center: center, radius: meanR)
        }

        // 3. Corner counting via RDP simplification -> Triangle or Rectangle
        let corners = simplifyCorners(pts, epsilon: max(8.0, diag * 0.08))
        if corners.count == 3 || corners.count == 4 && corners.first!.distance(to: corners.last!) < 24 {
            return .triangle(vertices: Array(corners.prefix(3)))
        }
        return .rectangle(rect: bounds)
    }

    private static func simplifyCorners(_ pts: [Vec2], epsilon: Double) -> [Vec2] {
        guard pts.count > 2 else { return pts }
        var maxD = 0.0
        var maxIdx = 0
        let a = pts.first!, b = pts.last!
        for i in 1..<(pts.count - 1) {
            let d = pointToSegmentDistance(pts[i], a, b)
            if d > maxD {
                maxD = d
                maxIdx = i
            }
        }
        if maxD > epsilon {
            let left = simplifyCorners(Array(pts[0...maxIdx]), epsilon: epsilon)
            let right = simplifyCorners(Array(pts[maxIdx..<pts.count]), epsilon: epsilon)
            return Array(left.dropLast()) + right
        }
        return [a, b]
    }

    public static func pointToSegmentDistance(_ p: Vec2, _ a: Vec2, _ b: Vec2) -> Double {
        let ab = b - a
        let len2 = ab.lengthSquared
        if len2 < 1e-8 { return p.distance(to: a) }
        let t = min(max(((p.x - a.x) * ab.x + (p.y - a.y) * ab.y) / len2, 0.0), 1.0)
        let proj = Vec2(a.x + ab.x * t, a.y + ab.y * t)
        return p.distance(to: proj)
    }
}
