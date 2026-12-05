import Foundation

/// Local-first offline document and library store backed by Application Support files.
public final class VeritasLibraryStore: @unchecked Sendable {
    public struct LibraryManifest: Codable, Sendable {
        public var dividers: [LibraryDivider]
        public var subjects: [LibrarySubject]
        public var summaries: [NoteCardSummary]
        public var settings: VeritasSettings

        public init(
            dividers: [LibraryDivider] = [],
            subjects: [LibrarySubject] = [],
            summaries: [NoteCardSummary] = [],
            settings: VeritasSettings = VeritasSettings()
        ) {
            self.dividers = dividers
            self.subjects = subjects
            self.summaries = summaries
            self.settings = settings
        }
    }

    public let rootDirectory: URL
    public let notesDirectory: URL
    public let assetsDirectory: URL
    public let thumbnailsDirectory: URL
    private let manifestURL: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let ioQueue = DispatchQueue(label: "com.veritas.library.io", qos: .utility)
    private var pendingDocSaves: [UUID: DispatchWorkItem] = [:]
    private var pendingManifestSave: DispatchWorkItem?

    public init(rootDirectory: URL? = nil) {
        let base: URL
        if let rootDirectory {
            base = rootDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            base = appSupport.appendingPathComponent("VeritasLibrary", isDirectory: true)
        }
        self.rootDirectory = base
        self.notesDirectory = base.appendingPathComponent("Notes", isDirectory: true)
        self.assetsDirectory = base.appendingPathComponent("Assets", isDirectory: true)
        self.thumbnailsDirectory = base.appendingPathComponent("Thumbnails", isDirectory: true)
        self.manifestURL = base.appendingPathComponent("manifest.json")

        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        self.encoder = enc

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        self.decoder = dec

        try? FileManager.default.createDirectory(at: notesDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: assetsDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: thumbnailsDirectory, withIntermediateDirectories: true)
    }

    public func loadManifestOrBootstrap() -> LibraryManifest {
        if let data = try? Data(contentsOf: manifestURL),
           var loaded = try? decoder.decode(LibraryManifest.self, from: data) {
            var didMutate = false
            // Guarantee a default "Welcome" folder exists and all active notes belong inside a folder
            if loaded.subjects.isEmpty {
                loaded.subjects.append(LibrarySubject(name: "Welcome", colorHex: "#D33157", sortOrder: 0))
                didMutate = true
            }
            if let fallbackSubjectID = loaded.subjects.first(where: { $0.name == "Welcome" })?.id ?? loaded.subjects.first?.id {
                for i in loaded.summaries.indices where loaded.summaries[i].subjectId == nil && loaded.summaries[i].deletedAt == nil {
                    loaded.summaries[i].subjectId = fallbackSubjectID
                    didMutate = true
                }
            }
            // Purge items deleted over 30 days ago
            let cutoff = Date().addingTimeInterval(-30 * 24 * 3600)
            let expiredIds = Set(loaded.summaries.compactMap { s in
                (s.deletedAt != nil && s.deletedAt! < cutoff) ? s.id : nil
            })
            if !expiredIds.isEmpty {
                for id in expiredIds {
                    try? FileManager.default.removeItem(at: noteURL(for: id))
                }
                loaded.summaries.removeAll { expiredIds.contains($0.id) }
                didMutate = true
            }
            if didMutate {
                try? saveManifest(loaded)
            }
            return loaded
        }

        // Bootstrap first-launch library matching Notability 16.15 starter workspace
        let welcomeSubject = LibrarySubject(name: "Welcome", colorHex: "#D33157", sortOrder: 0)
        var welcomeBoard = VeritasDocument(
            title: "Welcome Whiteboard",
            subjectId: welcomeSubject.id,
            layoutMode: .whiteboard,
            paperSize: .whiteboard,
            paperPattern: .dotsMedium,
            paperColor: .white
        )
        welcomeBoard.strokes = Self.sampleStarterStrokes()
        try? saveDocument(welcomeBoard)

        let manifest = LibraryManifest(
            dividers: [],
            subjects: [welcomeSubject],
            summaries: [NoteCardSummary(from: welcomeBoard)],
            settings: VeritasSettings()
        )
        try? saveManifest(manifest)
        return manifest
    }

    public func saveManifest(_ manifest: LibraryManifest) throws {
        try ioQueue.sync {
            pendingManifestSave?.cancel()
            pendingManifestSave = nil
            let data = try encoder.encode(manifest)
            try data.write(to: manifestURL, options: .atomic)
        }
    }

    public func scheduleSaveManifest(_ manifest: LibraryManifest, debounce: TimeInterval = 0.45) {
        ioQueue.async { [weak self] in
            guard let self else { return }
            self.pendingManifestSave?.cancel()
            let item = DispatchWorkItem { [weak self] in
                guard let self else { return }
                if let data = try? self.encoder.encode(manifest) {
                    try? data.write(to: self.manifestURL, options: .atomic)
                }
            }
            self.pendingManifestSave = item
            self.ioQueue.asyncAfter(deadline: .now() + debounce, execute: item)
        }
    }

    public func noteURL(for id: UUID) -> URL {
        notesDirectory.appendingPathComponent("\(id.uuidString).veritas.json")
    }

    public func thumbnailURL(for id: UUID, variant: String = "") -> URL {
        let suffix = variant.isEmpty ? "" : "_\(variant)"
        return thumbnailsDirectory.appendingPathComponent("\(id.uuidString)\(suffix).png")
    }

    public func removeThumbnails(for id: UUID) {
        let prefix = id.uuidString
        let files = (try? FileManager.default.contentsOfDirectory(at: thumbnailsDirectory, includingPropertiesForKeys: nil)) ?? []
        for f in files where f.lastPathComponent.hasPrefix(prefix) {
            try? FileManager.default.removeItem(at: f)
        }
    }

    public var stickersDirectory: URL {
        rootDirectory.appendingPathComponent("Stickers", isDirectory: true)
    }

    public func assetDirectory(for noteId: UUID) -> URL {
        assetsDirectory.appendingPathComponent(noteId.uuidString, isDirectory: true)
    }

    public func saveDocument(_ document: VeritasDocument) throws {
        try ioQueue.sync {
            pendingDocSaves[document.id]?.cancel()
            pendingDocSaves.removeValue(forKey: document.id)
            let data = try encoder.encode(document)
            try data.write(to: noteURL(for: document.id), options: .atomic)
        }
    }

    /// Encodes and persists large notes off the main thread so 3,500+ stroke `.ntb` editing never freezes the UI.
    public func scheduleSaveDocument(_ document: VeritasDocument, debounce: TimeInterval = 0.30) {
        let docID = document.id
        let url = noteURL(for: docID)
        let adaptiveDebounce = document.strokes.count > 1200 ? max(debounce, 1.25) : debounce
        ioQueue.async { [weak self] in
            guard let self else { return }
            self.pendingDocSaves[docID]?.cancel()
            let item = DispatchWorkItem { [weak self] in
                guard let self else { return }
                if let data = try? self.encoder.encode(document) {
                    try? data.write(to: url, options: .atomic)
                }
            }
            self.pendingDocSaves[docID] = item
            self.ioQueue.asyncAfter(deadline: .now() + adaptiveDebounce, execute: item)
        }
    }

    public func loadDocument(id: UUID) throws -> VeritasDocument {
        let data = try Data(contentsOf: noteURL(for: id))
        return try decoder.decode(VeritasDocument.self, from: data)
    }

    public func deleteDocumentPermanently(id: UUID) throws {
        try? FileManager.default.removeItem(at: noteURL(for: id))
        removeThumbnails(for: id)
        try? FileManager.default.removeItem(at: assetDirectory(for: id))
    }

    private static func sampleStarterStrokes() -> [InkStroke] {
        // Minimal crisp vector underline wave so first-launch preview looks alive
        let segs = [
            CubicInkSegment(
                p0: Vec2(160, 260),
                cp1: Vec2(210, 225),
                cp2: Vec2(260, 295),
                p1: Vec2(310, 260),
                width0: 3.1875,
                width1: 3.1875
            ),
            CubicInkSegment(
                p0: Vec2(310, 260),
                cp1: Vec2(360, 225),
                cp2: Vec2(410, 295),
                p1: Vec2(460, 260),
                width0: 3.1875,
                width1: 2.2
            )
        ]
        return [
            InkStroke(
                tool: .fountain,
                color: .notabilityBlue,
                baseWidth: 3.1875,
                segments: segs
            )
        ]
    }
}
