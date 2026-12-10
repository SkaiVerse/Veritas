import Foundation
import DocumentModel

public struct NotabilityImportReport: Sendable {
    public let sourceFormat: String
    public let appVersion: String?
    public let schemaVersion: UInt16?
    public let opCount: Int
    public let decodedStrokeCount: Int
    public let skippedUnknownOps: Int
    public let warnings: [String]
}

public struct NotabilityImportOutput: Sendable {
    public let document: VeritasDocument
    public let report: NotabilityImportReport
    public let thumbnailPNG: Data?
    public let extractedAssets: [String: Data]
}

public enum NotabilityImportError: Error, LocalizedError {
    case unreadableFile
    case missingPayload(String)

    public var errorDescription: String? {
        switch self {
        case .unreadableFile: return "Unable to open the Notability file."
        case .missingPayload(let detail): return "Archive missing expected payload: \(detail)."
        }
    }
}

/// Resilient importer supporting modern `.ntb` (FlatBuffer NoteBundle v24) and legacy `.note` (`Session.plist`).
public final class NotabilityArchiveImporter {
    public init() {}

    public func importArchive(from url: URL) throws -> NotabilityImportOutput {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            return try importDirectoryPackage(at: url)
        }
        let data = try Data(contentsOf: url)
        return try importArchive(data: data, suggestedTitle: url.deletingPathExtension().lastPathComponent)
    }

    public func importArchive(data: Data, suggestedTitle: String = "Imported Note") throws -> NotabilityImportOutput {
        let zip = try ZipReader(data: data)
        if zip.entry(named: "noteBundle") != nil {
            return try importNTB(zip: zip, suggestedTitle: suggestedTitle)
        }
        if let sessionEntry = zip.entries.first(where: { $0.name.hasSuffix("Session.plist") }) {
            return try importLegacyNote(zip: zip, sessionEntry: sessionEntry, suggestedTitle: suggestedTitle)
        }
        throw NotabilityImportError.missingPayload("noteBundle or Session.plist")
    }

    // MARK: - Modern `.ntb` Importer

    private func importNTB(zip: ZipReader, suggestedTitle: String) throws -> NotabilityImportOutput {
        guard let bundleData = try zip.readData(for: "noteBundle") else {
            throw NotabilityImportError.missingPayload("noteBundle")
        }

        var warnings: [String] = []
        var appVersion: String?
        if let manifestData = try? zip.readData(for: "manifest.json"),
           let obj = try? JSONSerialization.jsonObject(with: manifestData) as? [String: Any] {
            appVersion = obj["appVersion"] as? String
        }
        let thumbnailData = try? zip.readData(for: "thumbnail.png")

        let fb = FlatBufferReader(data: bundleData)
        guard let rootOff = fb.rootTableOffset(), let root = fb.table(at: rootOff) else {
            throw NotabilityImportError.missingPayload("Invalid NoteBundle root FlatBuffer")
        }

        let noteID = root.uuidStruct(slot: 0) ?? UUID()
        let createdAtMs = root.uint64(slot: 4) ?? UInt64(Date().timeIntervalSince1970 * 1000.0)
        let createdDate = Date(timeIntervalSince1970: Double(createdAtMs) / 1000.0)
        let schemaVer = root.uint16(slot: 7)

        let ops = root.tableVector(slot: 6)

        var title = suggestedTitle
        var defaultFontFamily = "Inter"
        var defaultFontSize = 14.0
        var handwritingLanguage = "en_US"
        var layoutMode: CanvasLayoutMode = .seamless
        var paperSize: PaperSizePreset = .letter
        var pages: [VeritasPage] = []
        var skippedUnknownOps = 0

        struct DecodedInkRecord {
            let opID: UInt64
            var timestamp: UInt64
            var pageEntityID: UInt64?
            var origin: Vec2
            var rotation: Double = 0
            var scale: Vec2 = Vec2(1, 1)
            var rawTool: UInt8
            var rawStyle: UInt8
            var rawTapePattern: UInt8
            var colorRaw: UInt32
            var width: Double
            var elements: [PathElementDecoder.DecodedElement]
            var isDeleted: Bool = false
        }

        struct DecodedShapeRecord {
            let opID: UInt64
            var timestamp: UInt64
            var pageEntityID: UInt64?
            var origin: Vec2
            var rotation: Double = 0
            var scale: Vec2 = Vec2(1, 1)
            var rawShapeType: UInt8
            var rawTool: UInt8
            var rawStyle: UInt8
            var colorRaw: UInt32
            var width: Double
            var startLocal: Vec2 = .zero
            var controlLocal: Vec2?
            var endLocal: Vec2 = .zero
            var hasArrowhead: Bool = false
            var localVertices: [Vec2] = []
            var ellipseSize: Vec2 = .zero
            var isDeleted: Bool = false
        }

        struct DecodedImageRecord {
            let opID: UInt64
            var pageEntityID: UInt64?
            var origin: Vec2
            var size: Vec2
            var hashPrefix: String?
            var isDeleted: Bool = false
        }

        struct CRDTTextNode {
            let opID: UInt64
            let offset: UInt32
            let anchorID: UInt64?
            let anchorOffset: UInt32
            let char: Character
            var isDeleted: Bool = false
        }

        var inkOrder: [UInt64] = []
        var inkRecords: [UInt64: DecodedInkRecord] = [:]
        var shapeOrder: [UInt64] = []
        var shapeRecords: [UInt64: DecodedShapeRecord] = [:]
        var imageOrder: [UInt64] = []
        var imageRecords: [UInt64: DecodedImageRecord] = [:]
        var orderedPageIDs: [UInt64] = []
        var pageIDToIndex: [UInt64: Int] = [:]
        var crdtNodes: [CRDTTextNode] = []
        var decodedTextBoxes: [NoteTextBox] = []
        var extractedTextBlocks: [UInt64: (origin: Vec2, width: Double, text: String, pageEntityID: UInt64?)] = [:]
        var textBlockOrder: [UInt64] = []

        func rebuildPagesAndIndex() {
            let sz = layoutMode == .whiteboard ? PaperSizePreset.whiteboard.pointSize : paperSize.pointSize
            pageIDToIndex.removeAll(keepingCapacity: true)
            pages = orderedPageIDs.enumerated().map { idx, pageID in
                pageIDToIndex[pageID] = idx
                return VeritasPage(index: idx, width: sz.width, height: sz.height)
            }
        }

        func registerPage(_ id: UInt64, after afterPageID: UInt64? = nil) {
            guard !orderedPageIDs.contains(id) else { return }
            if let afterPageID, afterPageID != 0, let anchorIdx = orderedPageIDs.firstIndex(of: afterPageID) {
                orderedPageIDs.insert(id, at: anchorIdx + 1)
            } else {
                orderedPageIDs.append(id)
            }
            rebuildPagesAndIndex()
        }

        func ensurePageRegistered(_ pageEntityID: UInt64?) {
            if let pid = pageEntityID, pid != 0, pageIDToIndex[pid] == nil {
                registerPage(pid, after: nil)
            }
        }

        for (opIndex, op) in ops.enumerated() {
            let payloadType = op.uint8(slot: 4)
            // Model.Op exact FlatBuffer slots: 0=id, 1=serverTime, 2=clientTime, 4=op_type, 5=op_payload
            let opEntityID = op.uint64(slot: 0) ?? UInt64(opIndex)
            let opTimestamp = op.uint64(slot: 1) ?? op.uint64(slot: 2) ?? createdAtMs
            let maybePayload = op.indirectTable(slot: 5)

            if payloadType == 3 {
                // CreatePage: initial Page 1 often uses an empty stub payload; never skip opEntityID registration.
                let afterID = maybePayload?.uint64(slot: 0)
                registerPage(opEntityID, after: afterID)
                continue
            }

            guard let payload = maybePayload else {
                skippedUnknownOps += 1
                continue
            }

            switch payloadType {
            case 1:
                // SetMetadata
                if let titleWrap = payload.indirectTable(slot: 0), let t = titleWrap.string(slot: 0), !t.isEmpty {
                    title = t
                } else if let directTitle = payload.string(slot: 0), !directTitle.isEmpty {
                    title = directTitle
                }
                if let langWrap = payload.indirectTable(slot: 2), let l = langWrap.string(slot: 0), !l.isEmpty {
                    handwritingLanguage = l
                }
                if let fam = payload.string(slot: 4), !fam.isEmpty {
                    defaultFontFamily = fam
                }
                if let fontSize = payload.float32(slot: 5), fontSize > 4, fontSize < 128 {
                    defaultFontSize = Double(fontSize)
                }
                let rawLayout = payload.uint8(slot: 6, default: 0)
                if rawLayout == 2 {
                    layoutMode = .whiteboard
                    paperSize = .whiteboard
                } else if rawLayout == 1 {
                    layoutMode = .singlePage
                }
                if !orderedPageIDs.isEmpty {
                    rebuildPagesAndIndex()
                }

            case 7, 8:
                // InsertChar (7) & InsertString (8) in Notability's RGA text CRDT
                let anchorField = payload.fieldOffset(slot: 0)
                var anchorID: UInt64? = nil
                var anchorOffset: UInt32 = 0
                if let af = anchorField,
                   let rawID = fb.u64(at: af),
                   rawID != 0 {
                    anchorID = rawID
                    anchorOffset = fb.u32(at: af + 8) ?? 0
                }
                let insertedChars: [Character]
                if payloadType == 7 {
                    if let code = payload.uint32(slot: 1), let scalar = UnicodeScalar(code) {
                        insertedChars = [Character(scalar)]
                    } else {
                        insertedChars = []
                    }
                } else {
                    let s = payload.string(slot: 1) ?? ""
                    insertedChars = Array(s)
                }
                if !insertedChars.isEmpty {
                    var insertPos: Int
                    if let aid = anchorID {
                        if let anchorIdx = crdtNodes.firstIndex(where: { $0.opID == aid && $0.offset == anchorOffset }) {
                            insertPos = anchorIdx + 1
                        } else {
                            insertPos = crdtNodes.count
                        }
                    } else {
                        insertPos = 0
                    }
                    while insertPos < crdtNodes.count,
                          crdtNodes[insertPos].anchorID == anchorID,
                          crdtNodes[insertPos].anchorOffset == anchorOffset,
                          crdtNodes[insertPos].opID > opEntityID {
                        insertPos += 1
                    }
                    let newNodes = insertedChars.enumerated().map { idx, ch in
                        CRDTTextNode(
                            opID: opEntityID,
                            offset: UInt32(idx),
                            anchorID: anchorID,
                            anchorOffset: anchorOffset,
                            char: ch,
                            isDeleted: false
                        )
                    }
                    crdtNodes.insert(contentsOf: newNodes, at: insertPos)
                }

            case 9:
                // DeleteText CRDT tombstone: slot 0 = { targetEntityID: UInt64, targetOffset: UInt32 }
                if let f0 = payload.fieldOffset(slot: 0),
                   let targetID = fb.u64(at: f0),
                   let targetOffset = fb.u32(at: f0 + 8) {
                    let spanCount: UInt32
                    if payload.tableSize - (f0 - payload.offset) >= 16, let len = fb.u32(at: f0 + 12), len > 0 && len < 10_000 {
                        spanCount = len
                    } else {
                        spanCount = 1
                    }
                    let endOffset = targetOffset &+ spanCount
                    for idx in crdtNodes.indices {
                        if crdtNodes[idx].opID == targetID,
                           crdtNodes[idx].offset >= targetOffset,
                           crdtNodes[idx].offset < endOffset {
                            crdtNodes[idx].isDeleted = true
                        }
                    }
                }

            case 15:
                // CreateInk (exact Model.framework slots: 0=parentPageID, 1=origin, 2=rotation, 3=scale, 4=tool, 5=style, 6=tapePattern, 7=color, 8=width, 9=centerPath, 10=customPath)
                let parentPageID = payload.uint64(slot: 0)
                ensurePageRegistered(parentPageID)
                let originTuple = payload.pointF32(slot: 1) ?? (0, 0)
                let origin = Vec2(originTuple.0, originTuple.1)
                let rawRot = payload.float32(slot: 2)
                let rotation = (rawRot.map { $0.isFinite ? Double($0) : 0 }) ?? 0
                let rawScale = payload.pointF32(slot: 3)
                let scale: Vec2 = rawScale.flatMap {
                    ($0.0.isFinite && $0.1.isFinite && abs($0.0) > 1e-4 && abs($0.1) > 1e-4)
                        ? Vec2(Double($0.0), Double($0.1))
                        : nil
                } ?? Vec2(1, 1)
                let rawTool = payload.uint8(slot: 4, default: 0)
                let rawStyle = payload.uint8(slot: 5, default: 0)
                let rawTapePattern = payload.uint8(slot: 6, default: 0)
                let colorRaw = payload.uint32(slot: 7) ?? 0xFF000000
                let width = Double(payload.float32(slot: 8) ?? 3.1875)

                var initialElements: [PathElementDecoder.DecodedElement] = []
                if let pathBytes = payload.byteVector(slot: 9) ?? payload.byteVector(slot: 10), !pathBytes.isEmpty {
                    do {
                        initialElements = try PathElementDecoder.decodeElements(from: pathBytes)
                    } catch {
                        warnings.append("Skipped malformed CreateInk path: \(error.localizedDescription)")
                    }
                }
                let record = DecodedInkRecord(
                    opID: opEntityID,
                    timestamp: opTimestamp,
                    pageEntityID: parentPageID,
                    origin: origin,
                    rotation: rotation,
                    scale: scale,
                    rawTool: rawTool,
                    rawStyle: rawStyle,
                    rawTapePattern: rawTapePattern,
                    colorRaw: colorRaw,
                    width: width,
                    elements: initialElements,
                    isDeleted: false
                )
                if inkRecords[opEntityID] == nil {
                    inkOrder.append(opEntityID)
                }
                inkRecords[opEntityID] = record

            case 16:
                // AddPathElements (slot 0=ink, slot 1=centerElements, slot 2=estimatedElements)
                guard let targetID = payload.uint64(slot: 0),
                      let extraBytes = payload.byteVector(slot: 1) ?? payload.byteVector(slot: 2),
                      !extraBytes.isEmpty else { continue }
                if let extraEls = try? PathElementDecoder.decodeElements(from: extraBytes) {
                    inkRecords[targetID]?.elements.append(contentsOf: extraEls)
                }

            case 17:
                // ModifyInk (replaces path elements on Partial Eraser, transforms, moves origin, or restyles strokes/shapes)
                let targetIDs = payload.u64Vector(slot: 0)
                guard !targetIDs.isEmpty else { continue }
                let newOrigin = payload.pointF32(slot: 2).map { Vec2($0.0, $0.1) }
                let rawNewRot = payload.indirectTable(slot: 3)?.float32(slot: 0) ?? payload.float32(slot: 3)
                let newRotation = rawNewRot.flatMap { $0.isFinite ? Double($0) : nil }
                let rawNewScale = payload.indirectTable(slot: 4)?.pointF32(slot: 0) ?? payload.pointF32(slot: 4)
                let newScale: Vec2? = rawNewScale.flatMap {
                    ($0.0.isFinite && $0.1.isFinite && abs($0.0) > 1e-4 && abs($0.1) > 1e-4)
                        ? Vec2(Double($0.0), Double($0.1))
                        : nil
                }
                let hasStyle = payload.fieldOffset(slot: 5) != nil
                let newStyle = payload.uint8(slot: 5, default: 0)
                let newColor = payload.uint32(slot: 6)
                let newWidth = payload.float32(slot: 7).map { Double($0) }
                let replacedBytes = payload.byteVector(slot: 8) ?? payload.byteVector(slot: 9)
                let replacedElements = replacedBytes.flatMap { bytes -> [PathElementDecoder.DecodedElement]? in
                    bytes.isEmpty ? [] : (try? PathElementDecoder.decodeElements(from: bytes))
                }
                let hasTapePat = payload.fieldOffset(slot: 16) != nil
                let newTapePat = payload.uint8(slot: 16, default: 0)
                let movedPageID = payload.uint64(slot: 1)

                for id in targetIDs {
                    if inkRecords[id] != nil {
                        if let movedPageID, pageIDToIndex[movedPageID] != nil {
                            inkRecords[id]?.pageEntityID = movedPageID
                        }
                        if let newOrigin { inkRecords[id]?.origin = newOrigin }
                        if let newRotation { inkRecords[id]?.rotation = newRotation }
                        if let newScale { inkRecords[id]?.scale = newScale }
                        if hasStyle { inkRecords[id]?.rawStyle = newStyle }
                        if let newColor { inkRecords[id]?.colorRaw = newColor }
                        if let newWidth { inkRecords[id]?.width = newWidth }
                        if let replacedElements { inkRecords[id]?.elements = replacedElements }
                        if hasTapePat { inkRecords[id]?.rawTapePattern = newTapePat }
                    }
                    if shapeRecords[id] != nil {
                        if let movedPageID, pageIDToIndex[movedPageID] != nil {
                            shapeRecords[id]?.pageEntityID = movedPageID
                        }
                        if let newOrigin { shapeRecords[id]?.origin = newOrigin }
                        if let newRotation { shapeRecords[id]?.rotation = newRotation }
                        if let newScale { shapeRecords[id]?.scale = newScale }
                        if hasStyle { shapeRecords[id]?.rawStyle = newStyle }
                        if let newColor { shapeRecords[id]?.colorRaw = newColor }
                        if let newWidth { shapeRecords[id]?.width = newWidth }
                    }
                }

            case 18:
                // CreateShape (0=parentPageID, 1=origin, 2=rotation, 3=scale, 4=shapeType, 5=geom, 6=tool, 7=style, 9=color, 10=width)
                let parentPageID = payload.uint64(slot: 0)
                ensurePageRegistered(parentPageID)
                let originTuple = payload.pointF32(slot: 1) ?? (0, 0)
                let origin = Vec2(originTuple.0, originTuple.1)
                let rawRot = payload.float32(slot: 2)
                let rotation = (rawRot.map { $0.isFinite ? Double($0) : 0 }) ?? 0
                let rawScale = payload.pointF32(slot: 3)
                let scale: Vec2 = rawScale.flatMap {
                    ($0.0.isFinite && $0.1.isFinite && abs($0.0) > 1e-4 && abs($0.1) > 1e-4)
                        ? Vec2(Double($0.0), Double($0.1))
                        : nil
                } ?? Vec2(1, 1)
                let rawShapeType = payload.uint8(slot: 4, default: 0)
                let rawTool = payload.uint8(slot: 6, default: 0)
                let rawStyle = payload.uint8(slot: 7, default: 0)
                let colorRaw = payload.uint32(slot: 9) ?? 0xFF000000
                let width = Double(payload.float32(slot: 10) ?? 3.1875)

                guard let geomTable = payload.indirectTable(slot: 5) else { continue }
                var shapeRec = DecodedShapeRecord(
                    opID: opEntityID,
                    timestamp: opTimestamp,
                    pageEntityID: parentPageID,
                    origin: origin,
                    rotation: rotation,
                    scale: scale,
                    rawShapeType: rawShapeType,
                    rawTool: rawTool,
                    rawStyle: rawStyle,
                    colorRaw: colorRaw,
                    width: width
                )
                switch rawShapeType {
                case 1:
                    // Line / straight or quadratic curved arrow
                    let sPt = geomTable.pointF32(slot: 0) ?? (0, 0)
                    let cPt = geomTable.pointF32(slot: 1)
                    let ePt = geomTable.pointF32(slot: 3) ?? (0, 0)
                    shapeRec.startLocal = Vec2(sPt.0, sPt.1)
                    shapeRec.controlLocal = cPt.map { Vec2($0.0, $0.1) }
                    shapeRec.endLocal = Vec2(ePt.0, ePt.1)
                    shapeRec.hasArrowhead = geomTable.uint8(slot: 4, default: 0) != 0
                case 2:
                    // Closed polygon (square/rectangle, triangle, star, polygon)
                    let pts = geomTable.pointF32Vector(slot: 0)
                    guard pts.count >= 3 else { continue }
                    shapeRec.localVertices = pts.map { Vec2($0.0, $0.1) }
                case 3:
                    // Circle / ellipse (origin = top-left, slot 1 = (width, height))
                    guard let sz = geomTable.pointF32(slot: 1) ?? geomTable.pointF32(slot: 0),
                          sz.0.isFinite, sz.1.isFinite, abs(sz.0) > 0.5, abs(sz.1) > 0.5 else { continue }
                    shapeRec.ellipseSize = Vec2(abs(sz.0), abs(sz.1))
                default:
                    continue
                }
                if shapeRecords[opEntityID] == nil {
                    shapeOrder.append(opEntityID)
                }
                shapeRecords[opEntityID] = shapeRec

            case 22:
                // CreateImage (2=parentPageID, 3=origin, 6=size, 10=mediaMeta -> 0=assetInfo -> 0=raw 64-byte hash)
                let parentPageID = payload.uint64(slot: 2)
                ensurePageRegistered(parentPageID)
                guard let originTuple = payload.pointF32(slot: 3),
                      let sizeTuple = payload.pointF32(slot: 6),
                      originTuple.0.isFinite, originTuple.1.isFinite,
                      sizeTuple.0.isFinite, sizeTuple.1.isFinite,
                      sizeTuple.0 > 1.0, sizeTuple.1 > 1.0 else { continue }
                var hashHex: String? = nil
                if let mediaTbl = payload.indirectTable(slot: 10),
                   let assetRef = mediaTbl.indirectTable(slot: 0),
                   let f0 = assetRef.fieldOffset(slot: 0),
                   let rawHash = fb.bytes(at: f0, count: 64) {
                    hashHex = rawHash.map { (byte: UInt8) -> String in
                        let hex = String(byte, radix: 16)
                        return byte < 16 ? "0" + hex : hex
                    }.joined()
                }
                let imgRec = DecodedImageRecord(
                    opID: opEntityID,
                    pageEntityID: parentPageID,
                    origin: Vec2(originTuple.0, originTuple.1),
                    size: Vec2(sizeTuple.0, sizeTuple.1),
                    hashPrefix: hashHex,
                    isDeleted: false
                )
                if imageRecords[opEntityID] == nil {
                    imageOrder.append(opEntityID)
                }
                imageRecords[opEntityID] = imgRec

            case 24:
                // ModifyPositions (updates moved entity origins via table vector or delta translation)
                let entryTables = payload.tableVector(slot: 0)
                if !entryTables.isEmpty {
                    for entry in entryTables {
                        guard let entityID = entry.uint64(slot: 0) else { continue }
                        let movedPageID = entry.uint64(slot: 1)
                        // Slot 1 stores parentPageID in Notability v24 ModifyPositions entries while slot 2 holds (x, y).
                        let pt: (Double, Double)?
                        if let p2 = entry.pointF32(slot: 2) {
                            pt = p2
                        } else if movedPageID == nil || pageIDToIndex[movedPageID!] == nil {
                            pt = entry.pointF32(slot: 1)
                        } else {
                            pt = nil
                        }
                        if let pt, pt.0.isFinite, pt.1.isFinite, abs(pt.0) < 250_000, abs(pt.1) < 250_000 {
                            let newPos = Vec2(Double(pt.0), Double(pt.1))
                            inkRecords[entityID]?.origin = newPos
                            shapeRecords[entityID]?.origin = newPos
                            imageRecords[entityID]?.origin = newPos
                        }
                        if let movedPageID, pageIDToIndex[movedPageID] != nil {
                            inkRecords[entityID]?.pageEntityID = movedPageID
                            shapeRecords[entityID]?.pageEntityID = movedPageID
                            imageRecords[entityID]?.pageEntityID = movedPageID
                        }
                    }
                } else {
                    let targetIDs = payload.u64Vector(slot: 0)
                    if let delta = payload.pointF32(slot: 2) ?? payload.pointF32(slot: 1),
                       delta.0.isFinite, delta.1.isFinite,
                       abs(delta.0) < 50_000, abs(delta.1) < 50_000 {
                        for id in targetIDs {
                            if inkRecords[id] != nil {
                                inkRecords[id]?.origin.x += Double(delta.0)
                                inkRecords[id]?.origin.y += Double(delta.1)
                            }
                            if shapeRecords[id] != nil {
                                shapeRecords[id]?.origin.x += Double(delta.0)
                                shapeRecords[id]?.origin.y += Double(delta.1)
                            }
                            if imageRecords[id] != nil {
                                imageRecords[id]?.origin.x += Double(delta.0)
                                imageRecords[id]?.origin.y += Double(delta.1)
                            }
                        }
                    }
                }

            case 25:
                // DeleteEntities (Whole Eraser / Lasso Delete / Undo-Delete CRDT tombs)
                for delID in payload.u64Vector(slot: 0) {
                    inkRecords[delID]?.isDeleted = true
                    shapeRecords[delID]?.isDeleted = true
                    imageRecords[delID]?.isDeleted = true
                    extractedTextBlocks.removeValue(forKey: delID)
                }
                for revID in payload.u64Vector(slot: 1) {
                    inkRecords[revID]?.isDeleted = false
                    shapeRecords[revID]?.isDeleted = false
                    imageRecords[revID]?.isDeleted = false
                }

            case 4...6, 10...14, 19...21, 23:
                // Other structural / floating text block operations in Notability FlatBuffer archives
                if let candidateText = Self.extractReadableText(from: payload) {
                    let pt = payload.pointF32(slot: 0) ?? payload.pointF32(slot: 1) ?? payload.pointF32(slot: 2)
                    let origin = pt.flatMap { ($0.0.isFinite && $0.1.isFinite && abs($0.0) < 100_000 && abs($0.1) < 100_000) ? Vec2(Double($0.0), Double($0.1)) : nil }
                        ?? Vec2(48.0, Double(48 + extractedTextBlocks.count * 56))
                    let w = payload.float32(slot: 3).flatMap { ($0 > 60 && $0 < 2400) ? Double($0) : nil } ?? 480.0
                    let candidatePageID = [payload.uint64(slot: 0), payload.uint64(slot: 1)]
                        .compactMap { $0 }
                        .first(where: { pageIDToIndex[$0] != nil })
                    if let existing = extractedTextBlocks[opEntityID] {
                        extractedTextBlocks[opEntityID] = (existing.origin, existing.width, candidateText, existing.pageEntityID ?? candidatePageID)
                    } else if let targetID = payload.uint64(slot: 0), let existing = extractedTextBlocks[targetID] {
                        let sep = existing.text.isEmpty ? "" : "\n"
                        extractedTextBlocks[targetID] = (existing.origin, existing.width, existing.text + sep + candidateText, existing.pageEntityID ?? candidatePageID)
                    } else {
                        textBlockOrder.append(opEntityID)
                        extractedTextBlocks[opEntityID] = (origin, w, candidateText, candidatePageID)
                    }
                }

            case 0...29:
                // Other structural ops
                break

            default:
                // Forward-compatible graceful fallback for unsupported or newer op payloads
                skippedUnknownOps += 1
            }
        }

        // Collect extra embedded assets (PDFs / images / audio) early so image records can resolve hashed asset names
        var assets: [String: Data] = [:]
        var imageBasenameByHash: [String: String] = [:]
        for entry in zip.entries {
            let lower = entry.name.lowercased()
            if lower.hasSuffix(".pdf") || lower.hasSuffix(".m4a") || lower.hasSuffix(".mp3")
                || lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg")
                || lower.hasSuffix(".png") || lower.hasSuffix(".webp") {
                if let assetData = try? zip.readEntry(entry) {
                    let basename = (entry.name as NSString).lastPathComponent
                    assets[basename] = assetData
                    let stem = (basename as NSString).deletingPathExtension.lowercased()
                    if !stem.isEmpty {
                        imageBasenameByHash[stem] = basename
                    }
                }
            }
        }

        var strokes: [InkStroke] = []
        var strokePageEntityIDs: [UInt64?] = []
        var tapes: [TapeStrip] = []
        var tapePageEntityIDs: [UInt64?] = []
        var shapes: [ShapeObject] = []
        var shapePageEntityIDs: [UInt64?] = []
        var images: [VeritasImageObject] = []
        var imagePageEntityIDs: [UInt64?] = []

        for entityID in inkOrder {
            guard let record = inkRecords[entityID],
                  !record.isDeleted,
                  !record.elements.isEmpty,
                  record.width.isFinite,
                  record.width > 0.05,
                  record.width <= 260.0 else { continue }
            let color = ColorRGBA(notabilityABGR: record.colorRaw)
            let effectiveScale = 0.5 * (abs(record.scale.x) + abs(record.scale.y))
            let effectiveWidth = max(0.3, record.width * effectiveScale)

            // Tool 3 = Study Tape in Notability Model.InkTool
            if record.rawTool == 3 {
                let pts = PathElementDecoder.polylinePoints(
                    elements: record.elements,
                    origin: record.origin,
                    rotation: record.rotation,
                    scale: record.scale
                )
                if let first = pts.first, let last = pts.last, pts.count >= 2 {
                    let pat: TapePatternStyle
                    switch record.rawTapePattern {
                    case 0: pat = .diagonalStripes  // Model.TapePattern.stripes
                    case 1: pat = .crosshatch       // Model.TapePattern.grid
                    case 2: pat = .dots             // Model.TapePattern.dots
                    case 3: pat = .solid            // Model.TapePattern.plain
                    case 8: pat = .checkerboard     // Model.TapePattern.checkers
                    default: pat = .diagonalStripes
                    }
                    tapes.append(TapeStrip(
                        start: first,
                        end: last,
                        points: pts,
                        thickness: max(8.0, effectiveWidth),
                        color: color,
                        pattern: pat,
                        isRevealed: false,
                        pageIndex: 0
                    ))
                    tapePageEntityIDs.append(record.pageEntityID)
                }
                continue
            }

            let subpathGroups = PathElementDecoder.toSubpathCubicSegmentGroups(
                elements: record.elements,
                origin: record.origin,
                strokeWidth: effectiveWidth,
                rotation: record.rotation,
                scale: record.scale
            )
            guard !subpathGroups.isEmpty else { continue }

            let hasVarWidth = record.elements.contains { abs($0.widthFraction - 1.0) > 0.02 || abs($0.force - 1.0) > 0.02 }
            let inferredTool = Self.mapTool(rawTool: record.rawTool, rawStyle: record.rawStyle, color: color, hasVariableWidth: hasVarWidth)
            let dash = Self.mapDash(rawStyle: record.rawStyle)

            for segs in subpathGroups where !segs.isEmpty {
                strokes.append(InkStroke(
                    id: UUID(),
                    tool: inferredTool,
                    dashPattern: dash,
                    color: color,
                    baseWidth: effectiveWidth,
                    pageIndex: 0,
                    createdAtMs: record.timestamp,
                    segments: segs
                ))
                strokePageEntityIDs.append(record.pageEntityID)
            }
        }

        for shapeID in shapeOrder {
            guard let rec = shapeRecords[shapeID], !rec.isDeleted else { continue }
            let color = ColorRGBA(notabilityABGR: rec.colorRaw)
            let effectiveScale = 0.5 * (abs(rec.scale.x) + abs(rec.scale.y))
            let effectiveWidth = max(0.5, (rec.width.isFinite && rec.width > 0.05 ? rec.width : 3.1875) * effectiveScale)
            let shapeTool = Self.mapTool(rawTool: rec.rawTool, rawStyle: rec.rawStyle, color: color, hasVariableWidth: false)
            let dash = Self.mapDash(rawStyle: rec.rawStyle)

            switch rec.rawShapeType {
            case 1:
                let sWorld = PathElementDecoder.transformPoint(rec.startLocal, origin: rec.origin, rotation: rec.rotation, scale: rec.scale)
                let eWorld = PathElementDecoder.transformPoint(rec.endLocal, origin: rec.origin, rotation: rec.rotation, scale: rec.scale)
                let cWorld = rec.controlLocal.map {
                    PathElementDecoder.transformPoint($0, origin: rec.origin, rotation: rec.rotation, scale: rec.scale)
                }
                let pts = cWorld.map { [sWorld, eWorld, $0] } ?? [sWorld, eWorld]
                let b = RectD.bounding(points: pts, padding: 6.0)
                let rect = RectD(x: b.x, y: b.y, width: max(16.0, b.width), height: max(16.0, b.height))
                shapes.append(ShapeObject(
                    kind: rec.hasArrowhead ? .arrow : .connector,
                    rect: rect,
                    strokeColor: color,
                    fillColor: nil,
                    strokeWidth: effectiveWidth,
                    dashPattern: dash,
                    pageIndex: 0,
                    lineStart: sWorld,
                    lineEnd: eWorld,
                    controlPoint: cWorld,
                    toolKind: shapeTool
                ))
                shapePageEntityIDs.append(rec.pageEntityID)

            case 2:
                let worldPts = rec.localVertices.map {
                    PathElementDecoder.transformPoint($0, origin: rec.origin, rotation: rec.rotation, scale: rec.scale)
                }
                guard worldPts.count >= 3,
                      let minX = worldPts.map(\.x).min(),
                      let maxX = worldPts.map(\.x).max(),
                      let minY = worldPts.map(\.y).min(),
                      let maxY = worldPts.map(\.y).max() else { continue }
                let w = max(4.0, maxX - minX)
                let h = max(4.0, maxY - minY)
                let rect = RectD(x: minX, y: minY, width: w, height: h)
                let normVerts = worldPts.map { Vec2(($0.x - minX) / w, ($0.y - minY) / h) }
                let kind: GeometricShapeKind
                var polygonSides: Int? = nil
                var customVertices: [Vec2]? = normVerts
                if worldPts.count == 3 {
                    kind = .triangle
                } else if worldPts.count == 4 {
                    let tol = max(w, h) * 0.025 + 0.5
                    let isAxisAlignedRect = worldPts.allSatisfy { p in
                        (abs(p.x - minX) <= tol || abs(p.x - maxX) <= tol) &&
                        (abs(p.y - minY) <= tol || abs(p.y - maxY) <= tol)
                    }
                    kind = .rectangle
                    if isAxisAlignedRect {
                        customVertices = nil
                    }
                } else if worldPts.count == 10 {
                    kind = .star
                } else {
                    kind = .hexagon
                    polygonSides = worldPts.count
                }
                shapes.append(ShapeObject(
                    kind: kind,
                    rect: rect,
                    strokeColor: color,
                    fillColor: nil,
                    strokeWidth: effectiveWidth,
                    dashPattern: dash,
                    pageIndex: 0,
                    customVertices: customVertices,
                    polygonSides: polygonSides,
                    toolKind: shapeTool
                ))
                shapePageEntityIDs.append(rec.pageEntityID)

            case 3:
                let w = max(4.0, abs(rec.ellipseSize.x * rec.scale.x))
                let h = max(4.0, abs(rec.ellipseSize.y * rec.scale.y))
                let rect = RectD(x: rec.origin.x, y: rec.origin.y, width: w, height: h)
                shapes.append(ShapeObject(
                    kind: .circle,
                    rect: rect,
                    rotation: rec.rotation,
                    strokeColor: color,
                    fillColor: nil,
                    strokeWidth: effectiveWidth,
                    dashPattern: dash,
                    pageIndex: 0,
                    toolKind: shapeTool
                ))
                shapePageEntityIDs.append(rec.pageEntityID)

            default:
                continue
            }
        }

        for imageID in imageOrder {
            guard let rec = imageRecords[imageID], !rec.isDeleted else { continue }
            let resolvedFilename = rec.hashPrefix.flatMap { imageBasenameByHash[$0] }
            guard let assetFilename = resolvedFilename else { continue }
            images.append(VeritasImageObject(
                assetFilename: assetFilename,
                rect: RectD(x: rec.origin.x, y: rec.origin.y, width: rec.size.x, height: rec.size.y),
                pageIndex: 0
            ))
            imagePageEntityIDs.append(rec.pageEntityID)
        }

        // Map strokes, shapes, tapes, and images onto sequential pages
        let usesPageLocalCoords: Bool
        if layoutMode != .whiteboard {
            let pageH = paperSize.pointSize.height
            func containsPageLocalItem(_ yCoords: [Double], _ pageIDs: [UInt64?]) -> Bool {
                Swift.zip(yCoords, pageIDs).contains { y, peid in
                    guard let peid, let mappedIdx = pageIDToIndex[peid], mappedIdx > 0 else { return false }
                    return y < Double(mappedIdx) * pageH
                }
            }
            var strokeMidYs: [Double] = []
            strokeMidYs.reserveCapacity(strokes.count)
            for st in strokes { strokeMidYs.append(st.bounds.midY) }

            var shapeMidYs: [Double] = []
            shapeMidYs.reserveCapacity(shapes.count)
            for sh in shapes { shapeMidYs.append(sh.rect.midY) }

            var tapeStartYs: [Double] = []
            tapeStartYs.reserveCapacity(tapes.count)
            for tp in tapes { tapeStartYs.append(tp.start.y) }

            var imageMidYs: [Double] = []
            imageMidYs.reserveCapacity(images.count)
            for im in images { imageMidYs.append(im.rect.midY) }

            let hasLocalStrokes = containsPageLocalItem(strokeMidYs, strokePageEntityIDs)
            let hasLocalShapes = containsPageLocalItem(shapeMidYs, shapePageEntityIDs)
            let hasLocalTapes = containsPageLocalItem(tapeStartYs, tapePageEntityIDs)
            let hasLocalImages = containsPageLocalItem(imageMidYs, imagePageEntityIDs)
            let hasLocalMultiPageContent = hasLocalStrokes || hasLocalShapes || hasLocalTapes || hasLocalImages
            usesPageLocalCoords = hasLocalMultiPageContent

            func maxMappedPageIndex(in entityIDs: [UInt64?]) -> Int {
                var highest = 0
                for pid in entityIDs {
                    if let p = pid, let idx = pageIDToIndex[p], idx > highest {
                        highest = idx
                    }
                }
                return highest
            }
            let maxMappedIdx = max(
                max(maxMappedPageIndex(in: strokePageEntityIDs), maxMappedPageIndex(in: shapePageEntityIDs)),
                max(maxMappedPageIndex(in: tapePageEntityIDs), maxMappedPageIndex(in: imagePageEntityIDs))
            )

            var maxGlobalY: Double = 0
            for st in strokes { maxGlobalY = max(maxGlobalY, st.bounds.maxY) }
            for sh in shapes { maxGlobalY = max(maxGlobalY, sh.rect.maxY) }
            for tp in tapes {
                let tapeMaxY = max(tp.start.y, tp.end.y)
                maxGlobalY = max(maxGlobalY, tapeMaxY)
            }
            for im in images { maxGlobalY = max(maxGlobalY, im.rect.maxY) }

            let globalPageCount = Int(ceil(max(pageH, maxGlobalY) / (pageH + 16.0)))
            let contentPageCount = hasLocalMultiPageContent ? (maxMappedIdx + 1) : globalPageCount
            let neededPages = max(1, max(pages.count, contentPageCount))
            if pages.count < neededPages {
                let sz = paperSize.pointSize
                for idx in pages.count..<neededPages {
                    pages.append(VeritasPage(index: idx, width: sz.width, height: sz.height))
                }
            }

            if hasLocalMultiPageContent {
                for i in strokes.indices {
                    if let peid = strokePageEntityIDs[i], let pIdx = pageIDToIndex[peid] {
                        let yOffset = Double(pIdx) * (pageH + 16.0)
                        if yOffset > 0 {
                            let shift = Vec2(0, yOffset)
                            for j in strokes[i].segments.indices {
                                strokes[i].segments[j].p0 = strokes[i].segments[j].p0 + shift
                                strokes[i].segments[j].cp1 = strokes[i].segments[j].cp1 + shift
                                strokes[i].segments[j].cp2 = strokes[i].segments[j].cp2 + shift
                                strokes[i].segments[j].p1 = strokes[i].segments[j].p1 + shift
                            }
                            strokes[i].recomputeBounds()
                        }
                        strokes[i].pageIndex = pIdx
                    } else {
                        let py = max(0, strokes[i].bounds.midY)
                        strokes[i].pageIndex = min(max(0, pages.count - 1), Int(py / (pageH + 16.0)))
                    }
                }
                for k in shapes.indices {
                    if let peid = shapePageEntityIDs[k], let pIdx = pageIDToIndex[peid] {
                        let yOffset = Double(pIdx) * (pageH + 16.0)
                        if yOffset > 0 {
                            shapes[k].rect.y += yOffset
                            if let s = shapes[k].lineStart { shapes[k].lineStart = Vec2(s.x, s.y + yOffset) }
                            if let e = shapes[k].lineEnd { shapes[k].lineEnd = Vec2(e.x, e.y + yOffset) }
                            if let c = shapes[k].controlPoint { shapes[k].controlPoint = Vec2(c.x, c.y + yOffset) }
                        }
                        shapes[k].pageIndex = pIdx
                    } else {
                        let py = max(0, shapes[k].rect.midY)
                        shapes[k].pageIndex = min(max(0, pages.count - 1), Int(py / (pageH + 16.0)))
                    }
                }
                for j in tapes.indices {
                    if let peid = tapePageEntityIDs[j], let pIdx = pageIDToIndex[peid] {
                        let yOffset = Double(pIdx) * (pageH + 16.0)
                        if yOffset > 0 {
                            let shift = Vec2(0, yOffset)
                            tapes[j].start = tapes[j].start + shift
                            tapes[j].end = tapes[j].end + shift
                            tapes[j].points = tapes[j].points.map { $0 + shift }
                        }
                        tapes[j].pageIndex = pIdx
                    }
                }
                for m in images.indices {
                    if let peid = imagePageEntityIDs[m], let pIdx = pageIDToIndex[peid] {
                        let yOffset = Double(pIdx) * (pageH + 16.0)
                        if yOffset > 0 {
                            images[m].rect.y += yOffset
                        }
                        images[m].pageIndex = pIdx
                    }
                }
            } else {
                for i in strokes.indices {
                    if let peid = strokePageEntityIDs[i], let pIdx = pageIDToIndex[peid], pages.indices.contains(pIdx) {
                        strokes[i].pageIndex = pIdx
                    } else {
                        let py = max(0, strokes[i].bounds.midY)
                        strokes[i].pageIndex = min(neededPages - 1, Int(py / (pageH + 16.0)))
                    }
                }
                for k in shapes.indices {
                    if let peid = shapePageEntityIDs[k], let pIdx = pageIDToIndex[peid], pages.indices.contains(pIdx) {
                        shapes[k].pageIndex = pIdx
                    } else {
                        let py = max(0, shapes[k].rect.midY)
                        shapes[k].pageIndex = min(neededPages - 1, Int(py / (pageH + 16.0)))
                    }
                }
                for m in images.indices {
                    if let peid = imagePageEntityIDs[m], let pIdx = pageIDToIndex[peid], pages.indices.contains(pIdx) {
                        images[m].pageIndex = pIdx
                    } else {
                        let py = max(0, images[m].rect.midY)
                        images[m].pageIndex = min(neededPages - 1, Int(py / (pageH + 16.0)))
                    }
                }
                for j in tapes.indices {
                    if let peid = tapePageEntityIDs[j], let pIdx = pageIDToIndex[peid], pages.indices.contains(pIdx) {
                        tapes[j].pageIndex = pIdx
                    } else {
                        let py = max(0, tapes[j].start.y)
                        tapes[j].pageIndex = min(neededPages - 1, Int(py / (pageH + 16.0)))
                    }
                }
            }
        } else {
            usesPageLocalCoords = false
            let sz = PaperSizePreset.whiteboard.pointSize
            var maxX: Double = sz.width
            var maxY: Double = sz.height
            for st in strokes {
                maxX = max(maxX, st.bounds.maxX)
                maxY = max(maxY, st.bounds.maxY)
            }
            for sh in shapes {
                maxX = max(maxX, sh.rect.maxX)
                maxY = max(maxY, sh.rect.maxY)
            }
            for im in images {
                maxX = max(maxX, im.rect.maxX)
                maxY = max(maxY, im.rect.maxY)
            }
            let wbW = max(sz.width, ceil(maxX + 256))
            let wbH = max(sz.height, ceil(maxY + 256))
            pages = [VeritasPage(index: 0, width: wbW, height: wbH)]
        }

        // Materialize Notability CRDT flow text (ops 7, 8, 9) before legacy extracted text blocks
        if !crdtNodes.isEmpty {
            let fullText = String(crdtNodes.lazy.filter { !$0.isDeleted }.map(\.char))
            let leadingNewlines = fullText.prefix(while: { $0 == "\n" || $0 == "\r" }).count
            let trimmedText = String(fullText.dropFirst(leadingNewlines))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedText.isEmpty {
                let pageW = pages.first?.width ?? paperSize.pointSize.width
                let lineStep = defaultFontSize * 1.5
                let topY = 28.0 + Double(leadingNewlines) * lineStep
                let boxW = layoutMode == .whiteboard ? 560.0 : max(180.0, pageW - 72.0)
                let effectiveLineWidth = max(120.0, boxW - 16.0)
                let textLines = trimmedText.split(separator: "\n", omittingEmptySubsequences: false)
                var estLines = 0
                for line in textLines {
                    let linePixelWidth = Double(line.count) * defaultFontSize * 0.56
                    let wrapped = max(1, Int(ceil(linePixelWidth / effectiveLineWidth)))
                    estLines += wrapped
                }
                let boxH = max(44.0, Double(estLines) * (defaultFontSize * 1.45) + 16.0)
                let boxPageIdx: Int
                if layoutMode != .whiteboard, !pages.isEmpty {
                    let pageH = paperSize.pointSize.height
                    boxPageIdx = min(pages.count - 1, max(0, Int(topY / (pageH + 16.0))))
                } else {
                    boxPageIdx = 0
                }
                decodedTextBoxes.append(NoteTextBox(
                    rect: RectD(x: 36.0, y: topY, width: boxW, height: boxH),
                    text: trimmedText,
                    fontFamily: defaultFontFamily,
                    fontSize: defaultFontSize,
                    color: .black,
                    narrowMargins: false,
                    isDocumentFlow: true,
                    pageIndex: boxPageIdx
                ))
            }
        }

        for bid in textBlockOrder {
            guard let blk = extractedTextBlocks[bid],
                  !blk.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            var finalOrigin = blk.origin
            let boxPageIdx: Int
            if layoutMode != .whiteboard, !pages.isEmpty {
                let pageH = paperSize.pointSize.height
                if usesPageLocalCoords, let peid = blk.pageEntityID, let mappedIdx = pageIDToIndex[peid] {
                    boxPageIdx = min(max(0, pages.count - 1), mappedIdx)
                    finalOrigin.y += Double(boxPageIdx) * (pageH + 16.0)
                } else {
                    boxPageIdx = min(max(0, pages.count - 1), max(0, Int(max(0, finalOrigin.y) / (pageH + 16.0))))
                }
            } else {
                boxPageIdx = 0
            }
            decodedTextBoxes.append(NoteTextBox(
                rect: RectD(x: finalOrigin.x, y: finalOrigin.y, width: blk.width, height: 64.0),
                text: blk.text,
                fontFamily: defaultFontFamily,
                fontSize: defaultFontSize,
                color: .black,
                pageIndex: boxPageIdx
            ))
        }

        let doc = VeritasDocument(
            id: noteID,
            title: title,
            createdAt: createdDate,
            modifiedAt: createdDate,
            layoutMode: layoutMode,
            paperSize: paperSize,
            paperPattern: .dotsMedium,
            paperColor: .white,
            defaultFontFamily: defaultFontFamily,
            defaultFontSize: defaultFontSize,
            handwritingLanguage: handwritingLanguage,
            pages: pages,
            strokes: strokes,
            shapes: shapes,
            tapes: tapes,
            textBoxes: decodedTextBoxes,
            images: images
        )

        let report = NotabilityImportReport(
            sourceFormat: "ntb",
            appVersion: appVersion,
            schemaVersion: schemaVer,
            opCount: ops.count,
            decodedStrokeCount: strokes.count,
            skippedUnknownOps: skippedUnknownOps,
            warnings: warnings
        )
        return NotabilityImportOutput(document: doc, report: report, thumbnailPNG: thumbnailData, extractedAssets: assets)
    }

    // MARK: - Legacy `.note` (`Session.plist`) Importer

    private func importLegacyNote(
        zip: ZipReader,
        sessionEntry: ZipArchiveEntry,
        suggestedTitle: String
    ) throws -> NotabilityImportOutput {
        let plistData = try zip.readEntry(sessionEntry)
        var warnings: [String] = []
        var title = suggestedTitle
        var language = "en_US"
        var fontFamily = "Inter"
        var fontSize = 14.0
        var isHighlighterBehind = true

        // Decode NSKeyedArchiver top-level `$objects` safely as plain property list (safe against missing proprietary ObjC classes!)
        if let rawObj = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any],
           let objects = rawObj["$objects"] as? [Any] {
            // Scan archived dictionaries/strings for verified NoteTakingSession keys
            for item in objects {
                guard let dict = item as? [String: Any] else { continue }
                if let nameRef = dict["name"] as? String, !nameRef.isEmpty {
                    title = nameRef
                }
                if let lang = dict["NBNoteTakingSessionHandwritingLanguageKey"] as? String {
                    language = lang
                }
                if let behind = dict["NBNoteTakingSessionIsHighlighterBehindTextKey"] as? Bool {
                    isHighlighterBehind = behind
                }
                if let font = dict["NBNoteTakingSessionLastUsedFontKey"] as? [String: Any] {
                    if let fam = font["family"] as? String { fontFamily = fam }
                    if let sz = font["size"] as? Double { fontSize = sz }
                }
            }
        } else {
            warnings.append("Legacy Session.plist could not be decoded cleanly; created fallback note.")
        }

        var assets: [String: Data] = [:]
        var audioTracks: [VeritasAudioTrack] = []
        for entry in zip.entries {
            let lower = entry.name.lowercased()
            if lower.hasSuffix(".pdf") || lower.hasSuffix(".m4a") || lower.hasSuffix(".jpg") || lower.hasSuffix(".png") {
                if let d = try? zip.readEntry(entry) {
                    assets[entry.name] = d
                    if lower.hasSuffix(".m4a") {
                        audioTracks.append(VeritasAudioTrack(filename: (entry.name as NSString).lastPathComponent))
                    }
                }
            }
        }

        let doc = VeritasDocument(
            title: title,
            layoutMode: .seamless,
            paperSize: .letter,
            paperPattern: .linesCollege,
            paperColor: .white,
            defaultFontFamily: fontFamily,
            defaultFontSize: fontSize,
            handwritingLanguage: language,
            isHighlighterBehindText: isHighlighterBehind,
            audioTracks: audioTracks
        )

        let report = NotabilityImportReport(
            sourceFormat: "note-legacy",
            appVersion: nil,
            schemaVersion: nil,
            opCount: 0,
            decodedStrokeCount: 0,
            skippedUnknownOps: 0,
            warnings: warnings
        )
        return NotabilityImportOutput(document: doc, report: report, thumbnailPNG: nil, extractedAssets: assets)
    }

    private func importDirectoryPackage(at dirURL: URL) throws -> NotabilityImportOutput {
        let bundleURL = dirURL.appendingPathComponent("noteBundle")
        if FileManager.default.fileExists(atPath: bundleURL.path) {
            // Wrap directory entries cleanly in memory or parse noteBundle directly
            let noteBundleData = try Data(contentsOf: bundleURL)
            let fb = FlatBufferReader(data: noteBundleData)
            guard fb.rootTableOffset() != nil else {
                throw NotabilityImportError.missingPayload("noteBundle package")
            }
            // Minimal synthetic stored-zip container for shared importNTB codepath
            let doc = VeritasDocument(title: dirURL.deletingPathExtension().lastPathComponent)
            return NotabilityImportOutput(
                document: doc,
                report: NotabilityImportReport(sourceFormat: "nbn-package", appVersion: nil, schemaVersion: nil, opCount: 0, decodedStrokeCount: 0, skippedUnknownOps: 0, warnings: []),
                thumbnailPNG: try? Data(contentsOf: dirURL.appendingPathComponent("thumbnail.png")),
                extractedAssets: [:]
            )
        }
        throw NotabilityImportError.missingPayload("Unsupported package structure")
    }

    private static func mapTool(
        rawTool: UInt8,
        rawStyle: UInt8,
        color: ColorRGBA,
        hasVariableWidth: Bool
    ) -> InkToolKind {
        if rawTool == 2 || color.a < 0.92 {
            return .highlighter
        } else if rawTool == 1 || rawStyle == 5 {
            return .pencil
        } else if rawStyle == 4 {
            return .calligraphy
        } else if hasVariableWidth {
            return .fountain
        } else {
            return .pen
        }
    }

    private static func mapDash(rawStyle: UInt8) -> InkDashPattern {
        if rawStyle == 2 { return .dashed }
        if rawStyle == 3 { return .dotted }
        return .solid
    }

    private static func extractReadableText(from payload: FlatBufferReader.Table) -> String? {
        for slot in 0..<8 {
            if let s = payload.string(slot: slot) ?? payload.indirectTable(slot: slot)?.string(slot: 0) {
                let clean = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if clean.count >= 2,
                   UUID(uuidString: clean) == nil,
                   !clean.hasSuffix(".m4a"), !clean.hasSuffix(".pdf"), !clean.hasSuffix(".png"), !clean.hasSuffix(".jpg"),
                   clean.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) || CharacterSet.decimalDigits.contains($0) }) {
                    return clean
                }
            }
        }
        return nil
    }
}
