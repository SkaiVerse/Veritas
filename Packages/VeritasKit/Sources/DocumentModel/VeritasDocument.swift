import Foundation

// MARK: - Color Representation

public struct ColorRGBA: Codable, Hashable, Sendable {
    public var r: Double
    public var g: Double
    public var b: Double
    public var a: Double

    public init(r: Double, g: Double, b: Double, a: Double = 1.0) {
        self.r = min(max(r, 0), 1)
        self.g = min(max(g, 0), 1)
        self.b = min(max(b, 0), 1)
        self.a = min(max(a, 0), 1)
    }

    public init(hex: String, alpha: Double = 1.0) {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "#", with: "")
        var value: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&value)
        if cleaned.count == 8 {
            self.r = Double((value >> 24) & 0xFF) / 255.0
            self.g = Double((value >> 16) & 0xFF) / 255.0
            self.b = Double((value >> 8) & 0xFF) / 255.0
            self.a = Double(value & 0xFF) / 255.0
        } else {
            self.r = Double((value >> 16) & 0xFF) / 255.0
            self.g = Double((value >> 8) & 0xFF) / 255.0
            self.b = Double(value & 0xFF) / 255.0
            self.a = alpha
        }
    }

    /// Dark-mode "Content matches theme" hue-preserving luminosity inversion
    /// (pure black flips to crisp off-white while chromatic ink preserves hue).
    public func invertedForDarkPaper() -> ColorRGBA {
        let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
        if luminance < 0.08 {
            return ColorRGBA(r: 0.96, g: 0.96, b: 0.97, a: a)
        }
        if luminance > 0.92 {
            return ColorRGBA(r: 0.06, g: 0.06, b: 0.08, a: a)
        }
        let maxC = max(r, max(g, b))
        let minC = min(r, min(g, b))
        // Invert lightness slightly for achromatic grays while preserving chromatic saturation
        if maxC - minC < 0.12 {
            let v = max(0.08, min(0.95, 1.0 - luminance))
            return ColorRGBA(r: v, g: v, b: v, a: a)
        }
        // Boost dark chromatic inks (e.g. deep navy) so they stay crisp & vivid on jet-black paper
        if luminance < 0.34 {
            let boost = min(1.85, 0.38 / max(luminance, 0.06))
            return ColorRGBA(
                r: min(1.0, r * boost + 0.08),
                g: min(1.0, g * boost + 0.08),
                b: min(1.0, b * boost + 0.08),
                a: a
            )
        }
        return self
    }

    public func withAlpha(_ alpha: Double) -> ColorRGBA {
        ColorRGBA(r: r, g: g, b: b, a: alpha)
    }

    public static let black = ColorRGBA(r: 0, g: 0, b: 0, a: 1)
    public static let white = ColorRGBA(r: 1, g: 1, b: 1, a: 1)
    public static let clear = ColorRGBA(r: 0, g: 0, b: 0, a: 0)
    public static let veritasBlue = ColorRGBA(hex: "#006FFF")
    public static let veritasRed = ColorRGBA(hex: "#F05F50")
    public static let veritasGreen = ColorRGBA(hex: "#5FB945")
    public static let highlighterYellow = ColorRGBA(r: 1.0, g: 0.96, b: 0.15, a: 0.42)
}

// MARK: - Geometry Primitives

public struct Vec2: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(_ x: Double = 0, _ y: Double = 0) {
        self.x = x
        self.y = y
    }

    public static let zero = Vec2(0, 0)

    public static func + (lhs: Vec2, rhs: Vec2) -> Vec2 { Vec2(lhs.x + rhs.x, lhs.y + rhs.y) }
    public static func - (lhs: Vec2, rhs: Vec2) -> Vec2 { Vec2(lhs.x - rhs.x, lhs.y - rhs.y) }
    public static func * (lhs: Vec2, s: Double) -> Vec2 { Vec2(lhs.x * s, lhs.y * s) }

    public var lengthSquared: Double { x * x + y * y }
    public var length: Double { hypot(x, y) }

    public func normalized() -> Vec2 {
        let len = length
        return len > 1e-8 ? Vec2(x / len, y / len) : Vec2(1, 0)
    }

    public func distance(to other: Vec2) -> Double {
        hypot(x - other.x, y - other.y)
    }
}

public struct RectD: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = max(0, width)
        self.height = max(0, height)
    }

    public static let zero = RectD(x: 0, y: 0, width: 0, height: 0)

    public var minX: Double { x }
    public var minY: Double { y }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var midX: Double { x + width * 0.5 }
    public var midY: Double { y + height * 0.5 }

    public func insetBy(dx: Double, dy: Double) -> RectD {
        RectD(x: x + dx, y: y + dy, width: max(0, width - dx * 2), height: max(0, height - dy * 2))
    }

    public func intersects(_ other: RectD) -> Bool {
        minX <= other.maxX && maxX >= other.minX && minY <= other.maxY && maxY >= other.minY
    }

    public func contains(_ p: Vec2) -> Bool {
        p.x >= minX && p.x <= maxX && p.y >= minY && p.y <= maxY
    }

    public func union(_ other: RectD) -> RectD {
        let nx = min(minX, other.minX)
        let ny = min(minY, other.minY)
        let mx = max(maxX, other.maxX)
        let my = max(maxY, other.maxY)
        return RectD(x: nx, y: ny, width: mx - nx, height: my - ny)
    }

    public static func bounding(points: [Vec2], padding: Double = 0) -> RectD {
        guard let first = points.first else { return .zero }
        var minX = first.x, minY = first.y, maxX = first.x, maxY = first.y
        for p in points {
            minX = min(minX, p.x)
            minY = min(minY, p.y)
            maxX = max(maxX, p.x)
            maxY = max(maxY, p.y)
        }
        return RectD(
            x: minX - padding,
            y: minY - padding,
            width: (maxX - minX) + padding * 2,
            height: (maxY - minY) + padding * 2
        )
    }
}

// MARK: - Ink Tools & Stroke Data Model

public enum InkToolKind: String, Codable, CaseIterable, Sendable {
    case pen
    case fountain
    case pencil
    case calligraphy
    case highlighter
}

public enum InkDashPattern: String, Codable, CaseIterable, Sendable {
    case solid
    case dashed
    case dotted
}

public struct StrokeInputSample: Codable, Hashable, Sendable {
    public var position: Vec2
    public var timestamp: TimeInterval
    public var force: Double          // Normalized pressure (typical Pencil ~0.0...4.0, default 1.0)
    public var altitude: Double       // Radians [0 ... pi/2] (pi/2 = perpendicular)
    public var azimuth: Double        // Radians [-pi ... pi]
    public var isPredicted: Bool
    public var estimationIndex: Int?

    public init(
        position: Vec2,
        timestamp: TimeInterval,
        force: Double = 1.0,
        altitude: Double = .pi / 2.0,
        azimuth: Double = 0.0,
        isPredicted: Bool = false,
        estimationIndex: Int? = nil
    ) {
        self.position = position
        self.timestamp = timestamp
        self.force = force
        self.altitude = altitude
        self.azimuth = azimuth
        self.isPredicted = isPredicted
        self.estimationIndex = estimationIndex
    }
}

public struct CubicInkSegment: Codable, Hashable, Sendable {
    public var p0: Vec2
    public var cp1: Vec2
    public var cp2: Vec2
    public var p1: Vec2
    public var width0: Double
    public var width1: Double
    public var force0: Double
    public var force1: Double
    public var altitude0: Double
    public var altitude1: Double
    public var azimuth0: Double
    public var azimuth1: Double

    public init(
        p0: Vec2,
        cp1: Vec2,
        cp2: Vec2,
        p1: Vec2,
        width0: Double,
        width1: Double,
        force0: Double = 1.0,
        force1: Double = 1.0,
        altitude0: Double = .pi / 2.0,
        altitude1: Double = .pi / 2.0,
        azimuth0: Double = 0.0,
        azimuth1: Double = 0.0
    ) {
        self.p0 = p0
        self.cp1 = cp1
        self.cp2 = cp2
        self.p1 = p1
        self.width0 = width0
        self.width1 = width1
        self.force0 = force0
        self.force1 = force1
        self.altitude0 = altitude0
        self.altitude1 = altitude1
        self.azimuth0 = azimuth0
        self.azimuth1 = azimuth1
    }
}

public struct InkStroke: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var tool: InkToolKind
    public var dashPattern: InkDashPattern
    public var color: ColorRGBA
    public var fillColor: ColorRGBA?
    public var baseWidth: Double
    public var nibAngle: Double
    public var pageIndex: Int
    public var createdAtMs: UInt64
    public var audioOffsetSeconds: Double?
    public var parentStickerID: UUID?
    public var segments: [CubicInkSegment]
    public var bounds: RectD

    public init(
        id: UUID = UUID(),
        tool: InkToolKind = .pen,
        dashPattern: InkDashPattern = .solid,
        color: ColorRGBA = .black,
        fillColor: ColorRGBA? = nil,
        baseWidth: Double = 3.1875,
        nibAngle: Double = .pi / 4.0,
        pageIndex: Int = 0,
        createdAtMs: UInt64 = UInt64(Date().timeIntervalSince1970 * 1000.0),
        audioOffsetSeconds: Double? = nil,
        parentStickerID: UUID? = nil,
        segments: [CubicInkSegment]
    ) {
        self.id = id
        self.tool = tool
        self.dashPattern = dashPattern
        self.color = color
        self.fillColor = fillColor
        self.baseWidth = baseWidth
        self.nibAngle = nibAngle
        self.pageIndex = pageIndex
        self.createdAtMs = createdAtMs
        self.audioOffsetSeconds = audioOffsetSeconds
        self.parentStickerID = parentStickerID
        self.segments = segments
        self.bounds = Self.computeBounds(segments: segments, baseWidth: baseWidth)
    }

    public mutating func recomputeBounds() {
        self.bounds = Self.computeBounds(segments: segments, baseWidth: baseWidth)
    }

    public static func computeBounds(segments: [CubicInkSegment], baseWidth: Double) -> RectD {
        guard let first = segments.first else { return .zero }
        var minX = first.p0.x, minY = first.p0.y, maxX = first.p0.x, maxY = first.p0.y
        var maxW = baseWidth
        for seg in segments {
            for pt in [seg.p0, seg.cp1, seg.cp2, seg.p1] {
                minX = min(minX, pt.x)
                minY = min(minY, pt.y)
                maxX = max(maxX, pt.x)
                maxY = max(maxY, pt.y)
            }
            maxW = max(maxW, max(seg.width0, seg.width1))
        }
        let pad = maxW * 1.5
        return RectD(x: minX - pad, y: minY - pad, width: (maxX - minX) + pad * 2, height: (maxY - minY) + pad * 2)
    }
}

// MARK: - Secondary Canvas Items (Shapes, Tape, Text)

public enum GeometricShapeKind: String, Codable, CaseIterable, Sendable {
    case connector
    case arrow
    case rectangle
    case circle
    case triangle
    case star
    case diamond
    case hexagon
}

public struct ErasedMaskPath: Codable, Hashable, Sendable {
    public var points: [Vec2]
    public var radius: Double

    public init(points: [Vec2] = [], radius: Double = 14.0) {
        self.points = points
        self.radius = radius
    }
}

public struct ShapeObject: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var kind: GeometricShapeKind
    public var rect: RectD
    public var rotation: Double
    public var strokeColor: ColorRGBA
    public var fillColor: ColorRGBA?
    public var strokeWidth: Double
    public var dashPattern: InkDashPattern
    public var pageIndex: Int
    public var labelText: String?
    /// Exact snapped polygon vertices in canvas coordinates (used for right-angle or oblique snapped triangles).
    public var customVertices: [Vec2]?
    /// Polygon side count (5, 6, 7, 8) when kind == .hexagon or regular N-gon.
    public var polygonSides: Int?
    public var cornerRadius: Double
    public var isLocked: Bool
    /// Explicit directional start/end points and optional quadratic bend handle in canvas space for `.connector` and `.arrow`.
    public var lineStart: Vec2?
    public var lineEnd: Vec2?
    public var controlPoint: Vec2?
    /// Partial-eraser cutout strokes masking portions of this shape cleanly.
    public var erasedPaths: [ErasedMaskPath]
    /// Original ink tool that created a Hold-to-Snap shape (`.pen`, `.pencil`, `.highlighter`, etc.).
    public var toolKind: InkToolKind
    /// Unified canvas stacking order (relative to `VeritasDocument.inkZOrder`).
    public var zOrder: Double
    /// Optional ID of a `Family.paper` ("Notes and Tape") sticker that acts as this shape's mini-canvas parent.
    public var parentStickerID: UUID?

    public init(
        id: UUID = UUID(),
        kind: GeometricShapeKind,
        rect: RectD,
        rotation: Double = 0,
        strokeColor: ColorRGBA,
        fillColor: ColorRGBA? = nil,
        strokeWidth: Double = 3.1875,
        dashPattern: InkDashPattern = .solid,
        pageIndex: Int = 0,
        labelText: String? = nil,
        customVertices: [Vec2]? = nil,
        polygonSides: Int? = nil,
        cornerRadius: Double = 0,
        isLocked: Bool = false,
        lineStart: Vec2? = nil,
        lineEnd: Vec2? = nil,
        controlPoint: Vec2? = nil,
        erasedPaths: [ErasedMaskPath] = [],
        toolKind: InkToolKind = .pen,
        zOrder: Double = -10.0,
        parentStickerID: UUID? = nil
    ) {
        self.id = id
        self.kind = kind
        self.rect = rect
        self.rotation = rotation
        self.strokeColor = strokeColor
        self.fillColor = fillColor
        self.strokeWidth = strokeWidth
        self.dashPattern = dashPattern
        self.pageIndex = pageIndex
        self.labelText = labelText
        self.customVertices = customVertices
        self.polygonSides = polygonSides
        self.cornerRadius = cornerRadius
        self.isLocked = isLocked
        self.lineStart = lineStart
        self.lineEnd = lineEnd
        self.controlPoint = controlPoint
        self.erasedPaths = erasedPaths
        self.toolKind = toolKind
        self.zOrder = zOrder
        self.parentStickerID = parentStickerID
    }

    enum CodingKeys: String, CodingKey {
        case id, kind, rect, rotation, strokeColor, fillColor, strokeWidth, dashPattern
        case pageIndex, labelText, customVertices, polygonSides, cornerRadius, isLocked
        case lineStart, lineEnd, controlPoint, erasedPaths, toolKind, zOrder, parentStickerID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        kind = try c.decode(GeometricShapeKind.self, forKey: .kind)
        rect = try c.decode(RectD.self, forKey: .rect)
        rotation = try c.decodeIfPresent(Double.self, forKey: .rotation) ?? 0
        strokeColor = try c.decode(ColorRGBA.self, forKey: .strokeColor)
        fillColor = try c.decodeIfPresent(ColorRGBA.self, forKey: .fillColor)
        strokeWidth = try c.decode(Double.self, forKey: .strokeWidth)
        dashPattern = try c.decodeIfPresent(InkDashPattern.self, forKey: .dashPattern) ?? .solid
        pageIndex = try c.decodeIfPresent(Int.self, forKey: .pageIndex) ?? 0
        labelText = try c.decodeIfPresent(String.self, forKey: .labelText)
        customVertices = try c.decodeIfPresent([Vec2].self, forKey: .customVertices)
        polygonSides = try c.decodeIfPresent(Int.self, forKey: .polygonSides)
        cornerRadius = try c.decodeIfPresent(Double.self, forKey: .cornerRadius) ?? 0
        isLocked = try c.decodeIfPresent(Bool.self, forKey: .isLocked) ?? false
        lineStart = try c.decodeIfPresent(Vec2.self, forKey: .lineStart)
        lineEnd = try c.decodeIfPresent(Vec2.self, forKey: .lineEnd)
        controlPoint = try c.decodeIfPresent(Vec2.self, forKey: .controlPoint)
        erasedPaths = try c.decodeIfPresent([ErasedMaskPath].self, forKey: .erasedPaths) ?? []
        toolKind = try c.decodeIfPresent(InkToolKind.self, forKey: .toolKind) ?? .pen
        zOrder = try c.decodeIfPresent(Double.self, forKey: .zOrder) ?? -10.0
        parentStickerID = try c.decodeIfPresent(UUID.self, forKey: .parentStickerID)
    }
}

public enum TapePatternStyle: String, Codable, CaseIterable, Sendable {
    case solid
    case diagonalStripes
    case checkerboard
    case dots
    case crosshatch
}

public struct TapeStrip: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var start: Vec2
    public var end: Vec2
    public var points: [Vec2]
    public var thickness: Double
    public var color: ColorRGBA
    public var pattern: TapePatternStyle
    public var isRevealed: Bool
    public var pageIndex: Int

    public var pathPoints: [Vec2] {
        points.count >= 2 ? points : [start, end]
    }

    public init(
        id: UUID = UUID(),
        start: Vec2,
        end: Vec2,
        points: [Vec2] = [],
        thickness: Double = 28.0,
        color: ColorRGBA = ColorRGBA(hex: "#414754"),
        pattern: TapePatternStyle = .diagonalStripes,
        isRevealed: Bool = false,
        pageIndex: Int = 0
    ) {
        self.id = id
        self.start = points.first ?? start
        self.end = points.last ?? end
        self.points = points.count >= 2 ? points : [start, end]
        self.thickness = thickness
        self.color = color
        self.pattern = pattern
        self.isRevealed = isRevealed
        self.pageIndex = pageIndex
    }

    enum CodingKeys: String, CodingKey {
        case id, start, end, points, thickness, color, pattern, isRevealed, pageIndex
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        start = try c.decode(Vec2.self, forKey: .start)
        end = try c.decode(Vec2.self, forKey: .end)
        let decodedPts = try c.decodeIfPresent([Vec2].self, forKey: .points) ?? []
        points = decodedPts.count >= 2 ? decodedPts : [start, end]
        thickness = try c.decode(Double.self, forKey: .thickness)
        color = try c.decode(ColorRGBA.self, forKey: .color)
        pattern = try c.decodeIfPresent(TapePatternStyle.self, forKey: .pattern) ?? .diagonalStripes
        isRevealed = try c.decode(Bool.self, forKey: .isRevealed)
        pageIndex = try c.decode(Int.self, forKey: .pageIndex)
    }
}

public struct NoteTextBox: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var rect: RectD
    public var text: String
    public var fontFamily: String
    public var fontSize: Double
    public var color: ColorRGBA
    public var isBold: Bool
    public var isItalic: Bool
    public var isUnderline: Bool
    public var textAlignmentRaw: Int
    public var isRTL: Bool
    public var narrowMargins: Bool
    public var isDocumentFlow: Bool
    public var pageIndex: Int
    public var cornerRadius: Double
    public var isLocked: Bool
    public var audioOffsetSeconds: Double?
    public var zOrder: Double
    /// Optional ID of a `Family.paper` ("Notes and Tape") sticker that acts as this text box's mini-canvas parent.
    public var parentStickerID: UUID?

    public init(
        id: UUID = UUID(),
        rect: RectD,
        text: String,
        fontFamily: String = "Inter",
        fontSize: Double = 14.0,
        color: ColorRGBA = .black,
        isBold: Bool = false,
        isItalic: Bool = false,
        isUnderline: Bool = false,
        textAlignmentRaw: Int = 0,
        isRTL: Bool = false,
        narrowMargins: Bool = false,
        isDocumentFlow: Bool = false,
        pageIndex: Int = 0,
        cornerRadius: Double = 0,
        isLocked: Bool = false,
        audioOffsetSeconds: Double? = nil,
        zOrder: Double = 10.0,
        parentStickerID: UUID? = nil
    ) {
        self.id = id
        self.rect = rect
        self.text = text
        self.fontFamily = fontFamily
        self.fontSize = fontSize
        self.color = color
        self.isBold = isBold
        self.isItalic = isItalic
        self.isUnderline = isUnderline
        self.textAlignmentRaw = textAlignmentRaw
        self.isRTL = isRTL
        self.narrowMargins = narrowMargins
        self.isDocumentFlow = isDocumentFlow
        self.pageIndex = pageIndex
        self.cornerRadius = cornerRadius
        self.isLocked = isLocked
        self.audioOffsetSeconds = audioOffsetSeconds
        self.zOrder = zOrder
        self.parentStickerID = parentStickerID
    }

    enum CodingKeys: String, CodingKey {
        case id, rect, text, fontFamily, fontSize, color, isBold, isItalic, isUnderline
        case textAlignmentRaw, isRTL, narrowMargins, isDocumentFlow, pageIndex
        case cornerRadius, isLocked, audioOffsetSeconds, zOrder, parentStickerID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        rect = try c.decode(RectD.self, forKey: .rect)
        text = try c.decode(String.self, forKey: .text)
        fontFamily = try c.decodeIfPresent(String.self, forKey: .fontFamily) ?? "Inter"
        fontSize = try c.decode(Double.self, forKey: .fontSize)
        color = try c.decode(ColorRGBA.self, forKey: .color)
        isBold = try c.decodeIfPresent(Bool.self, forKey: .isBold) ?? false
        isItalic = try c.decodeIfPresent(Bool.self, forKey: .isItalic) ?? false
        isUnderline = try c.decodeIfPresent(Bool.self, forKey: .isUnderline) ?? false
        textAlignmentRaw = try c.decodeIfPresent(Int.self, forKey: .textAlignmentRaw) ?? 0
        isRTL = try c.decodeIfPresent(Bool.self, forKey: .isRTL) ?? false
        narrowMargins = try c.decodeIfPresent(Bool.self, forKey: .narrowMargins) ?? false
        isDocumentFlow = try c.decodeIfPresent(Bool.self, forKey: .isDocumentFlow) ?? false
        pageIndex = try c.decodeIfPresent(Int.self, forKey: .pageIndex) ?? 0
        cornerRadius = try c.decodeIfPresent(Double.self, forKey: .cornerRadius) ?? 0
        isLocked = try c.decodeIfPresent(Bool.self, forKey: .isLocked) ?? false
        audioOffsetSeconds = try c.decodeIfPresent(Double.self, forKey: .audioOffsetSeconds)
        zOrder = try c.decodeIfPresent(Double.self, forKey: .zOrder) ?? 10.0
        parentStickerID = try c.decodeIfPresent(UUID.self, forKey: .parentStickerID)
    }
}

public enum TextFlowWrapMode: String, Codable, CaseIterable, Sendable {
    case wrapSquare
    case breakText
    case inFront
}

/// An embedded raster photo, scanned page image, or PNG/JPEG asset placed on a note canvas.
public struct VeritasImageObject: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var assetFilename: String
    public var rect: RectD
    public var rotation: Double
    public var pageIndex: Int
    public var zOrder: Double
    public var textWrapMode: TextFlowWrapMode

    public init(
        id: UUID = UUID(),
        assetFilename: String,
        rect: RectD,
        rotation: Double = 0,
        pageIndex: Int = 0,
        zOrder: Double = -20.0,
        textWrapMode: TextFlowWrapMode = .wrapSquare
    ) {
        self.id = id
        self.assetFilename = assetFilename
        self.rect = rect
        self.rotation = rotation
        self.pageIndex = pageIndex
        self.zOrder = zOrder
        self.textWrapMode = textWrapMode
    }

    enum CodingKeys: String, CodingKey {
        case id, assetFilename, rect, rotation, pageIndex, zOrder, textWrapMode
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        assetFilename = try c.decode(String.self, forKey: .assetFilename)
        rect = try c.decode(RectD.self, forKey: .rect)
        rotation = try c.decodeIfPresent(Double.self, forKey: .rotation) ?? 0
        pageIndex = try c.decodeIfPresent(Int.self, forKey: .pageIndex) ?? 0
        zOrder = try c.decodeIfPresent(Double.self, forKey: .zOrder) ?? -20.0
        textWrapMode = try c.decodeIfPresent(TextFlowWrapMode.self, forKey: .textWrapMode) ?? .wrapSquare
    }
}

/// Built-in vector sticker (or user photo-cutout sticker) placed beneath ink on a note canvas.
public struct StickerObject: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var stickerKind: String
    public var customAssetFilename: String?
    public var rect: RectD
    public var rotation: Double
    public var pageIndex: Int
    public var isLocked: Bool
    public var zOrder: Double

    public init(
        id: UUID = UUID(),
        stickerKind: String,
        customAssetFilename: String? = nil,
        rect: RectD,
        rotation: Double = 0,
        pageIndex: Int = 0,
        isLocked: Bool = false,
        zOrder: Double = -15.0
    ) {
        self.id = id
        self.stickerKind = stickerKind
        self.customAssetFilename = customAssetFilename
        self.rect = rect
        self.rotation = rotation
        self.pageIndex = pageIndex
        self.isLocked = isLocked
        self.zOrder = zOrder
    }

    enum CodingKeys: String, CodingKey {
        case id, stickerKind, customAssetFilename, rect, rotation, pageIndex, isLocked, zOrder
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        stickerKind = try c.decode(String.self, forKey: .stickerKind)
        customAssetFilename = try c.decodeIfPresent(String.self, forKey: .customAssetFilename)
        rect = try c.decode(RectD.self, forKey: .rect)
        rotation = try c.decodeIfPresent(Double.self, forKey: .rotation) ?? 0
        pageIndex = try c.decodeIfPresent(Int.self, forKey: .pageIndex) ?? 0
        isLocked = try c.decodeIfPresent(Bool.self, forKey: .isLocked) ?? false
        zOrder = try c.decodeIfPresent(Double.self, forKey: .zOrder) ?? -15.0
    }
}

public enum MediaEmbedKind: String, Codable, CaseIterable, Sendable {
    case webArticle
    case videoURL
    case videoFile
}

/// Embedded clickable Web Article card or playable Video card placed on a note canvas.
public struct MediaEmbedObject: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var kind: MediaEmbedKind
    public var title: String
    public var urlString: String?
    public var assetFilename: String?
    public var thumbnailFilename: String?
    public var rect: RectD
    public var pageIndex: Int
    public var isLocked: Bool
    public var zOrder: Double

    public init(
        id: UUID = UUID(),
        kind: MediaEmbedKind,
        title: String,
        urlString: String? = nil,
        assetFilename: String? = nil,
        thumbnailFilename: String? = nil,
        rect: RectD,
        pageIndex: Int = 0,
        isLocked: Bool = false,
        zOrder: Double = 5.0
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.urlString = urlString
        self.assetFilename = assetFilename
        self.thumbnailFilename = thumbnailFilename
        self.rect = rect
        self.pageIndex = pageIndex
        self.isLocked = isLocked
        self.zOrder = zOrder
    }

    enum CodingKeys: String, CodingKey {
        case id, kind, title, urlString, assetFilename, thumbnailFilename, rect, pageIndex, isLocked, zOrder
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        kind = try c.decode(MediaEmbedKind.self, forKey: .kind)
        title = try c.decode(String.self, forKey: .title)
        urlString = try c.decodeIfPresent(String.self, forKey: .urlString)
        assetFilename = try c.decodeIfPresent(String.self, forKey: .assetFilename)
        thumbnailFilename = try c.decodeIfPresent(String.self, forKey: .thumbnailFilename)
        rect = try c.decode(RectD.self, forKey: .rect)
        pageIndex = try c.decodeIfPresent(Int.self, forKey: .pageIndex) ?? 0
        isLocked = try c.decodeIfPresent(Bool.self, forKey: .isLocked) ?? false
        zOrder = try c.decodeIfPresent(Double.self, forKey: .zOrder) ?? 5.0
    }
}

// MARK: - Paper & Page Specifications

public enum PaperSizePreset: String, Codable, CaseIterable, Sendable {
    case letter
    case legal
    case tabloid
    case a5
    case a4
    case a3
    case widescreen
    case whiteboard

    /// Exact dimensions in points from standard paper PDF MediaBoxes + Widescreen (16:9).
    public var pointSize: (width: Double, height: Double) {
        switch self {
        case .letter: return (612.0, 792.0)
        case .legal: return (612.0, 1008.0)
        case .tabloid: return (792.0, 1224.0)
        case .a5: return (419.528, 595.276)
        case .a4: return (595.276, 841.89)
        case .a3: return (841.89, 1190.55)
        case .widescreen: return (960.0, 540.0)
        case .whiteboard: return (4096.0, 4096.0)
        }
    }

    public var displayName: String {
        switch self {
        case .letter: return "US Letter"
        case .legal: return "US Legal"
        case .tabloid: return "Tabloid"
        case .a5: return "A5"
        case .a4: return "A4"
        case .a3: return "A3"
        case .widescreen: return "Widescreen (16:9)"
        case .whiteboard: return "Whiteboard"
        }
    }
}

public enum PaperTemplatePattern: String, Codable, CaseIterable, Sendable {
    case blank
    case dotsSmall
    case dotsMedium
    case linesCollege
    case linesNarrow
    case linesWide
    case gridSmall
    case gridEngineering
    case cornell
    case isometric
    // Extended paper patterns
    case music
    case checklist
    case penmanship
    case dayPlanner
    case weekPlanner
    case storyboard

    public var displayName: String {
        switch self {
        case .blank: return "Blank"
        case .dotsSmall: return "Small Dots"
        case .dotsMedium: return "Medium Dots"
        case .linesCollege: return "College Ruled"
        case .linesNarrow: return "Narrow Ruled"
        case .linesWide: return "Wide Ruled"
        case .gridSmall: return "Small Grid"
        case .gridEngineering: return "Engineering Grid"
        case .cornell: return "Cornell"
        case .isometric: return "Isometric"
        case .music: return "Music Staff"
        case .checklist: return "Checklist"
        case .penmanship: return "Penmanship"
        case .dayPlanner: return "Day Planner"
        case .weekPlanner: return "Week Planner"
        case .storyboard: return "Storyboard"
        }
    }
}

public enum PaperThemeColor: String, Codable, CaseIterable, Sendable {
    case white
    case cream
    case dark
    // Extended paper tones
    case ivory
    case legalPad
    case slateGray
    case kraft
    case sage
    case blush
    case charcoal
    case chalkboard

    public var displayName: String {
        switch self {
        case .white: return "White"
        case .cream: return "Cream / Sepia"
        case .dark: return "Midnight Dark"
        case .ivory: return "Ivory"
        case .legalPad: return "Legal Yellow"
        case .slateGray: return "Warm Gray"
        case .kraft: return "Kraft"
        case .sage: return "Sage"
        case .blush: return "Blush"
        case .charcoal: return "Charcoal"
        case .chalkboard: return "Chalkboard"
        }
    }

    public var isDarkPaper: Bool {
        switch self {
        case .dark, .charcoal, .chalkboard: return true
        default: return false
        }
    }

    public var lightColor: ColorRGBA {
        switch self {
        case .white: return ColorRGBA(hex: "#FFFFFF")
        case .cream: return ColorRGBA(hex: "#F8F1BF")
        case .dark: return ColorRGBA(hex: "#000000")
        case .ivory: return ColorRGBA(r: 0.992, g: 0.976, b: 0.925, a: 1.0)
        case .legalPad: return ColorRGBA(r: 1.0, g: 0.973, b: 0.765, a: 1.0)
        case .slateGray: return ColorRGBA(r: 0.925, g: 0.929, b: 0.937, a: 1.0)
        case .kraft: return ColorRGBA(r: 0.851, g: 0.769, b: 0.627, a: 1.0)
        case .sage: return ColorRGBA(r: 0.867, g: 0.898, b: 0.843, a: 1.0)
        case .blush: return ColorRGBA(r: 0.965, g: 0.894, b: 0.878, a: 1.0)
        case .charcoal: return ColorRGBA(r: 0.165, g: 0.169, b: 0.184, a: 1.0)
        case .chalkboard: return ColorRGBA(r: 0.169, g: 0.243, b: 0.212, a: 1.0)
        }
    }

    public var patternColor: ColorRGBA {
        if isDarkPaper {
            return ColorRGBA(r: 1.0, g: 1.0, b: 1.0, a: 0.24)
        }
        return ColorRGBA(r: 0.45, g: 0.49, b: 0.56, a: 0.45)
    }
}

// MARK: - Veritas Note Cover Models

public enum VeritasCoverStyle: String, Codable, CaseIterable, Sendable {
    case firstPage
    case cloth
    case print
    case customImage
}

public enum VeritasClothColor: String, Codable, CaseIterable, Sendable {
    case oxblood, tomato, mustard, moss, jade, cobalt, navy, plum, slate, rose, oat

    public var displayName: String { rawValue.capitalized }

    public var hexRGB: String {
        switch self {
        case .oxblood: return "#6E2326"
        case .tomato: return "#C9452F"
        case .mustard: return "#D49B28"
        case .moss: return "#4C6245"
        case .jade: return "#3E6B64"
        case .cobalt: return "#2747B8"
        case .navy: return "#1E2D52"
        case .plum: return "#563254"
        case .slate: return "#4A5260"
        case .rose: return "#B66872"
        case .oat: return "#CEC2AC"
        }
    }
}

public enum VeritasRisoInk: String, Codable, CaseIterable, Sendable {
    case pink, yellow, teal, blue, black

    public var hexRGB: String {
        switch self {
        case .pink: return "#FF48B0"
        case .yellow: return "#FFE800"
        case .teal: return "#00A99D"
        case .blue: return "#0078BF"
        case .black: return "#1E1E24"
        }
    }
}

public struct VeritasCoverSpec: Codable, Hashable, Sendable {
    public var style: VeritasCoverStyle
    public var cloth: VeritasClothColor
    public var primaryInk: VeritasRisoInk
    public var secondaryInk: VeritasRisoInk
    public var seed: UInt32
    public var customImageFilename: String?

    public init(
        style: VeritasCoverStyle = .cloth,
        cloth: VeritasClothColor = .cobalt,
        primaryInk: VeritasRisoInk = .blue,
        secondaryInk: VeritasRisoInk = .yellow,
        seed: UInt32 = 1,
        customImageFilename: String? = nil
    ) {
        self.style = style
        self.cloth = cloth
        self.primaryInk = primaryInk
        self.secondaryInk = secondaryInk
        self.seed = seed
        self.customImageFilename = customImageFilename
    }
}

public enum CanvasLayoutMode: String, Codable, CaseIterable, Sendable {
    case seamless
    case singlePage
    case whiteboard
    case textDocument
}

// MARK: - Interactive Tables, Mind Maps & Pins

public struct VeritasTableCell: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var row: Int
    public var col: Int
    public var text: String
    public var fillColor: ColorRGBA?
    public var textColor: ColorRGBA?
    public var fontSize: Double
    public var isBold: Bool
    public var isItalic: Bool
    public var isUnderline: Bool
    public var isStrikethrough: Bool
    public var alignmentRaw: Int

    public init(
        id: UUID = UUID(),
        row: Int,
        col: Int,
        text: String = "",
        fillColor: ColorRGBA? = nil,
        textColor: ColorRGBA? = nil,
        fontSize: Double = 15.0,
        isBold: Bool = false,
        isItalic: Bool = false,
        isUnderline: Bool = false,
        isStrikethrough: Bool = false,
        alignmentRaw: Int = 0
    ) {
        self.id = id
        self.row = row
        self.col = col
        self.text = text
        self.fillColor = fillColor
        self.textColor = textColor
        self.fontSize = fontSize
        self.isBold = isBold
        self.isItalic = isItalic
        self.isUnderline = isUnderline
        self.isStrikethrough = isStrikethrough
        self.alignmentRaw = alignmentRaw
    }
}

public struct VeritasTableObject: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var rect: RectD
    public var rows: Int
    public var columns: Int
    public var cells: [VeritasTableCell]
    public var borderColor: ColorRGBA
    public var borderWidth: Double
    public var pageIndex: Int
    public var zOrder: Double
    public var isLocked: Bool
    public var textWrapMode: TextFlowWrapMode

    public init(
        id: UUID = UUID(),
        rect: RectD,
        rows: Int = 2,
        columns: Int = 2,
        cells: [VeritasTableCell]? = nil,
        borderColor: ColorRGBA = ColorRGBA(r: 0.55, g: 0.58, b: 0.64, a: 1.0),
        borderWidth: Double = 1.25,
        pageIndex: Int = 0,
        zOrder: Double = 12.0,
        isLocked: Bool = false,
        textWrapMode: TextFlowWrapMode = .breakText
    ) {
        self.id = id
        self.rect = rect
        let rCount = max(1, rows)
        let cCount = max(1, columns)
        self.rows = rCount
        self.columns = cCount
        if let cells {
            self.cells = cells
        } else {
            var created: [VeritasTableCell] = []
            for r in 0..<rCount {
                for c in 0..<cCount {
                    created.append(VeritasTableCell(row: r, col: c))
                }
            }
            self.cells = created
        }
        self.borderColor = borderColor
        self.borderWidth = borderWidth
        self.pageIndex = pageIndex
        self.zOrder = zOrder
        self.isLocked = isLocked
        self.textWrapMode = textWrapMode
    }

    enum CodingKeys: String, CodingKey {
        case id, rect, rows, columns, cells, borderColor, borderWidth, pageIndex, zOrder, isLocked, textWrapMode
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        rect = try c.decode(RectD.self, forKey: .rect)
        rows = try c.decode(Int.self, forKey: .rows)
        columns = try c.decode(Int.self, forKey: .columns)
        cells = try c.decode([VeritasTableCell].self, forKey: .cells)
        borderColor = try c.decode(ColorRGBA.self, forKey: .borderColor)
        borderWidth = try c.decode(Double.self, forKey: .borderWidth)
        pageIndex = try c.decodeIfPresent(Int.self, forKey: .pageIndex) ?? 0
        zOrder = try c.decodeIfPresent(Double.self, forKey: .zOrder) ?? 12.0
        isLocked = try c.decodeIfPresent(Bool.self, forKey: .isLocked) ?? false
        textWrapMode = try c.decodeIfPresent(TextFlowWrapMode.self, forKey: .textWrapMode) ?? .breakText
    }

    public func cell(row: Int, col: Int) -> VeritasTableCell {
        cells.first(where: { $0.row == row && $0.col == col }) ?? VeritasTableCell(row: row, col: col)
    }

    public mutating func updateCell(_ updated: VeritasTableCell) {
        if let idx = cells.firstIndex(where: { $0.row == updated.row && $0.col == updated.col }) {
            cells[idx] = updated
        } else {
            cells.append(updated)
        }
    }

    public mutating func addRow(preserveHeightPerRow: Bool = true) {
        insertRow(at: max(1, rows), preserveHeightPerRow: preserveHeightPerRow)
    }

    public mutating func insertRow(at index: Int, preserveHeightPerRow: Bool = true) {
        let oldRows = max(1, rows)
        let clamped = max(0, min(oldRows, index))
        let rowH = rect.height / Double(oldRows)
        for i in cells.indices where cells[i].row >= clamped {
            cells[i].row += 1
        }
        rows = oldRows + 1
        for c in 0..<columns {
            cells.append(VeritasTableCell(row: clamped, col: c))
        }
        if preserveHeightPerRow {
            rect.height += max(32.0, rowH)
        }
    }

    public mutating func addColumn(preserveWidthPerCol: Bool = true) {
        insertColumn(at: max(1, columns), preserveWidthPerCol: preserveWidthPerCol)
    }

    public mutating func insertColumn(at index: Int, preserveWidthPerCol: Bool = true) {
        let oldCols = max(1, columns)
        let clamped = max(0, min(oldCols, index))
        let colW = rect.width / Double(oldCols)
        for i in cells.indices where cells[i].col >= clamped {
            cells[i].col += 1
        }
        columns = oldCols + 1
        for r in 0..<rows {
            cells.append(VeritasTableCell(row: r, col: clamped))
        }
        if preserveWidthPerCol {
            rect.width += max(64.0, colW)
        }
    }

    public mutating func removeRow(at index: Int) {
        guard rows > 1, index >= 0, index < rows else { return }
        let rowH = rect.height / Double(rows)
        cells.removeAll { $0.row == index }
        for i in cells.indices where cells[i].row > index {
            cells[i].row -= 1
        }
        rows -= 1
        rect.height = max(36.0, rect.height - rowH)
    }

    public mutating func removeColumn(at index: Int) {
        guard columns > 1, index >= 0, index < columns else { return }
        let colW = rect.width / Double(columns)
        cells.removeAll { $0.col == index }
        for i in cells.indices where cells[i].col > index {
            cells[i].col -= 1
        }
        columns -= 1
        rect.width = max(80.0, rect.width - colW)
    }
}

public struct VeritasMindMapNode: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var parentId: UUID?
    public var text: String
    public var position: Vec2
    public var color: ColorRGBA
    /// 0 = capsule pill, 1 = rounded rectangle, 2 = circle/oval, 3 = clean underline
    public var shapeStyle: Int
    public var isCollapsed: Bool

    public init(
        id: UUID = UUID(),
        parentId: UUID? = nil,
        text: String = "Topic",
        position: Vec2 = .zero,
        color: ColorRGBA = .veritasBlue,
        shapeStyle: Int = 0,
        isCollapsed: Bool = false
    ) {
        self.id = id
        self.parentId = parentId
        self.text = text
        self.position = position
        self.color = color
        self.shapeStyle = shapeStyle
        self.isCollapsed = isCollapsed
    }
}

public struct VeritasMindMapObject: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var nodes: [VeritasMindMapNode]
    public var pageIndex: Int
    public var zOrder: Double
    public var isLocked: Bool

    public init(
        id: UUID = UUID(),
        nodes: [VeritasMindMapNode] = [],
        pageIndex: Int = 0,
        zOrder: Double = 14.0,
        isLocked: Bool = false
    ) {
        self.id = id
        self.nodes = nodes
        self.pageIndex = pageIndex
        self.zOrder = zOrder
        self.isLocked = isLocked
    }

    public static func starterMap(centeredAt center: Vec2, pageIndex: Int = 0) -> VeritasMindMapObject {
        let rootID = UUID()
        let root = VeritasMindMapNode(
            id: rootID,
            parentId: nil,
            text: "Central Idea",
            position: center,
            color: ColorRGBA(hex: "#006FFF"),
            shapeStyle: 1
        )
        let leftChild = VeritasMindMapNode(
            parentId: rootID,
            text: "Branch 1",
            position: Vec2(center.x - 165, center.y - 68),
            color: ColorRGBA(hex: "#FF9F0A"),
            shapeStyle: 0
        )
        let rightTop = VeritasMindMapNode(
            parentId: rootID,
            text: "Branch 2",
            position: Vec2(center.x + 165, center.y - 68),
            color: ColorRGBA(hex: "#30D158"),
            shapeStyle: 0
        )
        let rightBottom = VeritasMindMapNode(
            parentId: rootID,
            text: "Branch 3",
            position: Vec2(center.x + 165, center.y + 68),
            color: ColorRGBA(hex: "#AF52DE"),
            shapeStyle: 0
        )
        return VeritasMindMapObject(nodes: [root, leftChild, rightTop, rightBottom], pageIndex: pageIndex)
    }
}

public struct VeritasPinObject: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var title: String
    public var showTitle: Bool
    public var iconName: String
    public var color: ColorRGBA
    public var position: Vec2
    public var zoomLock: Bool
    public var savedZoom: Double
    /// 0 = Top Left, 1 = Center, 2 = Top Center
    public var jumpAnchorRaw: Int
    public var pageIndex: Int
    public var createdAt: Date

    private enum CodingKeys: String, CodingKey {
        case id, title, showTitle, iconName, color, position, zoomLock, savedZoom, jumpAnchorRaw, pageIndex, createdAt
    }

    public init(
        id: UUID = UUID(),
        title: String = "Pin",
        showTitle: Bool = true,
        iconName: String = "pin.fill",
        color: ColorRGBA = ColorRGBA(hex: "#FF9F0A"),
        position: Vec2 = .zero,
        zoomLock: Bool = false,
        savedZoom: Double = 1.0,
        jumpAnchorRaw: Int = 1,
        pageIndex: Int = 0,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.showTitle = showTitle
        self.iconName = iconName
        self.color = color
        self.position = position
        self.zoomLock = zoomLock
        self.savedZoom = savedZoom
        self.jumpAnchorRaw = jumpAnchorRaw
        self.pageIndex = pageIndex
        self.createdAt = createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Pin"
        showTitle = try c.decodeIfPresent(Bool.self, forKey: .showTitle) ?? true
        iconName = try c.decodeIfPresent(String.self, forKey: .iconName) ?? "pin.fill"
        color = try c.decodeIfPresent(ColorRGBA.self, forKey: .color) ?? ColorRGBA(hex: "#FF9F0A")
        position = try c.decodeIfPresent(Vec2.self, forKey: .position) ?? .zero
        zoomLock = try c.decodeIfPresent(Bool.self, forKey: .zoomLock) ?? false
        savedZoom = try c.decodeIfPresent(Double.self, forKey: .savedZoom) ?? 1.0
        jumpAnchorRaw = try c.decodeIfPresent(Int.self, forKey: .jumpAnchorRaw) ?? 1
        pageIndex = try c.decodeIfPresent(Int.self, forKey: .pageIndex) ?? 0
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }
}

public struct VeritasPage: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var index: Int
    public var width: Double
    public var height: Double
    public var isBookmarked: Bool
    public var pdfAssetFilename: String?
    public var pdfPageIndex: Int?
    public var rotationDegrees: Int
    /// Optional explicit canvas placement (used for PDFs placed onto Infinite Whiteboard).
    public var originX: Double?
    public var originY: Double?

    public init(
        id: UUID = UUID(),
        index: Int,
        width: Double = 612.0,
        height: Double = 792.0,
        isBookmarked: Bool = false,
        pdfAssetFilename: String? = nil,
        pdfPageIndex: Int? = nil,
        rotationDegrees: Int = 0,
        originX: Double? = nil,
        originY: Double? = nil
    ) {
        self.id = id
        self.index = index
        self.width = width
        self.height = height
        self.isBookmarked = isBookmarked
        self.pdfAssetFilename = pdfAssetFilename
        self.pdfPageIndex = pdfPageIndex
        self.rotationDegrees = rotationDegrees
        self.originX = originX
        self.originY = originY
    }

    enum CodingKeys: String, CodingKey {
        case id, index, width, height, isBookmarked, pdfAssetFilename, pdfPageIndex, rotationDegrees, originX, originY
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        index = try c.decode(Int.self, forKey: .index)
        width = try c.decode(Double.self, forKey: .width)
        height = try c.decode(Double.self, forKey: .height)
        isBookmarked = try c.decodeIfPresent(Bool.self, forKey: .isBookmarked) ?? false
        pdfAssetFilename = try c.decodeIfPresent(String.self, forKey: .pdfAssetFilename)
        pdfPageIndex = try c.decodeIfPresent(Int.self, forKey: .pdfPageIndex)
        rotationDegrees = try c.decodeIfPresent(Int.self, forKey: .rotationDegrees) ?? 0
        originX = try c.decodeIfPresent(Double.self, forKey: .originX)
        originY = try c.decodeIfPresent(Double.self, forKey: .originY)
    }
}

public struct VeritasAudioTrack: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var filename: String
    public var durationSeconds: Double
    public var recordedAt: Date
    public var transcriptSegments: [AudioTranscriptSegment]

    public init(
        id: UUID = UUID(),
        filename: String,
        durationSeconds: Double = 0,
        recordedAt: Date = Date(),
        transcriptSegments: [AudioTranscriptSegment] = []
    ) {
        self.id = id
        self.filename = filename
        self.durationSeconds = durationSeconds
        self.recordedAt = recordedAt
        self.transcriptSegments = transcriptSegments
    }
}

public struct AudioTranscriptSegment: Codable, Hashable, Sendable {
    public var startSeconds: Double
    public var endSeconds: Double
    public var text: String

    public init(startSeconds: Double, endSeconds: Double, text: String) {
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
        self.text = text
    }
}

// MARK: - Complete Offline Document Model

public struct VeritasDocument: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var title: String
    public var subjectId: UUID?
    public var isFavorite: Bool
    public var createdAt: Date
    public var modifiedAt: Date
    public var deletedAt: Date?

    public var layoutMode: CanvasLayoutMode
    public var paperSize: PaperSizePreset
    public var paperPattern: PaperTemplatePattern
    public var paperColor: PaperThemeColor
    public var defaultFontFamily: String
    public var defaultFontSize: Double
    public var handwritingLanguage: String
    public var isHighlighterBehindText: Bool
    public var narrowMargins: Bool

    public var pages: [VeritasPage]
    public var strokes: [InkStroke]
    public var shapes: [ShapeObject]
    public var tapes: [TapeStrip]
    public var textBoxes: [NoteTextBox]
    public var images: [VeritasImageObject]
    public var stickers: [StickerObject]
    public var mediaEmbeds: [MediaEmbedObject]
    public var audioTracks: [VeritasAudioTrack]
    public var tables: [VeritasTableObject]
    public var mindMaps: [VeritasMindMapObject]
    public var pins: [VeritasPinObject]
    public var richBodyRTFData: Data?
    public var richBodyPlainText: String
    public var coverSpec: VeritasCoverSpec?
    public var inkZOrder: Double
    public var lastViewportX: Double?
    public var lastViewportY: Double?
    public var lastViewportZoom: Double?

    public init(
        id: UUID = UUID(),
        title: String = "Note",
        subjectId: UUID? = nil,
        isFavorite: Bool = false,
        createdAt: Date = Date(),
        modifiedAt: Date = Date(),
        deletedAt: Date? = nil,
        layoutMode: CanvasLayoutMode = .seamless,
        paperSize: PaperSizePreset = .letter,
        paperPattern: PaperTemplatePattern = .dotsMedium,
        paperColor: PaperThemeColor = .white,
        defaultFontFamily: String = "Inter",
        defaultFontSize: Double = 14.0,
        handwritingLanguage: String = "en_US",
        isHighlighterBehindText: Bool = true,
        narrowMargins: Bool = false,
        pages: [VeritasPage]? = nil,
        strokes: [InkStroke] = [],
        shapes: [ShapeObject] = [],
        tapes: [TapeStrip] = [],
        textBoxes: [NoteTextBox] = [],
        images: [VeritasImageObject] = [],
        stickers: [StickerObject] = [],
        mediaEmbeds: [MediaEmbedObject] = [],
        audioTracks: [VeritasAudioTrack] = [],
        tables: [VeritasTableObject] = [],
        mindMaps: [VeritasMindMapObject] = [],
        pins: [VeritasPinObject] = [],
        richBodyRTFData: Data? = nil,
        richBodyPlainText: String = "",
        coverSpec: VeritasCoverSpec? = nil,
        inkZOrder: Double = 0.0,
        lastViewportX: Double? = nil,
        lastViewportY: Double? = nil,
        lastViewportZoom: Double? = nil
    ) {
        self.id = id
        self.title = title
        self.subjectId = subjectId
        self.isFavorite = isFavorite
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
        self.deletedAt = deletedAt
        self.layoutMode = layoutMode
        self.paperSize = paperSize
        self.paperPattern = paperPattern
        self.paperColor = paperColor
        self.defaultFontFamily = defaultFontFamily
        self.defaultFontSize = defaultFontSize
        self.handwritingLanguage = handwritingLanguage
        self.isHighlighterBehindText = isHighlighterBehindText
        self.narrowMargins = narrowMargins
        let sz = paperSize.pointSize
        if let pages {
            self.pages = pages
        } else if layoutMode == .whiteboard {
            self.pages = [VeritasPage(index: 0, width: sz.width, height: sz.height)]
        } else {
            self.pages = [
                VeritasPage(index: 0, width: sz.width, height: sz.height),
                VeritasPage(index: 1, width: sz.width, height: sz.height)
            ]
        }
        self.strokes = strokes
        self.shapes = shapes
        self.tapes = tapes
        self.textBoxes = textBoxes
        self.images = images
        self.stickers = stickers
        self.mediaEmbeds = mediaEmbeds
        self.audioTracks = audioTracks
        self.tables = tables
        self.mindMaps = mindMaps
        self.pins = pins
        self.richBodyRTFData = richBodyRTFData
        self.richBodyPlainText = richBodyPlainText
        self.coverSpec = coverSpec
        self.inkZOrder = inkZOrder
        self.lastViewportX = lastViewportX
        self.lastViewportY = lastViewportY
        self.lastViewportZoom = lastViewportZoom
    }

    enum CodingKeys: String, CodingKey {
        case id, title, subjectId, isFavorite, createdAt, modifiedAt, deletedAt
        case layoutMode, paperSize, paperPattern, paperColor
        case defaultFontFamily, defaultFontSize, handwritingLanguage
        case isHighlighterBehindText, narrowMargins
        case pages, strokes, shapes, tapes, textBoxes, images, stickers, mediaEmbeds, audioTracks
        case tables, mindMaps, pins, richBodyRTFData, richBodyPlainText
        case coverSpec, inkZOrder, lastViewportX, lastViewportY, lastViewportZoom
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        subjectId = try c.decodeIfPresent(UUID.self, forKey: .subjectId)
        isFavorite = try c.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        modifiedAt = try c.decode(Date.self, forKey: .modifiedAt)
        deletedAt = try c.decodeIfPresent(Date.self, forKey: .deletedAt)
        layoutMode = try c.decode(CanvasLayoutMode.self, forKey: .layoutMode)
        paperSize = try c.decode(PaperSizePreset.self, forKey: .paperSize)
        paperPattern = try c.decode(PaperTemplatePattern.self, forKey: .paperPattern)
        paperColor = try c.decode(PaperThemeColor.self, forKey: .paperColor)
        defaultFontFamily = try c.decodeIfPresent(String.self, forKey: .defaultFontFamily) ?? "Inter"
        defaultFontSize = try c.decodeIfPresent(Double.self, forKey: .defaultFontSize) ?? 14.0
        handwritingLanguage = try c.decodeIfPresent(String.self, forKey: .handwritingLanguage) ?? "en_US"
        isHighlighterBehindText = try c.decodeIfPresent(Bool.self, forKey: .isHighlighterBehindText) ?? true
        narrowMargins = try c.decodeIfPresent(Bool.self, forKey: .narrowMargins) ?? false
        pages = try c.decode([VeritasPage].self, forKey: .pages)
        strokes = try c.decodeIfPresent([InkStroke].self, forKey: .strokes) ?? []
        shapes = try c.decodeIfPresent([ShapeObject].self, forKey: .shapes) ?? []
        tapes = try c.decodeIfPresent([TapeStrip].self, forKey: .tapes) ?? []
        textBoxes = try c.decodeIfPresent([NoteTextBox].self, forKey: .textBoxes) ?? []
        images = try c.decodeIfPresent([VeritasImageObject].self, forKey: .images) ?? []
        stickers = try c.decodeIfPresent([StickerObject].self, forKey: .stickers) ?? []
        mediaEmbeds = try c.decodeIfPresent([MediaEmbedObject].self, forKey: .mediaEmbeds) ?? []
        audioTracks = try c.decodeIfPresent([VeritasAudioTrack].self, forKey: .audioTracks) ?? []
        tables = try c.decodeIfPresent([VeritasTableObject].self, forKey: .tables) ?? []
        mindMaps = try c.decodeIfPresent([VeritasMindMapObject].self, forKey: .mindMaps) ?? []
        pins = try c.decodeIfPresent([VeritasPinObject].self, forKey: .pins) ?? []
        richBodyRTFData = try c.decodeIfPresent(Data.self, forKey: .richBodyRTFData)
        richBodyPlainText = try c.decodeIfPresent(String.self, forKey: .richBodyPlainText) ?? ""
        coverSpec = try c.decodeIfPresent(VeritasCoverSpec.self, forKey: .coverSpec)
        inkZOrder = try c.decodeIfPresent(Double.self, forKey: .inkZOrder) ?? 0.0
        lastViewportX = try c.decodeIfPresent(Double.self, forKey: .lastViewportX)
        lastViewportY = try c.decodeIfPresent(Double.self, forKey: .lastViewportY)
        lastViewportZoom = try c.decodeIfPresent(Double.self, forKey: .lastViewportZoom)
    }
}

// MARK: - Library Organization, Themes & Editor Preferences

public struct LibraryDivider: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var isCollapsed: Bool
    public var sortOrder: Int

    public init(id: UUID = UUID(), name: String, isCollapsed: Bool = false, sortOrder: Int = 0) {
        self.id = id
        self.name = name
        self.isCollapsed = isCollapsed
        self.sortOrder = sortOrder
    }
}

public struct LibrarySubject: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var colorHex: String
    public var dividerId: UUID?
    public var sortOrder: Int

    public init(
        id: UUID = UUID(),
        name: String,
        colorHex: String = "#D33157",
        dividerId: UUID? = nil,
        sortOrder: Int = 0
    ) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.dividerId = dividerId
        self.sortOrder = sortOrder
    }
}

public struct NoteCardSummary: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var title: String
    public var subjectId: UUID?
    public var isFavorite: Bool
    public var isWhiteboard: Bool
    public var isTextDocument: Bool
    public var pageCount: Int
    public var strokeCount: Int
    public var createdAt: Date
    public var modifiedAt: Date
    public var deletedAt: Date?
    public var paperColor: PaperThemeColor
    public var coverSpec: VeritasCoverSpec?

    public init(from doc: VeritasDocument) {
        self.id = doc.id
        self.title = doc.title
        self.subjectId = doc.subjectId
        self.isFavorite = doc.isFavorite
        self.isWhiteboard = doc.layoutMode == .whiteboard
        self.isTextDocument = doc.layoutMode == .textDocument
        self.pageCount = doc.pages.count
        self.strokeCount = doc.strokes.count
        self.createdAt = doc.createdAt
        self.modifiedAt = doc.modifiedAt
        self.deletedAt = doc.deletedAt
        self.paperColor = doc.paperColor
        self.coverSpec = doc.coverSpec
    }

    enum CodingKeys: String, CodingKey {
        case id, title, subjectId, isFavorite, isWhiteboard, isTextDocument, pageCount, strokeCount, createdAt, modifiedAt, deletedAt, paperColor, coverSpec
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        subjectId = try c.decodeIfPresent(UUID.self, forKey: .subjectId)
        isFavorite = try c.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        isWhiteboard = try c.decodeIfPresent(Bool.self, forKey: .isWhiteboard) ?? false
        isTextDocument = try c.decodeIfPresent(Bool.self, forKey: .isTextDocument) ?? false
        pageCount = try c.decodeIfPresent(Int.self, forKey: .pageCount) ?? 1
        strokeCount = try c.decodeIfPresent(Int.self, forKey: .strokeCount) ?? 0
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        modifiedAt = try c.decode(Date.self, forKey: .modifiedAt)
        deletedAt = try c.decodeIfPresent(Date.self, forKey: .deletedAt)
        paperColor = try c.decodeIfPresent(PaperThemeColor.self, forKey: .paperColor) ?? .white
        coverSpec = try c.decodeIfPresent(VeritasCoverSpec.self, forKey: .coverSpec)
    }
}

public enum VeritasThemeID: String, Codable, CaseIterable, Sendable {
    case coreLight = "Core Light"
    case coreDark = "Core Dark"
    case darkBlue = "Dark Blue"
    case jetBlack = "Jet Black"
    case sepia = "Sepia"
    // Editorial UI themes
    case editorialPaper = "Editorial Paper"
    case editorialNight = "Editorial Night"

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case "OwlLuna Paper", "Editorial Paper": self = .editorialPaper
        case "OwlLuna Night", "Editorial Night": self = .editorialNight
        default:
            self = VeritasThemeID(rawValue: raw) ?? .coreLight
        }
    }

    public var isDark: Bool {
        switch self {
        case .coreLight, .sepia, .editorialPaper: return false
        case .coreDark, .darkBlue, .jetBlack, .editorialNight: return true
        }
    }
}

public enum ToolbarDockEdge: String, Codable, CaseIterable, Sendable {
    case top
    case bottom
    case left
    case right
}

public struct VeritasSettings: Codable, Hashable, Sendable {
    public var theme: VeritasThemeID = .coreLight
    public var matchSystemAppearance: Bool = false
    public var contentMatchesTheme: Bool = true
    public var colorfulFolders: Bool = true
    public var keepScreenAwake: Bool = false
    public var toolbarDock: ToolbarDockEdge = .top
    public var defaultLayoutMode: CanvasLayoutMode = .seamless
    public var narrowMargins: Bool = false
    public var sharpMediaCorners: Bool = true
    public var showStatusBarInEditor: Bool = false
    public var twoFingerTapUndoEnabled: Bool = true
    public var threeFingerTapRedoEnabled: Bool = true
    public var applePencilHoverEnabled: Bool = true
    public var pencilDoubleTapTogglesEraser: Bool = true
    public var fingerPansOnly: Bool = true

    public init() {}

    enum CodingKeys: String, CodingKey {
        case theme, matchSystemAppearance, contentMatchesTheme, colorfulFolders, keepScreenAwake
        case toolbarDock, defaultLayoutMode, narrowMargins, sharpMediaCorners, showStatusBarInEditor
        case twoFingerTapUndoEnabled, threeFingerTapRedoEnabled, applePencilHoverEnabled
        case pencilDoubleTapTogglesEraser, fingerPansOnly
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        theme = try c.decodeIfPresent(VeritasThemeID.self, forKey: .theme) ?? .coreLight
        matchSystemAppearance = try c.decodeIfPresent(Bool.self, forKey: .matchSystemAppearance) ?? false
        contentMatchesTheme = try c.decodeIfPresent(Bool.self, forKey: .contentMatchesTheme) ?? true
        colorfulFolders = try c.decodeIfPresent(Bool.self, forKey: .colorfulFolders) ?? true
        keepScreenAwake = try c.decodeIfPresent(Bool.self, forKey: .keepScreenAwake) ?? false
        toolbarDock = try c.decodeIfPresent(ToolbarDockEdge.self, forKey: .toolbarDock) ?? .top
        defaultLayoutMode = try c.decodeIfPresent(CanvasLayoutMode.self, forKey: .defaultLayoutMode) ?? .seamless
        narrowMargins = try c.decodeIfPresent(Bool.self, forKey: .narrowMargins) ?? false
        sharpMediaCorners = try c.decodeIfPresent(Bool.self, forKey: .sharpMediaCorners) ?? true
        showStatusBarInEditor = try c.decodeIfPresent(Bool.self, forKey: .showStatusBarInEditor) ?? false
        twoFingerTapUndoEnabled = try c.decodeIfPresent(Bool.self, forKey: .twoFingerTapUndoEnabled) ?? true
        threeFingerTapRedoEnabled = try c.decodeIfPresent(Bool.self, forKey: .threeFingerTapRedoEnabled) ?? true
        applePencilHoverEnabled = try c.decodeIfPresent(Bool.self, forKey: .applePencilHoverEnabled) ?? true
        pencilDoubleTapTogglesEraser = try c.decodeIfPresent(Bool.self, forKey: .pencilDoubleTapTogglesEraser) ?? true
        fingerPansOnly = try c.decodeIfPresent(Bool.self, forKey: .fingerPansOnly) ?? true
    }
}
