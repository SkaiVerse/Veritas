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
            // Crisp graphite needle upright (~0.85..1.05x) + organic broad shading when tilted below ~60 deg
            let tiltNorm = min(max((1.08 - altitude) / (0.28 * Double.pi), 0.0), 1.0)
            let clampedForce = min(max(force, 0.08), 2.0)
            let forceFactor = 0.78 + 0.30 * pow(min(clampedForce, 1.5), preset.pressureExponent)
            let tiltBroadening = 1.0 + (tiltNorm * tiltNorm) * 1.55
            return max(0.55, baseWidth * forceFactor * tiltBroadening)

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

        let startFloor: Double = (tool == .pen) ? 0.92 : 0.85
        let endFloor: Double = (tool == .pen) ? 0.90 : 0.78

        for i in 0..<segments.count {
            let dStart0 = cumulative[i]
            let dStart1 = cumulative[i + 1]
            let dEnd0 = totalLen - dStart0
            let dEnd1 = totalLen - dStart1

            let sFactor0 = startTaperLength > 0 ? (startFloor + (1.0 - startFloor) * min(1.0, max(0.0, dStart0 / startTaperLength))) : 1.0
            let sFactor1 = startTaperLength > 0 ? (startFloor + (1.0 - startFloor) * min(1.0, max(0.0, dStart1 / startTaperLength))) : 1.0

            // Gentle Notability-matched rounded end without needle points
            let eFactor0: Double
            if endTaperLength > 0 && dEnd0 < endTaperLength && totalLen > 8.0 {
                let u = min(max(dEnd0 / endTaperLength, 0.0), 1.0)
                eFactor0 = endFloor + (1.0 - endFloor) * (0.5 - 0.5 * cos(u * .pi))
            } else {
                eFactor0 = 1.0
            }
            let eFactor1: Double
            if endTaperLength > 0 && dEnd1 < endTaperLength && totalLen > 8.0 {
                let u = min(max(dEnd1 / endTaperLength, 0.0), 1.0)
                eFactor1 = endFloor + (1.0 - endFloor) * (0.5 - 0.5 * cos(u * .pi))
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

    /// Number of trailing segments kept speculative (smoothly freezes curves behind nib tip).
    private let speculativeLookahead = 3
    private var finalizedSegments: [CubicInkSegment] = []
    private var speculativeSegments: [CubicInkSegment] = []
    private var predictedSegments: [CubicInkSegment] = []
    private var pendingTip: (sample: StrokeInputSample, width: Double)?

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
        pointFilter.updateParameters(
            minCutoff: preset.oneEuroMinCutoff,
            beta: preset.oneEuroBeta,
            dCutoff: preset.oneEuroDerivativeCutoff
        )
        // Minimum knot separation in canvas points prevents 240Hz digitizer quantization wobble on curves
        let minKnotDistance = 2.4 + min(max(preset.stabilizationStrength, 0.0), 1.0) * 2.2

        for raw in samples {
            let filtered = pointFilter.filter(sample: raw, stabilizationStrength: preset.stabilizationStrength)

            guard let prev = committedSamples.last else {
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
                pendingTip = nil
                continue
            }

            let tipRef = pendingTip?.sample ?? prev
            let stepDist = filtered.position.distance(to: tipRef.position)
            let dt = max(filtered.timestamp - tipRef.timestamp, 0.002)
            if stepDist < 0.15 && dt < 0.012 {
                continue
            }

            let speed = min(stepDist / dt, 900.0)
            let delta = filtered.position - tipRef.position
            let angle = delta.lengthSquared > 1e-8 ? atan2(delta.y, delta.x) : nibAngle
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

            let chordFromAnchor = filtered.position.distance(to: prev.position)
            // Detect sharp corner at staged tip so corners ('7', 'A', 'M') stay razor crisp even below minKnotDistance
            var isSharpCorner = false
            if committedSamples.count >= 2, let staged = pendingTip {
                let d0 = (staged.sample.position - committedSamples[committedSamples.count - 2].position)
                let d1 = (filtered.position - staged.sample.position)
                if d0.lengthSquared > 0.25 && d1.lengthSquared > 0.25 {
                    let u0 = d0.normalized()
                    let u1 = d1.normalized()
                    if (u0.x * u1.x + u0.y * u1.y) < 0.58 {
                        isSharpCorner = true
                    }
                }
            }

            if isSharpCorner, let staged = pendingTip, staged.sample.position.distance(to: prev.position) >= 0.45 {
                committedSamples.append(staged.sample)
                committedWidths.append(staged.width)
                pendingTip = (filtered, w)
            } else if chordFromAnchor >= minKnotDistance {
                committedSamples.append(filtered)
                committedWidths.append(w)
                pendingTip = nil
            } else {
                pendingTip = (filtered, w)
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
        var result = finalizedSegments + speculativeSegments
        if let tail = buildPendingTipSegment() {
            result.append(tail)
        }
        return result
    }

    public func currentPredictedSegments() -> [CubicInkSegment] {
        predictedSegments
    }

    public func finalizeStroke() -> InkStroke {
        predictedSamples.removeAll()
        predictedSegments.removeAll()

        if let staged = pendingTip, let prev = committedSamples.last {
            if staged.sample.position.distance(to: prev.position) >= 0.35 {
                committedSamples.append(staged.sample)
                committedWidths.append(staged.width)
            }
            pendingTip = nil
            rebuildTrailingCurves()
        }

        // Single-tap dot becomes a tiny zero-length segment with rounded caps
        var all: [CubicInkSegment]
        if committedSamples.count == 1, let only = committedSamples.first {
            let w = committedWidths.first ?? baseWidth
            let dot = CubicInkSegment(
                p0: only.position,
                cp1: only.position,
                cp2: only.position,
                p1: Vec2(only.position.x + 0.05, only.position.y),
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
            // Corner-preserving geometry fairing removes polygonal facets on circles & curves cleanly
            let fairSamples = applyCurvatureFairing(to: committedSamples, strength: preset.stabilizationStrength)
            all = []
            all.reserveCapacity(max(0, fairSamples.count - 1))
            for i in 0..<(fairSamples.count - 1) {
                all.append(fitCatmullRomSegment(samples: fairSamples, widths: committedWidths, index: i))
            }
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

    private func applyCurvatureFairing(to input: [StrokeInputSample], strength: Double) -> [StrokeInputSample] {
        guard input.count >= 5 else { return input }
        var cur = input
        let passes = strength >= 0.45 ? 3 : 2
        let weight = 0.16 + min(max(strength, 0.0), 1.0) * 0.14
        for _ in 0..<passes {
            var next = cur
            for i in 1..<(cur.count - 1) {
                let d0 = cur[i].position - cur[i - 1].position
                let d1 = cur[i + 1].position - cur[i].position
                if d0.lengthSquared > 0.25 && d1.lengthSquared > 0.25 {
                    let u0 = d0.normalized()
                    let u1 = d1.normalized()
                    // Preserve sharp handwritten corners while smoothing curved arcs & circles
                    if (u0.x * u1.x + u0.y * u1.y) >= 0.70 {
                        let p = cur[i].position * (1.0 - 2.0 * weight)
                            + cur[i - 1].position * weight
                            + cur[i + 1].position * weight
                        next[i].position = p
                    }
                }
            }
            cur = next
        }
        return cur
    }

    private func buildPendingTipSegment() -> CubicInkSegment? {
        guard let tip = pendingTip, let last = committedSamples.last else { return nil }
        let dist = tip.sample.position.distance(to: last.position)
        guard dist >= 0.20 else { return nil }
        let lastW = committedWidths.last ?? baseWidth
        let delta = tip.sample.position - last.position
        return CubicInkSegment(
            p0: last.position,
            cp1: last.position + delta * 0.333,
            cp2: tip.sample.position - delta * 0.333,
            p1: tip.sample.position,
            width0: lastW,
            width1: tip.width,
            force0: last.force,
            force1: tip.sample.force,
            altitude0: last.altitude,
            altitude1: tip.sample.altitude,
            azimuth0: last.azimuth,
            azimuth1: tip.sample.azimuth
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
        let lastCommitted = pendingTip?.sample ?? committedSamples.last
        guard !predictedSamples.isEmpty, let anchor = lastCommitted else { return }

        // Smooth predicted touches continuously from a copy of pointFilter so live pen-tip never kinks
        var tempFilter = pointFilter
        var smoothedPred: [StrokeInputSample] = []
        smoothedPred.reserveCapacity(predictedSamples.count)
        for p in predictedSamples {
            let f = tempFilter.filter(sample: p, stabilizationStrength: preset.stabilizationStrength)
            if f.position.distance(to: smoothedPred.last?.position ?? anchor.position) >= 1.0 {
                smoothedPred.append(f)
            }
        }
        guard !smoothedPred.isEmpty else { return }

        let combined = [anchor] + smoothedPred
        let lastWidth = pendingTip?.width ?? committedWidths.last ?? baseWidth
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

    /// True Centripetal Catmull-Rom spline (alpha=0.5) converted to Cubic Bezier with sharp-corner protection.
    private func fitCatmullRomSegment(samples: [StrokeInputSample], widths: [Double], index i: Int) -> CubicInkSegment {
        let idx0 = max(0, i - 1)
        let idx1 = i
        let idx2 = min(samples.count - 1, i + 1)
        let idx3 = min(samples.count - 1, i + 2)

        let p0 = samples[idx0].position
        let p1 = samples[idx1].position
        let p2 = samples[idx2].position
        let p3 = samples[idx3].position

        let d01 = p0.distance(to: p1)
        let d12 = max(p1.distance(to: p2), 1e-4)
        let d23 = p2.distance(to: p3)
        let chordDir = (p2 - p1) * (1.0 / d12)

        // Start handle cp1 (uses centripetal parameter weighting unless at start cap or sharp corner)
        let cp1: Vec2
        if i == 0 || d01 < 1e-4 {
            cp1 = p1 + (p2 - p1) * 0.3333
        } else {
            let prevDir = (p1 - p0) * (1.0 / d01)
            let cornerDot = prevDir.x * chordDir.x + prevDir.y * chordDir.y
            if cornerDot < 0.25 {
                cp1 = p1 + (p2 - p1) * 0.28
            } else {
                let a1 = sqrt(d01)
                let a2 = sqrt(d12)
                let v1 = (p1 - p0) * (1.0 / a1) - (p2 - p0) * (1.0 / (a1 + a2)) + (p2 - p1) * (1.0 / a2)
                let handle = v1 * (a2 / 3.0)
                let maxLen = d12 * 0.45
                let clamped = handle.length > maxLen ? handle.normalized() * maxLen : handle
                cp1 = p1 + clamped
            }
        }

        // End handle cp2 (uses centripetal parameter weighting unless at end cap or sharp corner)
        let cp2: Vec2
        if i + 2 >= samples.count || d23 < 1e-4 {
            cp2 = p2 - (p2 - p1) * 0.3333
        } else {
            let nextDir = (p3 - p2) * (1.0 / d23)
            let cornerDot = chordDir.x * nextDir.x + chordDir.y * nextDir.y
            if cornerDot < 0.25 {
                cp2 = p2 - (p2 - p1) * 0.28
            } else {
                let a2 = sqrt(d12)
                let a3 = sqrt(d23)
                let v2 = (p3 - p2) * (1.0 / a3) - (p3 - p1) * (1.0 / (a2 + a3)) + (p2 - p1) * (1.0 / a2)
                let handle = v2 * (a2 / 3.0)
                let maxLen = d12 * 0.45
                let clamped = handle.length > maxLen ? handle.normalized() * maxLen : handle
                cp2 = p2 - clamped
            }
        }

        let s1 = samples[idx1]
        let s2 = samples[idx2]
        return CubicInkSegment(
            p0: p1,
            cp1: cp1,
            cp2: cp2,
            p1: p2,
            width0: widths[idx1],
            width1: widths[idx2],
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

        // Start semi-circle rounded endcap (bridged with degenerate vertex into spine strip)
        let first = samples[0]
        let firstDelta = samples[1].pos - first.pos
        let firstDir = firstDelta.lengthSquared > 1e-10 ? firstDelta.normalized() : Vec2(1, 0)
        let firstN = Vec2(-firstDir.y, firstDir.x)
        appendCap(
            center: first.pos,
            forward: Vec2(-firstDir.x, -firstDir.y),
            normal: firstN,
            radius: max(first.width * 0.5, 0.45),
            arc: 0,
            force: first.force,
            alt: first.alt,
            az: first.az,
            into: &vertices
        )
        if let lastCapV = vertices.last {
            // Degenerate bridge keeps triangle-strip parity intact when entering spine pairs
            vertices.append(lastCapV)
            let hw0 = Float(max(first.width * 0.5, 0.45))
            let bridgeLeft = Vec2(first.pos.x + firstN.x * Double(hw0), first.pos.y + firstN.y * Double(hw0))
            vertices.append(InkVertexData(
                x: Float(bridgeLeft.x), y: Float(bridgeLeft.y), edgeSign: 1,
                arcLength: 0, halfWidth: hw0,
                force: Float(first.force), altitude: Float(first.alt), azimuth: Float(first.az)
            ))
        }

        // Keep strictly paired (pLeft, pRight) vertices along the entire spine so triangle strip never inverts
        var lastValidDir = firstDir
        for i in 0..<count {
            let cur = samples[i]
            let tangent: Vec2
            var bevelPairs: [Vec2]? = nil
            if i == 0 {
                let d = samples[1].pos - cur.pos
                tangent = d.lengthSquared > 1e-10 ? d.normalized() : lastValidDir
            } else if i == count - 1 {
                let d = cur.pos - samples[i - 1].pos
                tangent = d.lengthSquared > 1e-10 ? d.normalized() : lastValidDir
            } else {
                let segPrev = cur.pos - samples[i - 1].pos
                let segNext = samples[i + 1].pos - cur.pos
                let dPrev = segPrev.lengthSquared > 1e-10 ? segPrev.normalized() : lastValidDir
                let dNext = segNext.lengthSquared > 1e-10 ? segNext.normalized() : dPrev
                let dotPN = min(max(dPrev.x * dNext.x + dPrev.y * dNext.y, -1.0), 1.0)
                let crossPN = dPrev.x * dNext.y - dPrev.y * dNext.x
                let turnAngle = atan2(crossPN, dotPN)
                if abs(turnAngle) > 0.55 {
                    // Clean progressive angular sweep from dPrev -> dNext (zero tangent/normal twist or scribble spikes)
                    let steps = abs(turnAngle) > 1.7 ? 3 : 2
                    var list: [Vec2] = []
                    list.reserveCapacity(steps + 1)
                    for s in 0...steps {
                        let th = turnAngle * (Double(s) / Double(steps))
                        let c = cos(th)
                        let sn = sin(th)
                        list.append(Vec2(dPrev.x * c - dPrev.y * sn, dPrev.x * sn + dPrev.y * c))
                    }
                    bevelPairs = list
                    tangent = dNext
                } else {
                    let avg = dPrev + dNext
                    tangent = avg.lengthSquared > 1e-10 ? avg.normalized() : dNext
                }
            }
            lastValidDir = tangent
            let hw = Float(max(cur.width * 0.5, 0.45))

            // Keep full ribbon width across dashed/dotted strokes; crisp circular/capsule SDF dashes run in inkFragmentShader!
            let effectiveHW = hw

            let dirsToEmit = bevelPairs ?? [tangent]
            for dir in dirsToEmit {
                let normal = Vec2(-dir.y, dir.x)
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
        }

        // End semi-circle rounded endcap (bridged via degenerate vertex from spine)
        let last = samples[count - 1]
        let lastSeg = last.pos - samples[count - 2].pos
        let lastDir = lastSeg.lengthSquared > 1e-10 ? lastSeg.normalized() : lastValidDir
        let lastN = Vec2(-lastDir.y, lastDir.x)
        if let prevSpineV = vertices.last {
            vertices.append(prevSpineV)
            vertices.append(InkVertexData(
                x: Float(last.pos.x), y: Float(last.pos.y), edgeSign: 0,
                arcLength: Float(last.arc), halfWidth: Float(max(last.width * 0.5, 0.45)),
                force: Float(last.force), altitude: Float(last.alt), azimuth: Float(last.az)
            ))
        }
        appendCap(
            center: last.pos,
            forward: lastDir,
            normal: lastN,
            radius: max(last.width * 0.5, 0.45),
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
        case arrow(start: Vec2, end: Vec2)
        case circle(center: Vec2, radius: Double)
        case ellipse(rect: RectD)
        case rectangle(rect: RectD)
        case triangle(vertices: [Vec2])
    }

    /// Inspects a completed freehand stroke on pause-and-hold and snaps to clean geometry while preserving ellipses, arrows, and right-angle triangles.
    public static func recognize(stroke: InkStroke) -> RecognizedShape? {
        let pts = stroke.segments.map { $0.p0 } + (stroke.segments.last.map { [$0.p1] } ?? [])
        guard pts.count >= 4, let first = pts.first, let last = pts.last else { return nil }

        let totalLen = zip(pts, pts.dropFirst()).reduce(0.0) { $0 + $1.0.distance(to: $1.1) }
        guard totalLen > 28.0 else { return nil }

        let endDist = first.distance(to: last)
        let bounds = RectD.bounding(points: pts)
        let diag = hypot(bounds.width, bounds.height)

        // 0. Open Single-Stroke Arrow check (shaft + sharp foldback chevron at tip)
        if let arrow = recognizeArrow(pts: pts, totalLen: totalLen) {
            return arrow
        }

        // 1. Open Straight Line check (end-to-end ratio >= 0.94)
        if endDist / max(totalLen, 1.0) >= 0.94 && endDist > 24.0 {
            return .line(start: first, end: last)
        }

        // Closed shape threshold: start and end reasonably close
        guard endDist <= max(30.0, diag * 0.28), bounds.width > 18, bounds.height > 18 else {
            return nil
        }

        // 2. Circle vs Ellipse check: normalized radial ellipse equation ((dx/rx)^2 + (dy/ry)^2 ≈ 1)
        let center = Vec2(bounds.midX, bounds.midY)
        let rx = max(bounds.width * 0.5, 4.0)
        let ry = max(bounds.height * 0.5, 4.0)
        let radialNorms = pts.map { hypot(($0.x - center.x) / rx, ($0.y - center.y) / ry) }
        let ellipseDev = radialNorms.map { abs($0 - 1.0) }.max() ?? 1.0
        let aspect = min(bounds.width, bounds.height) / max(bounds.width, bounds.height)

        if ellipseDev < 0.24 {
            if aspect >= 0.84 {
                return .circle(center: center, radius: (rx + ry) * 0.5)
            } else {
                return .ellipse(rect: bounds)
            }
        }

        // 3. Corner counting via RDP simplification -> Right-Angle/General Triangle or Rectangle
        let corners = simplifyCorners(pts, epsilon: max(8.0, diag * 0.075))
        let isClosed3 = corners.count == 3 || (corners.count == 4 && corners[0].distance(to: corners[3]) < max(26.0, diag * 0.16))
        if isClosed3 {
            var tri = Array(corners.prefix(3))
            // Snap nearly-right angles (~72°..108°) to an exact 90° right-angle corner preserving drawn orientation
            for k in 0..<3 {
                let a = tri[(k + 2) % 3]
                let b = tri[k]
                let c = tri[(k + 1) % 3]
                let v1 = a - b
                let v2 = c - b
                let len1 = v1.length, len2 = v2.length
                if len1 > 8 && len2 > 8 {
                    let cosA = (v1.x * v2.x + v1.y * v2.y) / (len1 * len2)
                    if abs(cosA) < 0.30 {
                        // Snap longest leg axis if near-horizontal/vertical and project second leg perpendicular
                        let u1: Vec2
                        if abs(v1.x) > abs(v1.y) * 5.0 {
                            u1 = Vec2(v1.x >= 0 ? 1 : -1, 0)
                        } else if abs(v1.y) > abs(v1.x) * 5.0 {
                            u1 = Vec2(0, v1.y >= 0 ? 1 : -1)
                        } else {
                            u1 = v1.normalized()
                        }
                        let perpSign = (u1.x * v2.y - u1.y * v2.x) >= 0 ? 1.0 : -1.0
                        let u2 = Vec2(-u1.y * perpSign, u1.x * perpSign)
                        tri[(k + 2) % 3] = b + u1 * len1
                        tri[(k + 1) % 3] = b + u2 * len2
                        break
                    }
                }
            }
            return .triangle(vertices: tri)
        }
        return .rectangle(rect: bounds)
    }

    private static func recognizeArrow(pts: [Vec2], totalLen: Double) -> RecognizedShape? {
        guard pts.count >= 6, let first = pts.first else { return nil }
        // Find the sharpest turnaround tip in the final 45% of the stroke where a straight shaft becomes a head wing
        var cum = [Double](repeating: 0, count: pts.count)
        for i in 1..<pts.count {
            cum[i] = cum[i - 1] + pts[i - 1].distance(to: pts[i])
        }
        var bestIdx: Int?
        var bestScore = -1.0
        for i in 2..<(pts.count - 1) {
            let sFrac = cum[i] / max(totalLen, 1.0)
            guard sFrac >= 0.42 && sFrac <= 0.93 else { continue }
            let tip = pts[i]
            let shaftChord = first.distance(to: tip)
            let shaftPathLen = cum[i]
            let headPathLen = totalLen - shaftPathLen
            guard shaftChord >= 24.0, shaftPathLen > 1.0 else { continue }
            guard (shaftChord / shaftPathLen) >= 0.87 else { continue }
            guard headPathLen >= 8.0, headPathLen <= shaftChord * 1.15 else { continue }

            let shaftDir = (tip - first).normalized()
            // Check that head moves back alongside -shaftDir at an acute wing angle
            let tailEnd = pts.last!
            let wingVec = tailEnd - tip
            if wingVec.length >= 6.0 {
                let wingDir = wingVec.normalized()
                let dotBack = -(shaftDir.x * wingDir.x + shaftDir.y * wingDir.y)
                if dotBack > 0.32 && dotBack < 0.97 {
                    let score = shaftChord - abs(dotBack - 0.78) * 10.0
                    if score > bestScore {
                        bestScore = score
                        bestIdx = i
                    }
                }
            }
            // Or V-head: tip -> wing1 -> wing2 where max perp deviation on head side is significant
            var maxHeadDist = 0.0
            var reverseOk = false
            for j in (i + 1)..<pts.count {
                let dv = pts[j] - tip
                let proj = dv.x * shaftDir.x + dv.y * shaftDir.y
                if proj < -4.0 { reverseOk = true }
                maxHeadDist = max(maxHeadDist, dv.length)
            }
            if reverseOk && maxHeadDist >= 8.0 && maxHeadDist <= min(72.0, max(24.0, shaftChord * 0.55)) {
                let farCheck = pts.filter { $0.distance(to: first) < shaftChord * 0.25 }
                if farCheck.count < max(2, pts.count / 5) && bestIdx == nil {
                    bestIdx = i
                }
            }
        }
        if let idx = bestIdx {
            return .arrow(start: first, end: pts[idx])
        }
        return nil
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
