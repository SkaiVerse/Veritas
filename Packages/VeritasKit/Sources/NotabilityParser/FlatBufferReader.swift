import Foundation

/// Safe bounds-checked FlatBuffers reader tailored for Notability NoteBundle and index buffers.
public struct FlatBufferReader: Sendable {
    public let data: Data

    public init(data: Data) {
        self.data = data
    }

    public func u8(at offset: Int) -> UInt8? {
        guard offset >= 0, offset < data.count else { return nil }
        return data[offset]
    }

    public func u16(at offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= data.count else { return nil }
        return UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    public func u32(at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        return UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    public func i32(at offset: Int) -> Int32? {
        guard let bits = u32(at: offset) else { return nil }
        return Int32(bitPattern: bits)
    }

    public func u64(at offset: Int) -> UInt64? {
        guard offset >= 0, offset + 8 <= data.count else { return nil }
        var val: UInt64 = 0
        for b in 0..<8 {
            val |= UInt64(data[offset + b]) << (b * 8)
        }
        return val
    }

    public func f32(at offset: Int) -> Float? {
        guard let bits = u32(at: offset) else { return nil }
        return Float(bitPattern: bits)
    }

    public func bytes(at offset: Int, count: Int) -> Data? {
        guard offset >= 0, count >= 0, offset + count <= data.count else { return nil }
        return data.subdata(in: offset..<(offset + count))
    }

    public func rootTableOffset() -> Int? {
        guard let root = u32(at: 0) else { return nil }
        return Int(root)
    }

    public struct Table: Sendable {
        public let reader: FlatBufferReader
        public let offset: Int
        public let vtableOffset: Int
        public let tableSize: Int
        public let slots: [Int] // relative offsets from `offset`, or 0 if absent

        public func fieldOffset(slot index: Int) -> Int? {
            guard index >= 0, index < slots.count else { return nil }
            let rel = slots[index]
            return rel == 0 ? nil : offset + rel
        }

        public func uint8(slot index: Int, default defaultValue: UInt8 = 0) -> UInt8 {
            guard let f = fieldOffset(slot: index), let v = reader.u8(at: f) else { return defaultValue }
            return v
        }

        public func uint16(slot index: Int, default defaultValue: UInt16 = 0) -> UInt16 {
            guard let f = fieldOffset(slot: index), let v = reader.u16(at: f) else { return defaultValue }
            return v
        }

        public func uint32(slot index: Int) -> UInt32? {
            guard let f = fieldOffset(slot: index) else { return nil }
            return reader.u32(at: f)
        }

        public func uint64(slot index: Int) -> UInt64? {
            guard let f = fieldOffset(slot: index) else { return nil }
            return reader.u64(at: f)
        }

        public func float32(slot index: Int) -> Float? {
            guard let f = fieldOffset(slot: index) else { return nil }
            return reader.f32(at: f)
        }

        public func pointF32(slot index: Int) -> (Double, Double)? {
            guard let f = fieldOffset(slot: index),
                  let x = reader.f32(at: f),
                  let y = reader.f32(at: f + 4) else { return nil }
            return (Double(x), Double(y))
        }

        public func uuidStruct(slot index: Int) -> UUID? {
            guard let f = fieldOffset(slot: index),
                  let raw = reader.bytes(at: f, count: 16) else { return nil }
            let uuidTuple: uuid_t = (
                raw[0], raw[1], raw[2], raw[3], raw[4], raw[5], raw[6], raw[7],
                raw[8], raw[9], raw[10], raw[11], raw[12], raw[13], raw[14], raw[15]
            )
            return UUID(uuid: uuidTuple)
        }

        public func indirectOffset(slot index: Int) -> Int? {
            guard let f = fieldOffset(slot: index), let rel = reader.u32(at: f) else { return nil }
            let target = f + Int(rel)
            return target >= 0 && target < reader.data.count ? target : nil
        }

        public func string(slot index: Int) -> String? {
            guard let strStart = indirectOffset(slot: index),
                  let len = reader.u32(at: strStart),
                  let raw = reader.bytes(at: strStart + 4, count: Int(len)) else { return nil }
            return String(data: raw, encoding: .utf8)
        }

        public func byteVector(slot index: Int) -> Data? {
            guard let vecStart = indirectOffset(slot: index),
                  let len = reader.u32(at: vecStart) else { return nil }
            return reader.bytes(at: vecStart + 4, count: Int(len))
        }

        public func u64Vector(slot index: Int) -> [UInt64] {
            guard let vecStart = indirectOffset(slot: index),
                  let count = reader.u32(at: vecStart) else { return [] }
            var values: [UInt64] = []
            values.reserveCapacity(Int(count))
            for i in 0..<Int(count) {
                if let val = reader.u64(at: vecStart + 4 + i * 8) {
                    values.append(val)
                }
            }
            return values
        }

        public func pointF32Vector(slot index: Int) -> [(Double, Double)] {
            guard let vecStart = indirectOffset(slot: index),
                  let count = reader.u32(at: vecStart),
                  count < 100_000 else { return [] }
            var pts: [(Double, Double)] = []
            pts.reserveCapacity(Int(count))
            for i in 0..<Int(count) {
                let base = vecStart + 4 + i * 8
                if let x = reader.f32(at: base), let y = reader.f32(at: base + 4) {
                    pts.append((Double(x), Double(y)))
                }
            }
            return pts
        }

        public func indirectTable(slot index: Int) -> Table? {
            guard let t = indirectOffset(slot: index) else { return nil }
            return reader.table(at: t)
        }

        public func tableVector(slot index: Int) -> [Table] {
            guard let vecStart = indirectOffset(slot: index),
                  let count = reader.u32(at: vecStart) else { return [] }
            var tables: [Table] = []
            tables.reserveCapacity(Int(count))
            for i in 0..<Int(count) {
                let elemField = vecStart + 4 + i * 4
                guard let rel = reader.u32(at: elemField) else { continue }
                let elemOffset = elemField + Int(rel)
                if let tbl = reader.table(at: elemOffset) {
                    tables.append(tbl)
                }
            }
            return tables
        }
    }

    public func table(at offset: Int) -> Table? {
        guard let vRel = i32(at: offset) else { return nil }
        let voff = offset - Int(vRel)
        // Notability emits `vsize == 2` for some empty payload tables (e.g., initial Page 1 CreatePage).
        guard let vsize = u16(at: voff), let tsize = u16(at: voff + 2),
              vsize >= 2, voff + Int(vsize) <= data.count else { return nil }
        let slotCount = max(0, (Int(vsize) - 4) / 2)
        var slots: [Int] = []
        slots.reserveCapacity(slotCount)
        for i in 0..<slotCount {
            guard let s = u16(at: voff + 4 + i * 2) else { return nil }
            slots.append(Int(s))
        }
        return Table(reader: self, offset: offset, vtableOffset: voff, tableSize: Int(tsize), slots: slots)
    }
}
