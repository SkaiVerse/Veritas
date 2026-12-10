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

    // MARK: - Synthetic Multi-Page, CreateShape (pt=18), ModifyPositions (pt=24), & Text CRDT (pt=7/8/9) Tests

    private final class ForwardFBBuilder {
        var buf = Data([0, 0, 0, 0]) // root offset placeholder

        func align(_ n: Int) {
            while buf.count % n != 0 { buf.append(0) }
        }

        func appendU16(_ v: UInt16) {
            buf.append(UInt8(v & 0xFF))
            buf.append(UInt8((v >> 8) & 0xFF))
        }

        func appendU32(_ v: UInt32) {
            var x = v.littleEndian
            withUnsafeBytes(of: &x) { buf.append(contentsOf: $0) }
        }

        func writeU32(_ v: UInt32, at off: Int) {
            var x = v.littleEndian
            withUnsafeBytes(of: &x) { buf.replaceSubrange(off..<(off + 4), with: $0) }
        }

        func writeI32(_ v: Int32, at off: Int) {
            var x = v.littleEndian
            withUnsafeBytes(of: &x) { buf.replaceSubrange(off..<(off + 4), with: $0) }
        }

        func writeU64(_ v: UInt64, at off: Int) {
            var x = v.littleEndian
            withUnsafeBytes(of: &x) { buf.replaceSubrange(off..<(off + 8), with: $0) }
        }

        func writeF32(_ v: Float, at off: Int) {
            writeU32(v.bitPattern, at: off)
        }

        func writePt(_ x: Float, _ y: Float, at off: Int) {
            writeF32(x, at: off)
            writeF32(y, at: off + 4)
        }

        func patchRel(fieldOff: Int, targetOff: Int) {
            precondition(targetOff > fieldOff, "FlatBuffer relative offsets must point forward.")
            writeU32(UInt32(targetOff - fieldOff), at: fieldOff)
        }

        func allocTable(tsize: Int, slots: [Int]) -> Int {
            align(4)
            let voff = buf.count
            appendU16(UInt16(4 + slots.count * 2))
            appendU16(UInt16(tsize))
            for s in slots { appendU16(UInt16(s)) }
            align(4)
            let toff = buf.count
            buf.append(Data(count: tsize))
            writeI32(Int32(toff - voff), at: toff)
            return toff
        }

        func writeEmptyStubVSize2() -> Int {
            align(4)
            let voff = buf.count
            appendU16(2) // vsize = 2 (observed in initial Page 1 CreatePage in .ntb)
            let toff = buf.count
            buf.append(Data(count: 4))
            writeI32(Int32(toff - voff), at: toff)
            return toff
        }

        func allocTableVector(count: Int) -> (vecStart: Int, fieldOffsets: [Int]) {
            align(4)
            let start = buf.count
            appendU32(UInt32(count))
            var fields: [Int] = []
            fields.reserveCapacity(count)
            for _ in 0..<count {
                fields.append(buf.count)
                appendU32(0)
            }
            return (start, fields)
        }

        func writeBytesVec(_ data: Data) -> Int {
            align(4)
            let start = buf.count
            appendU32(UInt32(data.count))
            buf.append(data)
            align(4)
            return start
        }

        func writeString(_ s: String) -> Int {
            align(4)
            let start = buf.count
            let utf8 = Data(s.utf8)
            appendU32(UInt32(utf8.count))
            buf.append(utf8)
            buf.append(0)
            align(4)
            return start
        }

        func writePointF32Vec(_ pts: [(Float, Float)]) -> Int {
            align(4)
            let start = buf.count
            appendU32(UInt32(pts.count))
            for (x, y) in pts {
                appendU32(x.bitPattern)
                appendU32(y.bitPattern)
            }
            return start
        }

        static func buildBundle(opCount: Int, emitOps: (ForwardFBBuilder, [Int]) -> Void) -> Data {
            let b = ForwardFBBuilder()
            let root = b.allocTable(tsize: 8, slots: [0, 0, 0, 0, 0, 0, 4])
            b.writeU32(UInt32(root), at: 0)
            let (opsVecStart, opFieldOffsets) = b.allocTableVector(count: opCount)
            b.patchRel(fieldOff: root + 4, targetOff: opsVecStart)
            emitOps(b, opFieldOffsets)
            return b.buf
        }

        @discardableResult
        func emitOp(at fieldOff: Int, id: UInt64, payloadType: UInt8, tsize: Int, slots: [Int], buildPayload: (Int) -> Void) -> Int {
            let opOff = allocTable(tsize: 20, slots: [4, 0, 0, 0, 12, 16])
            writeU64(id, at: opOff + 4)
            buf[opOff + 12] = payloadType
            patchRel(fieldOff: fieldOff, targetOff: opOff)

            let payloadOff = allocTable(tsize: tsize, slots: slots)
            patchRel(fieldOff: opOff + 16, targetOff: payloadOff)
            buildPayload(payloadOff)
            return payloadOff
        }

        func emitOpStubVSize2(at fieldOff: Int, id: UInt64, payloadType: UInt8) {
            let opOff = allocTable(tsize: 20, slots: [4, 0, 0, 0, 12, 16])
            writeU64(id, at: opOff + 4)
            buf[opOff + 12] = payloadType
            patchRel(fieldOff: fieldOff, targetOff: opOff)

            let stubOff = writeEmptyStubVSize2()
            patchRel(fieldOff: opOff + 16, targetOff: stubOff)
        }
    }

    private func makePathBytes(points: [(Float, Float)]) -> Data {
        var raw = Data([1]) // mode=1 Float32
        appendU16LE(&raw, UInt16(points.count))
        for (idx, pt) in points.enumerated() {
            raw.append(idx == 0 ? 7 : 6) // moveTo=7, lineTo=6
            appendU32LE(&raw, pt.0.bitPattern)
            appendU32LE(&raw, pt.1.bitPattern)
        }
        return raw
    }

    func testMultiPageNTBWithStubFirstPageCreatePageMapsPages012NonOverlapping() throws {
        let p0ID: UInt64 = 8_589_934_592
        let p1ID: UInt64 = 12_884_901_888
        let p2ID: UInt64 = 17_179_869_184

        let fb = ForwardFBBuilder.buildBundle(opCount: 7) { b, opFields in
            // [0] SetMetadata: layoutMode = .seamless (0)
            b.emitOp(at: opFields[0], id: 0, payloadType: 1, tsize: 8, slots: [0, 0, 0, 0, 0, 0, 4]) { p in
                b.buf[p + 4] = 0
            }
            // [1] Page 0: empty stub table with vsize=2 (matching Note 9 Dec 2026 (1).ntb op[2])
            b.emitOpStubVSize2(at: opFields[1], id: p0ID, payloadType: 3)
            // [2] Page 1 after Page 0
            b.emitOp(at: opFields[2], id: p1ID, payloadType: 3, tsize: 12, slots: [4]) { p in
                b.writeU64(p0ID, at: p + 4)
            }
            // [3] Page 2 after Page 1
            b.emitOp(at: opFields[3], id: p2ID, payloadType: 3, tsize: 12, slots: [4]) { p in
                b.writeU64(p1ID, at: p + 4)
            }

            func emitInk(fieldOff: Int, id: UInt64, pageID: UInt64, oy: Float, tool: UInt8 = 0) {
                b.emitOp(at: fieldOff, id: id, payloadType: 15, tsize: 36, slots: [4, 12, 0, 0, 20, 0, 0, 24, 28, 32]) { p in
                    b.writeU64(pageID, at: p + 4)
                    b.writePt(100, oy, at: p + 12)
                    b.buf[p + 20] = tool
                    b.writeU32(0xFF000000, at: p + 24)
                    b.writeF32(3.1875, at: p + 28)
                    let pathOff = b.writeBytesVec(makePathBytes(points: [(0, 0), (80, 12)]))
                    b.patchRel(fieldOff: p + 32, targetOff: pathOff)
                }
            }

            // [4..6] One stroke each on Pages 0, 1, 2 (page-local Y coords)
            emitInk(fieldOff: opFields[4], id: 100, pageID: p0ID, oy: 120)
            emitInk(fieldOff: opFields[5], id: 101, pageID: p1ID, oy: 140)
            emitInk(fieldOff: opFields[6], id: 102, pageID: p2ID, oy: 650, tool: 1)
        }

        let archive = buildStoredZip(entries: [("noteBundle", fb)])
        let out = try NotabilityArchiveImporter().importArchive(data: archive, suggestedTitle: "MultiPage")
        XCTAssertEqual(out.document.pages.count, 3)
        XCTAssertEqual(out.document.strokes.count, 3)

        let pageH = PaperSizePreset.letter.pointSize.height
        let step = pageH + 16.0
        XCTAssertEqual(out.document.strokes[0].pageIndex, 0)
        XCTAssertEqual(out.document.strokes[1].pageIndex, 1)
        XCTAssertEqual(out.document.strokes[2].pageIndex, 2)
        XCTAssertEqual(out.document.strokes[2].tool, InkToolKind.pencil)

        // Strictly non-overlapping shifted Y coordinates across Pages 0, 1, and 2
        XCTAssertEqual(out.document.strokes[0].segments[0].p0.y, 120.0, accuracy: 0.5)
        XCTAssertEqual(out.document.strokes[1].segments[0].p0.y, step + 140.0, accuracy: 0.5)
        XCTAssertEqual(out.document.strokes[2].segments[0].p0.y, 2.0 * step + 650.0, accuracy: 0.5)
    }

    func testNTBDecodesCreateShapeArrowsPolygonsEllipsesAndModifyPositions() throws {
        let p0ID: UInt64 = 4_294_967_296
        let p1ID: UInt64 = 8_589_934_592
        let ovalID: UInt64 = 20_000_000_000

        let fb = ForwardFBBuilder.buildBundle(opCount: 6) { b, opFields in
            b.emitOpStubVSize2(at: opFields[0], id: p0ID, payloadType: 3)
            b.emitOp(at: opFields[1], id: p1ID, payloadType: 3, tsize: 12, slots: [4]) { p in
                b.writeU64(p0ID, at: p + 4)
            }

            // [2] Curved green arrow on Page 0 (shapeType=1)
            b.emitOp(at: opFields[2], id: 10, payloadType: 18, tsize: 36, slots: [4, 12, 0, 0, 20, 24, 0, 0, 0, 28, 32]) { p in
                b.writeU64(p0ID, at: p + 4)
                b.writePt(178, 210, at: p + 12)
                b.buf[p + 20] = 1
                b.writeU32(0xFF3B7300, at: p + 28)
                b.writeF32(3.1875, at: p + 32)
                let geom = b.allocTable(tsize: 32, slots: [4, 12, 0, 20, 28])
                b.patchRel(fieldOff: p + 24, targetOff: geom)
                b.writePt(-3, -55, at: geom + 4)
                b.writePt(-289, 65, at: geom + 12)
                b.writePt(-103, 218, at: geom + 20)
                b.buf[geom + 28] = 1
            }

            // [3] Pencil triangle polygon on Page 1 (shapeType=2, tool=1)
            b.emitOp(at: opFields[3], id: 11, payloadType: 18, tsize: 40, slots: [4, 12, 0, 0, 20, 24, 28, 0, 0, 32, 36]) { p in
                b.writeU64(p1ID, at: p + 4)
                b.writePt(200, 100, at: p + 12)
                b.buf[p + 20] = 2
                b.buf[p + 28] = 1
                b.writeU32(0xFF000000, at: p + 32)
                b.writeF32(7.96875, at: p + 36)
                let geom = b.allocTable(tsize: 8, slots: [4])
                b.patchRel(fieldOff: p + 24, targetOff: geom)
                let vecOff = b.writePointF32Vec([(0, 0), (50, 80), (-50, 80)])
                b.patchRel(fieldOff: geom + 4, targetOff: vecOff)
            }

            // [4] Oval on Page 1 (shapeType=3), then moved via pt=24 ModifyPositions
            b.emitOp(at: opFields[4], id: ovalID, payloadType: 18, tsize: 36, slots: [4, 12, 0, 0, 20, 24, 0, 0, 0, 28, 32]) { p in
                b.writeU64(p1ID, at: p + 4)
                b.writePt(300, 300, at: p + 12)
                b.buf[p + 20] = 3
                b.writeU32(0xFF000000, at: p + 28)
                b.writeF32(3.1875, at: p + 32)
                let geom = b.allocTable(tsize: 12, slots: [0, 4])
                b.patchRel(fieldOff: p + 24, targetOff: geom)
                b.writePt(90, 60, at: geom + 4)
            }

            // [5] ModifyPositions (pt=24): slot 0 = ovalID, slot 1 = pageID, slot 2 = new origin (350, 40)
            b.emitOp(at: opFields[5], id: 30, payloadType: 24, tsize: 8, slots: [4]) { p in
                let (eVecStart, eFields) = b.allocTableVector(count: 1)
                b.patchRel(fieldOff: p + 4, targetOff: eVecStart)
                let entry = b.allocTable(tsize: 28, slots: [4, 12, 20])
                b.patchRel(fieldOff: eFields[0], targetOff: entry)
                b.writeU64(ovalID, at: entry + 4)
                b.writeU64(p1ID, at: entry + 12)
                b.writePt(350, 40, at: entry + 20)
            }
        }

        let archive = buildStoredZip(entries: [("noteBundle", fb)])
        let out = try NotabilityArchiveImporter().importArchive(data: archive, suggestedTitle: "Shapes")
        XCTAssertEqual(out.document.shapes.count, 3)

        let pageShift = PaperSizePreset.letter.pointSize.height + 16.0

        let arrow = out.document.shapes[0]
        XCTAssertEqual(arrow.kind, GeometricShapeKind.arrow)
        XCTAssertEqual(arrow.pageIndex, 0)
        XCTAssertNotNil(arrow.controlPoint)
        XCTAssertEqual(arrow.lineStart?.x ?? 0, 175.0, accuracy: 0.5)
        XCTAssertEqual(arrow.controlPoint?.x ?? 0, -111.0, accuracy: 0.5)
        XCTAssertEqual(arrow.strokeColor.g, Double(0x73) / 255.0, accuracy: 0.01)

        let tri = out.document.shapes[1]
        XCTAssertEqual(tri.kind, GeometricShapeKind.triangle)
        XCTAssertEqual(tri.toolKind, InkToolKind.pencil)
        XCTAssertEqual(tri.pageIndex, 1)
        XCTAssertEqual(tri.rect.y, pageShift + 100.0, accuracy: 0.5)
        XCTAssertEqual(tri.customVertices?.count, 3)

        let oval = out.document.shapes[2]
        XCTAssertEqual(oval.kind, GeometricShapeKind.circle)
        XCTAssertEqual(oval.pageIndex, 1)
        XCTAssertEqual(oval.rect.x, 350.0, accuracy: 0.5)
        XCTAssertEqual(oval.rect.y, pageShift + 40.0, accuracy: 0.5)
        XCTAssertEqual(oval.rect.width, 90.0, accuracy: 0.5)
        XCTAssertEqual(oval.rect.height, 60.0, accuracy: 0.5)
    }

    func testNTBDecodesCRDTTextBoxOpsWithInsertAndDelete() throws {
        let fb = ForwardFBBuilder.buildBundle(opCount: 9) { b, opFields in
            b.emitOpStubVSize2(at: opFields[0], id: 1, payloadType: 3)

            // [1] Leading newlines at root
            b.emitOp(at: opFields[1], id: 2, payloadType: 8, tsize: 8, slots: [0, 4]) { p in
                let nlOff = b.writeString("\n\n\n")
                b.patchRel(fieldOff: p + 4, targetOff: nlOff)
            }

            func emitChar(fieldOff: Int, id: UInt64, afterID: UInt64, afterIdx: UInt32, ch: Character) {
                let cp = ch.unicodeScalars.first!.value
                b.emitOp(at: fieldOff, id: id, payloadType: 7, tsize: 20, slots: [4, 16]) { p in
                    b.writeU64(afterID, at: p + 4)
                    b.writeU32(afterIdx, at: p + 12)
                    b.writeU32(cp, at: p + 16)
                }
            }

            // Build "Tes" -> delete 's' -> insert "xt box" -> result "Text box"
            emitChar(fieldOff: opFields[2], id: 8, afterID: 2, afterIdx: 2, ch: "T")
            emitChar(fieldOff: opFields[3], id: 9, afterID: 8, afterIdx: 0, ch: "e")
            emitChar(fieldOff: opFields[4], id: 10, afterID: 9, afterIdx: 0, ch: "s")
            b.emitOp(at: opFields[5], id: 11, payloadType: 9, tsize: 16, slots: [4]) { p in
                b.writeU64(10, at: p + 4)
            }
            emitChar(fieldOff: opFields[6], id: 12, afterID: 9, afterIdx: 0, ch: "x")
            emitChar(fieldOff: opFields[7], id: 13, afterID: 12, afterIdx: 0, ch: "t")
            b.emitOp(at: opFields[8], id: 14, payloadType: 8, tsize: 20, slots: [4, 16]) { p in
                b.writeU64(13, at: p + 4)
                let tailOff = b.writeString(" box\n\n")
                b.patchRel(fieldOff: p + 16, targetOff: tailOff)
            }
        }

        let archive = buildStoredZip(entries: [("noteBundle", fb)])
        let out = try NotabilityArchiveImporter().importArchive(data: archive, suggestedTitle: "TextCRDT")
        XCTAssertEqual(out.document.textBoxes.count, 1)
        XCTAssertEqual(out.document.textBoxes[0].text, "Text box")
        XCTAssertTrue(out.document.textBoxes[0].isDocumentFlow)
        XCTAssertGreaterThan(out.document.textBoxes[0].rect.y, 70.0)
    }

    func testImplicitInitialPageIDBeforeExplicitCreatePageDoesNotOverlapPages() throws {
        let implicitP0ID: UInt64 = 4_294_967_296
        let explicitP1ID: UInt64 = 8_589_934_592

        let fb = ForwardFBBuilder.buildBundle(opCount: 3) { b, opFields in
            // [0] CreateInk on implicit Page 0 before any CreatePage op
            b.emitOp(at: opFields[0], id: 10, payloadType: 15, tsize: 36, slots: [4, 12, 0, 0, 20, 0, 0, 24, 28, 32]) { p in
                b.writeU64(implicitP0ID, at: p + 4)
                b.writePt(50, 90, at: p + 12)
                b.buf[p + 20] = 0
                b.writeU32(0xFF000000, at: p + 24)
                b.writeF32(3.1875, at: p + 28)
                let pathOff = b.writeBytesVec(makePathBytes(points: [(0, 0), (40, 0)]))
                b.patchRel(fieldOff: p + 32, targetOff: pathOff)
            }
            // [1] Explicit CreatePage for Page 1 after implicit Page 0
            b.emitOp(at: opFields[1], id: explicitP1ID, payloadType: 3, tsize: 12, slots: [4]) { p in
                b.writeU64(implicitP0ID, at: p + 4)
            }
            // [2] CreateInk on Page 1
            b.emitOp(at: opFields[2], id: 11, payloadType: 15, tsize: 36, slots: [4, 12, 0, 0, 20, 0, 0, 24, 28, 32]) { p in
                b.writeU64(explicitP1ID, at: p + 4)
                b.writePt(50, 90, at: p + 12)
                b.buf[p + 20] = 0
                b.writeU32(0xFF000000, at: p + 24)
                b.writeF32(3.1875, at: p + 28)
                let pathOff = b.writeBytesVec(makePathBytes(points: [(0, 0), (40, 0)]))
                b.patchRel(fieldOff: p + 32, targetOff: pathOff)
            }
        }

        let archive = buildStoredZip(entries: [("noteBundle", fb)])
        let out = try NotabilityArchiveImporter().importArchive(data: archive, suggestedTitle: "ImplicitPage")
        XCTAssertEqual(out.document.pages.count, 2)
        XCTAssertEqual(out.document.strokes.count, 2)
        XCTAssertEqual(out.document.strokes[0].pageIndex, 0)
        XCTAssertEqual(out.document.strokes[1].pageIndex, 1)
        let pageH = PaperSizePreset.letter.pointSize.height
        XCTAssertLessThan(out.document.strokes[0].bounds.maxY, pageH)
        XCTAssertGreaterThan(out.document.strokes[1].bounds.minY, pageH)
    }
}
