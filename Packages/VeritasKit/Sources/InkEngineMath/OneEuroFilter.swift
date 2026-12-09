import Foundation
import DocumentModel

/// Scalar Low-Pass Filter used inside the One-Euro pipeline.
public struct LowPassFilter: Sendable {
    private var hasValue = false
    public private(set) var rawValue: Double = 0
    public private(set) var smoothedValue: Double = 0

    public init() {}

    public mutating func filter(_ value: Double, alpha: Double) -> Double {
        let a = min(max(alpha, 0.0001), 1.0)
        if !hasValue {
            hasValue = true
            rawValue = value
            smoothedValue = value
            return value
        }
        rawValue = value
        smoothedValue = a * value + (1.0 - a) * smoothedValue
        return smoothedValue
    }

    public mutating func reset() {
        hasValue = false
        rawValue = 0
        smoothedValue = 0
    }
}

/// Real-time 1D One-Euro filter (Casiez et al.) eliminating micro-jitter without rubber-banding.
public struct OneEuroScalarFilter: Sendable {
    public var minCutoff: Double
    public var beta: Double
    public var dCutoff: Double

    private var xFilter = LowPassFilter()
    private var dxFilter = LowPassFilter()
    private var lastTime: TimeInterval?

    public init(minCutoff: Double = 3.2, beta: Double = 0.025, dCutoff: Double = 1.0) {
        self.minCutoff = minCutoff
        self.beta = beta
        self.dCutoff = dCutoff
    }

    private static func alpha(cutoff: Double, dt: Double) -> Double {
        let tau = 1.0 / (2.0 * Double.pi * max(cutoff, 0.001))
        return 1.0 / (1.0 + tau / max(dt, 1e-5))
    }

    public mutating func filter(_ value: Double, timestamp: TimeInterval) -> Double {
        guard let prevTime = lastTime else {
            lastTime = timestamp
            _ = xFilter.filter(value, alpha: 1.0)
            _ = dxFilter.filter(0.0, alpha: 1.0)
            return value
        }

        let dt = max(timestamp - prevTime, 1.0 / 240.0)
        lastTime = timestamp

        let dx = (value - xFilter.rawValue) / dt
        let edx = dxFilter.filter(dx, alpha: Self.alpha(cutoff: dCutoff, dt: dt))
        let cutoff = minCutoff + beta * abs(edx)
        return xFilter.filter(value, alpha: Self.alpha(cutoff: cutoff, dt: dt))
    }

    public mutating func reset() {
        lastTime = nil
        xFilter.reset()
        dxFilter.reset()
    }
}

/// Time-duration trapezoidal wobble smoother (inspired by google/ink-stroke-modeler) using view-space speed_floor/speed_ceiling.
public struct TimeWindowWobbleSmoother: Sendable {
    private struct TimedSample: Sendable {
        var pos: Vec2
        var weightedMidPos: Vec2
        var dt: Double
        var timestamp: TimeInterval
    }

    private var samples: [TimedSample] = []
    private var weightedPosSum: Vec2 = .zero
    private var durationSum: Double = 0

    public init() {}

    public mutating func update(
        position: Vec2,
        timestamp: TimeInterval,
        zoomScale: Double,
        timeout: TimeInterval,
        speedFloor: Double,
        speedCeiling: Double
    ) -> Vec2 {
        let winTimeout = max(timeout, 0.004)
        let z = max(zoomScale, 0.25)

        if samples.isEmpty {
            samples.append(TimedSample(pos: position, weightedMidPos: .zero, dt: 0, timestamp: timestamp))
            weightedPosSum = .zero
            durationSum = 0
            return position
        }

        let prev = samples[samples.count - 1]
        let rawDt = timestamp - prev.timestamp
        if rawDt < 0 || rawDt > max(winTimeout * 2.5, 0.14) {
            samples = [TimedSample(pos: position, weightedMidPos: .zero, dt: 0, timestamp: timestamp)]
            weightedPosSum = .zero
            durationSum = 0
            return position
        }

        // Trapezoidal segment-midpoint integration eliminates odd-sample aliasing across 60/120/240Hz rates
        let entry = TimedSample(
            pos: position,
            weightedMidPos: (prev.pos + position) * (0.5 * rawDt),
            dt: rawDt,
            timestamp: timestamp
        )
        samples.append(entry)
        weightedPosSum = weightedPosSum + entry.weightedMidPos
        durationSum += entry.dt

        while samples.count > 1 && samples[0].timestamp < (timestamp - winTimeout) {
            let dropped = samples.removeFirst()
            weightedPosSum = weightedPosSum - dropped.weightedMidPos
            durationSum -= dropped.dt
        }

        let spanDt = timestamp - samples[0].timestamp
        guard durationSum > 1e-6, spanDt > 1e-6 else {
            return position
        }
        let avgPos = weightedPosSum * (1.0 / durationSum)
        // Net window chord speed in view space distinguishes genuine fast strokes from sideways jitter
        let netViewSpeed = (samples[0].pos.distance(to: position) / spanDt) * z
        let span = max(speedCeiling - speedFloor, 1.0)
        let t = min(max((netViewSpeed - speedFloor) / span, 0.0), 1.0)
        return Vec2(
            avgPos.x + (position.x - avgPos.x) * t,
            avgPos.y + (position.y - avgPos.y) * t
        )
    }

    public mutating func reset() {
        samples.removeAll()
        weightedPosSum = .zero
        durationSum = 0
    }
}

/// 2D point + force smoother using isotropic 2D One-Euro filtering (coupled X/Y speed prevents circle squaring) + optional time-windowed wobble smoother.
public struct StrokePointFilter2D: Sendable {
    private var minCutoff: Double
    private var beta: Double
    private var dCutoff: Double
    private var wobbleSmoother = TimeWindowWobbleSmoother()
    private var xRawFilter = LowPassFilter()
    private var yRawFilter = LowPassFilter()
    private var dxFilter = LowPassFilter()
    private var dyFilter = LowPassFilter()
    private var lastPosTime: TimeInterval?
    private var fFilter: OneEuroScalarFilter
    private var aFilter: OneEuroScalarFilter
    private var recentPositions: [(pos: Vec2, timestamp: TimeInterval)] = []

    /// Notability DataProviderSmooth 8ms rolling average window.
    private let smoothWindowSeconds: TimeInterval = 0.008

    public init(minCutoff: Double = 3.2, beta: Double = 0.025, dCutoff: Double = 1.0) {
        self.minCutoff = minCutoff
        self.beta = beta
        self.dCutoff = dCutoff
        self.fFilter = OneEuroScalarFilter(minCutoff: 5.0, beta: 0.01, dCutoff: 1.0)
        self.aFilter = OneEuroScalarFilter(minCutoff: 7.5, beta: 0.02, dCutoff: 1.0)
    }

    public mutating func updateParameters(minCutoff: Double, beta: Double, dCutoff: Double) {
        self.minCutoff = minCutoff
        self.beta = beta
        self.dCutoff = dCutoff
    }

    private static func smoothingAlpha(cutoff: Double, dt: Double) -> Double {
        let tau = 1.0 / (2.0 * Double.pi * max(cutoff, 0.001))
        return 1.0 / (1.0 + tau / max(dt, 1e-5))
    }

    public mutating func filter(
        sample: StrokeInputSample,
        stabilizationStrength: Double,
        zoomScale: Double = 1.0,
        enableWobbleSmoother: Bool = false,
        wobbleTimeoutSeconds: Double = 0.055,
        wobbleSpeedFloor: Double = 55.0,
        wobbleSpeedCeiling: Double = 145.0
    ) -> StrokeInputSample {
        // 0. Optional duration-weighted wobble smoother before One-Euro filtering (default OFF)
        let z = max(zoomScale, 0.25)
        let inputPos: Vec2
        if enableWobbleSmoother {
            inputPos = wobbleSmoother.update(
                position: sample.position,
                timestamp: sample.timestamp,
                zoomScale: z,
                timeout: wobbleTimeoutSeconds,
                speedFloor: wobbleSpeedFloor,
                speedCeiling: wobbleSpeedCeiling
            )
        } else {
            inputPos = sample.position
        }

        // 1. Isotropic 2D One-Euro cutoff (single scalar 2D speed avoids axis-dependent squaring on circles/loops)
        let s = min(max(stabilizationStrength, 0.0), 1.0)
        let adaptiveCutoff = max(4.5, minCutoff * (1.68 - s * 0.06))
        let euroPoint: Vec2
        if let prevTime = lastPosTime {
            let dt = max(sample.timestamp - prevTime, 1.0 / 240.0)
            lastPosTime = sample.timestamp
            let dAlpha = Self.smoothingAlpha(cutoff: dCutoff, dt: dt)
            let edx = dxFilter.filter((inputPos.x - xRawFilter.rawValue) / dt, alpha: dAlpha)
            let edy = dyFilter.filter((inputPos.y - yRawFilter.rawValue) / dt, alpha: dAlpha)
            // Use screen-space speed for adaptive One-Euro cutoff so zoom level keeps identical corner response
            let speed2D = hypot(edx, edy) * z
            let cutoff = adaptiveCutoff + beta * speed2D
            let alpha = Self.smoothingAlpha(cutoff: cutoff, dt: dt)
            let fx = xRawFilter.filter(inputPos.x, alpha: alpha)
            let fy = yRawFilter.filter(inputPos.y, alpha: alpha)
            euroPoint = Vec2(fx, fy)
        } else {
            lastPosTime = sample.timestamp
            let fx = xRawFilter.filter(inputPos.x, alpha: 1.0)
            let fy = yRawFilter.filter(inputPos.y, alpha: 1.0)
            _ = dxFilter.filter(0.0, alpha: 1.0)
            _ = dyFilter.filter(0.0, alpha: 1.0)
            euroPoint = Vec2(fx, fy)
        }

        let ff = fFilter.filter(sample.force, timestamp: sample.timestamp)
        let fa = min(max(aFilter.filter(sample.altitude, timestamp: sample.timestamp), 0.10), Double.pi * 0.5)

        // Reset rolling window across acute direction reversals (> ~70 deg) scaled cleanly to zoom
        let cornerMinSq = max(0.002, 0.12 / (z * z))
        if recentPositions.count >= 2 {
            let p1 = recentPositions[recentPositions.count - 1].pos
            let p0 = recentPositions[recentPositions.count - 2].pos
            let v0 = p1 - p0
            let v1 = euroPoint - p1
            if v0.lengthSquared > cornerMinSq && v1.lengthSquared > cornerMinSq {
                let u0 = v0.normalized()
                let u1 = v1.normalized()
                if (u0.x * u1.x + u0.y * u1.y) < 0.35 {
                    recentPositions.removeAll(keepingCapacity: true)
                }
            }
        }

        // 2. Mild rolling micro-jitter blend (< 1% curvature shrink on small R=15pt circles)
        recentPositions.append((euroPoint, sample.timestamp))
        if recentPositions.count > 4 {
            recentPositions.removeFirst(recentPositions.count - 4)
        }
        let blendWeight = 0.04 + s * 0.05
        let finalPos: Vec2
        let windowSec = smoothWindowSeconds + s * 0.003
        let windowed = recentPositions.filter { (sample.timestamp - $0.timestamp) <= windowSec }
        if windowed.count >= 2 {
            var wSum = 0.0
            var acc = Vec2.zero
            for (idx, item) in windowed.enumerated() {
                let w = Double(idx + 1)
                acc = acc + item.pos * w
                wSum += w
            }
            let smoothedPos = acc * (1.0 / max(wSum, 1.0))
            finalPos = Vec2(
                euroPoint.x * (1.0 - blendWeight) + smoothedPos.x * blendWeight,
                euroPoint.y * (1.0 - blendWeight) + smoothedPos.y * blendWeight
            )
        } else {
            finalPos = euroPoint
        }

        return StrokeInputSample(
            position: finalPos,
            timestamp: sample.timestamp,
            force: ff,
            altitude: fa,
            azimuth: sample.azimuth,
            isPredicted: sample.isPredicted,
            estimationIndex: sample.estimationIndex
        )
    }

    public mutating func reset() {
        lastPosTime = nil
        wobbleSmoother.reset()
        xRawFilter.reset()
        yRawFilter.reset()
        dxFilter.reset()
        dyFilter.reset()
        fFilter.reset()
        aFilter.reset()
        recentPositions.removeAll()
    }
}

/// Velocity smoother mirroring Notability InkCurveBuilderClassic (4-sample window + deceleration freeze).
public struct VelocitySmoother: Sendable {
    private var window: [Double] = []
    private var lastClampedMultiplier: Double = 0
    private var emaSpeed: Double = 0

    public init() {}

    public mutating func smooth(
        multiplier: Double,
        screenSpeed: Double = 400.0,
        allowFreeze: Bool = false
    ) -> Double {
        if emaSpeed <= 0 {
            emaSpeed = max(screenSpeed, 0.0)
        } else {
            // Fast rise on acceleration, slow decay on deceleration so stopping before lift-off freezes width instead of swelling
            let alpha = screenSpeed >= emaSpeed ? 0.30 : 0.02
            emaSpeed += (screenSpeed - emaSpeed) * alpha
        }

        let clamped: Double
        if lastClampedMultiplier > 0 {
            let isWidening = multiplier > lastClampedMultiplier
            let moveScale: Double
            if isWidening && allowFreeze && emaSpeed > 80.0 {
                let rel = screenSpeed / emaSpeed
                let norm = min(max((rel - 0.85) / 0.15, 0.0), 1.0)
                moveScale = norm * norm
            } else {
                moveScale = 1.0
            }
            let allowGrow = isWidening ? moveScale : 1.0
            let low = lastClampedMultiplier * 0.8
            let high = lastClampedMultiplier * (1.0 + 0.25 * allowGrow)
            let bounded = min(max(multiplier, low), high)
            clamped = isWidening
                ? lastClampedMultiplier + (bounded - lastClampedMultiplier) * moveScale
                : bounded
        } else {
            clamped = multiplier
        }
        lastClampedMultiplier = clamped
        window.append(clamped)
        if window.count > 4 {
            window.removeFirst(window.count - 4)
        }
        let total = window.reduce(0.0, +)
        return total / Double(window.count)
    }

    public mutating func reset() {
        window.removeAll()
        lastClampedMultiplier = 0
        emaSpeed = 0
    }
}
