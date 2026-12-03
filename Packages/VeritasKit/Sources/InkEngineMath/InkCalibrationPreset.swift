import Foundation
import DocumentModel

/// Live-tunable calibration preset matching Notability 16.15 stroke math.
public struct InkCalibrationPreset: Codable, Hashable, Sendable {
    /// Non-linear exponent applied to normalized Apple Pencil force (1.0 = linear, >1 softens light touches).
    public var pressureExponent: Double
    /// Minimum width multiplier at high speed / light touch (1pt classic nib uses 0.27...0.60 by baseWidth).
    public var minWidthRatio: Double
    /// Maximum width multiplier at rest / heavy press (1pt classic nib uses 1.30...1.00 by baseWidth).
    public var maxWidthRatio: Double
    /// Weight of stroke velocity thinning in Fountain / Classic mode (Notability default: 0.80).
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
    /// Entry taper distance in points for crisp stroke starts.
    public var taperStartLength: Double
    /// Exit lift-off taper distance in points for flicks (crossing 't', dotting 'i').
    public var taperEndLength: Double
    /// Render UIKit/Apple Pencil predictedTouches on a transient Metal pass to eliminate latency.
    public var enablePredictedTouches: Bool
    /// Scale factor mapping Notability legacy 768pt coordinates to 612pt paper (612 / 768 = 0.796875).
    public var pageWidthScaleFactor: Double

    public init(
        pressureExponent: Double = 1.25,
        minWidthRatio: Double = 0.27,
        maxWidthRatio: Double = 1.30,
        velocityInfluenceWeight: Double = 0.80,
        velocityReferenceCeiling: Double = 700.0,
        oneEuroMinCutoff: Double = 3.2,
        oneEuroBeta: Double = 0.025,
        oneEuroDerivativeCutoff: Double = 1.0,
        stabilizationStrength: Double = 0.35,
        taperStartLength: Double = 8.0,
        taperEndLength: Double = 14.0,
        enablePredictedTouches: Bool = true,
        pageWidthScaleFactor: Double = 612.0 / 768.0
    ) {
        self.pressureExponent = pressureExponent
        self.minWidthRatio = minWidthRatio
        self.maxWidthRatio = maxWidthRatio
        self.velocityInfluenceWeight = velocityInfluenceWeight
        self.velocityReferenceCeiling = velocityReferenceCeiling
        self.oneEuroMinCutoff = oneEuroMinCutoff
        self.oneEuroBeta = oneEuroBeta
        self.oneEuroDerivativeCutoff = oneEuroDerivativeCutoff
        self.stabilizationStrength = stabilizationStrength
        self.taperStartLength = taperStartLength
        self.taperEndLength = taperEndLength
        self.enablePredictedTouches = enablePredictedTouches
        self.pageWidthScaleFactor = pageWidthScaleFactor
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

    /// Generates clean copy-pasteable preset text for the HUD "Copy Preset" button.
    public func formattedPresetReport() -> String {
        let f: (Double, Int) -> String = { val, digits in
            String(format: "%.\(digits)f", val)
        }
        return """
        Veritas Ink Calibration Preset:
        - pressureExponent: \(f(pressureExponent, 3))
        - minWidthRatio: \(f(minWidthRatio, 3))
        - maxWidthRatio: \(f(maxWidthRatio, 3))
        - velocityInfluenceWeight: \(f(velocityInfluenceWeight, 3))
        - velocityReferenceCeiling: \(f(velocityReferenceCeiling, 1))
        - oneEuroMinCutoff: \(f(oneEuroMinCutoff, 3))
        - oneEuroBeta: \(f(oneEuroBeta, 4))
        - stabilizationStrength: \(f(stabilizationStrength, 2))
        - taperStartLength: \(f(taperStartLength, 1))
        - taperEndLength: \(f(taperEndLength, 1))
        - enablePredictedTouches: \(enablePredictedTouches)
        """
    }
}
