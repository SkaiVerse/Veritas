import Foundation
import DocumentModel

// MARK: - Notability-Calibrated Stroke Width Physics

public enum InkWidthPhysics {
    /// Smoothly maps Apple Pencil `UITouch.force` (neutral ~1.0) to a dynamic width multiplier (~0.42x...1.78x).
    public static func pressureWidthMultiplier(force: Double, exponent: Double = 1.0) -> Double {
        let cf = min(max(force, 0.05), 3.2)
        let exp = min(max(exponent, 0.45), 2.2)
        if cf <= 1.0 {
            let u = min(max((cf - 0.12) / 0.88, 0.0), 1.0)
            return 0.42 + 0.58 * pow(u, 0.82 * exp)
        } else {
            let u = min(max((cf - 1.0) / 1.80, 0.0), 1.0)
            return 1.0 + 0.78 * pow(u, 0.82 * exp)
        }
    }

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
        preset: InkCalibrationPreset,
        usePressure: Bool? = nil
    ) -> Double {
        let effectiveForce = (usePressure == false) ? 1.0 : force
        switch tool {
        case .pen:
            if usePressure == true {
                let pm = pressureWidthMultiplier(force: effectiveForce, exponent: preset.pressureExponent)
                return max(0.35, baseWidth * pm)
            }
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

            // Neutral pressure (force = 1.0) maps to 1.0x; explicit Pressure toggle enables responsive 0.42x..1.78x curve
            let pressureMultiplier: Double
            if usePressure == true {
                pressureMultiplier = pressureWidthMultiplier(force: effectiveForce, exponent: preset.pressureExponent)
            } else {
                let clampedForce = min(max(effectiveForce, 0.05), 3.0)
                let normalizedForce = min(max(clampedForce, 0.45), 1.65)
                let forceBlend = pow(normalizedForce, preset.pressureExponent)
                let configuredInfluence = min(max(preset.forceWidthInfluence, 0.0), 1.0)
                let forceInfluence = (usePressure == false) ? 0.0 : configuredInfluence
                pressureMultiplier = 1.0 + (forceBlend - 1.0) * forceInfluence
            }

            return max(0.35, baseWidth * velocityMultiplier * pressureMultiplier)

        case .pencil:
            // Sharp fine tip upright (53-90 deg) -> wide textured graphite shading when tilted (< 53 deg), isolated from HUD calibration
            let clampedAlt = min(max(altitude, 0.18), Double.pi * 0.5)
            let tiltNorm = min(max((0.92 - clampedAlt) / 0.68, 0.0), 1.0)
            let tiltCurve = pow(tiltNorm, 1.15)
            let clampedForce = min(max(effectiveForce, 0.08), 2.0)
            let forceFactor = (usePressure == false)
                ? 0.96
                : (0.68 + 0.38 * pow(min(clampedForce, 1.5), 0.85))
            let tiltBroadening = 1.0 + tiltCurve * 3.80
            return max(0.55, baseWidth * forceFactor * tiltBroadening)

        case .calligraphy:
            // Smooth chisel-nib projection completely isolated from Ink Calibration HUD sliders (like Pencil)
            let sinDelta = abs(sin(tangentAngle - nibAngle))
            let squash = max(0.32, 0.34 + 0.66 * sinDelta)
            let forceTerm = (usePressure == true)
                ? pressureWidthMultiplier(force: effectiveForce, exponent: 1.0)
                : 1.0
            return max(0.35, baseWidth * squash * forceTerm)
        }
    }

    /// Computes clean lift-off / entry taper profile scaled by stroke width in screen space.
    public static func applyTaper(
        to segments: inout [CubicInkSegment],
        tool: InkToolKind,
        startTaperLength: Double,
        endTaperLength: Double,
        applyStart: Bool = true,
        applyEnd: Bool = true,
        zoomScale: Double = 1.0
    ) {
        guard tool == .fountain || tool == .pen else { return }
        guard !segments.isEmpty else { return }

        var cumulative = [Double](repeating: 0, count: segments.count + 1)
        for i in 0..<segments.count {
            let chord = segments[i].p0.distance(to: segments[i].p1)
            cumulative[i + 1] = cumulative[i] + max(chord, 0.001)
        }
        let totalLen = cumulative.last ?? 0
        let z = max(zoomScale, 0.25)
        guard totalLen > max(0.25, 1.0 / z) else { return }

        let startFloor: Double = (tool == .pen) ? 0.90 : 0.85
        let endFloor: Double = (tool == .pen) ? 0.88 : 0.74
        let refW0 = max(segments.first?.width0 ?? 1.0, 0.5)
        let refW1 = max(segments.last?.width1 ?? 1.0, 0.5)
        let rawStart = max(0.0, startTaperLength) * refW0
        let rawEnd = max(0.0, endTaperLength) * refW1
        let capSum = rawStart + rawEnd
        let scale = (capSum > totalLen * 0.85 && capSum > 1e-6) ? ((totalLen * 0.85) / capSum) : 1.0
        let effStartLen = rawStart * scale
        let effEndLen = rawEnd * scale

        let minLenThreshold = max(0.5, 2.5 / z)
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

    /// Computes mean width multipliers inside the first and last `screenPixels` (default 12px) along the stroke.
    public static func endZoneWidthMultipliers(
        for stroke: InkStroke,
        zoomScale: Double,
        screenScale: Double,
        screenPixels: Double = 12.0
    ) -> (firstPx: Double, lastPx: Double) {
        let denom = max(stroke.baseWidth, 0.1)
        guard !stroke.segments.isEmpty else { return (1.0, 1.0) }

        var cumulative = [Double](repeating: 0, count: stroke.segments.count + 1)
        for i in 0..<stroke.segments.count {
            cumulative[i + 1] = cumulative[i] + max(stroke.segments[i].p0.distance(to: stroke.segments[i].p1), 0.001)
        }
        let totalLen = cumulative.last ?? 0
        let pxScale = max(zoomScale * max(screenScale, 1.0), 0.25)
        let canvasSpan = max(0.05, screenPixels / pxScale)

        var firstVals: [Double] = []
        var lastVals: [Double] = []
        for i in 0..<stroke.segments.count {
            let seg = stroke.segments[i]
            if cumulative[i] <= canvasSpan {
                firstVals.append(seg.width0 / denom)
            }
            if (totalLen - cumulative[i + 1]) <= canvasSpan {
                lastVals.append(seg.width1 / denom)
            }
        }
        let firstAvg = firstVals.isEmpty ? (stroke.segments.first!.width0 / denom) : (firstVals.reduce(0.0, +) / Double(firstVals.count))
        let lastAvg = lastVals.isEmpty ? (stroke.segments.last!.width1 / denom) : (lastVals.reduce(0.0, +) / Double(lastVals.count))
        return (firstAvg, lastAvg)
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
    public let zoomScale: Double
    public let screenScale: Double
    public var preset: InkCalibrationPreset

    private var pointFilter: StrokePointFilter2D
    private var velocitySmoother = VelocitySmoother()
    private var committedSamples: [StrokeInputSample] = []   // Unsmoothed fixed-step (~1.25 view pt) resampled knots
    private var committedWidths: [Double] = []
    private var latchedAnchors: Set<Int> = [0]
    private var predictedSamples: [StrokeInputSample] = []
    private var lastFilteredSample: (sample: StrokeInputSample, width: Double)?
    private var lastRawSampleForSpeed: StrokeInputSample?
    private var rawStartTimestamp: TimeInterval?
    private var rawEntryArc: Double = 0.0
    private var earlyBackfilled = false
    public var usePressure: Bool?
    private var smoothedCalligraphyDir: Vec2?
    private var calligraphyWidthEMA: Double?
    private var pressureMultiplierEMA: Double?

    private var safeZoom: Double { max(zoomScale, 0.25) }
    private var resampleStep: Double {
        max(0.22, min(2.50, 1.25 / safeZoom))
    }
    private var smoothingHalfWidth: Double {
        if tool == .calligraphy || tool == .pencil {
            // Fixed clean baseline fairing decoupled from Ink Calibration HUD fountain stabilization
            return max(0.30, 5.5 / safeZoom)
        }
        let sNorm = min(max(preset.stabilizationStrength, 0.0), 1.0)
        return max(0.30, (1.5 + sNorm * 15.0) / safeZoom) // 1.5..16.5 view points scaled into canvas space
    }

    /// Freeze delay strictly >= smoothing half-width + 1 resample step + macro/p3 margin (4 knots at 0%, 17 knots at 100%, zoom-invariant).
    private var dynamicLookahead: Int {
        if tool == .calligraphy || tool == .pencil {
            return max(4, Int(ceil((6.5 / safeZoom) / resampleStep)))
        }
        let sNorm = min(max(preset.stabilizationStrength, 0.0), 1.0)
        if sNorm <= 0.02 { return 4 }
        let z = safeZoom
        let requiredArc = max(smoothingHalfWidth + resampleStep, 13.0 / z) + 2.0 * resampleStep
        return max(4, Int(ceil(requiredArc / resampleStep)))
    }
    public var currentLookaheadCount: Int { dynamicLookahead }

    private var frozenVertexCount: Int = 0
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
        preset: InkCalibrationPreset = .notabilityDefault,
        zoomScale: Double = 1.0,
        screenScale: Double = 2.0,
        usePressure: Bool? = nil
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
        self.zoomScale = max(zoomScale, 0.25)
        self.screenScale = max(screenScale, 1.0)
        self.usePressure = usePressure
        self.pointFilter = (tool == .calligraphy || tool == .pencil)
            ? StrokePointFilter2D(minCutoff: 3.4, beta: 0.015, dCutoff: 2.0)
            : StrokePointFilter2D(
                minCutoff: preset.oneEuroMinCutoff,
                beta: preset.oneEuroBeta,
                dCutoff: preset.oneEuroDerivativeCutoff
            )
    }

    private func appendResampledKnot(sample: StrokeInputSample, width: Double, forceAnchor: Bool) {
        guard let prev = committedSamples.last, let prevW = committedWidths.last else {
            committedSamples.append(sample)
            committedWidths.append(width)
            latchedAnchors.insert(0)
            return
        }
        let d = prev.position.distance(to: sample.position)
        let dedupMin = max(0.04, min(0.50, 0.25 / safeZoom))
        if d < dedupMin && !forceAnchor { return }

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
                let iw = prevW + (width - prevW) * u
                committedSamples.append(interp)
                committedWidths.append(iw)
            }
        }
        committedSamples.append(sample)
        committedWidths.append(width)
        if forceAnchor {
            latchedAnchors.insert(committedSamples.count - 1)
        }
    }

    private func backfillInitialVelocityIfReady(currentTime: TimeInterval) {
        guard !earlyBackfilled, !committedSamples.isEmpty else { return }
        let z = safeZoom
        guard rawEntryArc >= max(2.2 / z, 1.8 * resampleStep) else { return }

        earlyBackfilled = true
        let elapsed = max(currentTime - (rawStartTimestamp ?? committedSamples[0].timestamp), 0.004)
        let entryScreenSpeed = min((rawEntryArc / elapsed) * z, 1500.0)
        guard tool == .fountain else { return }

        velocitySmoother.reset()
        pressureMultiplierEMA = nil
        for i in 0..<committedSamples.count {
            let s = committedSamples[i]
            let segAngle: Double
            if i + 1 < committedSamples.count {
                let d = committedSamples[i + 1].position - s.position
                segAngle = d.lengthSquared > 1e-8 ? atan2(d.y, d.x) : nibAngle
            } else if let tipRaw = lastRawSampleForSpeed {
                let d = tipRaw.position - s.position
                segAngle = d.lengthSquared > 1e-8 ? atan2(d.y, d.x) : nibAngle
            } else {
                segAngle = nibAngle
            }
            if usePressure == true {
                let velOnlyW = InkWidthPhysics.computeWidth(
                    tool: tool,
                    baseWidth: baseWidth,
                    velocity: entryScreenSpeed,
                    force: 1.0,
                    altitude: s.altitude,
                    azimuth: s.azimuth,
                    tangentAngle: segAngle,
                    nibAngle: nibAngle,
                    preset: preset,
                    usePressure: false
                )
                let smoothedVelW = velocitySmoother.smooth(multiplier: velOnlyW, screenSpeed: entryScreenSpeed, allowFreeze: false)
                let rawPM = InkWidthPhysics.pressureWidthMultiplier(force: s.force, exponent: preset.pressureExponent)
                let prevPM = pressureMultiplierEMA ?? rawPM
                let smoothedPM = prevPM + (rawPM - prevPM) * 0.42
                pressureMultiplierEMA = smoothedPM
                committedWidths[i] = max(0.35, smoothedVelW * smoothedPM)
            } else {
                let rw = InkWidthPhysics.computeWidth(
                    tool: tool,
                    baseWidth: baseWidth,
                    velocity: entryScreenSpeed,
                    force: s.force,
                    altitude: s.altitude,
                    azimuth: s.azimuth,
                    tangentAngle: segAngle,
                    nibAngle: nibAngle,
                    preset: preset,
                    usePressure: usePressure
                )
                committedWidths[i] = velocitySmoother.smooth(multiplier: rw, screenSpeed: entryScreenSpeed, allowFreeze: false)
            }
        }
        if let staged = pendingTip {
            pendingTip = (staged.sample, committedWidths.last ?? staged.width)
        }
        lastFilteredSample = (committedSamples.last!, committedWidths.last!)
    }

    public func appendCoalesced(_ samples: [StrokeInputSample]) {
        if tool == .calligraphy || tool == .pencil {
            pointFilter.updateParameters(minCutoff: 3.4, beta: 0.015, dCutoff: 2.0)
        } else {
            pointFilter.updateParameters(
                minCutoff: preset.oneEuroMinCutoff,
                beta: preset.oneEuroBeta,
                dCutoff: preset.oneEuroDerivativeCutoff
            )
        }
        let z = safeZoom
        let microSkipDist = max(0.025, min(0.35, 0.15 / z))
        let cornerMinSq = max(0.004, 0.25 / (z * z))
        let cornerAnchorMinDist = max(0.08, min(0.90, 0.45 / z))

        for raw in samples {
            let isHUDIsolated = (tool == .calligraphy || tool == .pencil)
            let effectiveStab = isHUDIsolated ? 0.35 : preset.stabilizationStrength
            let filtered = pointFilter.filter(
                sample: raw,
                stabilizationStrength: effectiveStab,
                zoomScale: z,
                enableWobbleSmoother: isHUDIsolated ? false : preset.enableWobbleSmoother,
                wobbleTimeoutSeconds: preset.wobbleTimeoutSeconds,
                wobbleSpeedFloor: preset.wobbleSpeedFloor,
                wobbleSpeedCeiling: preset.wobbleSpeedCeiling
            )

            guard let prevFiltered = lastFilteredSample else {
                // Seed initial width from mid-writing speed (not 0) until the first real segment arrives
                let seedSpeed = preset.velocityReferenceCeiling * 0.45
                let w: Double
                if tool == .fountain && usePressure == true {
                    let velOnly = InkWidthPhysics.computeWidth(
                        tool: tool,
                        baseWidth: baseWidth,
                        velocity: seedSpeed,
                        force: 1.0,
                        altitude: filtered.altitude,
                        azimuth: filtered.azimuth,
                        tangentAngle: nibAngle + .pi * 0.5,
                        nibAngle: nibAngle,
                        preset: preset,
                        usePressure: false
                    )
                    let smoothedVel = velocitySmoother.smooth(multiplier: velOnly, screenSpeed: seedSpeed, allowFreeze: false)
                    let pm = InkWidthPhysics.pressureWidthMultiplier(force: filtered.force, exponent: preset.pressureExponent)
                    pressureMultiplierEMA = pm
                    w = max(0.35, smoothedVel * pm)
                } else {
                    let initialW = InkWidthPhysics.computeWidth(
                        tool: tool,
                        baseWidth: baseWidth,
                        velocity: seedSpeed,
                        force: filtered.force,
                        altitude: filtered.altitude,
                        azimuth: filtered.azimuth,
                        tangentAngle: nibAngle + .pi * 0.5,
                        nibAngle: nibAngle,
                        preset: preset,
                        usePressure: usePressure
                    )
                    if tool == .pen && usePressure == true {
                        pressureMultiplierEMA = InkWidthPhysics.pressureWidthMultiplier(force: filtered.force, exponent: preset.pressureExponent)
                    }
                    w = tool == .fountain
                        ? velocitySmoother.smooth(multiplier: initialW, screenSpeed: seedSpeed, allowFreeze: false)
                        : initialW
                }
                calligraphyWidthEMA = (tool == .calligraphy) ? w : nil
                lastFilteredSample = (filtered, w)
                lastRawSampleForSpeed = raw
                rawStartTimestamp = raw.timestamp
                rawEntryArc = 0.0
                appendResampledKnot(sample: filtered, width: w, forceAnchor: true)
                pendingTip = nil
                continue
            }

            let tipRef = pendingTip?.sample ?? prevFiltered.sample
            let stepDist = filtered.position.distance(to: tipRef.position)
            let dt = max(filtered.timestamp - tipRef.timestamp, 0.002)
            if stepDist < microSkipDist && dt < 0.012 {
                continue
            }

            let prevRaw = lastRawSampleForSpeed ?? raw
            let rawStepDist = raw.position.distance(to: prevRaw.position)
            let rawDt = max(raw.timestamp - prevRaw.timestamp, 0.002)
            if rawEntryArc < (0.05 / z) && rawStepDist < (0.02 / z) {
                rawStartTimestamp = raw.timestamp
            }
            rawEntryArc += rawStepDist
            lastRawSampleForSpeed = raw

            backfillInitialVelocityIfReady(currentTime: raw.timestamp)

            // Evaluate velocity thinning in screen/view space from raw touch speed (avoids One-Euro startup lag bubble)
            let screenSpeed = min((rawStepDist / rawDt) * z, 1500.0)
            let delta = filtered.position - tipRef.position
            let angle: Double
            if tool == .calligraphy, delta.lengthSquared > 1e-8 {
                let rawDir = delta.normalized()
                if let prevDir = smoothedCalligraphyDir {
                    let blended = prevDir * 0.68 + rawDir * 0.32
                    smoothedCalligraphyDir = blended.lengthSquared > 1e-8 ? blended.normalized() : rawDir
                } else {
                    smoothedCalligraphyDir = rawDir
                }
                let sd = smoothedCalligraphyDir ?? rawDir
                angle = atan2(sd.y, sd.x)
            } else {
                angle = delta.lengthSquared > 1e-8 ? atan2(delta.y, delta.x) : nibAngle
            }
            // Freeze velocity thinning cleanly when pen slows, while keeping explicit Pencil pressure responsive at any speed
            let w: Double
            if tool == .fountain {
                if usePressure == true {
                    let velOnly = InkWidthPhysics.computeWidth(
                        tool: tool,
                        baseWidth: baseWidth,
                        velocity: screenSpeed,
                        force: 1.0,
                        altitude: filtered.altitude,
                        azimuth: filtered.azimuth,
                        tangentAngle: angle,
                        nibAngle: nibAngle,
                        preset: preset,
                        usePressure: false
                    )
                    let smoothedVel = velocitySmoother.smooth(multiplier: velOnly, screenSpeed: screenSpeed, allowFreeze: earlyBackfilled)
                    let rawPM = InkWidthPhysics.pressureWidthMultiplier(force: filtered.force, exponent: preset.pressureExponent)
                    let prevPM = pressureMultiplierEMA ?? rawPM
                    let smoothedPM = prevPM + (rawPM - prevPM) * 0.42
                    pressureMultiplierEMA = smoothedPM
                    w = max(0.35, smoothedVel * smoothedPM)
                } else {
                    let rawWidth = InkWidthPhysics.computeWidth(
                        tool: tool,
                        baseWidth: baseWidth,
                        velocity: screenSpeed,
                        force: filtered.force,
                        altitude: filtered.altitude,
                        azimuth: filtered.azimuth,
                        tangentAngle: angle,
                        nibAngle: nibAngle,
                        preset: preset,
                        usePressure: usePressure
                    )
                    w = velocitySmoother.smooth(multiplier: rawWidth, screenSpeed: screenSpeed, allowFreeze: earlyBackfilled)
                }
            } else if tool == .calligraphy {
                let rawWidth = InkWidthPhysics.computeWidth(
                    tool: tool,
                    baseWidth: baseWidth,
                    velocity: screenSpeed,
                    force: filtered.force,
                    altitude: filtered.altitude,
                    azimuth: filtered.azimuth,
                    tangentAngle: angle,
                    nibAngle: nibAngle,
                    preset: preset,
                    usePressure: usePressure
                )
                let prevCW = calligraphyWidthEMA ?? rawWidth
                let smoothCW = prevCW + (rawWidth - prevCW) * (usePressure == true ? 0.36 : 0.28)
                calligraphyWidthEMA = smoothCW
                w = smoothCW
            } else if tool == .pen && usePressure == true {
                let rawPM = InkWidthPhysics.pressureWidthMultiplier(force: filtered.force, exponent: preset.pressureExponent)
                let prevPM = pressureMultiplierEMA ?? rawPM
                let smoothedPM = prevPM + (rawPM - prevPM) * 0.42
                pressureMultiplierEMA = smoothedPM
                w = max(0.35, baseWidth * smoothedPM)
            } else {
                w = InkWidthPhysics.computeWidth(
                    tool: tool,
                    baseWidth: baseWidth,
                    velocity: screenSpeed,
                    force: filtered.force,
                    altitude: filtered.altitude,
                    azimuth: filtered.azimuth,
                    tangentAngle: angle,
                    nibAngle: nibAngle,
                    preset: preset,
                    usePressure: usePressure
                )
            }

            // Detect sharp corner at staged tip before inserting smoothed tail so M/N/W/7/Z vertices lock cleanly
            var isSharpCorner = false
            if committedSamples.count >= 2, let staged = pendingTip {
                let d0 = staged.sample.position - committedSamples[committedSamples.count - 2].position
                let d1 = filtered.position - staged.sample.position
                if d0.lengthSquared > cornerMinSq && d1.lengthSquared > cornerMinSq {
                    let u0 = d0.normalized()
                    let u1 = d1.normalized()
                    if (u0.x * u1.x + u0.y * u1.y) < 0.58 {
                        isSharpCorner = true
                    }
                }
            }

            let anchorDist = committedSamples.last.map { filtered.position.distance(to: $0.position) } ?? 0
            if isSharpCorner, let staged = pendingTip,
               let anchorPos = committedSamples.last?.position,
               staged.sample.position.distance(to: anchorPos) >= cornerAnchorMinDist {
                appendResampledKnot(sample: staged.sample, width: staged.width, forceAnchor: true)
                lastFilteredSample = (staged.sample, staged.width)
                pendingTip = (filtered, w)
            } else if anchorDist >= resampleStep {
                appendResampledKnot(sample: filtered, width: w, forceAnchor: false)
                lastFilteredSample = (filtered, w)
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

    /// Converts very short strokes (< ~1.5x baseWidth, such as 'i'/'j' dots and taps) into one uniform disc or straight pill without notches.
    private func collapsedShortSegmentsIfNeeded(samples: [StrokeInputSample], widths: [Double]) -> [CubicInkSegment]? {
        guard let first = samples.first, let last = samples.last else { return nil }
        let z = safeZoom
        if samples.count == 1 {
            let w = (tool == .pen || tool == .highlighter) ? baseWidth : (widths.first ?? baseWidth)
            return [CubicInkSegment(
                p0: first.position,
                cp1: first.position,
                cp2: first.position,
                p1: Vec2(first.position.x + (0.04 / z), first.position.y),
                width0: w,
                width1: w,
                force0: first.force,
                force1: first.force,
                altitude0: first.altitude,
                altitude1: first.altitude,
                azimuth0: first.azimuth,
                azimuth1: first.azimuth
            )]
        }

        var totalArc = 0.0
        for i in 1..<samples.count {
            totalArc += samples[i - 1].position.distance(to: samples[i].position)
        }
        let shortLimit = max(baseWidth * 1.5, 4.0 / z)
        guard totalArc <= shortLimit else { return nil }

        let consistentW: Double
        if (tool == .pen && usePressure != true) || tool == .highlighter {
            consistentW = baseWidth
        } else if !widths.isEmpty {
            let sorted = widths.sorted()
            consistentW = sorted[sorted.count / 2]
        } else {
            consistentW = baseWidth
        }

        let span = first.position.distance(to: last.position)
        if span <= max(baseWidth * 0.25, 0.8 / z) {
            let center = (first.position + last.position) * 0.5
            return [CubicInkSegment(
                p0: center,
                cp1: center,
                cp2: center,
                p1: Vec2(center.x + (0.04 / z), center.y),
                width0: consistentW,
                width1: consistentW,
                force0: first.force,
                force1: last.force,
                altitude0: first.altitude,
                altitude1: last.altitude,
                azimuth0: first.azimuth,
                azimuth1: last.azimuth
            )]
        }

        let delta = last.position - first.position
        return [CubicInkSegment(
            p0: first.position,
            cp1: first.position + delta * 0.333,
            cp2: last.position - delta * 0.333,
            p1: last.position,
            width0: consistentW,
            width1: consistentW,
            force0: first.force,
            force1: last.force,
            altitude0: first.altitude,
            altitude1: last.altitude,
            azimuth0: first.azimuth,
            azimuth1: last.azimuth
        )]
    }

    public func currentCommittedSegments() -> [CubicInkSegment] {
        var liveSamples = committedSamples
        var liveWidths = committedWidths
        if let staged = pendingTip {
            let tipRef = liveSamples.last
            if tipRef == nil || staged.sample.position.distance(to: tipRef!.position) >= max(0.04, 0.20 / safeZoom) {
                liveSamples.append(staged.sample)
                liveWidths.append(staged.width)
            }
        }
        if let short = collapsedShortSegmentsIfNeeded(samples: liveSamples, widths: liveWidths) {
            return short
        }

        var result = finalizedSegments + speculativeSegments
        if let tail = buildPendingTipSegment() {
            result.append(tail)
        }
        if !result.isEmpty {
            // Mirror BOTH start & end taper live so ends match lift-off without popping
            InkWidthPhysics.applyTaper(
                to: &result,
                tool: tool,
                startTaperLength: preset.taperStartLength,
                endTaperLength: preset.taperEndLength,
                applyStart: true,
                applyEnd: true,
                zoomScale: safeZoom
            )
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
            if staged.sample.position.distance(to: prev.position) >= max(0.04, 0.35 / safeZoom) {
                appendResampledKnot(sample: staged.sample, width: staged.width, forceAnchor: false)
            }
            pendingTip = nil
        }

        var all: [CubicInkSegment]
        if let short = collapsedShortSegmentsIfNeeded(samples: committedSamples, widths: committedWidths) {
            all = short
        } else {
            rebuildTrailingCurves(finalizing: true)
            let anchors = detectAnchorsOnUnsmoothed().anchors
            all = finalizedSegments
            if committedSamples.count >= 2 && finalizedSegments.count < (committedSamples.count - 1) {
                all.reserveCapacity(committedSamples.count - 1)
                for i in finalizedSegments.count..<(committedSamples.count - 1) {
                    all.append(fitCatmullRomSegment(samples: fairedSamples, widths: committedWidths, anchors: anchors, index: i))
                }
            }
            InkWidthPhysics.applyTaper(
                to: &all,
                tool: tool,
                startTaperLength: preset.taperStartLength,
                endTaperLength: preset.taperEndLength,
                applyStart: true,
                applyEnd: true,
                zoomScale: safeZoom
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
        for i in 1..<n {
            arc[i] = arc[i - 1] + committedSamples[i - 1].position.distance(to: committedSamples[i].position)
        }
        var anchors = Set<Int>(latchedAnchors.filter { $0 < n })
        anchors.insert(0)
        if n > 0 { anchors.insert(n - 1) }

        guard n >= 5 else { return (anchors, anchors.sorted(), arc) }

        let z = safeZoom
        let chordWindow = max(0.8, 4.5 / z)
        let minVecSq = max(0.04, 4.0 / (z * z))
        let dotCutoff = 0.22
        var scores = [Double](repeating: 1.0, count: n)
        let startScan = max(1, frozenVertexCount)
        for i in startScan..<(n - 1) {
            var l = i
            while l > 0 && (arc[i] - arc[l]) < chordWindow { l -= 1 }
            var r = i
            while r < n - 1 && (arc[r] - arc[i]) < chordWindow { r += 1 }
            if l < i && i < r {
                let v0 = committedSamples[i].position - committedSamples[l].position
                let v1 = committedSamples[r].position - committedSamples[i].position
                if v0.lengthSquared >= minVecSq && v1.lengthSquared >= minVecSq {
                    let u0 = v0.normalized()
                    let u1 = v1.normalized()
                    scores[i] = u0.x * u1.x + u0.y * u1.y
                }
            }
        }
        for i in startScan..<(n - 1) {
            if scores[i] < dotCutoff {
                var isMin = true
                let jLo = max(1, i - 8)
                let jHi = min(n - 2, i + 8)
                if jLo <= jHi {
                    for j in jLo...jHi where j != i && abs(arc[j] - arc[i]) <= chordWindow {
                        if scores[j] < scores[i] || (scores[j] == scores[i] && j < i) {
                            isMin = false
                            break
                        }
                    }
                }
                if isMin {
                    anchors.insert(i)
                    if i < n - max(4, min(6, dynamicLookahead)) {
                        latchedAnchors.insert(i)
                    }
                }
            }
        }
        return (anchors, anchors.sorted(), arc)
    }

    /// Fixed-grid symmetric triweight fairing using unsmoothed input samples so frozen vertices never shift and circles shrink < 2%.
    private func applyArcLengthFairingFromUnsmoothed(
        strength: Double,
        sortedAnchors: [Int],
        arc: [Double],
        frozenPrefixCount: Int
    ) -> [StrokeInputSample] {
        let n = committedSamples.count
        guard n >= 4 else { return committedSamples }

        let sNorm = min(max(strength, 0.0), 1.0)
        if sNorm <= 0.02 { return committedSamples }

        let z = safeZoom
        let targetSigma = smoothingHalfWidth
        var sigmas = [Double](repeating: targetSigma, count: n)
        let macroHalf = max(1.0, 7.0 / z)
        let sigSmoothHalf = max(0.9, 6.0 / z)
        let minSigma = max(0.35, 1.8 / z)

        // Smooth sub-stroke scale envelope so large curves get full targetSigma while small loops/circles stay zoom-consistent.
        for segIdx in 0..<(sortedAnchors.count - 1) {
            let a0 = sortedAnchors[segIdx]
            let a1 = sortedAnchors[segIdx + 1]
            let spanLen = arc[a1] - arc[a0]
            let countSpan = a1 - a0 + 1
            var rawSig = [Double](repeating: targetSigma, count: countSpan)
            for idx in 0..<countSpan {
                let i = a0 + idx
                var l = i
                while l > a0 && (arc[i] - arc[l]) < macroHalf { l -= 1 }
                var r = i
                while r < a1 && (arc[r] - arc[i]) < macroHalf { r += 1 }
                if l < i && i < r {
                    let dl = committedSamples[i].position.distance(to: committedSamples[l].position)
                    let dr = committedSamples[r].position.distance(to: committedSamples[i].position)
                    let u0 = (committedSamples[i].position - committedSamples[l].position).normalized()
                    let u1 = (committedSamples[r].position - committedSamples[i].position).normalized()
                    let ang = acos(min(max(u0.x * u1.x + u0.y * u1.y, -1.0), 1.0))
                    let rEst = max(0.5 * (dl + dr), 0.25 / z) / max(ang, 1e-4)
                    let cap = max(minSigma, 0.32 * rEst)
                    rawSig[idx] = min(targetSigma, cap, max(minSigma, spanLen * 0.45))
                } else {
                    rawSig[idx] = min(targetSigma, max(minSigma, spanLen * 0.45))
                }
            }
            for idx in 0..<countSpan {
                let i = a0 + idx
                var ws = 0.0
                var acc = 0.0
                for jIdx in max(0, idx - 12)...min(countSpan - 1, idx + 12) {
                    let d = abs(arc[a0 + jIdx] - arc[i])
                    if d >= sigSmoothHalf { continue }
                    let u = d / sigSmoothHalf
                    let u2 = 1.0 - u * u
                    let w = u2 * u2 * u2
                    acc += rawSig[jIdx] * w
                    ws += w
                }
                sigmas[i] = ws > 1e-9 ? (acc / ws) : rawSig[idx]
            }
        }

        var result = committedSamples
        // Preserve already-frozen vertices verbatim
        for i in 0..<min(frozenPrefixCount, min(fairedSamples.count, n)) {
            result[i] = fairedSamples[i]
        }

        for segIdx in 0..<(sortedAnchors.count - 1) {
            let a0 = sortedAnchors[segIdx]
            let a1 = sortedAnchors[segIdx + 1]
            if a1 - a0 < 2 { continue }
            let loopStart = max(a0 + 1, frozenPrefixCount)
            if loopStart >= a1 { continue }
            for i in loopStart..<a1 {
                let sigma = sigmas[i]
                let sCenter = arc[i]
                var sum = Vec2.zero
                var wSum = 0.0

                let jLo = max(a0, i - 32)
                let jHi = min(a1, i + 32)
                for j in jLo...jHi {
                    let d = abs(arc[j] - sCenter)
                    if d >= sigma { continue }
                    let u = d / sigma
                    let u2 = 1.0 - u * u
                    let w = u2 * u2 * u2
                    sum = sum + committedSamples[j].position * w
                    wSum += w
                }
                if (arc[i] - arc[a0]) < sigma {
                    for j in (a0 + 1)...a1 {
                        let dv = (arc[i] - arc[a0]) + (arc[j] - arc[a0])
                        if dv >= sigma { break }
                        let u = dv / sigma
                        let u2 = 1.0 - u * u
                        let w = u2 * u2 * u2
                        let pRef = committedSamples[a0].position * 2.0 - committedSamples[j].position
                        sum = sum + pRef * w
                        wSum += w
                    }
                }
                if (arc[a1] - arc[i]) < sigma {
                    for j in stride(from: a1 - 1, through: a0, by: -1) {
                        let dv = (arc[a1] - arc[i]) + (arc[a1] - arc[j])
                        if dv >= sigma { break }
                        let u = dv / sigma
                        let u2 = 1.0 - u * u
                        let w = u2 * u2 * u2
                        let pRef = committedSamples[a1].position * 2.0 - committedSamples[j].position
                        sum = sum + pRef * w
                        wSum += w
                    }
                }
                if wSum > 1e-6 {
                    result[i].position = sum * (1.0 / wSum)
                }
            }
        }
        return result
    }

    private func buildPendingTipSegment() -> CubicInkSegment? {
        guard let tip = pendingTip, let last = fairedSamples.last ?? committedSamples.last else { return nil }
        let dist = tip.sample.position.distance(to: last.position)
        guard dist >= max(0.04, 0.20 / safeZoom) else { return nil }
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
            let desiredFreezeIndex = max(0, n - 1 - dynamicLookahead)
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

        // Incoming committed direction for sharp-turn overhang rejection and C1 join
        let lastSegEndCP = pendingTail?.cp2 ?? speculativeSegments.last?.cp2 ?? finalizedSegments.last?.cp2
        var prevDir: Vec2?
        if let prevPos = lastSegEndCP, anchor.position.distance(to: prevPos) > 1e-4 {
            prevDir = (anchor.position - prevPos).normalized()
        } else if committedSamples.count >= 2 {
            let d = anchor.position - committedSamples[committedSamples.count - 2].position
            if d.lengthSquared > 1e-6 { prevDir = d.normalized() }
        }

        // Smooth predicted touches continuously from a copy of pointFilter; stop before sharp turns (> ~45 deg)
        var tempFilter = pointFilter
        var smoothedPred: [StrokeInputSample] = []
        smoothedPred.reserveCapacity(predictedSamples.count)
        let predStepMin = max(0.20, 1.0 / safeZoom)
        let maxPredTotal = max(baseWidth * 1.8, 28.0 / safeZoom)
        var predTotalArc = 0.0

        for p in predictedSamples {
            let f = tempFilter.filter(
                sample: p,
                stabilizationStrength: preset.stabilizationStrength,
                zoomScale: safeZoom,
                enableWobbleSmoother: preset.enableWobbleSmoother,
                wobbleTimeoutSeconds: preset.wobbleTimeoutSeconds,
                wobbleSpeedFloor: preset.wobbleSpeedFloor,
                wobbleSpeedCeiling: preset.wobbleSpeedCeiling
            )
            let prevPos = smoothedPred.last?.position ?? anchor.position
            let step = f.position.distance(to: prevPos)
            guard step >= predStepMin else { continue }
            let stepDir = (f.position - prevPos) * (1.0 / step)
            if let refDir = prevDir {
                let turnDot = refDir.x * stepDir.x + refDir.y * stepDir.y
                if turnDot < 0.70 {
                    break
                }
            }
            if predTotalArc + step > maxPredTotal {
                break
            }
            predTotalArc += step
            prevDir = stepDir
            smoothedPred.append(f)
        }
        guard !smoothedPred.isEmpty else { return }

        let combined = [anchor] + smoothedPred
        let joinWidth = currentCommittedSegments().last?.width1 ?? (pendingTail?.width1) ?? committedWidths.last ?? baseWidth
        let tipWidth = joinWidth * 0.90
        for i in 0..<(combined.count - 1) {
            let s0 = combined[i]
            let s1 = combined[i + 1]
            let delta = s1.position - s0.position
            let chordLen = max(delta.length, 1e-4)
            let cp1: Vec2
            if i == 0, let prevPos = lastSegEndCP, s0.position.distance(to: prevPos) > 1e-4 {
                let inDir = (s0.position - prevPos).normalized()
                cp1 = s0.position + inDir * (chordLen * 0.333)
            } else {
                cp1 = s0.position + delta * 0.333
            }
            let cp2 = s1.position - delta * 0.333
            let t0 = Double(i) / Double(max(1, combined.count - 1))
            let t1 = Double(i + 1) / Double(max(1, combined.count - 1))
            predictedSegments.append(CubicInkSegment(
                p0: s0.position,
                cp1: cp1,
                cp2: cp2,
                p1: s1.position,
                width0: joinWidth + (tipWidth - joinWidth) * t0,
                width1: joinWidth + (tipWidth - joinWidth) * t1,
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

        let targetStep = max(0.08, min(0.90, 0.85 / max(zoomScale, 0.25)))
        let pxScale = max(zoomScale * max(screenScale, 1.0), 0.25)
        let feather = 1.0 / pxScale
        if segments.count == 1,
           let single = segments.first,
           single.p0.distance(to: single.p1) <= max(0.35, 0.35 / max(zoomScale, 0.25)) {
            let center = (single.p0 + single.p1) * 0.5
            let radius = max((single.width0 + single.width1) * 0.25, 0.45)
            let hw = Float(radius)
            let outerRadius = radius + feather
            let outerEdgeSign = Float(outerRadius / max(radius, 0.001))
            let ringSteps = 32
            var discVerts: [InkVertexData] = []
            discVerts.reserveCapacity((ringSteps + 1) * 2)
            for s in 0...ringSteps {
                let th = (Double(s) / Double(ringSteps)) * (.pi * 2.0)
                let edge = Vec2(center.x + cos(th) * outerRadius, center.y + sin(th) * outerRadius)
                discVerts.append(InkVertexData(
                    x: Float(center.x), y: Float(center.y), edgeSign: 0,
                    arcLength: 0, halfWidth: hw, force: Float(single.force0), altitude: Float(single.altitude0), azimuth: Float(single.azimuth0)
                ))
                discVerts.append(InkVertexData(
                    x: Float(edge.x), y: Float(edge.y), edgeSign: outerEdgeSign,
                    arcLength: 0, halfWidth: hw, force: Float(single.force0), altitude: Float(single.altitude0), azimuth: Float(single.azimuth0)
                ))
            }
            return discVerts
        }

        let samples = flattenedSamples(from: segments, targetStep: targetStep, zoomScale: zoomScale)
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
        let targetStep = max(0.08, min(0.90, 0.85 / max(zoomScale, 0.25)))
        let samples = flattenedSamples(from: segments, targetStep: targetStep, zoomScale: zoomScale)
        guard samples.count >= 2 else { return (0, 0) }
        let tangents = continuousTangents(for: samples, segments: segments)
        let dStart = min(max(tangents[0].x * tangents[1].x + tangents[0].y * tangents[1].y, -1.0), 1.0)
        let lastIdx = samples.count - 1
        let dEnd = min(max(tangents[lastIdx - 1].x * tangents[lastIdx].x + tangents[lastIdx - 1].y * tangents[lastIdx].y, -1.0), 1.0)
        return (acos(dStart) * 180.0 / .pi, acos(dEnd) * 180.0 / .pi)
    }

    private static func flattenedSamples(
        from segments: [CubicInkSegment],
        targetStep: Double,
        zoomScale: Double = 1.0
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
        let dedupMin = max(0.015, min(0.16, 0.08 / max(zoomScale, 0.25)))
        var totalArc: Double = 0
        for (idx, item) in rawSamples.enumerated() {
            if let prev = samples.last {
                let d = prev.pos.distance(to: item.pos)
                let isLast = (idx == rawSamples.count - 1)
                if d < dedupMin && !isLast { continue }
                if d < dedupMin && isLast && samples.count >= 2 {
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

        // Trim closure overshoot & sample uniformly around loop (closedAtStart pipeline)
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
            guard sFrac >= 0.38 && sFrac <= 0.97 else { continue }
            let tip = pts[i]
            let shaftChord = first.distance(to: tip)
            let shaftPathLen = cum[i]
            let headPathLen = totalLen - shaftPathLen
            guard shaftChord >= 20.0, shaftPathLen > 1.0 else { continue }
            guard (shaftChord / shaftPathLen) >= 0.58 else { continue }
            guard headPathLen >= 5.0, headPathLen <= max(40.0, shaftChord * 0.95) else { continue }
            guard last.distance(to: tip) <= max(80.0, shaftChord * 0.65), last.distance(to: first) >= shaftChord * 0.28 else { continue }

            // Local tangent near tip (covers both straight shafts and curved arc shafts cleanly)
            let prevRefIdx = max(0, i - max(1, i / 4))
            let tipTan = (tip - pts[prevRefIdx]).lengthSquared > 1e-6
                ? (tip - pts[prevRefIdx]).normalized()
                : (tip - first).normalized()

            let wingVec = last - tip
            if wingVec.length >= 5.0 {
                let wingDir = wingVec.normalized()
                let dotBack = -(tipTan.x * wingDir.x + tipTan.y * wingDir.y)
                if dotBack > 0.12 && dotBack < 0.99 {
                    let score = shaftChord - abs(dotBack - 0.72) * 10.0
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
                if proj < -2.5 { reverseOk = true }
                maxHeadDist = max(maxHeadDist, dv.length)
            }
            if reverseOk && maxHeadDist >= 6.0 && maxHeadDist <= min(88.0, max(28.0, shaftChord * 0.65)) {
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
