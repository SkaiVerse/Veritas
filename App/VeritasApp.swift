import SwiftUI
import UIKit
import DocumentModel
import InkEngineMath
import NotabilityParser

@main
public struct VeritasApp: App {
    private let store: VeritasLibraryStore
    private let ocrIndexer: VisionOCRIndexer

    @State private var manifest: VeritasLibraryStore.LibraryManifest
    @State private var calibrationPreset: InkCalibrationPreset
    @State private var editorDocument: VeritasDocument = VeritasDocument()
    @State private var isEditingNote: Bool = false
    @State private var pendingSearchJump: (pageIndex: Int, normRect: RectD)?
    @State private var showEditorSettingsSheet = false

    @StateObject private var audioManager = AudioSyncManager()
    @StateObject private var backupManager = FilesFolderBackupManager()

    private static let presetDefaultsKey = "com.veritas.inkCalibrationPreset.v5"

    public init() {
        AppLogManager.shared.installCrashHandlersAndLogLaunch()
        let store = VeritasLibraryStore()
        self.store = store
        self.ocrIndexer = VisionOCRIndexer()
        self._manifest = State(initialValue: store.loadManifestOrBootstrap())

        let initialPreset: InkCalibrationPreset
        if let data = UserDefaults.standard.data(forKey: Self.presetDefaultsKey),
           let decoded = try? JSONDecoder().decode(InkCalibrationPreset.self, from: data) {
            initialPreset = decoded
        } else {
            initialPreset = .notabilityDefault
        }
        self._calibrationPreset = State(initialValue: initialPreset)
        AppLogManager.shared.updateCalibrationPresetSummary(initialPreset.formattedPresetReport())
    }

    public var body: some Scene {
        WindowGroup {
            ZStack {
                if isEditingNote {
                    NoteEditorView(
                        document: $editorDocument,
                        settings: $manifest.settings,
                        calibrationPreset: $calibrationPreset,
                        store: store,
                        ocrIndexer: ocrIndexer,
                        audioManager: audioManager,
                        allSummaries: manifest.summaries,
                        onSaveDocument: { updated in
                            saveUpdatedDocument(updated, immediate: false)
                        },
                        onDismissWithDocument: { finalDoc in
                            saveUpdatedDocument(finalDoc, immediate: true)
                            withAnimation(.easeInOut(duration: 0.2)) {
                                isEditingNote = false
                                pendingSearchJump = nil
                            }
                        },
                        onOpenSettings: {
                            showEditorSettingsSheet = true
                        },
                        initialSearchJump: pendingSearchJump
                    )
                    .transition(.opacity)
                } else {
                    LibraryRootView(
                        manifest: $manifest,
                        calibrationPreset: $calibrationPreset,
                        store: store,
                        ocrIndexer: ocrIndexer,
                        audioManager: audioManager,
                        backupManager: backupManager,
                        activeDocument: Binding(
                            get: { isEditingNote ? editorDocument : nil },
                            set: { newDoc in
                                if let newDoc {
                                    editorDocument = newDoc
                                    isEditingNote = true
                                } else {
                                    isEditingNote = false
                                }
                            }
                        ),
                        pendingSearchJump: $pendingSearchJump
                    )
                    .transition(.opacity)
                }
            }
            .onAppear {
                UIApplication.shared.isIdleTimerDisabled = manifest.settings.keepScreenAwake
            }
            .onChange(of: manifest.settings.keepScreenAwake) { _, awake in
                UIApplication.shared.isIdleTimerDisabled = awake
            }
            .onOpenURL { url in
                handleIncomingExternalFile(url: url)
            }
            .onChange(of: calibrationPreset) { _, newPreset in
                AppLogManager.shared.updateCalibrationPresetSummary(newPreset.formattedPresetReport())
                if let encoded = try? JSONEncoder().encode(newPreset) {
                    UserDefaults.standard.set(encoded, forKey: Self.presetDefaultsKey)
                }
            }
            .onChange(of: manifest.settings) { _, _ in
                try? store.saveManifest(manifest)
            }
            .sheet(isPresented: $showEditorSettingsSheet) {
                let currentPalette = VeritasThemePalette.palette(for: manifest.settings.theme)
                SettingsSheetView(
                    manifest: $manifest,
                    store: store,
                    backupManager: backupManager,
                    palette: currentPalette,
                    onSaveManifest: { try? store.saveManifest(manifest) },
                    onRestoreCompleted: { _ in },
                    onRecoverDeleted: { _ in },
                    onPermanentDelete: { _ in }
                )
                .frame(minWidth: 700, minHeight: 520)
            }
        }
    }

    // MARK: - Persistence & Document Sync

    private func saveUpdatedDocument(_ doc: VeritasDocument, immediate: Bool = false) {
        syncSummary(for: doc)
        if immediate {
            try? store.saveDocument(doc)
            store.removeThumbnails(for: doc.id)
            try? store.saveManifest(manifest)
        } else {
            store.scheduleSaveDocument(doc, debounce: 0.25)
            DispatchQueue.global(qos: .utility).async { [store, id = doc.id] in
                store.removeThumbnails(for: id)
            }
            store.scheduleSaveManifest(manifest, debounce: 0.45)
        }
    }

    private func syncSummary(for doc: VeritasDocument) {
        let updatedSummary = NoteCardSummary(from: doc)
        if let idx = manifest.summaries.firstIndex(where: { $0.id == doc.id }) {
            manifest.summaries[idx] = updatedSummary
        } else {
            manifest.summaries.insert(updatedSummary, at: 0)
        }
    }

    // MARK: - Open in Veritas (.ntb / .note / .pdf / .veritas)

    private func handleIncomingExternalFile(url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        let ext = url.pathExtension.lowercased()
        let importer = NotabilityArchiveImporter()

        do {
            if ext == "ntb" || ext == "note" {
                let out = try importer.importArchive(from: url)
                let assetDir = store.assetDirectory(for: out.document.id)
                try FileManager.default.createDirectory(at: assetDir, withIntermediateDirectories: true)
                for (filename, data) in out.extractedAssets {
                    try? data.write(to: assetDir.appendingPathComponent(filename))
                }
                saveUpdatedDocument(out.document)
                ocrIndexer.indexEntireDocument(out.document)
                pendingSearchJump = nil
                editorDocument = out.document
                isEditingNote = true
                AppLogManager.shared.log(.info, category: "IMPORT", "Opened external archive \(url.lastPathComponent): \(out.document.strokes.count) strokes")
            } else if ext == "pdf" {
                var doc = VeritasDocument(
                    title: url.deletingPathExtension().lastPathComponent,
                    layoutMode: .seamless,
                    paperSize: .letter,
                    paperPattern: .blank,
                    paperColor: .white,
                    pages: []
                )
                try PDFAndExportManager.appendPDFPages(
                    pdfURL: url,
                    to: &doc,
                    assetDirectory: store.assetDirectory(for: doc.id)
                )
                if doc.pages.isEmpty { doc.pages = [VeritasPage(index: 0)] }
                saveUpdatedDocument(doc)
                ocrIndexer.indexEntireDocument(doc)
                pendingSearchJump = nil
                editorDocument = doc
                isEditingNote = true
                AppLogManager.shared.log(.info, category: "PDF", "Opened external PDF \(url.lastPathComponent): \(doc.pages.count) pages")
            } else if ext == "veritas" || ext == "json" {
                let data = try Data(contentsOf: url)
                let imported = try PDFAndExportManager.importVeritasArchive(from: data)
                var doc = imported.document
                doc.id = UUID()
                doc.modifiedAt = Date()
                if doc.subjectId == nil {
                    doc.subjectId = manifest.subjects.first(where: { $0.name == "Welcome" })?.id ?? manifest.subjects.first?.id
                }
                let assetDir = store.assetDirectory(for: doc.id)
                if !imported.assets.isEmpty {
                    try FileManager.default.createDirectory(at: assetDir, withIntermediateDirectories: true)
                    for (filename, bytes) in imported.assets {
                        try? bytes.write(to: assetDir.appendingPathComponent(filename))
                    }
                }
                saveUpdatedDocument(doc, immediate: true)
                ocrIndexer.indexEntireDocument(doc)
                pendingSearchJump = nil
                editorDocument = doc
                isEditingNote = true
                AppLogManager.shared.log(.info, category: "IMPORT", "Opened external Veritas archive \(url.lastPathComponent): \(doc.strokes.count) strokes")
            }
            PDFAndExportManager.cleanupInboxDuplicateIfNeeded(url: url)
        } catch {
            AppLogManager.shared.log(.error, category: "IMPORT", "Failed opening external file \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }
}
