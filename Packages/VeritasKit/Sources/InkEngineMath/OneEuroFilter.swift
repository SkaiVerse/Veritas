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

/// 2D point + force smoother combining Notability's 8ms 3-sample temporal window with One-Euro filtering.
public struct StrokePointFilter2D: Sendable {
    private var xFilter: OneEuroScalarFilter
    private var yFilter: OneEuroScalarFilter
    private var fFilter: OneEuroScalarFilter
    private var aFilter: OneEuroScalarFilter
    private var recentPositions: [(pos: Vec2, timestamp: TimeInterval)] = []

    /// Notability DataProviderSmooth 8ms rolling average window.
    private let smoothWindowSeconds: TimeInterval = 0.008

    public init(minCutoff: Double = 3.2, beta: Double = 0.025, dCutoff: Double = 1.0) {
        self.xFilter = OneEuroScalarFilter(minCutoff: minCutoff, beta: beta, dCutoff: dCutoff)
        self.yFilter = OneEuroScalarFilter(minCutoff: minCutoff, beta: beta, dCutoff: dCutoff)
        self.fFilter = OneEuroScalarFilter(minCutoff: 5.0, beta: 0.01, dCutoff: 1.0)
        self.aFilter = OneEuroScalarFilter(minCutoff: 7.5, beta: 0.02, dCutoff: 1.0)
    }

    public mutating func updateParameters(minCutoff: Double, beta: Double, dCutoff: Double) {
        xFilter.minCutoff = minCutoff
        xFilter.beta = beta
        xFilter.dCutoff = dCutoff
        yFilter.minCutoff = minCutoff
        yFilter.beta = beta
        yFilter.dCutoff = dCutoff
    }

    public mutating func filter(sample: StrokeInputSample, stabilizationStrength: Double) -> StrokeInputSample {
        // 1. Dynamic One-Euro cutoff tuned to stabilizationStrength so Low stays locked under the nib on curves
        let s = min(max(stabilizationStrength, 0.0), 1.0)
        let adaptiveCutoff = max(2.8, xFilter.minCutoff * (1.42 - s * 0.42))
        let savedMinCutoff = xFilter.minCutoff
        xFilter.minCutoff = adaptiveCutoff
        yFilter.minCutoff = adaptiveCutoff

        let fx = xFilter.filter(sample.position.x, timestamp: sample.timestamp)
        let fy = yFilter.filter(sample.position.y, timestamp: sample.timestamp)
        xFilter.minCutoff = savedMinCutoff
        yFilter.minCutoff = savedMinCutoff

        let ff = fFilter.filter(sample.force, timestamp: sample.timestamp)
        let fa = min(max(aFilter.filter(sample.altitude, timestamp: sample.timestamp), 0.10), Double.pi * 0.5)
        let euroPoint = Vec2(fx, fy)

        // 2. Crisp near-zero lag on Low -> gentle weighted damping at higher stabilization (curve smoothness handled cleanly by arc-length fairing)
        recentPositions.append((euroPoint, sample.timestamp))
        if recentPositions.count > 4 {
            recentPositions.removeFirst(recentPositions.count - 4)
        }
        let blendWeight = 0.06 + s * 0.50
        let finalPos: Vec2
        let windowSec = smoothWindowSeconds + s * 0.008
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
        xFilter.reset()
        yFilter.reset()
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
