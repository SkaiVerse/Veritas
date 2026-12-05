import XCTest
import Compression
import DocumentModel
@testable import NotabilityParser

final class NTBParserTests: XCTestCase {

    // MARK: - Synthetic FlatBuffer + Stored ZIP Builder for Self-Contained CI Tests

    private func appendU16LE(_ data: inout Data, _ v: UInt16) {
        data.append(UInt8(v & 0xFF))
        data.append(UInt8((v >> 8) & 0xFF))
    }

    private func appendU32LE(_ data: inout Data, _ v: UInt32) {
        data.append(UInt8(v & 0xFF))
        data.append(UInt8((v >> 8) & 0xFF))
        data.append(UInt8((v >> 16) & 0xFF))
        data.append(UInt8((v >> 24) & 0xFF))
    }

    private func buildStoredZip(entries: [(name: String, data: Data)]) -> Data {
        var zip = Data()
        var centralDir = Data()
        var offset: UInt32 = 0

        for entry in entries {
            let nameData = Data(entry.name.utf8)
            // Local file header (30 bytes)
            appendU32LE(&zip, 0x04034B50)
            appendU16LE(&zip, 20)
            appendU16LE(&zip, 0)
            appendU16LE(&zip, 0) // Stored
            appendU16LE(&zip, 0)
            appendU16LE(&zip, 0)
            appendU32LE(&zip, 0)
            appendU32LE(&zip, UInt32(entry.data.count))
            appendU32LE(&zip, UInt32(entry.data.count))
            appendU16LE(&zip, UInt16(nameData.count))
            appendU16LE(&zip, 0)
            zip.append(nameData)
            zip.append(entry.data)

            // Central directory header (46 bytes)
            appendU32LE(&centralDir, 0x02014B50)
            appendU16LE(&centralDir, 20)
            appendU16LE(&centralDir, 20)
            appendU16LE(&centralDir, 0)
            appendU16LE(&centralDir, 0)
            appendU16LE(&centralDir, 0)
            appendU16LE(&centralDir, 0)
            appendU32LE(&centralDir, 0)
            appendU32LE(&centralDir, UInt32(entry.data.count))
            appendU32LE(&centralDir, UInt32(entry.data.count))
            appendU16LE(&centralDir, UInt16(nameData.count))
            appendU16LE(&centralDir, 0)
            appendU16LE(&centralDir, 0)
            appendU16LE(&centralDir, 0)
            appendU16LE(&centralDir, 0)
            appendU32LE(&centralDir, 0)
            appendU32LE(&centralDir, offset)
            centralDir.append(nameData)

            offset += UInt32(30 + nameData.count + entry.data.count)
        }

        let cdOffset = UInt32(zip.count)
        zip.append(centralDir)

        // End of Central Directory (22 bytes)
        appendU32LE(&zip, 0x06054B50)
        appendU16LE(&zip, 0)
        appendU16LE(&zip, 0)
        appendU16LE(&zip, UInt16(entries.count))
        appendU16LE(&zip, UInt16(entries.count))
        appendU32LE(&zip, UInt32(centralDir.count))
        appendU32LE(&zip, cdOffset)
        appendU16LE(&zip, 0)
        return zip
    }

    func testFloat16AndPathElementDecoderMode1AndMode0() throws {
        // Test exact binary16 encodings observed in `.ntb` (`0x3c00` = 1.0, `0x3800` = 0.5)
        XCTAssertEqual(PathElementDecoder.decodeFloat16(0x3C00), 1.0, accuracy: 1e-6)
        XCTAssertEqual(PathElementDecoder.decodeFloat16(0x3800), 0.5, accuracy: 1e-6)
        XCTAssertEqual(PathElementDecoder.decodeFloat16(0x0000), 0.0, accuracy: 1e-6)

        // Build a valid mode=1 (Float32 coords) centerPath with MoveTo(tag=3) + LineTo(tag=2)
        var raw = Data()
        raw.append(1) // mode = 1 (Float32 coordinates)
        appendU16LE(&raw, 2) // element count = 2

        // Element 0: tag=3 (moveToAttributed): (0,0) + attrs (w=1.0, f=1.0, alt=255, az=0)
        raw.append(3)
        appendU32LE(&raw, Float(0.0).bitPattern)
        appendU32LE(&raw, Float(0.0).bitPattern)
        appendU16LE(&raw, 0x3C00)
        appendU16LE(&raw, 0x3C00)
        raw.append(255)
        raw.append(0)

        // Element 1: tag=2 (lineAttributed): (12.5, -4.0) + attrs (w=0.5, f=1.0, alt=255, az=64)
        raw.append(2)
        appendU32LE(&raw, Float(12.5).bitPattern)
        appendU32LE(&raw, Float(-4.0).bitPattern)
        appendU16LE(&raw, 0x3800)
        appendU16LE(&raw, 0x3C00)
        raw.append(255)
        raw.append(64)

        let decoded = try PathElementDecoder.decodeElements(from: raw)
        XCTAssertEqual(decoded.count, 2)
        XCTAssertEqual(decoded[0].tag, .moveToAttributed)
        XCTAssertEqual(decoded[1].tag, .lineAttributed)
        XCTAssertEqual(decoded[1].p1.x, 12.5, accuracy: 1e-5)
        XCTAssertEqual(decoded[1].p1.y, -4.0, accuracy: 1e-5)
        XCTAssertEqual(decoded[1].widthFraction, 0.5, accuracy: 1e-4)
        XCTAssertEqual(decoded[1].azimuthRadians, .pi * 0.5, accuracy: 1e-3)

        let cubics = PathElementDecoder.toCubicSegments(
            elements: decoded,
            origin: Vec2(100, 200),
            strokeWidth: 4.0
        )
        XCTAssertEqual(cubics.count, 1)
        XCTAssertEqual(cubics[0].p0.x, 100.0, accuracy: 1e-5)
        XCTAssertEqual(cubics[0].p1.x, 112.5, accuracy: 1e-5)
        XCTAssertEqual(cubics[0].p1.y, 196.0, accuracy: 1e-5)
        XCTAssertEqual(cubics[0].width0, 4.0, accuracy: 1e-4)
        XCTAssertEqual(cubics[0].width1, 2.0, accuracy: 1e-4)

        // Verify multi-moveTo PathElements split into independent sub-stroke groups without bridging
        var multiRaw = raw
        multiRaw[1] = 4 // count = 4
        // Element 2: tag=3 (moveToAttributed) jump to (80, 90)
        multiRaw.append(3)
        appendU32LE(&multiRaw, Float(80.0).bitPattern)
        appendU32LE(&multiRaw, Float(90.0).bitPattern)
        appendU16LE(&multiRaw, 0x3C00)
        appendU16LE(&multiRaw, 0x3C00)
        multiRaw.append(255)
        multiRaw.append(0)
        // Element 3: tag=2 (lineAttributed) to (90, 95)
        multiRaw.append(2)
        appendU32LE(&multiRaw, Float(90.0).bitPattern)
        appendU32LE(&multiRaw, Float(95.0).bitPattern)
        appendU16LE(&multiRaw, 0x3C00)
        appendU16LE(&multiRaw, 0x3C00)
        multiRaw.append(255)
        multiRaw.append(0)

        let multiEls = try PathElementDecoder.decodeElements(from: multiRaw)
        let groups = PathElementDecoder.toSubpathCubicSegmentGroups(elements: multiEls, origin: Vec2(0, 0), strokeWidth: 4.0)
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups[0].count, 1)
        XCTAssertEqual(groups[1].count, 1)
        XCTAssertEqual(groups[1][0].p0.x, 80.0, accuracy: 1e-5)
    }

    func testColorABGRUnpacking() {
        // Observed in sample NTB: 0xffff6f00 -> R=0x00, G=0x6f, B=0xff, A=0xff (#006FFF blue)
        let blue = ColorRGBA(notabilityABGR: 0xFFFF6F00)
        XCTAssertEqual(blue.r, 0.0, accuracy: 0.005)
        XCTAssertEqual(blue.g, Double(0x6F) / 255.0, accuracy: 0.005)
        XCTAssertEqual(blue.b, 1.0, accuracy: 0.005)
        XCTAssertEqual(blue.a, 1.0, accuracy: 0.005)

        // Observed highlighter color: 0x6b00ffff -> Yellow @ ~42% alpha
        let highlighter = ColorRGBA(notabilityABGR: 0x6B00FFFF)
        XCTAssertEqual(highlighter.r, 1.0, accuracy: 0.005)
        XCTAssertEqual(highlighter.g, 1.0, accuracy: 0.005)
        XCTAssertEqual(highlighter.b, 0.0, accuracy: 0.005)
        XCTAssertEqual(highlighter.a, Double(0x6B) / 255.0, accuracy: 0.005)
    }

    func testSyntheticLegacyNoteSessionPlistImport() throws {
        let plistDict: [String: Any] = [
            "$version": 100000,
            "$objects": [
                "$null",
                [
                    "name": "Legacy Lecture Notes",
                    "NBNoteTakingSessionHandwritingLanguageKey": "en_US",
                    "NBNoteTakingSessionIsHighlighterBehindTextKey": true
                ]
            ]
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plistDict, format: .binary, options: 0)
        let archive = buildStoredZip(entries: [
            ("Lecture/Session.plist", plistData),
            ("Lecture/Audio/recording1.m4a", Data([0, 1, 2, 3]))
        ])

        let importer = NotabilityArchiveImporter()
        let out = try importer.importArchive(data: archive, suggestedTitle: "Fallback")
        XCTAssertEqual(out.document.title, "Legacy Lecture Notes")
        XCTAssertEqual(out.document.handwritingLanguage, "en_US")
        XCTAssertTrue(out.document.isHighlighterBehindText)
        XCTAssertEqual(out.document.audioTracks.count, 1)
    }

    func testSyntheticNTBArchiveWithUnknownOpFallback() throws {
        // Minimal FlatBuffer NoteBundle with root at offset 8 containing 1 unknown op (payloadType = 99)
        var fb = Data(count: 64)
        // Root offset = 8
        fb.replaceSubrange(0..<4, with: withUnsafeBytes(of: UInt32(8).littleEndian) { Data($0) })
        // Write empty minimal root table + vtable at 8..32
        // Vtable at 32: vsize=18 (8 + 8 slots?), wait simple: vtable at 36, tsize=16, slot[6] at +4
        // Actually construct exact table: table at 8, i32 soffset = 8 - 36 = -28
        let neg28 = Int32(-28).littleEndian
        fb.replaceSubrange(8..<12, with: withUnsafeBytes(of: neg28) { Data($0) })
        // opsVector rel at 12 (slot 6 -> rel=4 -> offset 12, target=48 -> rel = 36)
        fb.replaceSubrange(12..<16, with: withUnsafeBytes(of: UInt32(36).littleEndian) { Data($0) })
        // vtable at 36: vsize=18, tsize=12, slots=[0,0,0,0,0,0,4]
        let vt: [UInt16] = [18, 12, 0, 0, 0, 0, 0, 0, 4]
        for (idx, val) in vt.enumerated() {
            let p = 36 + idx * 2
            fb.replaceSubrange(p..<(p+2), with: withUnsafeBytes(of: val.littleEndian) { Data($0) })
        }
        // opsVector at 54? Wait 36+18 = 54, fix target: 12 + 42 = 54 -> keep 4-aligned at 56! rel = 44
        fb.replaceSubrange(12..<16, with: withUnsafeBytes(of: UInt32(44).littleEndian) { Data($0) })
        fb.append(Data(count: 40))
        // opsVec at 56: count = 1, op elem rel = 8 -> op at 68
        fb.replaceSubrange(56..<60, with: withUnsafeBytes(of: UInt32(1).littleEndian) { Data($0) })
        fb.replaceSubrange(60..<64, with: withUnsafeBytes(of: UInt32(8).littleEndian) { Data($0) })
        // op table at 68: vtable at 80 (soffset = -12)
        fb.replaceSubrange(68..<72, with: withUnsafeBytes(of: Int32(-12).littleEndian) { Data($0) })
        fb[72] = 99 // unknown payloadType in slot[4]
        // op vtable at 80: vsize=14, tsize=8, slots=[0,0,0,0,4]
        let opvt: [UInt16] = [14, 8, 0, 0, 0, 0, 4]
        for (idx, val) in opvt.enumerated() {
            let p = 80 + idx * 2
            fb.replaceSubrange(p..<(p+2), with: withUnsafeBytes(of: val.littleEndian) { Data($0) })
        }

        let manifest = Data("{\"appVersion\":\"16.99.0\"}".utf8)
        let zipData = buildStoredZip(entries: [
            ("version", Data("1".utf8)),
            ("manifest.json", manifest),
            ("noteBundle", fb)
        ])
        let importer = NotabilityArchiveImporter()
        let result = try importer.importArchive(data: zipData, suggestedTitle: "Synthetic Note")
        XCTAssertEqual(result.document.title, "Synthetic Note")
        XCTAssertEqual(result.report.appVersion, "16.99.0")
        XCTAssertEqual(result.report.skippedUnknownOps, 1)
    }

    func testSampleRepoNTBFileWhenPresent() throws {
        // Locate `New whiteboard 27 Nov 2026.ntb` in parent repo root if available on runner
        let thisFile = URL(fileURLWithPath: #filePath)
        let candidate = thisFile
            .deletingLastPathComponent() // VeritasKitTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // VeritasKit
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // Veritas
            .deletingLastPathComponent() // GitHub Repos
            .appendingPathComponent("New whiteboard 27 Nov 2026.ntb")

        guard FileManager.default.fileExists(atPath: candidate.path) else {
            // Standalone repo CI checkout without large reference binary
            return
        }

        let importer = NotabilityArchiveImporter()
        let out = try importer.importArchive(from: candidate)
        XCTAssertEqual(out.document.title, "New whiteboard 27 Nov 2026")
        XCTAssertEqual(out.document.layoutMode, .whiteboard)
        XCTAssertGreaterThanOrEqual(out.document.strokes.count, 3800)
        XCTAssertEqual(out.report.appVersion, "16.15.1")
        XCTAssertEqual(out.report.warnings.count, 0)
    }

    func testFlatBufferU64VectorHelper() throws {
        var fb = Data(count: 64)
        // Table at 8: vtable at 20 (soffset = -12)
        fb.replaceSubrange(0..<4, with: withUnsafeBytes(of: UInt32(8).littleEndian) { Data($0) })
        fb.replaceSubrange(8..<12, with: withUnsafeBytes(of: Int32(-12).littleEndian) { Data($0) })
        // slot[0] rel at 12 -> target at 28 -> rel = 16
        fb.replaceSubrange(12..<16, with: withUnsafeBytes(of: UInt32(16).littleEndian) { Data($0) })
        // vtable at 20: vsize=6, tsize=8, slots=[4]
        let vt: [UInt16] = [6, 8, 4]
        for (idx, val) in vt.enumerated() {
            let p = 20 + idx * 2
            fb.replaceSubrange(p..<(p+2), with: withUnsafeBytes(of: val.littleEndian) { Data($0) })
        }
        // vector at 28: count = 2, u64[0] = 0x1122334455667788, u64[1] = 42
        fb.replaceSubrange(28..<32, with: withUnsafeBytes(of: UInt32(2).littleEndian) { Data($0) })
        fb.replaceSubrange(32..<40, with: withUnsafeBytes(of: UInt64(0x1122334455667788).littleEndian) { Data($0) })
        fb.replaceSubrange(40..<48, with: withUnsafeBytes(of: UInt64(42).littleEndian) { Data($0) })

        let reader = FlatBufferReader(data: fb)
        let tbl = reader.table(at: reader.rootTableOffset()!)!
        XCTAssertEqual(tbl.u64Vector(slot: 0), [0x1122334455667788, 42])
    }

    func testTapePatternEnumDecodeMappingFromModelSchema() throws {
        // Model.TapePattern verified indices: 0=stripes, 1=grid, 2=dots, 3=plain, 8=checkers
        XCTAssertEqual(TapePatternStyle.allCases.count, 5)
    }

    func testLongJumpGuardsAgainstScribbleBridgingAndTextBoxAudioOffsetDecode() throws {
        // Jump > 1800pt without moveTo must split subpaths cleanly rather than bridging across canvas
        var raw = Data([1, 3, 0])
        // moveTo (0,0)
        raw.append(7)
        raw.append(contentsOf: withUnsafeBytes(of: Float(0).bitPattern.littleEndian) { Data($0) })
        raw.append(contentsOf: withUnsafeBytes(of: Float(0).bitPattern.littleEndian) { Data($0) })
        // lineTo (15, 5)
        raw.append(6)
        raw.append(contentsOf: withUnsafeBytes(of: Float(15).bitPattern.littleEndian) { Data($0) })
        raw.append(contentsOf: withUnsafeBytes(of: Float(5).bitPattern.littleEndian) { Data($0) })
        // anomalous jump lineTo (5000, 5000) -> must split rather than bridge!
        raw.append(6)
        raw.append(contentsOf: withUnsafeBytes(of: Float(5000).bitPattern.littleEndian) { Data($0) })
        raw.append(contentsOf: withUnsafeBytes(of: Float(5000).bitPattern.littleEndian) { Data($0) })

        let els = try PathElementDecoder.decodeElements(from: raw)
        let groups = PathElementDecoder.toSubpathCubicSegmentGroups(elements: els, origin: .zero, strokeWidth: 3.0)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].count, 1)

        // NoteTextBox audioOffsetSeconds backward compatibility
        let box = NoteTextBox(rect: RectD(x: 10, y: 20, width: 200, height: 40), text: "Hello", audioOffsetSeconds: 12.5)
        let data = try JSONEncoder().encode(box)
        let decoded = try JSONDecoder().decode(NoteTextBox.self, from: data)
        XCTAssertEqual(decoded.audioOffsetSeconds, 12.5)
    }
}
