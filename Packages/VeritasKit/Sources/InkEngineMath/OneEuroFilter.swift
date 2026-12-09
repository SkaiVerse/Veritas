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

/// 2D point + force smoother using isotropic 2D One-Euro filtering (coupled X/Y speed prevents circle squaring) + sharp-corner guard.
public struct StrokePointFilter2D: Sendable {
    private var minCutoff: Double
    private var beta: Double
    private var dCutoff: Double
    private var xRawFilter = LowPassFilter()
    private var yRawFilter = LowPassFilter()
    private var dxFilter = LowPassFilter()
    private var dyFilter = LowPassFilter()
    private var lastPosTime: TimeInterval?
    private var hasVelocitySample = false
    private var fFilter: OneEuroScalarFilter
    private var aFilter: OneEuroScalarFilter
    private var recentPositions: [(pos: Vec2, timestamp: TimeInterval)] = []

    /// Notability DataProviderSmooth 8ms rolling average window.
    private let smoothWindowSeconds: TimeInterval = 0.008

    public init(minCutoff: Double = 5.5, beta: Double = 0.006, dCutoff: Double = 1.6) {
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

    public mutating func filter(sample: StrokeInputSample, stabilizationStrength: Double) -> StrokeInputSample {
        // 1. Isotropic 2D One-Euro cutoff strongly scaled by stabilization: ~5.5 Hz at 0% -> ~2.75 Hz at 100%.
        let s = min(max(stabilizationStrength, 0.0), 1.0)
        let adaptiveCutoff = max(1.5, minCutoff * (1.0 - s * 0.50))
        let euroPoint: Vec2
        if let prevTime = lastPosTime {
            let dt = max(sample.timestamp - prevTime, 1.0 / 240.0)
            lastPosTime = sample.timestamp
            let vx = (sample.position.x - xRawFilter.rawValue) / dt
            let vy = (sample.position.y - yRawFilter.rawValue) / dt
            let edx: Double
            let edy: Double
            if !hasVelocitySample {
                hasVelocitySample = true
                edx = dxFilter.filter(vx, alpha: 1.0)
                edy = dyFilter.filter(vy, alpha: 1.0)
            } else {
                let dAlpha = Self.smoothingAlpha(cutoff: dCutoff, dt: dt)
                edx = dxFilter.filter(vx, alpha: dAlpha)
                edy = dyFilter.filter(vy, alpha: dAlpha)
            }
            let speed2D = hypot(edx, edy)
            let cutoff = adaptiveCutoff + beta * speed2D
            let alpha = Self.smoothingAlpha(cutoff: cutoff, dt: dt)
            let fx = xRawFilter.filter(sample.position.x, alpha: alpha)
            let fy = yRawFilter.filter(sample.position.y, alpha: alpha)
            euroPoint = Vec2(fx, fy)
        } else {
            lastPosTime = sample.timestamp
            hasVelocitySample = false
            let fx = xRawFilter.filter(sample.position.x, alpha: 1.0)
            let fy = yRawFilter.filter(sample.position.y, alpha: 1.0)
            _ = dxFilter.filter(0.0, alpha: 1.0)
            _ = dyFilter.filter(0.0, alpha: 1.0)
            euroPoint = Vec2(fx, fy)
        }

        let ff = fFilter.filter(sample.force, timestamp: sample.timestamp)
        let fa = min(max(aFilter.filter(sample.altitude, timestamp: sample.timestamp), 0.10), Double.pi * 0.5)

        // Reset rolling window across acute direction reversals (> ~70 deg) so sharp corners stay crisp
        if recentPositions.count >= 2 {
            let p1 = recentPositions[recentPositions.count - 1].pos
            let p0 = recentPositions[recentPositions.count - 2].pos
            let v0 = p1 - p0
            let v1 = euroPoint - p1
            if v0.lengthSquared > 0.12 && v1.lengthSquared > 0.12 {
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
        hasVelocitySample = false
        xRawFilter.reset()
        yRawFilter.reset()
        dxFilter.reset()
        dyFilter.reset()
        fFilter.reset()
        aFilter.reset()
        recentPositions.removeAll()
    }
}

/// Velocity smoother mirroring Notability InkCurveBuilderClassic (4-sample window + 0.8x..1.25x clamp).
public struct VelocitySmoother: Sendable {
    private var window: [Double] = []
    private var lastClampedMultiplier: Double = 0

    public init() {}

    public mutating func smooth(multiplier: Double) -> Double {
        let clamped: Double
        if lastClampedMultiplier > 0 {
            let low = lastClampedMultiplier * 0.8
            let high = lastClampedMultiplier * 1.25
            clamped = min(max(multiplier, low), high)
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
    }
}
