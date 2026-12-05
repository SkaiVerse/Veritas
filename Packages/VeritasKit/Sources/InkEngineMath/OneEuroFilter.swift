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
        // 1. Cascaded Notability temporal pre-window (8ms..22ms) feeds de-jittered input into One-Euro
        //    so nib quantization doesn't inflate velocity derivative while 0% begins smooth and 100% flows deeply.
        let s = min(max(stabilizationStrength, 0.0), 1.0)
        recentPositions.append((sample.position, sample.timestamp))
        if recentPositions.count > 12 {
            recentPositions.removeFirst(recentPositions.count - 12)
        }

        let n = recentPositions.count
        let windowSec = smoothWindowSeconds + s * 0.014
        let windowed = recentPositions.filter { (sample.timestamp - $0.timestamp) <= windowSec }
        let inputPos: Vec2
        if windowed.count >= 2 {
            var wSum = 0.0
            var acc = Vec2.zero
            for (idx, item) in windowed.enumerated() {
                let w = pow(Double(idx + 1), 1.1)
                acc = acc + item.pos * w
                wSum += w
            }
            let smoothedRaw = acc * (1.0 / max(wSum, 1.0))
            let rawBlend = 0.38 + s * 0.36
            inputPos = Vec2(
                sample.position.x * (1.0 - rawBlend) + smoothedRaw.x * rawBlend,
                sample.position.y * (1.0 - rawBlend) + smoothedRaw.y * rawBlend
            )
        } else {
            inputPos = sample.position
        }

        // Fast initial settling across the first few samples sheds step-0 landing noise quickly before ramping smoothing
        let warmupWeights = [0.15, 0.25, 0.45, 0.65, 0.85, 0.95]
        let onsetBoosts = [1.0, 2.8, 1.8, 1.35, 1.15, 1.05]
        let warmupFactor = n <= warmupWeights.count ? warmupWeights[n - 1] : 1.0
        let onsetBoost = n <= onsetBoosts.count ? onsetBoosts[n - 1] : 1.0
        let sEff = s * warmupFactor

        let adaptiveCutoff = max(1.05, xFilter.minCutoff * (0.92 - sEff * 0.58) * onsetBoost)
        let savedMinCutoff = xFilter.minCutoff
        let savedBeta = xFilter.beta
        xFilter.minCutoff = adaptiveCutoff
        yFilter.minCutoff = adaptiveCutoff
        let adaptiveBeta = max(0.012, savedBeta * (0.95 - sEff * 0.35))
        xFilter.beta = adaptiveBeta
        yFilter.beta = adaptiveBeta

        let fx = xFilter.filter(inputPos.x, timestamp: sample.timestamp)
        let fy = yFilter.filter(inputPos.y, timestamp: sample.timestamp)
        xFilter.minCutoff = savedMinCutoff
        yFilter.minCutoff = savedMinCutoff
        xFilter.beta = savedBeta
        yFilter.beta = savedBeta

        let ff = fFilter.filter(sample.force, timestamp: sample.timestamp)
        let fa = min(max(aFilter.filter(sample.altitude, timestamp: sample.timestamp), 0.10), Double.pi * 0.5)
        let finalPos = Vec2(fx, fy)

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
