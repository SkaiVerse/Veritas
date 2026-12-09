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
            // Interpolated velocity-driven Notability curve (at size 12 / legacy 30pt, range spans largeNibMin..Max = 0.60..1.00)
            let legacyWidth = baseWidth / max(preset.pageWidthScaleFactor, 0.2)
            let t = min(max((legacyWidth - 1.0) / 29.0, 0.0), 1.0)

            let minR = preset.minWidthRatio + (preset.largeNibMinWidthRatio - preset.minWidthRatio) * t
            let maxS = preset.maxWidthRatio + (preset.largeNibMaxWidthRatio - preset.maxWidthRatio) * t

            // Normalize velocity directly so normal fast writing (700..900 pt/s) reaches the full [minR, maxS] range
            let sens = min(max(preset.velocityInfluenceWeight, 0.0), 1.0)
            let speedGain = sens <= 0.01 ? 0.0 : (0.55 + 0.45 * min(sens / 0.62, 1.0))
            let vNorm = min(max((velocity * speedGain) / max(preset.velocityReferenceCeiling, 50.0), 0.0), 1.0)
            let velocityMultiplier = maxS + (minR - maxS) * vNorm

            // Neutral pressure (force = 1.0) maps to 1.0x; optional pressure contribution scales smoothly via forceWidthInfluence
            let clampedForce = min(max(force, 0.05), 3.0)
            let normalizedForce = min(max(clampedForce, 0.45), 1.65)
            let forceBlend = pow(normalizedForce, preset.pressureExponent)
            let forceInfluence = min(max(preset.forceWidthInfluence, 0.0), 1.0)
            let pressureMultiplier = 1.0 + (forceBlend - 1.0) * forceInfluence

            return max(0.55, baseWidth * velocityMultiplier * pressureMultiplier)

        case .pencil:
            // Sharp fine tip upright (53-90 deg) -> immediate dramatic jump to wide soft graphite shading when tilted (< 53 deg)
            let clampedAlt = min(max(altitude, 0.18), Double.pi * 0.5)
            let tiltNorm = min(max((0.92 - clampedAlt) / 0.68, 0.0), 1.0)
            let tiltCurve = pow(tiltNorm, 1.15)
            let clampedForce = min(max(force, 0.08), 2.0)
            let forceFactor = 0.78 + 0.28 * pow(min(clampedForce, 1.5), preset.pressureExponent)
            let tiltBroadening = 1.0 + tiltCurve * 3.80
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

    /// Computes clean lift-off / entry taper profile so start and end flow smoothly into circular caps at every stabilization level.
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

        let startFloor: Double
        let endFloor: Double
        let effStartLen: Double
        let effEndLen: Double
        if tool == .pen {
            // Preserve blunt ballpoint caps
            startFloor = 0.90
            endFloor = 0.89
            effStartLen = max(0.0, startTaperLength)
            effEndLen = max(0.0, endTaperLength)
        } else {
            // Width-relative smooth cosine taper for fountain / calligraphy (start ~0.5x width -> 0.85, end ~1.0x width -> 0.70)
            startFloor = 0.85
            endFloor = 0.70
            let refW0 = max(segments.first?.width0 ?? 1.0, 1.0)
            let refW1 = max(segments.last?.width1 ?? 1.0, 1.0)
            let rawStart = max(0.0, startTaperLength) * refW0
            let rawEnd = max(0.0, endTaperLength) * refW1
            let capSum = rawStart + rawEnd
            let scale = (capSum > totalLen * 0.85 && capSum > 1e-6) ? ((totalLen * 0.85) / capSum) : 1.0
            effStartLen = rawStart * scale
            effEndLen = rawEnd * scale
        }

        let minLenThreshold = tool == .pen ? 6.0 : 2.5
        for i in 0..<segments.count {
            let dStart0 = cumulative[i]
            let dStart1 = cumulative[i + 1]
            let dEnd0 = totalLen - dStart0
            let dEnd1 = totalLen - dStart1

            let sFactor0: Double
            let sFactor1: Double
            if effStartLen > 0 && totalLen > minLenThreshold {
                let u0 = min(max(dStart0 / effStartLen, 0.0), 1.0)
                let u1 = min(max(dStart1 / effStartLen, 0.0), 1.0)
                sFactor0 = startFloor + (1.0 - startFloor) * (0.5 - 0.5 * cos(u0 * .pi))
                sFactor1 = startFloor + (1.0 - startFloor) * (0.5 - 0.5 * cos(u1 * .pi))
            } else {
                sFactor0 = 1.0
                sFactor1 = 1.0
            }

            let eFactor0: Double
            let eFactor1: Double
            if effEndLen > 0 && totalLen > minLenThreshold {
                let u0 = min(max(dEnd0 / effEndLen, 0.0), 1.0)
                let u1 = min(max(dEnd1 / effEndLen, 0.0), 1.0)
                eFactor0 = endFloor + (1.0 - endFloor) * (0.5 - 0.5 * cos(u0 * .pi))
                eFactor1 = endFloor + (1.0 - endFloor) * (0.5 - 0.5 * cos(u1 * .pi))
            } else {
                eFactor0 = 1.0
                eFactor1 = 1.0
            }

            segments[i].width0 *= min(sFactor0, eFactor0)
            segments[i].width1 *= min(sFactor1, eFactor1)
        }
    }

    /// Computes width multiplier statistics (min, mean, max relative to baseWidth) across a stroke for telemetry.
    public static func widthMultiplierStats(for stroke: InkStroke) -> (min: Double, mean: Double, max: Double) {
        let denom = max(stroke.baseWidth, 0.1)
        guard !stroke.segments.isEmpty else { return (1.0, 1.0, 1.0) }
        var minW = Double.infinity
        var maxW = 0.0
        var sumW = 0.0
        var count = 0
        for seg in stroke.segments {
            for w in [seg.width0, seg.width1] {
                let m = w / denom
                if m < minW { minW = m }
                if m > maxW { maxW = m }
                sumW += m
                count += 1
            }
        }
        let meanW = count > 0 ? (sumW / Double(count)) : 1.0
        return (minW.isFinite ? minW : 1.0, meanW, maxW > 0 ? maxW : 1.0)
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

    /// Number of trailing segments kept speculative (compact range 4..8 prevents lift-off popping while keeping curves smooth).
    private var dynamicLookahead: Int {
        4 + Int((min(max(preset.stabilizationStrength, 0.0), 1.0) * 4.0).rounded())
    }
    private var fairedSamples: [StrokeInputSample] = []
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
        // Always keep spline knots compact (~1.8..2.1pt) regardless of stabilization so curves NEVER turn polygonal or boxy
        let sNorm = min(max(preset.stabilizationStrength, 0.0), 1.0)
        let minKnotDistance = 1.8 + (1.0 - sNorm) * 0.35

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

            let speed = min(stepDist / dt, 1200.0)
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
            // OwlLuna-inspired arc-length triweight low-pass + size-preserving unsharp fairing (circles never shrink, corners stay sharp)
            let fairSamples = applyArcLengthFairing(to: committedSamples, strength: preset.stabilizationStrength, frozenPrefixCount: 0)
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

    /// Corner-preserving bidirectional arc-length triweight + size-preserving unsharp fairing modeled after OwlLuna's LineSmoothing.
    /// Single crisp pass (6.2pt at 0% -> 13.0pt at 100%) anchoring genuine acute reversals (dot < -0.25) so handwriting stays crisp.
    private func applyArcLengthFairing(
        to input: [StrokeInputSample],
        strength: Double,
        frozenPrefixCount: Int
    ) -> [StrokeInputSample] {
        let n = input.count
        guard n >= 4 else { return input }

        let sNorm = min(max(strength, 0.0), 1.0)
        // Only lock genuine acute reversals (~105+ deg turn) so smooth circles and cursive loops never lock false anchors
        let dotCutoff1 = -0.25
        let dotCutoff2 = -0.25
        var anchors = Set<Int>([0, n - 1])
        for i in 0..<min(frozenPrefixCount, n) {
            anchors.insert(i)
        }
        for i in 1..<(n - 1) {
            let pPrev = input[i - 1].position
            let pCur = input[i].position
            let pNext = input[i + 1].position
            let d0 = pCur - pPrev
            let d1 = pNext - pCur
            if d0.lengthSquared > 4.0 && d1.lengthSquared > 4.0 {
                let u0 = d0.normalized()
                let u1 = d1.normalized()
                if (u0.x * u1.x + u0.y * u1.y) < dotCutoff1 {
                    anchors.insert(i)
                    continue
                }
            }
            let w0 = max(0, i - 2)
            let w1 = min(n - 1, i + 2)
            if w0 < i && i < w1 {
                let a0 = pCur - input[w0].position
                let a1 = input[w1].position - pCur
                if a0.lengthSquared >= 16.0 && a1.lengthSquared >= 16.0 {
                    let ua0 = a0.normalized()
                    let ua1 = a1.normalized()
                    if (ua0.x * ua1.x + ua0.y * ua1.y) < dotCutoff2 {
                        anchors.insert(i)
                    }
                }
            }
        }

        let sortedAnchors = anchors.sorted()
        var arc = [Double](repeating: 0, count: n)
        for i in 1..<n {
            arc[i] = arc[i - 1] + input[i - 1].position.distance(to: input[i].position)
        }

        let baseSigma = 6.2 + sNorm * 6.8
        let bendShare = 1.65

        func triweightLowPass(points: [Vec2]) -> [Vec2] {
            var out = points
            for segIdx in 0..<(sortedAnchors.count - 1) {
                let startIdx = sortedAnchors[segIdx]
                let endIdx = sortedAnchors[segIdx + 1]
                if endIdx - startIdx < 2 { continue }
                for i in (startIdx + 1)..<endIdx {
                    if i < frozenPrefixCount { continue }
                    let leftSpan = arc[i] - arc[startIdx]
                    let rightSpan = arc[endIdx] - arc[i]
                    let arm = min(points[i].distance(to: points[i - 1]), points[i + 1].distance(to: points[i]))
                    let d0 = points[i] - points[i - 1]
                    let d1 = points[i + 1] - points[i]
                    var turn = 0.0
                    if d0.lengthSquared > 1e-6 && d1.lengthSquared > 1e-6 {
                        let u0 = d0.normalized(), u1 = d1.normalized()
                        turn = acos(min(max(u0.x * u1.x + u0.y * u1.y, -1.0), 1.0))
                    }
                    let bendCap = turn > 0.10 ? (bendShare * arm / max(turn, 0.08)) : baseSigma
                    let sigma = max(1.8, min(baseSigma, min(leftSpan, rightSpan) * 0.92, bendCap))

                    var sum = Vec2.zero
                    var wSum = 0.0
                    let sCenter = arc[i]
                    for j in startIdx...endIdx {
                        let d = abs(arc[j] - sCenter)
                        if d >= sigma { continue }
                        let u = d / sigma
                        let u2 = 1.0 - u * u
                        let w = u2 * u2 * u2
                        sum = sum + points[j] * w
                        wSum += w
                    }
                    if wSum > 1e-6 {
                        out[i] = sum * (1.0 / wSum)
                    }
                }
            }
            return out
        }

        let rawPts = input.map { $0.position }
        let once = triweightLowPass(points: rawPts)
        let twice = triweightLowPass(points: once)

        var result = input
        for i in 1..<(n - 1) {
            if anchors.contains(i) || i < frozenPrefixCount { continue }
            let chord = 0.5 * (rawPts[i].distance(to: rawPts[i - 1]) + rawPts[i].distance(to: rawPts[i + 1]))
            let unsharp = once[i] - twice[i]
            let maxShift = min(2.0, chord * 0.35)
            let len = unsharp.length
            let clampedShift = len > maxShift && len > 1e-6 ? unsharp * (maxShift / len) : unsharp
            result[i].position = once[i] + clampedShift
        }
        return result
    }

    private func buildPendingTipSegment() -> CubicInkSegment? {
        guard let tip = pendingTip, let last = fairedSamples.last ?? committedSamples.last else { return nil }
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
            fairedSamples = committedSamples
            finalizedSegments.removeAll()
            speculativeSegments.removeAll()
            return
        }

        let frozenVertCount = max(0, min(finalizedSegments.count, n))
        var merged = committedSamples
        if frozenVertCount > 0 && fairedSamples.count >= frozenVertCount {
            for i in 0..<frozenVertCount {
                merged[i].position = fairedSamples[i].position
            }
        }
        fairedSamples = applyArcLengthFairing(to: merged, strength: preset.stabilizationStrength, frozenPrefixCount: frozenVertCount)

        let frozenEndIndex = finalizedSegments.count
        let desiredFreezeIndex = max(0, n - 1 - dynamicLookahead)

        if desiredFreezeIndex > frozenEndIndex {
            for i in frozenEndIndex..<desiredFreezeIndex {
                finalizedSegments.append(fitCatmullRomSegment(samples: fairedSamples, widths: committedWidths, index: i))
            }
        }

        speculativeSegments.removeAll(keepingCapacity: true)
        for i in finalizedSegments.count..<(n - 1) {
            speculativeSegments.append(fitCatmullRomSegment(samples: fairedSamples, widths: committedWidths, index: i))
        }
    }

    private func rebuildPredictedSuffix() {
        predictedSegments.removeAll(keepingCapacity: true)
        let pendingTail = buildPendingTipSegment()
        let anchor: StrokeInputSample? = (pendingTail != nil ? pendingTip?.sample : nil) ?? fairedSamples.last ?? committedSamples.last
        guard !predictedSamples.isEmpty, let anchor else { return }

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
        let lastWidth = (pendingTail?.width1) ?? committedWidths.last ?? baseWidth
        // Match incoming committed tangent for a C1 join at anchor
        let prevCommittedPos: Vec2? = pendingTail?.cp2 ?? finalizedSegments.last?.cp2 ?? speculativeSegments.last?.cp2
        for i in 0..<(combined.count - 1) {
            let s0 = combined[i]
            let s1 = combined[i + 1]
            let delta = s1.position - s0.position
            let chordLen = max(delta.length, 1e-4)
            let cp1: Vec2
            if i == 0, let prevPos = prevCommittedPos, s0.position.distance(to: prevPos) > 1e-4 {
                let inDir = (s0.position - prevPos).normalized()
                cp1 = s0.position + inDir * (chordLen * 0.333)
            } else {
                cp1 = s0.position + delta * 0.333
            }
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
    /// Flattens cubic Bezier segments adaptively using zoom scale with continuous spline end tangents and optional end caps.
    public static func tessellateRibbon(
        segments: [CubicInkSegment],
        zoomScale: Double,
        dashPattern: InkDashPattern = .solid,
        baseWidth: Double = 3.1875,
        includeStartCap: Bool = true,
        includeEndCap: Bool = true
    ) -> [InkVertexData] {
        guard !segments.isEmpty else { return [] }

        let targetStep = max(0.24, min(0.90, 0.85 / max(zoomScale, 0.25)))
        let samples = flattenedSamples(from: segments, targetStep: targetStep)
        let count = samples.count
        guard count >= 2 else { return [] }

        let tangents = continuousTangents(for: samples, segments: segments)
        let firstDir = tangents[0]
        let endDir = tangents[count - 1]

        var vertices: [InkVertexData] = []
        vertices.reserveCapacity(count * 3 + 72)

        // Start semi-circle rounded endcap bridged with exact shared normal & halfWidth into spine strip
        let first = samples[0]
        let firstN = Vec2(-firstDir.y, firstDir.x)
        let hw0 = Float(max(first.width * 0.5, 0.45))
        if includeStartCap {
            appendCap(
                center: first.pos,
                forward: Vec2(-firstDir.x, -firstDir.y),
                normal: firstN,
                radius: Double(hw0),
                arc: 0,
                force: first.force,
                alt: first.alt,
                az: first.az,
                into: &vertices
            )
            let bridgeLeftPos = Vec2(first.pos.x + firstN.x * Double(hw0), first.pos.y + firstN.y * Double(hw0))
            let bridgeLeft = InkVertexData(
                x: Float(bridgeLeftPos.x), y: Float(bridgeLeftPos.y), edgeSign: 1,
                arcLength: 0, halfWidth: hw0,
                force: Float(first.force), altitude: Float(first.alt), azimuth: Float(first.az)
            )
            if let lastCapV = vertices.last {
                vertices.append(lastCapV)
                vertices.append(bridgeLeft)
            }
        }

        @inline(__always)
        func emitEdgePair(pos: Vec2, dir: Vec2, hw: Float, cur: (pos: Vec2, width: Double, force: Double, alt: Double, az: Double, arc: Double)) {
            let normal = Vec2(-dir.y, dir.x)
            let pLeft = Vec2(pos.x + normal.x * Double(hw), pos.y + normal.y * Double(hw))
            let pRight = Vec2(pos.x - normal.x * Double(hw), pos.y - normal.y * Double(hw))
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

        var lastValidDir = firstDir
        for i in 0..<count {
            let cur = samples[i]
            let hw = Float(max(cur.width * 0.5, 0.45))

            if i == 0 || i == count - 1 {
                let d = tangents[i]
                lastValidDir = d
                emitEdgePair(pos: cur.pos, dir: d, hw: hw, cur: cur)
                continue
            }

            let segPrev = cur.pos - samples[i - 1].pos
            let segNext = samples[i + 1].pos - cur.pos
            let dPrev = segPrev.lengthSquared > 1e-10 ? segPrev.normalized() : lastValidDir
            let dNext = segNext.lengthSquared > 1e-10 ? segNext.normalized() : dPrev
            let dotPN = min(max(dPrev.x * dNext.x + dPrev.y * dNext.y, -1.0), 1.0)
            let crossPN = dPrev.x * dNext.y - dPrev.y * dNext.x
            let turnAngle = atan2(crossPN, dotPN)

            if abs(turnAngle) > 0.30 {
                // Zero-overlap outer round fan hinged at cur.pos with degenerate bridges into/out of orthogonal spine edges
                emitEdgePair(pos: cur.pos, dir: dPrev, hw: hw, cur: cur)
                let nPrev = Vec2(-dPrev.y, dPrev.x)
                let prevRight = Vec2(cur.pos.x - nPrev.x * Double(hw), cur.pos.y - nPrev.y * Double(hw))
                let centerV = InkVertexData(
                    x: Float(cur.pos.x), y: Float(cur.pos.y), edgeSign: 0,
                    arcLength: Float(cur.arc), halfWidth: hw,
                    force: Float(cur.force), altitude: Float(cur.alt), azimuth: Float(cur.az)
                )
                vertices.append(InkVertexData(
                    x: Float(prevRight.x), y: Float(prevRight.y), edgeSign: -1,
                    arcLength: Float(cur.arc), halfWidth: hw,
                    force: Float(cur.force), altitude: Float(cur.alt), azimuth: Float(cur.az)
                ))
                vertices.append(centerV)

                let steps = max(4, min(14, Int(ceil(abs(turnAngle) / 0.22))))
                for s in 0...steps {
                    let th = turnAngle * (Double(s) / Double(steps))
                    let c = cos(th), sn = sin(th)
                    let dir = Vec2(dPrev.x * c - dPrev.y * sn, dPrev.x * sn + dPrev.y * c)
                    let n = Vec2(-dir.y, dir.x)
                    if turnAngle > 0 {
                        let outer = Vec2(cur.pos.x - n.x * Double(hw), cur.pos.y - n.y * Double(hw))
                        vertices.append(centerV)
                        vertices.append(InkVertexData(
                            x: Float(outer.x), y: Float(outer.y), edgeSign: -1,
                            arcLength: Float(cur.arc), halfWidth: hw,
                            force: Float(cur.force), altitude: Float(cur.alt), azimuth: Float(cur.az)
                        ))
                    } else {
                        let outer = Vec2(cur.pos.x + n.x * Double(hw), cur.pos.y + n.y * Double(hw))
                        vertices.append(centerV)
                        vertices.append(InkVertexData(
                            x: Float(outer.x), y: Float(outer.y), edgeSign: 1,
                            arcLength: Float(cur.arc), halfWidth: hw,
                            force: Float(cur.force), altitude: Float(cur.alt), azimuth: Float(cur.az)
                        ))
                    }
                }
                if let lastFanOuter = vertices.last {
                    let nNext = Vec2(-dNext.y, dNext.x)
                    let nextLeft = Vec2(cur.pos.x + nNext.x * Double(hw), cur.pos.y + nNext.y * Double(hw))
                    vertices.append(lastFanOuter)
                    vertices.append(InkVertexData(
                        x: Float(nextLeft.x), y: Float(nextLeft.y), edgeSign: 1,
                        arcLength: Float(cur.arc), halfWidth: hw,
                        force: Float(cur.force), altitude: Float(cur.alt), azimuth: Float(cur.az)
                    ))
                }
                emitEdgePair(pos: cur.pos, dir: dNext, hw: hw, cur: cur)
                lastValidDir = dNext
            } else {
                let tangent = tangents[i]
                lastValidDir = tangent
                emitEdgePair(pos: cur.pos, dir: tangent, hw: hw, cur: cur)
            }
        }

        // End semi-circle rounded endcap (bridged with exact shared normal & halfWidth from spine edge)
        if includeEndCap {
            let last = samples[count - 1]
            let lastN = Vec2(-endDir.y, endDir.x)
            let hwLast = Float(max(last.width * 0.5, 0.45))
            let bridgeRightPos = Vec2(last.pos.x - lastN.x * Double(hwLast), last.pos.y - lastN.y * Double(hwLast))
            vertices.append(InkVertexData(
                x: Float(bridgeRightPos.x), y: Float(bridgeRightPos.y), edgeSign: -1,
                arcLength: Float(last.arc), halfWidth: hwLast,
                force: Float(last.force), altitude: Float(last.alt), azimuth: Float(last.az)
            ))
            vertices.append(InkVertexData(
                x: Float(last.pos.x), y: Float(last.pos.y), edgeSign: 0,
                arcLength: Float(last.arc), halfWidth: hwLast,
                force: Float(last.force), altitude: Float(last.alt), azimuth: Float(last.az)
            ))
            appendCap(
                center: last.pos,
                forward: endDir,
                normal: lastN,
                radius: Double(hwLast),
                arc: last.arc,
                force: last.force,
                alt: last.alt,
                az: last.az,
                into: &vertices
            )
        }

        return vertices
    }

    /// Computes maximum start/end edge direction step in degrees between sample 0->1 and (N-2)->(N-1) for cap junction diagnostics.
    public static func capJunctionAngleDegrees(segments: [CubicInkSegment], zoomScale: Double = 1.0) -> (startDeg: Double, endDeg: Double) {
        let targetStep = max(0.24, min(0.90, 0.85 / max(zoomScale, 0.25)))
        let samples = flattenedSamples(from: segments, targetStep: targetStep)
        guard samples.count >= 2 else { return (0, 0) }
        let tangents = continuousTangents(for: samples, segments: segments)
        let dStart = min(max(tangents[0].x * tangents[1].x + tangents[0].y * tangents[1].y, -1.0), 1.0)
        let lastIdx = samples.count - 1
        let dEnd = min(max(tangents[lastIdx - 1].x * tangents[lastIdx].x + tangents[lastIdx - 1].y * tangents[lastIdx].y, -1.0), 1.0)
        return (acos(dStart) * 180.0 / .pi, acos(dEnd) * 180.0 / .pi)
    }

    private static func flattenedSamples(
        from segments: [CubicInkSegment],
        targetStep: Double
    ) -> [(pos: Vec2, width: Double, force: Double, alt: Double, az: Double, arc: Double)] {
        var rawSamples: [(pos: Vec2, width: Double, force: Double, alt: Double, az: Double)] = []
        for seg in segments {
            let chord = seg.p0.distance(to: seg.p1)
            let dev1 = seg.p0.distance(to: seg.cp1)
            let dev2 = seg.cp2.distance(to: seg.p1)
            let approxLen = max(chord, (chord + dev1 + dev2) * 0.65)
            let steps = max(2, min(48, Int(ceil(approxLen / targetStep))))

            for k in 0..<steps {
                let t = Double(k) / Double(steps)
                let pt = evalCubic(seg.p0, seg.cp1, seg.cp2, seg.p1, t: t)
                let w = seg.width0 + (seg.width1 - seg.width0) * t
                let f = seg.force0 + (seg.force1 - seg.force0) * t
                let alt = seg.altitude0 + (seg.altitude1 - seg.altitude0) * t
                let az = seg.azimuth0 + (seg.azimuth1 - seg.azimuth0) * t
                rawSamples.append((pt, w, f, alt, az))
            }
        }
        if let lastSeg = segments.last {
            rawSamples.append((lastSeg.p1, lastSeg.width1, lastSeg.force1, lastSeg.altitude1, lastSeg.azimuth1))
        }
        guard !rawSamples.isEmpty else { return [] }

        var samples: [(pos: Vec2, width: Double, force: Double, alt: Double, az: Double, arc: Double)] = []
        samples.reserveCapacity(rawSamples.count)
        var totalArc: Double = 0
        for (idx, item) in rawSamples.enumerated() {
            if let prev = samples.last {
                let d = prev.pos.distance(to: item.pos)
                let isLast = (idx == rawSamples.count - 1)
                if d < 0.08 && !isLast { continue }
                if d < 0.08 && isLast && samples.count >= 2 {
                    samples[samples.count - 1].width = item.width
                    samples[samples.count - 1].force = item.force
                    samples[samples.count - 1].alt = item.alt
                    samples[samples.count - 1].az = item.az
                    continue
                }
                totalArc += d
            }
            samples.append((item.pos, item.width, item.force, item.alt, item.az, totalArc))
        }
        return samples
    }

    private static func continuousTangents(
        for samples: [(pos: Vec2, width: Double, force: Double, alt: Double, az: Double, arc: Double)],
        segments: [CubicInkSegment]
    ) -> [Vec2] {
        let count = samples.count
        var tangents = [Vec2](repeating: Vec2(1, 0), count: count)
        guard count >= 2 else { return tangents }

        // Interior samples use smooth local chord bisector
        for i in 1..<(count - 1) {
            let sPrev = samples[i].pos - samples[i - 1].pos
            let sNext = samples[i + 1].pos - samples[i].pos
            let dPrev = sPrev.lengthSquared > 1e-10 ? sPrev.normalized() : tangents[i - 1]
            let dNext = sNext.lengthSquared > 1e-10 ? sNext.normalized() : dPrev
            let avg = dPrev + dNext
            tangents[i] = avg.lengthSquared > 1e-10 ? avg.normalized() : dNext
        }

        // Endpoint tangents use the exact spline derivative (falling back to Lagrange quadratic derivative / short 3pt chord)
        // so cap orientation matches the neighboring spine tangent cleanly (< 3 deg step) on curves.
        if let sFirst = segments.first, (sFirst.cp1 - sFirst.p0).lengthSquared > 1e-6 {
            tangents[0] = (sFirst.cp1 - sFirst.p0).normalized()
        } else if count >= 3, samples[1].arc > 1e-4, (samples[2].arc - samples[1].arc) > 1e-4 {
            let s1 = samples[1].arc
            let s2 = samples[2].arc
            let d1 = samples[1].pos - samples[0].pos
            let d2 = samples[2].pos - samples[0].pos
            let deriv = (d1 * (s2 * s2) - d2 * (s1 * s1)) * (1.0 / max(s1 * s2 * (s2 - s1), 1e-6))
            tangents[0] = deriv.lengthSquared > 1e-10 ? deriv.normalized() : (samples[1].pos - samples[0].pos).normalized()
        } else {
            let d = samples[1].pos - samples[0].pos
            tangents[0] = d.lengthSquared > 1e-10 ? d.normalized() : Vec2(1, 0)
        }

        let lastIdx = count - 1
        if let sLast = segments.last, (sLast.p1 - sLast.cp2).lengthSquared > 1e-6 {
            tangents[lastIdx] = (sLast.p1 - sLast.cp2).normalized()
        } else if count >= 3 {
            let e0 = samples[lastIdx].arc - samples[lastIdx - 1].arc
            let e1 = samples[lastIdx].arc - samples[lastIdx - 2].arc
            if e0 > 1e-4 && (e1 - e0) > 1e-4 {
                let d0 = samples[lastIdx].pos - samples[lastIdx - 1].pos
                let d1 = samples[lastIdx].pos - samples[lastIdx - 2].pos
                let deriv = (d0 * (e1 * e1) - d1 * (e0 * e0)) * (1.0 / max(e0 * e1 * (e1 - e0), 1e-6))
                tangents[lastIdx] = deriv.lengthSquared > 1e-10 ? deriv.normalized() : (samples[lastIdx].pos - samples[lastIdx - 1].pos).normalized()
            } else {
                let d = samples[lastIdx].pos - samples[lastIdx - 1].pos
                tangents[lastIdx] = d.lengthSquared > 1e-10 ? d.normalized() : tangents[lastIdx - 1]
            }
        } else {
            let d = samples[lastIdx].pos - samples[lastIdx - 1].pos
            tangents[lastIdx] = d.lengthSquared > 1e-10 ? d.normalized() : tangents[0]
        }

        return tangents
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
        let capSteps = 16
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
        case arrow(start: Vec2, end: Vec2, controlPoint: Vec2?)
        case circle(center: Vec2, radius: Double)
        case ellipse(rect: RectD, rotation: Double)
        case rectangle(rect: RectD)
        case triangle(vertices: [Vec2])
    }

    /// Inspects a completed freehand stroke on pause-and-hold and snaps to clean geometry while preserving wide/tilted ellipses, bent arrows, and right-angle triangles.
    public static func recognize(stroke: InkStroke) -> RecognizedShape? {
        let rawPts = stroke.segments.map { $0.p0 } + (stroke.segments.last.map { [$0.p1] } ?? [])
        guard rawPts.count >= 4, let first = rawPts.first, let last = rawPts.last else { return nil }

        let totalLen = zip(rawPts, rawPts.dropFirst()).reduce(0.0) { $0 + $1.0.distance(to: $1.1) }
        guard totalLen > 28.0 else { return nil }

        let endDist = first.distance(to: last)
        let rawBounds = RectD.bounding(points: rawPts)
        let rawDiag = hypot(rawBounds.width, rawBounds.height)

        // 0. Open Single-Stroke Arrow check (straight or smoothly curved shaft + sharp tip turnaround wing)
        if let arrow = recognizeArrow(pts: rawPts, totalLen: totalLen) {
            return arrow
        }

        // 1. Open Straight Line check (end-to-end ratio >= 0.94)
        if endDist / max(totalLen, 1.0) >= 0.94 && endDist > 24.0 {
            return .line(start: first, end: last)
        }

        // Closed shape threshold: start and end reasonably close
        guard endDist <= max(36.0, rawDiag * 0.30), rawBounds.width > 16, rawBounds.height > 16 else {
            return nil
        }

        // Trim closure overshoot & sample uniformly around loop (OwlLuna ShapeSnap closedAtStart pipeline)
        let resampled = resampleByArcLength(rawPts, count: 72)
        let loop = closedLoopWithoutOvershoot(resampled, fallbackDiag: rawDiag)
        guard loop.count >= 6 else { return nil }

        let bounds = RectD.bounding(points: loop)
        let diag = max(hypot(bounds.width, bounds.height), 1.0)

        // 2. Principal-axis Ellipse candidate (supports horizontal, vertical, AND diagonal wide ovals using mean radial deviation)
        let ellipseFit = fitPrincipalEllipse(loop: loop)

        // 3. Cyclic corner-aligned Polygon candidates (Triangle 3-gon & Quad/Rect 4-gon)
        let triCandidate = bestClosedPolygon(loop: loop, targetSides: 3, diag: diag)
        let triErr = triCandidate.map { normalizedMeanPolygonError(loop: loop, vertices: $0, diag: diag) }
        let quadCandidate = bestClosedPolygon(loop: loop, targetSides: 4, diag: diag)
        let quadErr = quadCandidate.map { normalizedMeanPolygonError(loop: loop, vertices: $0, diag: diag) }

        // Check non-degenerate Triangle winner first when 3 distinct straight sides beat ellipse error
        if let tri = triCandidate, let tErr = triErr {
            let area = abs(
                (tri[1].x - tri[0].x) * (tri[2].y - tri[0].y) -
                (tri[2].x - tri[0].x) * (tri[1].y - tri[0].y)
            ) * 0.5
            let hasDistinctSides = area >= diag * diag * 0.035
            if hasDistinctSides && tErr <= min(0.085, ellipseFit.meanError * 1.30) {
                return .triangle(vertices: snapNearRightAngles(tri))
            }
        }

        // Check Rectangle/Quad vs Ellipse when quad fits tightly (avoid forcing tilted ovals into rectangles)
        if let qErr = quadErr, qErr <= min(0.075, ellipseFit.meanError * 0.85) {
            return .rectangle(rect: bounds)
        }

        // Ellipse / Circle snap
        if ellipseFit.meanError < 0.22 {
            let aspect = min(ellipseFit.rx, ellipseFit.ry) / max(ellipseFit.rx, ellipseFit.ry)
            if aspect >= 0.85 {
                return .circle(center: ellipseFit.center, radius: (ellipseFit.rx + ellipseFit.ry) * 0.5)
            } else {
                let eRect = RectD(
                    x: ellipseFit.center.x - ellipseFit.rx,
                    y: ellipseFit.center.y - ellipseFit.ry,
                    width: ellipseFit.rx * 2.0,
                    height: ellipseFit.ry * 2.0
                )
                return .ellipse(rect: eRect, rotation: ellipseFit.rotation)
            }
        }

        if let qErr = quadErr, qErr < 0.14 {
            return .rectangle(rect: bounds)
        }
        return nil
    }

    private static func resampleByArcLength(_ pts: [Vec2], count: Int) -> [Vec2] {
        guard pts.count >= 2, count >= 4 else { return pts }
        var cum = [Double](repeating: 0, count: pts.count)
        for i in 1..<pts.count {
            cum[i] = cum[i - 1] + pts[i - 1].distance(to: pts[i])
        }
        guard let total = cum.last, total > 1e-4 else { return pts }
        var out: [Vec2] = []
        out.reserveCapacity(count)
        var segIdx = 0
        for k in 0..<count {
            let target = total * (Double(k) / Double(count - 1))
            while segIdx + 1 < cum.count - 1 && cum[segIdx + 1] < target {
                segIdx += 1
            }
            let d0 = cum[segIdx]
            let d1 = cum[segIdx + 1]
            let span = max(d1 - d0, 1e-6)
            let t = min(max((target - d0) / span, 0.0), 1.0)
            let p0 = pts[segIdx]
            let p1 = pts[segIdx + 1]
            out.append(Vec2(p0.x + (p1.x - p0.x) * t, p0.y + (p1.y - p0.y) * t))
        }
        return out
    }

    private static func closedLoopWithoutOvershoot(_ pts: [Vec2], fallbackDiag: Double) -> [Vec2] {
        let n = pts.count
        guard n >= 12 else { return pts }
        let searchHead = max(3, n / 4)
        let searchTailStart = min(n - 3, (n * 3) / 4)
        var bestI = 0
        var bestJ = n - 1
        var bestD = pts[0].distance(to: pts[n - 1])
        for i in 0..<searchHead {
            for j in searchTailStart..<n where j - i >= n / 2 {
                let d = pts[i].distance(to: pts[j])
                if d < bestD * 0.92 && d < max(24.0, fallbackDiag * 0.22) {
                    bestD = d
                    bestI = i
                    bestJ = j
                }
            }
        }
        var trimmed = Array(pts[bestI...bestJ])
        if trimmed.count >= 4, let a = trimmed.first, let b = trimmed.last, a.distance(to: b) < 8.0 {
            trimmed.removeLast()
        }
        return trimmed
    }

    private static func fitPrincipalEllipse(loop: [Vec2]) -> (center: Vec2, rx: Double, ry: Double, rotation: Double, meanError: Double) {
        let count = Double(loop.count)
        let centroid = loop.reduce(Vec2.zero) { $0 + $1 } * (1.0 / max(count, 1.0))

        var ixx = 0.0, iyy = 0.0, ixy = 0.0
        for p in loop {
            let dx = p.x - centroid.x
            let dy = p.y - centroid.y
            ixx += dx * dx
            iyy += dy * dy
            ixy += dx * dy
        }
        var rot = 0.5 * atan2(2.0 * ixy, ixx - iyy)
        // Normalize angle cleanly to [-pi/4, pi/4]; snap near-horizontal/vertical ellipses to crisp axis-aligned geometry
        while rot > .pi * 0.25 { rot -= .pi * 0.5 }
        while rot < -.pi * 0.25 { rot += .pi * 0.5 }
        if abs(rot) < 0.14 { rot = 0.0 }

        let c = cos(rot)
        let s = sin(rot)
        var minU = Double.greatestFiniteMagnitude, maxU = -Double.greatestFiniteMagnitude
        var minV = Double.greatestFiniteMagnitude, maxV = -Double.greatestFiniteMagnitude
        for p in loop {
            let dx = p.x - centroid.x
            let dy = p.y - centroid.y
            let u = dx * c + dy * s
            let v = -dx * s + dy * c
            minU = min(minU, u); maxU = max(maxU, u)
            minV = min(minV, v); maxV = max(maxV, v)
        }
        let rx = max((maxU - minU) * 0.5, 4.0)
        let ry = max((maxV - minV) * 0.5, 4.0)
        let uMid = (minU + maxU) * 0.5
        let vMid = (minV + maxV) * 0.5
        let boxCenter = Vec2(
            centroid.x + c * uMid - s * vMid,
            centroid.y + s * uMid + c * vMid
        )

        var errSum = 0.0
        for p in loop {
            let dx = p.x - boxCenter.x
            let dy = p.y - boxCenter.y
            let u = (dx * c + dy * s) / rx
            let v = (-dx * s + dy * c) / ry
            errSum += abs(hypot(u, v) - 1.0)
        }
        return (boxCenter, rx, ry, rot, errSum / max(count, 1.0))
    }

    private static func bestClosedPolygon(loop: [Vec2], targetSides: Int, diag: Double) -> [Vec2]? {
        let m = loop.count
        guard m >= targetSides * 2 else { return nil }

        // Rotate loop to the sharpest corner vertex first so starting mid-edge never introduces a false vertex
        let w = max(2, min(4, m / 12))
        var peakIdx = 0
        var peakDot = 2.0
        for i in 0..<m {
            let prev = loop[(i - w + m) % m]
            let cur = loop[i]
            let next = loop[(i + w) % m]
            let d0 = cur - prev
            let d1 = next - cur
            if d0.lengthSquared > 1e-4 && d1.lengthSquared > 1e-4 {
                let u0 = d0.normalized(), u1 = d1.normalized()
                let dot = u0.x * u1.x + u0.y * u1.y
                if dot < peakDot {
                    peakDot = dot
                    peakIdx = i
                }
            }
        }
        let rotated = Array(loop[peakIdx...] + loop[..<peakIdx])
        let closedPath = rotated + [rotated[0]]

        let epsFactors = [0.055, 0.075, 0.095, 0.125]
        for factor in epsFactors {
            let eps = max(5.5, diag * factor)
            var corners = simplifyCorners(closedPath, epsilon: eps)
            if corners.count >= 2 && corners.first!.distance(to: corners.last!) < max(8.0, diag * 0.08) {
                corners.removeLast()
            }
            corners = withoutStraightCorners(corners, minGap: max(9.0, diag * 0.08))
            if corners.count == targetSides {
                return corners
            }
        }
        return nil
    }

    private static func withoutStraightCorners(_ corners: [Vec2], minGap: Double) -> [Vec2] {
        var pts = corners
        var changed = true
        while changed && pts.count > 3 {
            changed = false
            for i in 0..<pts.count {
                let prev = pts[(i - 1 + pts.count) % pts.count]
                let cur = pts[i]
                let next = pts[(i + 1) % pts.count]
                if prev.distance(to: cur) < minGap {
                    pts.remove(at: i)
                    changed = true
                    break
                }
                let d0 = (cur - prev).normalized()
                let d1 = (next - cur).normalized()
                if (d0.x * d1.x + d0.y * d1.y) > 0.94 {
                    pts.remove(at: i)
                    changed = true
                    break
                }
            }
        }
        return pts
    }

    private static func normalizedMeanPolygonError(loop: [Vec2], vertices: [Vec2], diag: Double) -> Double {
        guard vertices.count >= 3, !loop.isEmpty else { return 1.0 }
        var total = 0.0
        for pt in loop {
            var best = Double.greatestFiniteMagnitude
            for i in 0..<vertices.count {
                let a = vertices[i]
                let b = vertices[(i + 1) % vertices.count]
                best = min(best, pointToSegmentDistance(pt, a, b))
            }
            total += best
        }
        return (total / Double(loop.count)) / max(diag * 0.5, 1.0)
    }

    private static func snapNearRightAngles(_ triangle: [Vec2]) -> [Vec2] {
        var tri = triangle
        guard tri.count == 3 else { return tri }
        for k in 0..<3 {
            let a = tri[(k + 2) % 3]
            let b = tri[k]
            let c = tri[(k + 1) % 3]
            let v1 = a - b
            let v2 = c - b
            let len1 = v1.length, len2 = v2.length
            if len1 > 8 && len2 > 8 {
                let cosA = (v1.x * v2.x + v1.y * v2.y) / (len1 * len2)
                if abs(cosA) < 0.34 {
                    let u1: Vec2
                    if abs(v1.x) > abs(v1.y) * 4.5 {
                        u1 = Vec2(v1.x >= 0 ? 1 : -1, 0)
                    } else if abs(v1.y) > abs(v1.x) * 4.5 {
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
        return tri
    }

    private static func recognizeArrow(pts: [Vec2], totalLen: Double) -> RecognizedShape? {
        guard pts.count >= 6, let first = pts.first, let last = pts.last else { return nil }
        // Closed loops (ellipses, circles, triangles) return near start -> reject immediately before testing arrow turnaround
        let overallBounds = RectD.bounding(points: pts)
        let overallDiag = hypot(overallBounds.width, overallBounds.height)
        guard first.distance(to: last) > max(22.0, overallDiag * 0.36) else { return nil }

        var cum = [Double](repeating: 0, count: pts.count)
        for i in 1..<pts.count {
            cum[i] = cum[i - 1] + pts[i - 1].distance(to: pts[i])
        }
        var bestIdx: Int?
        var bestScore = -1.0
        for i in 2..<(pts.count - 1) {
            let sFrac = cum[i] / max(totalLen, 1.0)
            guard sFrac >= 0.45 && sFrac <= 0.94 else { continue }
            let tip = pts[i]
            let shaftChord = first.distance(to: tip)
            let shaftPathLen = cum[i]
            let headPathLen = totalLen - shaftPathLen
            guard shaftChord >= 24.0, shaftPathLen > 1.0 else { continue }
            guard (shaftChord / shaftPathLen) >= 0.72 else { continue }
            guard headPathLen >= 8.0, headPathLen <= shaftChord * 0.65 else { continue }
            guard last.distance(to: tip) <= max(64.0, shaftChord * 0.45), last.distance(to: first) >= shaftChord * 0.42 else { continue }

            // Local tangent near tip (covers both straight shafts and curved arc shafts cleanly)
            let prevRefIdx = max(0, i - max(1, i / 4))
            let tipTan = (tip - pts[prevRefIdx]).lengthSquared > 1e-6
                ? (tip - pts[prevRefIdx]).normalized()
                : (tip - first).normalized()

            let wingVec = last - tip
            if wingVec.length >= 6.0 {
                let wingDir = wingVec.normalized()
                let dotBack = -(tipTan.x * wingDir.x + tipTan.y * wingDir.y)
                if dotBack > 0.30 && dotBack < 0.97 {
                    let score = shaftChord - abs(dotBack - 0.78) * 10.0
                    if score > bestScore {
                        bestScore = score
                        bestIdx = i
                    }
                }
            }
            var maxHeadDist = 0.0
            var reverseOk = false
            for j in (i + 1)..<pts.count {
                let dv = pts[j] - tip
                let proj = dv.x * tipTan.x + dv.y * tipTan.y
                if proj < -4.0 { reverseOk = true }
                maxHeadDist = max(maxHeadDist, dv.length)
            }
            if reverseOk && maxHeadDist >= 8.0 && maxHeadDist <= min(72.0, max(24.0, shaftChord * 0.45)) {
                let farCheck = pts.filter { $0.distance(to: first) < shaftChord * 0.25 }
                if farCheck.count < max(2, pts.count / 5) && bestIdx == nil {
                    bestIdx = i
                }
            }
        }
        guard let idx = bestIdx else { return nil }
        let tip = pts[idx]
        let chord = first.distance(to: tip)
        // Extract quadratic curve control point if shaft bends significantly away from straight chord
        var maxDev = 0.0
        var apex = (first + tip) * 0.5
        for j in 1..<idx {
            let d = pointToSegmentDistance(pts[j], first, tip)
            if d > maxDev {
                maxDev = d
                apex = pts[j]
            }
        }
        let controlPt: Vec2? = (maxDev >= max(9.0, chord * 0.06))
            ? Vec2(apex.x * 2.0 - (first.x + tip.x) * 0.5, apex.y * 2.0 - (first.y + tip.y) * 0.5)
            : nil
        return .arrow(start: first, end: tip, controlPoint: controlPt)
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
