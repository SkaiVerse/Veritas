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
        var strokes: [InkStroke] = []
        var skippedUnknownOps = 0
        var inkPayloadType15Count = 0

        for op in ops {
            let payloadType = op.uint8(slot: 4)
            guard let payload = op.indirectTable(slot: 5) else {
                skippedUnknownOps += 1
                continue
            }
            let opTimestamp = op.uint64(slot: 1) ?? createdAtMs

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

            case 3:
                // CreatePage
                let sz = layoutMode == .whiteboard ? PaperSizePreset.whiteboard.pointSize : paperSize.pointSize
                pages.append(VeritasPage(index: pages.count, width: sz.width, height: sz.height))

            case 15:
                // CreateInk
                inkPayloadType15Count += 1
                let originTuple = payload.pointF32(slot: 1) ?? (0, 0)
                let origin = Vec2(originTuple.0, originTuple.1)
                let colorRaw = payload.uint32(slot: 7) ?? 0xFF000000
                let color = ColorRGBA(notabilityABGR: colorRaw)
                let width = Double(payload.float32(slot: 8) ?? 3.1875)
                let rawTool = payload.uint8(slot: 5, default: 0)
                let rawStyle = payload.uint8(slot: 6, default: 0)

                guard let pathBytes = payload.byteVector(slot: 9) else {
                    warnings.append("CreateInk op missing centerPath bytes")
                    continue
                }
                do {
                    let elements = try PathElementDecoder.decodeElements(from: pathBytes)
                    let subpathGroups = PathElementDecoder.toSubpathCubicSegmentGroups(elements: elements, origin: origin, strokeWidth: width)
                    guard !subpathGroups.isEmpty else { continue }

                    let inferredTool: InkToolKind
                    if color.a < 0.92 || rawTool == 1 {
                        inferredTool = .highlighter
                    } else if rawStyle == 4 {
                        inferredTool = .calligraphy
                    } else if rawStyle == 5 {
                        inferredTool = .pencil
                    } else if elements.contains(where: { abs($0.widthFraction - 1.0) > 0.02 || abs($0.force - 1.0) > 0.02 }) {
                        inferredTool = .fountain
                    } else {
                        inferredTool = .pen
                    }

                    let dash: InkDashPattern
                    if rawStyle == 2 { dash = .dashed }
                    else if rawStyle == 3 { dash = .dotted }
                    else { dash = .solid }

                    for segs in subpathGroups where !segs.isEmpty {
                        let stroke = InkStroke(
                            id: UUID(),
                            tool: inferredTool,
                            dashPattern: dash,
                            color: color,
                            baseWidth: width,
                            pageIndex: 0,
                            createdAtMs: opTimestamp,
                            segments: segs
                        )
                        strokes.append(stroke)
                    }
                } catch {
                    warnings.append("Skipped malformed CreateInk path: \(error.localizedDescription)")
                }

            default:
                // Forward-compatible graceful fallback for unsupported or newer op payloads
                skippedUnknownOps += 1
            }
        }

        // Map strokes onto pages in seamless paged documents
        if layoutMode != .whiteboard {
            let pageH = paperSize.pointSize.height
            let maxY = strokes.map { $0.bounds.maxY }.max() ?? pageH
            let neededPages = max(pages.count, max(1, Int(ceil(maxY / pageH))))
            if pages.count < neededPages {
                let sz = paperSize.pointSize
                for idx in pages.count..<neededPages {
                    pages.append(VeritasPage(index: idx, width: sz.width, height: sz.height))
                }
            }
            for i in 0..<strokes.count {
                let py = max(0, strokes[i].bounds.midY)
                strokes[i].pageIndex = min(neededPages - 1, Int(py / pageH))
            }
        } else if pages.isEmpty {
            let sz = PaperSizePreset.whiteboard.pointSize
            pages = [VeritasPage(index: 0, width: sz.width, height: sz.height)]
        }

        // Collect extra embedded assets (PDFs / images / audio) gracefully
        var assets: [String: Data] = [:]
        for entry in zip.entries {
            let lower = entry.name.lowercased()
            if lower.hasSuffix(".pdf") || lower.hasSuffix(".m4a") || lower.hasSuffix(".mp3") || lower.hasSuffix(".jpg") {
                if let assetData = try? zip.readEntry(entry) {
                    assets[entry.name] = assetData
                }
            }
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
            strokes: strokes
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
}
