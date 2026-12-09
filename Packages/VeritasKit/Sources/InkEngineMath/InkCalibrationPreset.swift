import Foundation
import DocumentModel

/// Live-tunable calibration preset matching Notability 16.15 stroke math.
public struct InkCalibrationPreset: Codable, Hashable, Sendable {
    /// Non-linear exponent applied to normalized Apple Pencil force (1.0 = linear, >1 softens light touches).
    public var pressureExponent: Double
    /// How strongly Apple Pencil pressure modulates fountain pen width (0.0 = pure velocity like Notability, 1.0 = full pressure).
    public var forceWidthInfluence: Double
    /// Minimum width multiplier at high speed for small/classic nibs (1pt baseline).
    public var minWidthRatio: Double
    /// Maximum width multiplier at rest for small/classic nibs (1pt baseline).
    public var maxWidthRatio: Double
    /// Minimum width multiplier at high speed interpolated for large nibs (legacy 30pt baseline).
    public var largeNibMinWidthRatio: Double
    /// Maximum width multiplier at rest interpolated for large nibs (legacy 30pt baseline).
    public var largeNibMaxWidthRatio: Double
    /// Weight of stroke velocity thinning in Fountain / Classic mode (Notability default: 0.62).
    public var velocityInfluenceWeight: Double
    /// Velocity ceiling in pt/s where thinning reaches maximum (Notability constant: 700.0 pt/s).
    public var velocityReferenceCeiling: Double
    /// One-Euro minimum cutoff frequency in Hz (lower = smoother slow strokes, higher = snappier).
    public var oneEuroMinCutoff: Double
    /// One-Euro speed slope beta (higher = reduces lag during fast strokes).
    public var oneEuroBeta: Double
    /// One-Euro derivative filter cutoff in Hz.
    public var oneEuroDerivativeCutoff: Double
    /// Temporal smoothing slider (0.0 = raw coalesced points, 1.0 = maximum stabilization).
    public var stabilizationStrength: Double
    /// Entry taper distance in points (ballpoint) or multiples of stroke width (fountain/calligraphy, ~0.5x width).
    public var taperStartLength: Double
    /// Exit lift-off taper distance in points (ballpoint) or multiples of stroke width (fountain/calligraphy, ~1.0x width).
    public var taperEndLength: Double
    /// Enables time-windowed WobbleSmoother (speed_floor..speed_ceiling in view pt/s) before One-Euro filtering (default OFF).
    public var enableWobbleSmoother: Bool
    /// Time window duration in seconds for WobbleSmoother (default 55 ms).
    public var wobbleTimeoutSeconds: Double
    /// View-space speed floor (pt/s) at or below which full wobble smoothing applies.
    public var wobbleSpeedFloor: Double
    /// View-space speed ceiling (pt/s) at or above which wobble smoothing drops to 0 (raw responsiveness).
    public var wobbleSpeedCeiling: Double
    /// Render UIKit/Apple Pencil predictedTouches on a transient Metal pass to eliminate latency.
    public var enablePredictedTouches: Bool
    /// Scale factor mapping Notability legacy 768pt coordinates to 612pt paper (612 / 768 = 0.796875).
    public var pageWidthScaleFactor: Double

    public init(
        pressureExponent: Double = 1.0,
        forceWidthInfluence: Double = 0.0,
        minWidthRatio: Double = 0.46,
        maxWidthRatio: Double = 1.24,
        largeNibMinWidthRatio: Double = 0.75,
        largeNibMaxWidthRatio: Double = 1.00,
        velocityInfluenceWeight: Double = 0.62,
        velocityReferenceCeiling: Double = 1000.0,
        oneEuroMinCutoff: Double = 5.2,
        oneEuroBeta: Double = 0.032,
        oneEuroDerivativeCutoff: Double = 1.4,
        stabilizationStrength: Double = 0.12,
        taperStartLength: Double = 0.5,
        taperEndLength: Double = 1.2,
        enableWobbleSmoother: Bool = false,
        wobbleTimeoutSeconds: Double = 0.055,
        wobbleSpeedFloor: Double = 55.0,
        wobbleSpeedCeiling: Double = 145.0,
        enablePredictedTouches: Bool = true,
        pageWidthScaleFactor: Double = 612.0 / 768.0
    ) {
        self.pressureExponent = pressureExponent
        self.forceWidthInfluence = forceWidthInfluence
        self.minWidthRatio = minWidthRatio
        self.maxWidthRatio = maxWidthRatio
        self.largeNibMinWidthRatio = largeNibMinWidthRatio
        self.largeNibMaxWidthRatio = largeNibMaxWidthRatio
        self.velocityInfluenceWeight = velocityInfluenceWeight
        self.velocityReferenceCeiling = velocityReferenceCeiling
        self.oneEuroMinCutoff = oneEuroMinCutoff
        self.oneEuroBeta = oneEuroBeta
        self.oneEuroDerivativeCutoff = oneEuroDerivativeCutoff
        self.stabilizationStrength = stabilizationStrength
        self.taperStartLength = taperStartLength
        self.taperEndLength = taperEndLength
        self.enableWobbleSmoother = enableWobbleSmoother
        self.wobbleTimeoutSeconds = wobbleTimeoutSeconds
        self.wobbleSpeedFloor = wobbleSpeedFloor
        self.wobbleSpeedCeiling = wobbleSpeedCeiling
        self.enablePredictedTouches = enablePredictedTouches
        self.pageWidthScaleFactor = pageWidthScaleFactor
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = InkCalibrationPreset.notabilityDefault
        self.pressureExponent = try c.decodeIfPresent(Double.self, forKey: .pressureExponent) ?? d.pressureExponent
        self.forceWidthInfluence = try c.decodeIfPresent(Double.self, forKey: .forceWidthInfluence) ?? d.forceWidthInfluence
        self.minWidthRatio = try c.decodeIfPresent(Double.self, forKey: .minWidthRatio) ?? d.minWidthRatio
        self.maxWidthRatio = try c.decodeIfPresent(Double.self, forKey: .maxWidthRatio) ?? d.maxWidthRatio
        self.largeNibMinWidthRatio = try c.decodeIfPresent(Double.self, forKey: .largeNibMinWidthRatio) ?? d.largeNibMinWidthRatio
        self.largeNibMaxWidthRatio = try c.decodeIfPresent(Double.self, forKey: .largeNibMaxWidthRatio) ?? d.largeNibMaxWidthRatio
        self.velocityInfluenceWeight = try c.decodeIfPresent(Double.self, forKey: .velocityInfluenceWeight) ?? d.velocityInfluenceWeight
        self.velocityReferenceCeiling = try c.decodeIfPresent(Double.self, forKey: .velocityReferenceCeiling) ?? d.velocityReferenceCeiling
        self.oneEuroMinCutoff = try c.decodeIfPresent(Double.self, forKey: .oneEuroMinCutoff) ?? d.oneEuroMinCutoff
        self.oneEuroBeta = try c.decodeIfPresent(Double.self, forKey: .oneEuroBeta) ?? d.oneEuroBeta
        self.oneEuroDerivativeCutoff = try c.decodeIfPresent(Double.self, forKey: .oneEuroDerivativeCutoff) ?? d.oneEuroDerivativeCutoff
        self.stabilizationStrength = try c.decodeIfPresent(Double.self, forKey: .stabilizationStrength) ?? d.stabilizationStrength
        self.taperStartLength = try c.decodeIfPresent(Double.self, forKey: .taperStartLength) ?? d.taperStartLength
        self.taperEndLength = try c.decodeIfPresent(Double.self, forKey: .taperEndLength) ?? d.taperEndLength
        self.enableWobbleSmoother = try c.decodeIfPresent(Bool.self, forKey: .enableWobbleSmoother) ?? d.enableWobbleSmoother
        self.wobbleTimeoutSeconds = try c.decodeIfPresent(Double.self, forKey: .wobbleTimeoutSeconds) ?? d.wobbleTimeoutSeconds
        self.wobbleSpeedFloor = try c.decodeIfPresent(Double.self, forKey: .wobbleSpeedFloor) ?? d.wobbleSpeedFloor
        self.wobbleSpeedCeiling = try c.decodeIfPresent(Double.self, forKey: .wobbleSpeedCeiling) ?? d.wobbleSpeedCeiling
        self.enablePredictedTouches = try c.decodeIfPresent(Bool.self, forKey: .enablePredictedTouches) ?? d.enablePredictedTouches
        self.pageWidthScaleFactor = try c.decodeIfPresent(Double.self, forKey: .pageWidthScaleFactor) ?? d.pageWidthScaleFactor
    }

    public static let notabilityDefault = InkCalibrationPreset()

    /// 12 canonical Notability pen widths scaled for US Letter 612pt paper (legacy * 0.796875).
    public static let notabilityPenWidths: [Double] = [
        1.133014, 1.59375, 2.390625, 3.1875, 3.984375, 4.78125,
        5.976562, 7.96875, 9.5625, 11.953125, 15.9375, 23.90625
    ]

    /// Quick 3 size dots matching toolbar sub-tray in IMG_0250 & IMG_0251.
    public static let quickPenSizes: [Double] = [1.59375, 3.1875, 5.976562]

    /// Highlighter width dots.
    public static let quickHighlighterSizes: [Double] = [9.5625, 15.9375, 23.90625]

    /// Full 12 sizes for Tape, Eraser & Pointer width parity matching Pen.
    public static let notabilityTapeWidths: [Double] = [
        8.0, 11.0, 14.0, 18.0, 22.0, 24.0,
        28.0, 32.0, 36.0, 42.0, 48.0, 56.0
    ]

    public static let notabilityEraserRadii: [Double] = [
        4.0, 6.0, 8.0, 10.0, 12.0, 14.0,
        18.0, 22.0, 26.0, 32.0, 38.0, 46.0
    ]

    public static let notabilityPointerWidths: [Double] = [
        2.5, 3.5, 4.5, 5.5, 7.0, 8.5,
        10.0, 12.0, 14.0, 16.0, 20.0, 24.0
    ]

    /// Generates clean copy-pasteable preset text for the HUD "Copy Preset" button.
    public func formattedPresetReport() -> String {
        let f: (Double, Int) -> String = { val, digits in
            String(format: "%.\(digits)f", val)
        }
        return """
        Veritas Ink Calibration Preset:
        - pressureExponent: \(f(pressureExponent, 3))
        - forceWidthInfluence: \(f(forceWidthInfluence, 3))
        - minWidthRatio: \(f(minWidthRatio, 3))
        - maxWidthRatio: \(f(maxWidthRatio, 3))
        - largeNibMinWidthRatio: \(f(largeNibMinWidthRatio, 3))
        - largeNibMaxWidthRatio: \(f(largeNibMaxWidthRatio, 3))
        - velocityInfluenceWeight: \(f(velocityInfluenceWeight, 3))
        - velocityReferenceCeiling: \(f(velocityReferenceCeiling, 1))
        - oneEuroMinCutoff: \(f(oneEuroMinCutoff, 3))
        - oneEuroBeta: \(f(oneEuroBeta, 4))
        - stabilizationStrength: \(f(stabilizationStrength, 2))
        - taperStartLength: \(f(taperStartLength, 2))x width
        - taperEndLength: \(f(taperEndLength, 2))x width
        - enableWobbleSmoother: \(enableWobbleSmoother)
        - wobbleTimeoutSeconds: \(f(wobbleTimeoutSeconds, 3))
        - wobbleSpeedFloor: \(f(wobbleSpeedFloor, 1))
        - wobbleSpeedCeiling: \(f(wobbleSpeedCeiling, 1))
        - enablePredictedTouches: \(enablePredictedTouches)
        """
    }
}
