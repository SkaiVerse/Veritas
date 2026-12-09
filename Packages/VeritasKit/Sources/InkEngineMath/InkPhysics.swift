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

    private static func cumulativeChords(_ segments: [CubicInkSegment]) -> (arcs: [Double], totalLen: Double) {
        var arcs = [Double](repeating: 0, count: segments.count + 1)
        for i in 0..<segments.count {
            arcs[i + 1] = arcs[i] + max(segments[i].p0.distance(to: segments[i].p1), 0.001)
        }
        return (arcs, arcs.last ?? 0.0)
    }

    /// Maps lift-off speed + `endTaperSpeedGain` to Fountain/Calligraphy end taper floor (0.85 slow -> 0.65 fast, down to 0.35 at high gain).
    public static func fountainEndTaperFloor(liftOffSpeed: Double, preset: InkCalibrationPreset) -> Double {
        let speedNorm = min(max(liftOffSpeed / max(preset.velocityReferenceCeiling, 50.0), 0.0), 1.0)
        return min(max(0.85 - 0.20 * max(preset.endTaperSpeedGain, 0.0) * speedNorm, 0.35), 0.90)
    }

    /// Clamps widths over the first ~0.5x stroke width monotonically non-decreasing so slow initial samples never create a wide start bubble.
    public static func applyStartMonotonicClamp(
        to segments: inout [CubicInkSegment],
        tool: InkToolKind,
        baseWidth: Double
    ) {
        guard tool == .fountain || tool == .calligraphy else { return }
        guard !segments.isEmpty else { return }

        let (cumulative, totalLen) = cumulativeChords(segments)
        guard totalLen > 1.0 else { return }

        let span = max(0.5 * baseWidth, 4.0)
        let targetArc = min(span, totalLen * 0.90)
        var boundaryVertex = segments.count
        for v in 1...segments.count {
            if cumulative[v] >= targetArc {
                boundaryVertex = v
                break
            }
        }
        guard boundaryVertex >= 1 else { return }

        var runningMin = segments[boundaryVertex - 1].width1
        for k in stride(from: boundaryVertex - 1, through: 0, by: -1) {
            runningMin = min(runningMin, segments[k].width0)
            segments[k].width0 = runningMin
            if k < boundaryVertex - 1 {
                segments[k].width1 = segments[k + 1].width0
            }
        }
    }

    /// Clamps widths over the final ~1.0x stroke width (or ~70ms tail) monotonically non-increasing so deceleration at lift-off never creates a wide end bubble.
    public static func applyEndMonotonicClamp(
        to segments: inout [CubicInkSegment],
        tool: InkToolKind,
        baseWidth: Double,
        minSpanOverride: Double? = nil
    ) {
        guard tool == .fountain || tool == .calligraphy else { return }
        guard !segments.isEmpty else { return }

        let (cumulative, totalLen) = cumulativeChords(segments)
        guard totalLen > 1.0 else { return }

        let baseSpan = max(1.15 * baseWidth, 4.0)
        let timeSpan = minSpanOverride ?? 0.0
        let targetSpan = min(max(baseSpan, min(timeSpan, max(baseSpan, 2.5 * baseWidth))), totalLen * 0.65)
        let cutoffArc = totalLen - targetSpan

        var boundaryVertex = 0
        for v in stride(from: segments.count - 1, through: 0, by: -1) {
            if cumulative[v] <= cutoffArc {
                boundaryVertex = v
                break
            }
        }
        guard boundaryVertex < segments.count else { return }

        var runningMin = segments[boundaryVertex].width0
        for k in boundaryVertex..<segments.count {
            runningMin = min(runningMin, segments[k].width1)
            if k > boundaryVertex {
                segments[k].width0 = segments[k - 1].width1
            }
            segments[k].width1 = runningMin
        }
    }

    /// Computes clean lift-off / entry taper profile so start and end flow smoothly into circular caps at every stabilization level.
    public static func applyTaper(
        to segments: inout [CubicInkSegment],
        tool: InkToolKind,
        startTaperLength: Double,
        endTaperLength: Double,
        applyStart: Bool = true,
        applyEnd: Bool = true,
        startFloorOverride: Double? = nil,
        endFloorOverride: Double? = nil
    ) {
        guard tool == .fountain || tool == .calligraphy || tool == .pen else { return }
        guard !segments.isEmpty else { return }

        let (cumulative, totalLen) = cumulativeChords(segments)
        guard totalLen > 1.0 else { return }

        // Width-relative smooth cosine taper for Ballpoint (.pen: 0.85/0.75) and Fountain/Calligraphy (0.82/0.85..0.65)
        let defaultPreset = InkCalibrationPreset.notabilityDefault
        let startFloor: Double = startFloorOverride ?? (
            tool == .pen ? defaultPreset.ballpointStartTaperFloor : defaultPreset.fountainStartTaperFloor
        )
        let endFloor: Double = endFloorOverride ?? (
            tool == .pen ? defaultPreset.ballpointEndTaperFloor : 0.75
        )
        let refW0 = max(segments.first?.width0 ?? 1.0, 1.0)
        let refW1 = max(segments.last?.width1 ?? 1.0, 1.0)
        let rawStart = max(0.0, startTaperLength) * refW0
        let rawEnd = max(0.0, endTaperLength) * refW1
        let capSum = rawStart + rawEnd
        let scale = (capSum > totalLen * 0.85 && capSum > 1e-6) ? ((totalLen * 0.85) / capSum) : 1.0
        let effStartLen = rawStart * scale
        let effEndLen = rawEnd * scale

        let minLenThreshold = 2.0
        for i in 0..<segments.count {
            let dStart0 = cumulative[i]
            let dStart1 = cumulative[i + 1]
            let dEnd0 = totalLen - dStart0
            let dEnd1 = totalLen - dStart1

            let sFactor0: Double
            let sFactor1: Double
            if applyStart, effStartLen > 0, totalLen > minLenThreshold {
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
            if applyEnd, effEndLen > 0, totalLen > minLenThreshold {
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

    /// Computes width multiplier statistics (min, median, mean, max, startTip, endTip relative to baseWidth) across a stroke for telemetry.
    public static func widthMultiplierStats(
        for stroke: InkStroke
    ) -> (min: Double, median: Double, mean: Double, max: Double, startTip: Double, endTip: Double) {
        let denom = max(stroke.baseWidth, 0.1)
        guard !stroke.segments.isEmpty else { return (1.0, 1.0, 1.0, 1.0, 1.0, 1.0) }
        var values: [Double] = []
        values.reserveCapacity(stroke.segments.count * 2)
        var minW = Double.infinity
        var maxW = 0.0
        var sumW = 0.0
        for seg in stroke.segments {
            for w in [seg.width0, seg.width1] {
                let m = w / denom
                values.append(m)
                if m < minW { minW = m }
                if m > maxW { maxW = m }
                sumW += m
            }
        }
        values.sort()
        let medianW = values.isEmpty ? 1.0 : values[values.count / 2]
        let meanW = values.isEmpty ? 1.0 : (sumW / Double(values.count))
        let startTip = (stroke.segments.first?.width0 ?? denom) / denom
        let endTip = (stroke.segments.last?.width1 ?? denom) / denom
        return (
            minW.isFinite ? minW : 1.0,
            medianW,
            meanW,
            maxW > 0 ? maxW : 1.0,
            startTip,
            endTip
        )
    }
}

// MARK: - Stroke Wobble & Smoothness Diagnostics

public struct StrokeWobbleStats: Sendable {
    public let rawWobbleMax: Double
    public let rawWobbleRMS: Double
    public let finalWobbleMax: Double
    public let finalWobbleRMS: Double
    public let maxCurvatureRestore: Double
    public let cornerAnchorCount: Int

    public init(
        rawWobbleMax: Double = 0,
        rawWobbleRMS: Double = 0,
        finalWobbleMax: Double = 0,
        finalWobbleRMS: Double = 0,
        maxCurvatureRestore: Double = 0,
        cornerAnchorCount: Int = 0
    ) {
        self.rawWobbleMax = rawWobbleMax
        self.rawWobbleRMS = rawWobbleRMS
        self.finalWobbleMax = finalWobbleMax
        self.finalWobbleRMS = finalWobbleRMS
        self.maxCurvatureRestore = maxCurvatureRestore
        self.cornerAnchorCount = cornerAnchorCount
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
    private var committedSamples: [StrokeInputSample] = []   // Filtered fixed-step (~1.25pt) resampled knots
    private var committedRawPositions: [Vec2] = []           // Corresponding raw stylus positions (for sharp-corner apexes & wobble telemetry)
    private var committedWidths: [Double] = []
    private var committedRawSpeeds: [Double] = []
    private var earlyRawSamples: [StrokeInputSample] = []
    private var recentRawSamples: [StrokeInputSample] = []
    private var lastRawSample: StrokeInputSample?
    private var latchedAnchors: Set<Int> = [0]
    private var predictedSamples: [StrokeInputSample] = []
    private var lastFilteredSample: (sample: StrokeInputSample, width: Double)?

    private let resampleStep: Double = 1.25
    private var smoothingHalfWidth: Double {
        let sNorm = min(max(preset.stabilizationStrength, 0.0), 1.0)
        return 6.5 + sNorm * 21.5 // 6.5pt at 0% -> 28.0pt at 100%
    }

    /// Freeze delay >= Taubin half-width + margin so finalized segments converge cleanly before locking.
    private var dynamicLookahead: Int {
        let sNorm = min(max(preset.stabilizationStrength, 0.0), 1.0)
        if sNorm <= 0.02 { return 6 }
        let requiredArc = max(smoothingHalfWidth + resampleStep, 16.0) + 2.0 * resampleStep
        return max(6, Int(ceil(requiredArc / resampleStep)))
    }
    public var currentLookaheadCount: Int { dynamicLookahead }

    private var frozenVertexCount: Int = 0
    private var fairedSamples: [StrokeInputSample] = []
    private var finalizedSegments: [CubicInkSegment] = []
    private var speculativeSegments: [CubicInkSegment] = []
    private var predictedSegments: [CubicInkSegment] = []
    private var pendingTip: (sample: StrokeInputSample, width: Double, rawSpeed: Double, rawPos: Vec2)?
    private var startSpeedResolved: Bool = false
    private var lastMaxCurvatureRestore: Double = 0.0
    private var lastCornerAnchorCount: Int = 0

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

    private func appendResampledKnot(
        sample: StrokeInputSample,
        rawPosition: Vec2,
        width: Double,
        rawSpeed: Double,
        forceAnchor: Bool
    ) {
        guard let prev = committedSamples.last,
              let prevRawPos = committedRawPositions.last,
              let prevW = committedWidths.last,
              let prevRaw = committedRawSpeeds.last else {
            committedSamples.append(sample)
            committedRawPositions.append(rawPosition)
            committedWidths.append(width)
            committedRawSpeeds.append(rawSpeed)
            latchedAnchors.insert(0)
            return
        }
        let d = prev.position.distance(to: sample.position)
        if d < 0.25 && !forceAnchor { return }

        if d > resampleStep * 1.15 {
            let steps = max(1, Int(floor(d / resampleStep)))
            var daz = sample.azimuth - prev.azimuth
            if daz > .pi { daz -= 2.0 * .pi }
            if daz < -.pi { daz += 2.0 * .pi }
            for k in 1..<steps {
                let u = (Double(k) * resampleStep) / d
                guard u < 0.92 else { continue }
                let interp = StrokeInputSample(
                    position: Vec2(
                        prev.position.x + (sample.position.x - prev.position.x) * u,
                        prev.position.y + (sample.position.y - prev.position.y) * u
                    ),
                    timestamp: prev.timestamp + (sample.timestamp - prev.timestamp) * u,
                    force: prev.force + (sample.force - prev.force) * u,
                    altitude: prev.altitude + (sample.altitude - prev.altitude) * u,
                    azimuth: prev.azimuth + daz * u,
                    isPredicted: sample.isPredicted,
                    estimationIndex: sample.estimationIndex
                )
                let irawPos = Vec2(
                    prevRawPos.x + (rawPosition.x - prevRawPos.x) * u,
                    prevRawPos.y + (rawPosition.y - prevRawPos.y) * u
                )
                let iw = prevW + (width - prevW) * u
                let ir = prevRaw + (rawSpeed - prevRaw) * u
                committedSamples.append(interp)
                committedRawPositions.append(irawPos)
                committedWidths.append(iw)
                committedRawSpeeds.append(ir)
            }
        }
        committedSamples.append(sample)
        committedRawPositions.append(rawPosition)
        committedWidths.append(width)
        committedRawSpeeds.append(rawSpeed)
        if forceAnchor {
            latchedAnchors.insert(committedSamples.count - 1)
        }
    }

    private func backfillEarlyWidths() {
        let count = committedSamples.count
        guard count >= 2 || (count == 1 && pendingTip != nil) else { return }

        // Estimate early stroke speed from raw touch positions so One-Euro startup damping never inflates start width
        let earlySpeed: Double
        if earlyRawSamples.count >= 2 {
            var totalDist = 0.0
            for i in 1..<earlyRawSamples.count {
                totalDist += earlyRawSamples[i - 1].position.distance(to: earlyRawSamples[i].position)
            }
            let elapsed = max(earlyRawSamples.last!.timestamp - earlyRawSamples[0].timestamp, 0.004)
            earlySpeed = min(totalDist / elapsed, 1200.0)
        } else {
            var totalDist = 0.0
            for i in 1..<count {
                totalDist += committedSamples[i - 1].position.distance(to: committedSamples[i].position)
            }
            if let tip = pendingTip, let last = committedSamples.last {
                totalDist += last.position.distance(to: tip.sample.position)
            }
            let endTime = pendingTip?.sample.timestamp ?? committedSamples.last!.timestamp
            let elapsed = max(endTime - committedSamples[0].timestamp, 0.004)
            earlySpeed = min(totalDist / elapsed, 1200.0)
        }

        velocitySmoother.reset()
        for i in 0..<count {
            let s = committedSamples[i]
            let angle: Double
            if i + 1 < count {
                let d = committedSamples[i + 1].position - s.position
                angle = d.lengthSquared > 1e-8 ? atan2(d.y, d.x) : nibAngle
            } else if i > 0 {
                let d = s.position - committedSamples[i - 1].position
                angle = d.lengthSquared > 1e-8 ? atan2(d.y, d.x) : nibAngle
            } else if let tip = pendingTip {
                let d = tip.sample.position - s.position
                angle = d.lengthSquared > 1e-8 ? atan2(d.y, d.x) : nibAngle
            } else {
                angle = nibAngle
            }

            let speed = (i == 0 || i >= committedRawSpeeds.count)
                ? earlySpeed
                : (0.45 * earlySpeed + 0.55 * committedRawSpeeds[i])

            let rawW = InkWidthPhysics.computeWidth(
                tool: tool,
                baseWidth: baseWidth,
                velocity: speed,
                force: s.force,
                altitude: s.altitude,
                azimuth: s.azimuth,
                tangentAngle: angle,
                nibAngle: nibAngle,
                preset: preset
            )
            committedWidths[i] = tool == .fountain ? velocitySmoother.smooth(multiplier: rawW) : rawW
        }

        if let tip = pendingTip, let lastSample = committedSamples.last {
            let d = tip.sample.position - lastSample.position
            let angle = d.lengthSquared > 1e-8 ? atan2(d.y, d.x) : nibAngle
            let rawTipW = InkWidthPhysics.computeWidth(
                tool: tool,
                baseWidth: baseWidth,
                velocity: 0.45 * earlySpeed + 0.55 * tip.rawSpeed,
                force: tip.sample.force,
                altitude: tip.sample.altitude,
                azimuth: tip.sample.azimuth,
                tangentAngle: angle,
                nibAngle: nibAngle,
                preset: preset
            )
            let smoothedTipW = tool == .fountain ? velocitySmoother.smooth(multiplier: rawTipW) : rawTipW
            pendingTip = (tip.sample, smoothedTipW, tip.rawSpeed, tip.rawPos)
            lastFilteredSample = (tip.sample, smoothedTipW)
        } else if let lastSample = committedSamples.last, let lastW = committedWidths.last {
            lastFilteredSample = (lastSample, lastW)
        }
    }

    public func appendCoalesced(_ samples: [StrokeInputSample]) {
        pointFilter.updateParameters(
            minCutoff: preset.oneEuroMinCutoff,
            beta: preset.oneEuroBeta,
            dCutoff: preset.oneEuroDerivativeCutoff
        )

        for raw in samples {
            let filtered = pointFilter.filter(sample: raw, stabilizationStrength: preset.stabilizationStrength)

            guard let prevFiltered = lastFilteredSample else {
                // Keep provisional touch-down width outside velocitySmoother; early knots backfill once motion arrives (a 1-tap dot retains baseWidth).
                let provisionalW = InkWidthPhysics.computeWidth(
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
                lastFilteredSample = (filtered, provisionalW)
                lastRawSample = raw
                earlyRawSamples = [raw]
                recentRawSamples = [raw]
                appendResampledKnot(sample: filtered, rawPosition: raw.position, width: provisionalW, rawSpeed: 0.0, forceAnchor: true)
                pendingTip = nil
                startSpeedResolved = false
                continue
            }

            let rawPrev = lastRawSample ?? prevFiltered.sample
            let rawDist = raw.position.distance(to: rawPrev.position)
            let rawDt = max(raw.timestamp - rawPrev.timestamp, 0.002)
            let tipRef = pendingTip?.sample ?? prevFiltered.sample
            let stepDist = filtered.position.distance(to: tipRef.position)
            let dt = max(filtered.timestamp - tipRef.timestamp, 0.002)
            if max(stepDist, rawDist) < 0.15 && max(dt, rawDt) < 0.012 {
                continue
            }

            lastRawSample = raw
            if !startSpeedResolved {
                earlyRawSamples.append(raw)
            }
            recentRawSamples.append(raw)
            if recentRawSamples.count > 40 {
                recentRawSamples.removeFirst(recentRawSamples.count - 40)
            }

            // Compute stylus speed from raw touch coordinates so One-Euro startup filtering does not create slow-start/flick width inflation
            let speed = min(rawDist / rawDt, 1200.0)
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
            let w = (!startSpeedResolved || tool != .fountain) ? rawWidth : velocitySmoother.smooth(multiplier: rawWidth)

            // Preserve crisp acute corners at staged tip (stiff reversal < -0.25) without false-latching cursive loops
            var isSharpCorner = false
            if committedSamples.count >= 2, let staged = pendingTip {
                let d0 = staged.sample.position - committedSamples[committedSamples.count - 2].position
                let d1 = filtered.position - staged.sample.position
                if d0.lengthSquared > 0.25 && d1.lengthSquared > 0.25 {
                    let u0 = d0.normalized()
                    let u1 = d1.normalized()
                    if (u0.x * u1.x + u0.y * u1.y) < -0.25 {
                        isSharpCorner = true
                    }
                }
            }

            let anchorDist = committedSamples.last.map { filtered.position.distance(to: $0.position) } ?? 0
            if isSharpCorner, let staged = pendingTip,
               let anchorPos = committedSamples.last?.position,
               staged.sample.position.distance(to: anchorPos) >= 0.45 {
                appendResampledKnot(sample: staged.sample, rawPosition: staged.rawPos, width: staged.width, rawSpeed: staged.rawSpeed, forceAnchor: false)
                lastFilteredSample = (staged.sample, staged.width)
                pendingTip = (filtered, w, speed, raw.position)
            } else if anchorDist >= resampleStep {
                appendResampledKnot(sample: filtered, rawPosition: raw.position, width: w, rawSpeed: speed, forceAnchor: false)
                lastFilteredSample = (filtered, w)
                pendingTip = nil
            } else {
                pendingTip = (filtered, w, speed, raw.position)
            }

            if !startSpeedResolved {
                backfillEarlyWidths()
                let endT = earlyRawSamples.last?.timestamp ?? filtered.timestamp
                let elapsed = endT - (earlyRawSamples.first?.timestamp ?? committedSamples[0].timestamp)
                if (committedSamples.count >= 3 && elapsed >= 0.020) || (committedSamples.count >= 2 && elapsed >= 0.025) {
                    startSpeedResolved = true
                }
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
        if !result.isEmpty {
            InkWidthPhysics.applyStartMonotonicClamp(to: &result, tool: tool, baseWidth: baseWidth)
            // Mirror start taper live so stroke starts never shift width on lift-off
            InkWidthPhysics.applyTaper(
                to: &result,
                tool: tool,
                startTaperLength: preset.taperStartLength,
                endTaperLength: preset.taperEndLength,
                applyStart: true,
                applyEnd: false,
                startFloorOverride: tool == .pen ? preset.ballpointStartTaperFloor : preset.fountainStartTaperFloor
            )
        }
        return result
    }

    public func currentPredictedSegments() -> [CubicInkSegment] {
        predictedSegments
    }

    private func measureEndWindow(seconds: Double, preferRaw: Bool) -> (arc: Double, speed: Double) {
        let source = (preferRaw && recentRawSamples.count >= 2) ? recentRawSamples : committedSamples
        let count = source.count
        guard count >= 2 else { return (0.0, 0.0) }
        let endTime = source[count - 1].timestamp
        var dist = 0.0
        var startIdx = count - 1
        for i in stride(from: count - 1, through: 1, by: -1) {
            dist += source[i - 1].position.distance(to: source[i].position)
            startIdx = i - 1
            if (endTime - source[startIdx].timestamp) >= seconds {
                break
            }
        }
        let dt = max(endTime - source[startIdx].timestamp, 1.0 / 240.0)
        return (dist, min(dist / dt, 1200.0))
    }

    public func finalizeStroke() -> InkStroke {
        predictedSamples.removeAll()
        predictedSegments.removeAll()

        if let staged = pendingTip, let prev = committedSamples.last {
            if staged.sample.position.distance(to: prev.position) >= 0.35 {
                appendResampledKnot(sample: staged.sample, rawPosition: staged.rawPos, width: staged.width, rawSpeed: staged.rawSpeed, forceAnchor: false)
            }
            pendingTip = nil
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
            if committedSamples.count >= 2 && !startSpeedResolved {
                backfillEarlyWidths()
                startSpeedResolved = true
            }
            rebuildTrailingCurves(finalizing: true)
            let anchors = detectAnchorsOnUnsmoothed().anchors
            all = finalizedSegments
            if committedSamples.count >= 2 && finalizedSegments.count < (committedSamples.count - 1) {
                all.reserveCapacity(committedSamples.count - 1)
                for i in finalizedSegments.count..<(committedSamples.count - 1) {
                    all.append(fitCatmullRomSegment(samples: fairedSamples, widths: committedWidths, anchors: anchors, index: i))
                }
            }
            let endClampArc = measureEndWindow(seconds: 0.085, preferRaw: false).arc
            let liftSpeed = measureEndWindow(seconds: 0.018, preferRaw: true).speed
            let fountainEndFloor = InkWidthPhysics.fountainEndTaperFloor(liftOffSpeed: liftSpeed, preset: preset)
            InkWidthPhysics.applyStartMonotonicClamp(to: &all, tool: tool, baseWidth: baseWidth)
            InkWidthPhysics.applyEndMonotonicClamp(
                to: &all,
                tool: tool,
                baseWidth: baseWidth,
                minSpanOverride: endClampArc
            )
            InkWidthPhysics.applyTaper(
                to: &all,
                tool: tool,
                startTaperLength: preset.taperStartLength,
                endTaperLength: preset.taperEndLength,
                startFloorOverride: tool == .pen ? preset.ballpointStartTaperFloor : preset.fountainStartTaperFloor,
                endFloorOverride: tool == .pen ? preset.ballpointEndTaperFloor : fountainEndFloor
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

    private func detectAnchorsOnUnsmoothed() -> (anchors: Set<Int>, sortedAnchors: [Int], arc: [Double]) {
        let n = committedSamples.count
        var arc = [Double](repeating: 0, count: n)
        var rawArc = [Double](repeating: 0, count: n)
        for i in 1..<n {
            arc[i] = arc[i - 1] + committedSamples[i - 1].position.distance(to: committedSamples[i].position)
            let pPrev = i - 1 < committedRawPositions.count ? committedRawPositions[i - 1] : committedSamples[i - 1].position
            let pCur = i < committedRawPositions.count ? committedRawPositions[i] : committedSamples[i].position
            rawArc[i] = rawArc[i - 1] + pPrev.distance(to: pCur)
        }
        var anchors = Set<Int>(latchedAnchors.filter { $0 < n })
        anchors.insert(0)
        if n > 0 { anchors.insert(n - 1) }

        guard n >= 10 else {
            lastCornerAnchorCount = max(0, anchors.count - 2)
            return (anchors, anchors.sorted(), arc)
        }

        // Baseline stroke speed (median per-knot speed) + larger chord & tighter reversal angle + pen slow-down gate
        var knotSpeeds: [Double] = []
        knotSpeeds.reserveCapacity(n - 1)
        for i in 1..<n {
            let dt = max(committedSamples[i].timestamp - committedSamples[i - 1].timestamp, 1.0 / 240.0)
            let ds = rawArc[i] - rawArc[i - 1]
            if ds > 0.05 { knotSpeeds.append(ds / dt) }
        }
        knotSpeeds.sort()
        let refSpeed = knotSpeeds.isEmpty ? 100.0 : knotSpeeds[knotSpeeds.count / 2]

        let chordWindow = 8.5      // Larger chord window ignores cursive loop curvature
        let innerWindow = 3.0      // Verifies turn concentrates at vertex rather than sweeping round arch
        let outerDotCutoff = -0.22 // Sharper than ~102.7 deg
        let innerDotCutoff = -0.05 // Concentrates > 93 deg inside vertex neighborhood
        let slowdownCutoff = 0.88  // Requires pen deceleration near vertex

        var outerDots = [Double](repeating: 1.0, count: n)
        var innerDots = [Double](repeating: 1.0, count: n)
        var slowRatios = [Double](repeating: 1.0, count: n)
        let startScan = max(1, frozenVertexCount)

        for i in startScan..<(n - 1) {
            let pMid = i < committedRawPositions.count ? committedRawPositions[i] : committedSamples[i].position
            var l = i
            while l > 0 && (rawArc[i] - rawArc[l]) < chordWindow { l -= 1 }
            var r = i
            while r < n - 1 && (rawArc[r] - rawArc[i]) < chordWindow { r += 1 }
            if l < i && i < r {
                let pL = l < committedRawPositions.count ? committedRawPositions[l] : committedSamples[l].position
                let pR = r < committedRawPositions.count ? committedRawPositions[r] : committedSamples[r].position
                let v0 = pMid - pL
                let v1 = pR - pMid
                if v0.lengthSquared >= 12.25 && v1.lengthSquared >= 12.25 {
                    let u0 = v0.normalized()
                    let u1 = v1.normalized()
                    outerDots[i] = u0.x * u1.x + u0.y * u1.y
                }
                let il0 = max(0, i - 2)
                let ir0 = min(n - 1, i + 2)
                let dtLoc = max(committedSamples[ir0].timestamp - committedSamples[il0].timestamp, 1e-4)
                let vFilt = (arc[ir0] - arc[il0]) / dtLoc
                let vRaw = (rawArc[ir0] - rawArc[il0]) / dtLoc
                slowRatios[i] = min(vFilt, vRaw) / max(refSpeed, 10.0)
            }

            var li = i
            while li > 0 && (rawArc[i] - rawArc[li]) < innerWindow { li -= 1 }
            var ri = i
            while ri < n - 1 && (rawArc[ri] - rawArc[i]) < innerWindow { ri += 1 }
            if li < i && i < ri {
                let pLi = li < committedRawPositions.count ? committedRawPositions[li] : committedSamples[li].position
                let pRi = ri < committedRawPositions.count ? committedRawPositions[ri] : committedSamples[ri].position
                let iv0 = pMid - pLi
                let iv1 = pRi - pMid
                if iv0.lengthSquared >= 2.25 && iv1.lengthSquared >= 2.25 {
                    let iu0 = iv0.normalized()
                    let iu1 = iv1.normalized()
                    innerDots[i] = iu0.x * iu1.x + iu0.y * iu1.y
                }
            }
        }

        let latchMargin = max(10, dynamicLookahead / 2)
        for i in startScan..<(n - 1) {
            let sLo = max(1, i - 4)
            let sHi = min(n - 2, i + 4)
            var localMinSlow = slowRatios[i]
            for k in sLo...sHi { localMinSlow = min(localMinSlow, slowRatios[k]) }

            if outerDots[i] < outerDotCutoff && innerDots[i] < innerDotCutoff && localMinSlow <= slowdownCutoff {
                var isMin = true
                let jLo = max(1, i - 10)
                let jHi = min(n - 2, i + 10)
                if jLo <= jHi {
                    for j in jLo...jHi where j != i && abs(rawArc[j] - rawArc[i]) <= chordWindow {
                        if outerDots[j] < outerDots[i] || (outerDots[j] == outerDots[i] && j < i) {
                            isMin = false
                            break
                        }
                    }
                }
                if isMin {
                    anchors.insert(i)
                    if i < n - latchMargin {
                        latchedAnchors.insert(i)
                    }
                }
            }
        }
        lastCornerAnchorCount = max(0, anchors.count - 2)
        return (anchors, anchors.sorted(), arc)
    }

    private static func smoothPositionsHann(
        _ positions: [Vec2],
        arc: [Double],
        lo: Int,
        hi: Int,
        sigmas: [Double]
    ) -> [Vec2] {
        var out = positions
        guard hi - lo >= 2 else { return out }
        for i in (lo + 1)..<hi {
            let sigma = max(sigmas[i], 0.5)
            let sCenter = arc[i]
            var sum = Vec2.zero
            var wSum = 0.0

            let jLo = max(lo, i - 96)
            let jHi = min(hi, i + 96)
            for j in jLo...jHi {
                let d = abs(arc[j] - sCenter)
                if d >= sigma { continue }
                let w = 0.5 * (1.0 + cos(Double.pi * d / sigma))
                sum = sum + positions[j] * w
                wSum += w
            }
            if (arc[i] - arc[lo]) < sigma {
                for j in (lo + 1)...hi {
                    let dv = (arc[i] - arc[lo]) + (arc[j] - arc[lo])
                    if dv >= sigma { break }
                    let w = 0.5 * (1.0 + cos(Double.pi * dv / sigma))
                    sum = sum + (positions[lo] * 2.0 - positions[j]) * w
                    wSum += w
                }
            }
            if (arc[hi] - arc[i]) < sigma {
                for j in stride(from: hi - 1, through: lo, by: -1) {
                    let dv = (arc[hi] - arc[i]) + (arc[hi] - arc[j])
                    if dv >= sigma { break }
                    let w = 0.5 * (1.0 + cos(Double.pi * dv / sigma))
                    sum = sum + (positions[hi] * 2.0 - positions[j]) * w
                    wSum += w
                }
            }
            if wSum > 1e-6 {
                out[i] = sum * (1.0 / wSum)
            }
        }
        return out
    }

    private static func smoothScalarHann(
        _ values: [Double],
        arc: [Double],
        lo: Int,
        hi: Int,
        sigma: Double
    ) -> [Double] {
        var out = values
        guard hi >= lo else { return out }
        for i in lo...hi {
            let sCenter = arc[i]
            var acc = 0.0
            var ws = 0.0
            for j in max(lo, i - 48)...min(hi, i + 48) {
                let d = abs(arc[j] - sCenter)
                if d >= sigma { continue }
                let w = 0.5 * (1.0 + cos(Double.pi * d / sigma))
                acc += values[j] * w
                ws += w
            }
            if ws > 1e-9 { out[i] = acc / ws }
        }
        return out
    }

    private static func computeArcTable(_ positions: [Vec2]) -> [Double] {
        var arcs = [Double](repeating: 0, count: positions.count)
        guard positions.count >= 2 else { return arcs }
        for i in 1..<positions.count {
            arcs[i] = arcs[i - 1] + positions[i - 1].distance(to: positions[i])
        }
        return arcs
    }

    /// Pre-smoothed 16pt macro curvature cap + non-shrinking Taubin λ|μ fairing + One-Euro lag curvature restoration.
    private func applyArcLengthFairingFromUnsmoothed(
        strength: Double,
        sortedAnchors: [Int],
        arc: [Double],
        frozenPrefixCount: Int
    ) -> [StrokeInputSample] {
        let n = committedSamples.count
        guard n >= 4 else { return committedSamples }

        let sNorm = min(max(strength, 0.0), 1.0)
        let targetSigma = smoothingHalfWidth
        var result = committedSamples
        for i in 0..<min(frozenPrefixCount, min(fairedSamples.count, n)) {
            result[i] = fairedSamples[i]
        }

        // Base positions copy where unlocked sharp interior corner anchors snap cleanly to their raw turn apex
        var basePositions = committedSamples.map(\.position)
        for idx in sortedAnchors where idx >= frozenPrefixCount && idx > 0 && idx < n - 1 {
            let loC = max(0, idx - 16)
            let hiC = min(n - 1, idx + 12)
            let pA = loC < committedRawPositions.count ? committedRawPositions[loC] : basePositions[loC]
            let pB = hiC < committedRawPositions.count ? committedRawPositions[hiC] : basePositions[hiC]
            let ab = pB - pA
            let abLen = ab.length
            if abLen > 2.0 {
                let loS = max(0, idx - 14)
                let hiS = min(n - 1, idx + 6)
                var bestPos = idx < committedRawPositions.count ? committedRawPositions[idx] : basePositions[idx]
                var bestPerp = -1.0
                for k in loS...hiS {
                    let pK = k < committedRawPositions.count ? committedRawPositions[k] : basePositions[k]
                    let d = pK - pA
                    let perp = abs(d.x * ab.y - d.y * ab.x) / abLen
                    if perp > bestPerp {
                        bestPerp = perp
                        bestPos = pK
                    }
                }
                basePositions[idx] = bestPos
                result[idx].position = bestPos
            }
        }

        let taubinLambda = 0.80
        let taubinMu = -0.82
        let taubinPasses = sNorm > 0.25 ? 3 : 2
        let macroHalf = 16.0          // 12–20pt window for tremor-immune curvature estimate
        let preBlurSigma = 12.0       // Pre-smoothed path for curvature estimation
        let baseCut = max(1.5, preset.effectiveOneEuroMinCutoff)
        var maxRestorePt = frozenPrefixCount == 0 ? 0.0 : lastMaxCurvatureRestore

        for segIdx in 0..<(sortedAnchors.count - 1) {
            let a0 = sortedAnchors[segIdx]
            let a1 = sortedAnchors[segIdx + 1]
            if a1 - a0 < 3 { continue }
            let loopStart = max(a0 + 1, frozenPrefixCount)
            if loopStart >= a1 { continue }

            // Bounded active window guarantees O(1) per-frame smoothing cost even on very long strokes
            let spanLo = max(a0, loopStart - 72)

            // 1. Estimate curvature on a pre-smoothed copy of the path over a 16pt (12-20pt) window
            let prePositions = Self.smoothPositionsHann(
                basePositions,
                arc: arc,
                lo: spanLo,
                hi: a1,
                sigmas: [Double](repeating: preBlurSigma, count: n)
            )
            let preArc = Self.computeArcTable(prePositions)
            var sigmas = [Double](repeating: targetSigma, count: n)
            for i in spanLo...a1 {
                var l = i
                while l > spanLo && (preArc[i] - preArc[l]) < macroHalf { l -= 1 }
                var r = i
                while r < a1 && (preArc[r] - preArc[i]) < macroHalf { r += 1 }
                if l < i && i < r {
                    let dl = prePositions[i].distance(to: prePositions[l])
                    let dr = prePositions[r].distance(to: prePositions[i])
                    if dl > 1.0 && dr > 1.0 {
                        let u0 = (prePositions[i] - prePositions[l]).normalized()
                        let u1 = (prePositions[r] - prePositions[i]).normalized()
                        let ang = acos(min(max(u0.x * u1.x + u0.y * u1.y, -1.0), 1.0))
                        let rEst = max(0.5 * (dl + dr), 1.0) / max(ang, 1e-4)
                        let cap = max(7.0, 0.90 * rEst)
                        sigmas[i] = min(targetSigma, cap)
                    }
                }
            }
            sigmas = Self.smoothScalarHann(sigmas, arc: arc, lo: spanLo, hi: a1, sigma: 7.0)

            // 2. Non-shrinking Taubin λ|μ smoothing passes along arc-length Hann stencils
            var cur = basePositions
            for _ in 0..<taubinPasses {
                let avg1 = Self.smoothPositionsHann(cur, arc: arc, lo: spanLo, hi: a1, sigmas: sigmas)
                for i in (spanLo + 1)..<a1 {
                    cur[i] = cur[i] + (avg1[i] - cur[i]) * taubinLambda
                }
                let avg2 = Self.smoothPositionsHann(cur, arc: arc, lo: spanLo, hi: a1, sigmas: sigmas)
                for i in (spanLo + 1)..<a1 {
                    cur[i] = cur[i] + (avg2[i] - cur[i]) * taubinMu
                }
            }

            // 3. Curvature-restoring pass compensating causal One-Euro centripetal shrinkage on curved arcs
            let curArc = Self.computeArcTable(cur)
            let restoreHalf = 12.0
            for i in loopStart..<a1 {
                let maxAvail = min(curArc[i] - curArc[spanLo], curArc[a1] - curArc[i])
                let effHalf = min(restoreHalf, maxAvail)
                if effHalf >= 4.0 {
                    var l = i
                    while l > spanLo && (curArc[i] - curArc[l]) < effHalf { l -= 1 }
                    var r = i
                    while r < a1 && (curArc[r] - curArc[i]) < effHalf { r += 1 }
                    if l < i && i < r {
                        let d0 = cur[i] - cur[l]
                        let d1 = cur[r] - cur[i]
                        let ds0 = d0.length
                        let ds1 = d1.length
                        if ds0 > 2.0 && ds1 > 2.0 {
                            let u0 = d0 * (1.0 / ds0)
                            let u1 = d1 * (1.0 / ds1)
                            let nOut = u0 - u1
                            let nLen = nOut.length
                            let ang = acos(min(max(u0.x * u1.x + u0.y * u1.y, -1.0), 1.0))
                            let rCur = max(0.5 * (ds0 + ds1), 1.0) / max(ang, 1e-5)

                            let loS = max(spanLo, i - 10)
                            let hiS = min(a1, i + 10)
                            let dtV = max(committedSamples[hiS].timestamp - committedSamples[loS].timestamp, 1e-4)
                            let speed = (curArc[hiS] - curArc[loS]) / dtV
                            let fcEff = baseCut + preset.oneEuroBeta * speed
                            let tau = 1.0 / (2.0 * Double.pi * max(fcEff, 1.5))
                            let lag = speed * tau

                            let rawBoost = min(sqrt(rCur * rCur + lag * lag) - rCur, 4.5)
                            let endFade = min(1.0, maxAvail / 8.0)
                            let boost = rawBoost * endFade
                            if nLen > 1e-6 && boost > 0.0 {
                                maxRestorePt = max(maxRestorePt, boost)
                                result[i].position = cur[i] + nOut * (boost / nLen)
                                continue
                            }
                        }
                    }
                }
                result[i].position = cur[i]
            }
        }

        lastMaxCurvatureRestore = maxRestorePt
        return result
    }

    /// Computes lateral wobble against local Kasa circle-or-line fits for raw vs stabilized stroke paths.
    public func wobbleStats() -> StrokeWobbleStats {
        let rawPts = committedRawPositions.count == committedSamples.count
            ? committedRawPositions
            : committedSamples.map(\.position)
        let finalPts = fairedSamples.count == committedSamples.count
            ? fairedSamples.map(\.position)
            : committedSamples.map(\.position)
        let rawMetric = Self.localCurveRippleMetrics(points: rawPts)
        let finalMetric = Self.localCurveRippleMetrics(points: finalPts)
        return StrokeWobbleStats(
            rawWobbleMax: rawMetric.max,
            rawWobbleRMS: rawMetric.rms,
            finalWobbleMax: finalMetric.max,
            finalWobbleRMS: finalMetric.rms,
            maxCurvatureRestore: lastMaxCurvatureRestore,
            cornerAnchorCount: lastCornerAnchorCount
        )
    }

    private static func localCurveRippleMetrics(points: [Vec2]) -> (max: Double, rms: Double) {
        let n = points.count
        guard n >= 16 else { return (0.0, 0.0) }
        let halfWin = 6
        var residuals: [Double] = []
        residuals.reserveCapacity(n)

        for i in (halfWin + 2)..<(n - halfWin - 2) {
            let lo = i - halfWin
            let hi = i + halfWin
            let count = Double(hi - lo + 1)
            var xm = 0.0, ym = 0.0
            for k in lo...hi { xm += points[k].x; ym += points[k].y }
            xm /= count; ym /= count

            var suu = 0.0, suv = 0.0, svv = 0.0
            var suuu = 0.0, suuv = 0.0, suvv = 0.0, svvv = 0.0
            for k in lo...hi {
                let u = points[k].x - xm
                let v = points[k].y - ym
                let u2 = u * u, v2 = v * v
                suu += u2; suv += u * v; svv += v2
                suuu += u2 * u; suuv += u2 * v; suvv += u * v2; svvv += v2 * v
            }
            let det = 4.0 * (suu * svv - suv * suv)
            let residual: Double
            if abs(det) > 1e-3 {
                let rhs1 = suuu + suvv
                let rhs2 = suuv + svvv
                let cx = (rhs1 * (2.0 * svv) - rhs2 * (2.0 * suv)) / det
                let cy = ((2.0 * suu) * rhs2 - (2.0 * suv) * rhs1) / det
                var rMean = 0.0
                for k in lo...hi {
                    rMean += hypot((points[k].x - xm) - cx, (points[k].y - ym) - cy)
                }
                rMean /= count
                let rCenter = hypot((points[i].x - xm) - cx, (points[i].y - ym) - cy)
                residual = abs(rCenter - rMean)
            } else {
                let chord = points[hi] - points[lo]
                let clen = chord.length
                if clen > 1e-4 {
                    let dir = chord * (1.0 / clen)
                    let off = points[i] - Vec2(xm, ym)
                    residual = abs(off.x * (-dir.y) + off.y * dir.x)
                } else {
                    residual = 0.0
                }
            }
            residuals.append(residual)
        }
        guard !residuals.isEmpty else { return (0.0, 0.0) }
        let maxW = residuals.max() ?? 0.0
        let sumSq = residuals.reduce(0.0) { $0 + $1 * $1 }
        return (maxW, sqrt(sumSq / Double(residuals.count)))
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

    private func rebuildTrailingCurves(finalizing: Bool = false) {
        let n = committedSamples.count
        guard n >= 2 else {
            fairedSamples = committedSamples
            finalizedSegments.removeAll()
            speculativeSegments.removeAll()
            frozenVertexCount = 0
            return
        }

        let detected = detectAnchorsOnUnsmoothed()
        fairedSamples = applyArcLengthFairingFromUnsmoothed(
            strength: preset.stabilizationStrength,
            sortedAnchors: detected.sortedAnchors,
            arc: detected.arc,
            frozenPrefixCount: frozenVertexCount
        )

        if !finalizing {
            let frozenEndIndex = finalizedSegments.count
            let desiredFreezeIndex = startSpeedResolved ? max(0, n - 1 - dynamicLookahead) : 0
            if desiredFreezeIndex > frozenEndIndex {
                for i in frozenEndIndex..<desiredFreezeIndex {
                    finalizedSegments.append(fitCatmullRomSegment(samples: fairedSamples, widths: committedWidths, anchors: detected.anchors, index: i))
                }
                // Lock up to desiredFreezeIndex + 2 (so p0..p3 of the last frozen segment and p0..p2 of the C1 join never shift)
                frozenVertexCount = max(frozenVertexCount, min(n - 1, desiredFreezeIndex + 2))
            }

            speculativeSegments.removeAll(keepingCapacity: true)
            for i in finalizedSegments.count..<(n - 1) {
                speculativeSegments.append(fitCatmullRomSegment(samples: fairedSamples, widths: committedWidths, anchors: detected.anchors, index: i))
            }
        } else {
            speculativeSegments.removeAll(keepingCapacity: true)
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
    private func fitCatmullRomSegment(
        samples: [StrokeInputSample],
        widths: [Double],
        anchors: Set<Int>,
        index i: Int
    ) -> CubicInkSegment {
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
        if i == 0 || anchors.contains(i) || d01 < 1e-4 {
            cp1 = p1 + (p2 - p1) * 0.28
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
        if i + 2 >= samples.count || anchors.contains(i + 1) || d23 < 1e-4 {
            cp2 = p2 - (p2 - p1) * 0.28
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
    /// Flattens cubic Bezier segments adaptively using zoom scale with continuous spline end tangents and 1-pixel outer AA feather.
    public static func tessellateRibbon(
        segments: [CubicInkSegment],
        zoomScale: Double,
        screenScale: Double = 2.0,
        dashPattern: InkDashPattern = .solid,
        baseWidth: Double = 3.1875,
        includeStartCap: Bool = true,
        includeEndCap: Bool = true
    ) -> [InkVertexData] {
        guard !segments.isEmpty else { return [] }

        let targetStep = max(0.24, min(0.90, 0.85 / max(zoomScale, 0.25)))
        let pxScale = max(zoomScale * max(screenScale, 1.0), 0.25)
        let feather = 1.0 / pxScale
        let samples = flattenedSamples(from: segments, targetStep: targetStep)
        let count = samples.count
        guard count >= 2 else { return [] }

        let tangents = continuousTangents(for: samples, segments: segments)
        let firstDir = tangents[0]
        let endDir = tangents[count - 1]

        var vertices: [InkVertexData] = []
        vertices.reserveCapacity(count * 3 + 72)

        // Start semi-circle rounded endcap expanded outward by 1 screen pixel feather and bridged cleanly into spine strip
        let first = samples[0]
        let firstN = Vec2(-firstDir.y, firstDir.x)
        let hw0D = max(first.width * 0.5, 0.45)
        let hw0 = Float(hw0D)
        let outer0 = hw0D + feather
        let edgeScale0 = Float(outer0 / hw0D)
        if includeStartCap {
            appendCap(
                center: first.pos,
                forward: Vec2(-firstDir.x, -firstDir.y),
                normal: firstN,
                radius: hw0D,
                feather: feather,
                arc: 0,
                force: first.force,
                alt: first.alt,
                az: first.az,
                into: &vertices
            )
            let bridgeLeftPos = Vec2(first.pos.x + firstN.x * outer0, first.pos.y + firstN.y * outer0)
            let bridgeLeft = InkVertexData(
                x: Float(bridgeLeftPos.x), y: Float(bridgeLeftPos.y), edgeSign: edgeScale0,
                arcLength: 0, halfWidth: hw0,
                force: Float(first.force), altitude: Float(first.alt), azimuth: Float(first.az)
            )
            if let lastCapV = vertices.last {
                vertices.append(lastCapV)
                vertices.append(bridgeLeft)
            }
        }

        @inline(__always)
        func emitEdgePair(pos: Vec2, dir: Vec2, hwD: Double, cur: (pos: Vec2, width: Double, force: Double, alt: Double, az: Double, arc: Double)) {
            let hw = Float(hwD)
            let outer = hwD + feather
            let edgeScale = Float(outer / hwD)
            let normal = Vec2(-dir.y, dir.x)
            let pLeft = Vec2(pos.x + normal.x * outer, pos.y + normal.y * outer)
            let pRight = Vec2(pos.x - normal.x * outer, pos.y - normal.y * outer)
            vertices.append(InkVertexData(
                x: Float(pLeft.x), y: Float(pLeft.y), edgeSign: edgeScale,
                arcLength: Float(cur.arc), halfWidth: hw,
                force: Float(cur.force), altitude: Float(cur.alt), azimuth: Float(cur.az)
            ))
            vertices.append(InkVertexData(
                x: Float(pRight.x), y: Float(pRight.y), edgeSign: -edgeScale,
                arcLength: Float(cur.arc), halfWidth: hw,
                force: Float(cur.force), altitude: Float(cur.alt), azimuth: Float(cur.az)
            ))
        }

        var lastValidDir = firstDir
        for i in 0..<count {
            let cur = samples[i]
            let hwD = max(cur.width * 0.5, 0.45)
            let hw = Float(hwD)
            let outer = hwD + feather
            let edgeScale = Float(outer / hwD)

            if i == 0 || i == count - 1 {
                let d = tangents[i]
                lastValidDir = d
                emitEdgePair(pos: cur.pos, dir: d, hwD: hwD, cur: cur)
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
                // Zero-overlap outer round fan + bridge triangles expanded identically by 1px feather
                emitEdgePair(pos: cur.pos, dir: dPrev, hwD: hwD, cur: cur)
                let nPrev = Vec2(-dPrev.y, dPrev.x)
                let prevRight = Vec2(cur.pos.x - nPrev.x * outer, cur.pos.y - nPrev.y * outer)
                let centerV = InkVertexData(
                    x: Float(cur.pos.x), y: Float(cur.pos.y), edgeSign: 0,
                    arcLength: Float(cur.arc), halfWidth: hw,
                    force: Float(cur.force), altitude: Float(cur.alt), azimuth: Float(cur.az)
                )
                vertices.append(InkVertexData(
                    x: Float(prevRight.x), y: Float(prevRight.y), edgeSign: -edgeScale,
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
                        let outerPt = Vec2(cur.pos.x - n.x * outer, cur.pos.y - n.y * outer)
                        vertices.append(centerV)
                        vertices.append(InkVertexData(
                            x: Float(outerPt.x), y: Float(outerPt.y), edgeSign: -edgeScale,
                            arcLength: Float(cur.arc), halfWidth: hw,
                            force: Float(cur.force), altitude: Float(cur.alt), azimuth: Float(cur.az)
                        ))
                    } else {
                        let outerPt = Vec2(cur.pos.x + n.x * outer, cur.pos.y + n.y * outer)
                        vertices.append(centerV)
                        vertices.append(InkVertexData(
                            x: Float(outerPt.x), y: Float(outerPt.y), edgeSign: edgeScale,
                            arcLength: Float(cur.arc), halfWidth: hw,
                            force: Float(cur.force), altitude: Float(cur.alt), azimuth: Float(cur.az)
                        ))
                    }
                }
                if let lastFanOuter = vertices.last {
                    let nNext = Vec2(-dNext.y, dNext.x)
                    let nextLeft = Vec2(cur.pos.x + nNext.x * outer, cur.pos.y + nNext.y * outer)
                    vertices.append(lastFanOuter)
                    vertices.append(InkVertexData(
                        x: Float(nextLeft.x), y: Float(nextLeft.y), edgeSign: edgeScale,
                        arcLength: Float(cur.arc), halfWidth: hw,
                        force: Float(cur.force), altitude: Float(cur.alt), azimuth: Float(cur.az)
                    ))
                }
                emitEdgePair(pos: cur.pos, dir: dNext, hwD: hwD, cur: cur)
                lastValidDir = dNext
            } else {
                let tangent = tangents[i]
                lastValidDir = tangent
                emitEdgePair(pos: cur.pos, dir: tangent, hwD: hwD, cur: cur)
            }
        }

        // End semi-circle rounded endcap expanded outward by 1 screen pixel feather and bridged cleanly
        if includeEndCap {
            let last = samples[count - 1]
            let lastN = Vec2(-endDir.y, endDir.x)
            let hwLastD = max(last.width * 0.5, 0.45)
            let hwLast = Float(hwLastD)
            let outerLast = hwLastD + feather
            let edgeScaleLast = Float(outerLast / hwLastD)
            let bridgeRightPos = Vec2(last.pos.x - lastN.x * outerLast, last.pos.y - lastN.y * outerLast)
            vertices.append(InkVertexData(
                x: Float(bridgeRightPos.x), y: Float(bridgeRightPos.y), edgeSign: -edgeScaleLast,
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
                radius: hwLastD,
                feather: feather,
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

        // Endpoint tangents use the exact spline derivative when segments >= 2.0pt, or a short ~2.8pt one-sided chord
        // so sub-millimeter lift/start tremors never tilt end caps while curves stay tangent-continuous (< 3 deg step).
        let shortChordSpan = 2.8
        let totalArc = samples[count - 1].arc

        if let sFirst = segments.first,
           sFirst.p0.distance(to: sFirst.p1) >= 2.0,
           (sFirst.cp1 - sFirst.p0).lengthSquared > 1e-6 {
            tangents[0] = (sFirst.cp1 - sFirst.p0).normalized()
        } else {
            var targetIdx = count - 1
            for k in 1..<count where samples[k].arc >= shortChordSpan {
                targetIdx = k
                break
            }
            let d = samples[targetIdx].pos - samples[0].pos
            tangents[0] = d.lengthSquared > 1e-10 ? d.normalized() : (samples[1].pos - samples[0].pos).normalized()
        }

        let lastIdx = count - 1
        if let sLast = segments.last,
           sLast.p0.distance(to: sLast.p1) >= 2.0,
           (sLast.p1 - sLast.cp2).lengthSquared > 1e-6 {
            tangents[lastIdx] = (sLast.p1 - sLast.cp2).normalized()
        } else {
            var baseIdx = 0
            for k in stride(from: lastIdx - 1, through: 0, by: -1) where (totalArc - samples[k].arc) >= shortChordSpan {
                baseIdx = k
                break
            }
            let d = samples[lastIdx].pos - samples[baseIdx].pos
            tangents[lastIdx] = d.lengthSquared > 1e-10 ? d.normalized() : tangents[max(0, lastIdx - 1)]
        }

        return tangents
    }

    private static func appendCap(
        center: Vec2,
        forward: Vec2,
        normal: Vec2,
        radius: Double,
        feather: Double,
        arc: Double,
        force: Double,
        alt: Double,
        az: Double,
        into vertices: inout [InkVertexData]
    ) {
        let capSteps = 16
        let hw = Float(radius)
        let outerRadius = radius + feather
        let outerEdgeSign = Float(outerRadius / max(radius, 0.001))
        for step in 0...capSteps {
            let theta = (Double(step) / Double(capSteps)) * .pi - (.pi * 0.5)
            let dir = Vec2(forward.x * cos(theta) + normal.x * sin(theta), forward.y * cos(theta) + normal.y * sin(theta))
            let edge = Vec2(center.x + dir.x * outerRadius, center.y + dir.y * outerRadius)
            vertices.append(InkVertexData(
                x: Float(center.x), y: Float(center.y), edgeSign: 0,
                arcLength: Float(arc), halfWidth: hw, force: Float(force), altitude: Float(alt), azimuth: Float(az)
            ))
            vertices.append(InkVertexData(
                x: Float(edge.x), y: Float(edge.y), edgeSign: outerEdgeSign,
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
