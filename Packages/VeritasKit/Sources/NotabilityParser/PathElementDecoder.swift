import Foundation
import DocumentModel

/// Decodes Notability Model.PathElement compressed binary vectors from `.ntb` CreateInk/ModifyInk payloads.
/// Reverse-engineered directly from Notability `Model.framework` (`FUN_00127f10` / `FUN_00127cd0` / `FUN_00127c4c`).
public enum PathElementDecoder {
    public enum ElementTag: UInt8, Sendable {
        case cubicAttributed = 0
        case quadAttributed = 1
        case lineAttributed = 2
        case moveToAttributed = 3
        case cubic = 4
        case quad = 5
        case line = 6
        case moveTo = 7

        public var hasAttributes: Bool { rawValue < 4 }
        public var hasSecondPoint: Bool { (rawValue & 0xFA) == 0 }
        public var hasThirdPoint: Bool { (rawValue & 0xFB) == 0 }
    }

    public struct DecodedElement: Sendable, Hashable {
        public let tag: ElementTag
        public let p1: Vec2
        public let p2: Vec2?
        public let p3: Vec2?
        public let widthFraction: Double
        public let force: Double
        public let altitudeRadians: Double
        public let azimuthRadians: Double
    }

    public enum DecodeError: Error, LocalizedError {
        case truncatedHeader
        case unknownTag(UInt8)
        case truncatedPayload

        public var errorDescription: String? {
            switch self {
            case .truncatedHeader: return "PathElement byte stream header is truncated."
            case .unknownTag(let t): return "Unknown PathElement tag \(t)."
            case .truncatedPayload: return "PathElement byte stream ended unexpectedly."
            }
        }
    }

    /// Architecture-safe IEEE 754 binary16 -> Float conversion (works identically on arm64 & x86_64).
    public static func decodeFloat16(_ bits: UInt16) -> Double {
        let sign = UInt32((bits >> 15) & 0x1) << 31
        let exp = UInt32((bits >> 10) & 0x1F)
        let mant = UInt32(bits & 0x3FF)

        let fBits: UInt32
        if exp == 0 {
            if mant == 0 {
                fBits = sign
            } else {
                // Subnormal
                var m = mant
                var e: UInt32 = 127 - 15 + 1
                while (m & 0x400) == 0 {
                    m <<= 1
                    e -= 1
                }
                m &= 0x3FF
                fBits = sign | (e << 23) | (m << 13)
            }
        } else if exp == 31 {
            fBits = sign | 0x7F800000 | (mant << 13)
        } else {
            fBits = sign | ((exp + 112) << 23) | (mant << 13)
        }
        return Double(Float(bitPattern: fBits))
    }

    /// Parses Notability's 3-byte header + N packed PathElements into strongly-typed structs.
    public static func decodeElements(from raw: Data) throws -> [DecodedElement] {
        guard raw.count >= 3 else { throw DecodeError.truncatedHeader }
        let mode = raw[raw.startIndex]
        let isFloat32 = (mode == 1)
        let count = Int(UInt16(raw[raw.startIndex + 1]) | (UInt16(raw[raw.startIndex + 2]) << 8))

        var cursor = raw.startIndex + 3
        let end = raw.endIndex

        func readU16() throws -> UInt16 {
            guard cursor + 2 <= end else { throw DecodeError.truncatedPayload }
            let val = UInt16(raw[cursor]) | (UInt16(raw[cursor + 1]) << 8)
            cursor += 2
            return val
        }

        func readF32() throws -> Double {
            guard cursor + 4 <= end else { throw DecodeError.truncatedPayload }
            let bits = UInt32(raw[cursor])
                | (UInt32(raw[cursor + 1]) << 8)
                | (UInt32(raw[cursor + 2]) << 16)
                | (UInt32(raw[cursor + 3]) << 24)
            cursor += 4
            return Double(Float(bitPattern: bits))
        }

        func readPoint() throws -> Vec2 {
            if isFloat32 {
                let x = try readF32()
                let y = try readF32()
                return Vec2(x, y)
            } else {
                let x = decodeFloat16(try readU16())
                let y = decodeFloat16(try readU16())
                return Vec2(x, y)
            }
        }

        var result: [DecodedElement] = []
        result.reserveCapacity(count)

        for _ in 0..<count {
            guard cursor < end else { throw DecodeError.truncatedPayload }
            let rawTag = raw[cursor]
            cursor += 1
            guard let tag = ElementTag(rawValue: rawTag) else {
                throw DecodeError.unknownTag(rawTag)
            }

            let p1 = try readPoint()
            let p2 = tag.hasSecondPoint ? try readPoint() : nil
            let p3 = tag.hasThirdPoint ? try readPoint() : nil

            var wFrac = 1.0
            var force = 1.0
            var alt = Double.pi * 0.5
            var az = 0.0

            if tag.hasAttributes {
                wFrac = decodeFloat16(try readU16())
                force = decodeFloat16(try readU16())
                guard cursor + 2 <= end else { throw DecodeError.truncatedPayload }
                let altByte = raw[cursor]
                let azByte = raw[cursor + 1]
                cursor += 2
                alt = (Double(altByte) / 255.0) * (Double.pi * 0.5)
                az = (Double(azByte) / 256.0) * (Double.pi * 2.0)
            }

            result.append(DecodedElement(
                tag: tag,
                p1: p1,
                p2: p2,
                p3: p3,
                widthFraction: wFrac,
                force: force,
                altitudeRadians: alt,
                azimuthRadians: az
            ))
        }
        return result
    }

    @inline(__always)
    public static func transformPoint(
        _ local: Vec2,
        origin: Vec2,
        rotation: Double,
        scale: Vec2
    ) -> Vec2 {
        let sx = scale.x * local.x
        let sy = scale.y * local.y
        if abs(rotation) < 1e-6 {
            return Vec2(origin.x + sx, origin.y + sy)
        }
        let c = cos(rotation)
        let s = sin(rotation)
        return Vec2(
            origin.x + sx * c - sy * s,
            origin.y + sx * s + sy * c
        )
    }

    /// Converts PathElements to sampled polyline points (used for `.ntb` Tape brush strokes).
    public static func polylinePoints(
        elements: [DecodedElement],
        origin: Vec2,
        rotation: Double = 0,
        scale: Vec2 = Vec2(1, 1)
    ) -> [Vec2] {
        var pts: [Vec2] = []
        pts.reserveCapacity(elements.count)
        for el in elements {
            let local: Vec2
            switch el.tag {
            case .moveTo, .moveToAttributed, .line, .lineAttributed:
                local = el.p1
            case .quad, .quadAttributed:
                local = el.p2 ?? el.p1
            case .cubic, .cubicAttributed:
                local = el.p3 ?? el.p2 ?? el.p1
            }
            let candidate = transformPoint(local, origin: origin, rotation: rotation, scale: scale)
            if candidate.x.isFinite && candidate.y.isFinite && abs(candidate.x) < 250_000 && abs(candidate.y) < 250_000 {
                pts.append(candidate)
            }
        }
        return pts
    }

    /// Splits multi-subpath PathElements at each `moveTo` so independent sub-contours never bridge across empty space.
    public static func toSubpathCubicSegmentGroups(
        elements: [DecodedElement],
        origin: Vec2,
        strokeWidth: Double,
        rotation: Double = 0,
        scale: Vec2 = Vec2(1, 1)
    ) -> [[CubicInkSegment]] {
        @inline(__always)
        func isValidPoint(_ p: Vec2) -> Bool {
            p.x.isFinite && p.y.isFinite && abs(p.x) < 250_000 && abs(p.y) < 250_000
        }

        guard isValidPoint(origin) else { return [] }
        var current = origin
        var lastFracW = elements.first?.widthFraction.isFinite == true ? (elements.first?.widthFraction ?? 1.0) : 1.0
        var lastForce = elements.first?.force.isFinite == true ? (elements.first?.force ?? 1.0) : 1.0
        var lastAlt = elements.first?.altitudeRadians ?? (Double.pi * 0.5)
        var lastAz = elements.first?.azimuthRadians ?? 0.0

        var groups: [[CubicInkSegment]] = []
        var activeGroup: [CubicInkSegment] = []
        var hasPendingDotMove = false
        var pendingDotWidth = strokeWidth
        var pendingDotForce = lastForce
        var pendingDotAlt = lastAlt
        var pendingDotAz = lastAz

        @inline(__always)
        func flushPendingDotIfEmpty() {
            guard hasPendingDotMove, activeGroup.isEmpty else { return }
            activeGroup.append(CubicInkSegment(
                p0: current,
                cp1: current,
                cp2: current,
                p1: Vec2(current.x + 0.05, current.y),
                width0: pendingDotWidth,
                width1: pendingDotWidth,
                force0: pendingDotForce,
                force1: pendingDotForce,
                altitude0: pendingDotAlt,
                altitude1: pendingDotAlt,
                azimuth0: pendingDotAz,
                azimuth1: pendingDotAz
            ))
        }

        func breakSubpathIfNeeded() {
            flushPendingDotIfEmpty()
            if !activeGroup.isEmpty {
                groups.append(activeGroup)
                activeGroup.removeAll(keepingCapacity: true)
            }
        }

        for el in elements {
            let safeFracW = (el.widthFraction.isFinite && el.widthFraction > 0) ? min(el.widthFraction, 8.0) : lastFracW
            let safeForce = el.force.isFinite ? min(max(el.force, 0.01), 4.0) : lastForce
            let absP1 = transformPoint(el.p1, origin: origin, rotation: rotation, scale: scale)
            guard isValidPoint(absP1) else {
                breakSubpathIfNeeded()
                continue
            }
            let w0 = max(0.2, strokeWidth * lastFracW)
            let w1 = max(0.2, strokeWidth * safeFracW)

            switch el.tag {
            case .moveTo, .moveToAttributed:
                breakSubpathIfNeeded()
                current = absP1
                hasPendingDotMove = true
                pendingDotWidth = w1
                pendingDotForce = safeForce
                pendingDotAlt = el.altitudeRadians
                pendingDotAz = el.azimuthRadians

            case .line, .lineAttributed:
                if current.distance(to: absP1) > 1800.0 {
                    breakSubpathIfNeeded()
                    current = absP1
                    continue
                }
                hasPendingDotMove = false
                activeGroup.append(CubicInkSegment(
                    p0: current,
                    cp1: current,
                    cp2: absP1,
                    p1: absP1,
                    width0: w0,
                    width1: w1,
                    force0: lastForce,
                    force1: safeForce,
                    altitude0: lastAlt,
                    altitude1: el.altitudeRadians,
                    azimuth0: lastAz,
                    azimuth1: el.azimuthRadians
                ))
                current = absP1

            case .quad, .quadAttributed:
                let absEnd = el.p2.map { transformPoint($0, origin: origin, rotation: rotation, scale: scale) } ?? absP1
                guard isValidPoint(absEnd),
                      current.distance(to: absEnd) <= 1800.0,
                      current.distance(to: absP1) <= 1800.0 else {
                    breakSubpathIfNeeded()
                    if isValidPoint(absEnd) { current = absEnd }
                    continue
                }
                hasPendingDotMove = false
                let cp1 = current + (absP1 - current) * (2.0 / 3.0)
                let cp2 = absEnd + (absP1 - absEnd) * (2.0 / 3.0)
                activeGroup.append(CubicInkSegment(
                    p0: current,
                    cp1: cp1,
                    cp2: cp2,
                    p1: absEnd,
                    width0: w0,
                    width1: w1,
                    force0: lastForce,
                    force1: safeForce,
                    altitude0: lastAlt,
                    altitude1: el.altitudeRadians,
                    azimuth0: lastAz,
                    azimuth1: el.azimuthRadians
                ))
                current = absEnd

            case .cubic, .cubicAttributed:
                let absCP2 = el.p2.map { transformPoint($0, origin: origin, rotation: rotation, scale: scale) } ?? absP1
                let absEnd = el.p3.map { transformPoint($0, origin: origin, rotation: rotation, scale: scale) } ?? absCP2
                guard isValidPoint(absCP2), isValidPoint(absEnd),
                      current.distance(to: absEnd) <= 1800.0,
                      current.distance(to: absP1) <= 1800.0,
                      absEnd.distance(to: absCP2) <= 1800.0 else {
                    breakSubpathIfNeeded()
                    if isValidPoint(absEnd) { current = absEnd }
                    continue
                }
                hasPendingDotMove = false
                activeGroup.append(CubicInkSegment(
                    p0: current,
                    cp1: absP1,
                    cp2: absCP2,
                    p1: absEnd,
                    width0: w0,
                    width1: w1,
                    force0: lastForce,
                    force1: safeForce,
                    altitude0: lastAlt,
                    altitude1: el.altitudeRadians,
                    azimuth0: lastAz,
                    azimuth1: el.azimuthRadians
                ))
                current = absEnd
            }

            lastFracW = safeFracW
            lastForce = safeForce
            lastAlt = el.altitudeRadians
            lastAz = el.azimuthRadians
        }
        flushPendingDotIfEmpty()
        if !activeGroup.isEmpty {
            groups.append(activeGroup)
        }
        return groups
    }

    /// Converts Notability's relative PathElements + CreateInk origin into flattened Veritas `CubicInkSegment`s.
    public static func toCubicSegments(
        elements: [DecodedElement],
        origin: Vec2,
        strokeWidth: Double,
        rotation: Double = 0,
        scale: Vec2 = Vec2(1, 1)
    ) -> [CubicInkSegment] {
        toSubpathCubicSegmentGroups(
            elements: elements,
            origin: origin,
            strokeWidth: strokeWidth,
            rotation: rotation,
            scale: scale
        ).flatMap { $0 }
    }
}
