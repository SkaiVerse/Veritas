import Foundation
import Compression

public enum ZipReaderError: Error, LocalizedError {
    case invalidArchive
    case unsupportedCompression(UInt16)
    case corruptedEntry(String)

    public var errorDescription: String? {
        switch self {
        case .invalidArchive: return "The file is not a valid ZIP archive."
        case .unsupportedCompression(let method): return "Unsupported ZIP compression method \(method)."
        case .corruptedEntry(let name): return "Corrupted ZIP entry: \(name)."
        }
    }
}

public struct ZipArchiveEntry: Sendable {
    public let name: String
    public let compressionMethod: UInt16
    public let compressedSize: Int
    public let uncompressedSize: Int
    public let localHeaderOffset: Int
}

/// Pure Swift + Apple Compression framework ZIP reader (handles Stored & Deflate on both iOS and macOS).
public struct ZipReader {
    public let data: Data
    public let entries: [ZipArchiveEntry]

    public init(data: Data) throws {
        self.data = data
        self.entries = try Self.parseCentralDirectory(from: data)
    }

    public func entry(named name: String) -> ZipArchiveEntry? {
        entries.first { $0.name == name }
    }

    public func readEntry(_ entry: ZipArchiveEntry) throws -> Data {
        let off = entry.localHeaderOffset
        guard off >= 0, off + 30 <= data.count else {
            throw ZipReaderError.corruptedEntry(entry.name)
        }
        guard readUInt32LE(at: off) == 0x04034B50 else {
            throw ZipReaderError.corruptedEntry(entry.name)
        }
        let nameLen = Int(readUInt16LE(at: off + 26))
        let extraLen = Int(readUInt16LE(at: off + 28))
        let payloadStart = off + 30 + nameLen + extraLen
        let payloadEnd = payloadStart + entry.compressedSize
        guard payloadStart >= 0, payloadEnd <= data.count else {
            throw ZipReaderError.corruptedEntry(entry.name)
        }
        let compressedSlice = data.subdata(in: payloadStart..<payloadEnd)

        switch entry.compressionMethod {
        case 0:
            return compressedSlice
        case 8:
            if entry.uncompressedSize == 0 { return Data() }
            // Provide a generous headroom in case metadata lies slightly, at least uncompressedSize
            let dstCapacity = max(entry.uncompressedSize, 64)
            var out = Data(count: dstCapacity)
            let decodedCount = compressedSlice.withUnsafeBytes { srcBuf -> Int in
                guard let srcBase = srcBuf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return out.withUnsafeMutableBytes { dstBuf -> Int in
                    guard let dstBase = dstBuf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                    return compression_decode_buffer(
                        dstBase,
                        dstCapacity,
                        srcBase,
                        compressedSlice.count,
                        nil,
                        COMPRESSION_ZLIB
                    )
                }
            }
            guard decodedCount > 0 else {
                throw ZipReaderError.corruptedEntry(entry.name)
            }
            out.count = decodedCount
            return out
        default:
            throw ZipReaderError.unsupportedCompression(entry.compressionMethod)
        }
    }

    public func readData(for entryName: String) throws -> Data? {
        guard let e = entry(named: entryName) else { return nil }
        return try readEntry(e)
    }

    private static func parseCentralDirectory(from data: Data) throws -> [ZipArchiveEntry] {
        guard data.count >= 22 else { throw ZipReaderError.invalidArchive }
        // Search backwards up to 64 KB for End of Central Directory (0x06054b50)
        let minSearch = max(0, data.count - 65_557)
        var eocdOffset: Int?
        var i = data.count - 22
        while i >= minSearch {
            if u32LE(data, at: i) == 0x06054B50 {
                eocdOffset = i
                break
            }
            i -= 1
        }
        guard let eocd = eocdOffset else { throw ZipReaderError.invalidArchive }

        let totalEntries = Int(u16LE(data, at: eocd + 10))
        let cdOffset = Int(u32LE(data, at: eocd + 16))
        guard cdOffset >= 0, cdOffset <= data.count else { throw ZipReaderError.invalidArchive }

        var cursor = cdOffset
        var result: [ZipArchiveEntry] = []
        result.reserveCapacity(totalEntries)

        for _ in 0..<totalEntries {
            guard cursor + 46 <= data.count, u32LE(data, at: cursor) == 0x02014B50 else { break }
            let method = u16LE(data, at: cursor + 10)
            let compSize = Int(u32LE(data, at: cursor + 20))
            let uncompSize = Int(u32LE(data, at: cursor + 24))
            let nameLen = Int(u16LE(data, at: cursor + 28))
            let extraLen = Int(u16LE(data, at: cursor + 30))
            let commentLen = Int(u16LE(data, at: cursor + 32))
            let localOffset = Int(u32LE(data, at: cursor + 42))

            let nameStart = cursor + 46
            let nameEnd = nameStart + nameLen
            guard nameEnd <= data.count else { break }
            let name = String(data: data.subdata(in: nameStart..<nameEnd), encoding: .utf8)
                ?? String(data: data.subdata(in: nameStart..<nameEnd), encoding: .isoLatin1)
                ?? ""

            if !name.hasSuffix("/") {
                result.append(ZipArchiveEntry(
                    name: name,
                    compressionMethod: method,
                    compressedSize: compSize,
                    uncompressedSize: uncompSize,
                    localHeaderOffset: localOffset
                ))
            }
            cursor = nameEnd + extraLen + commentLen
        }
        return result
    }

    private func readUInt16LE(at offset: Int) -> UInt16 {
        Self.u16LE(data, at: offset)
    }

    private func readUInt32LE(at offset: Int) -> UInt32 {
        Self.u32LE(data, at: offset)
    }

    private static func u16LE(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func u32LE(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }
}
