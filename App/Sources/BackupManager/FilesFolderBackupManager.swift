import Foundation
import UIKit
import UniformTypeIdentifiers
import SwiftUI
import DocumentModel

/// Sideloadly-safe backup manager using UIDocumentPickerViewController + Security-Scoped Bookmarks
/// so users can target iCloud Drive, Google Drive, OneDrive, or local Files folders without paid Apple entitlements.
@MainActor
public final class FilesFolderBackupManager: ObservableObject {
    private let bookmarkKey = "com.veritas.backup.folderBookmark"
    @Published public private(set) var destinationName: String?
    @Published public private(set) var lastBackupDate: Date?
    @Published public private(set) var statusMessage: String = "No backup folder selected"

    public init() {
        restoreSavedFolderDisplayName()
    }

    public func savePickedFolderBookmark(url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }
        do {
            let bookmark = try url.bookmarkData(
                options: [],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            UserDefaults.standard.set(bookmark, forKey: bookmarkKey)
            destinationName = url.lastPathComponent
            statusMessage = "Connected to \(url.lastPathComponent)"
            AppLogManager.shared.log(.info, category: "BACKUP", "Connected backup folder: \(url.lastPathComponent)")
        } catch {
            statusMessage = "Failed to save folder access: \(error.localizedDescription)"
            AppLogManager.shared.log(.error, category: "BACKUP", "Bookmark save failed: \(error.localizedDescription)")
        }
    }

    public func clearBookmark() {
        UserDefaults.standard.removeObject(forKey: bookmarkKey)
        destinationName = nil
        statusMessage = "Disconnected"
    }

    public func backupLibrary(store: VeritasLibraryStore) {
        guard let url = resolveBookmarkedURL() else {
            statusMessage = "Choose a folder in Files first."
            return
        }
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }

        do {
            let backupDir = url.appendingPathComponent("VeritasBackup", isDirectory: true)
            let notesBackup = backupDir.appendingPathComponent("Notes", isDirectory: true)
            try FileManager.default.createDirectory(at: notesBackup, withIntermediateDirectories: true)

            let manifestSrc = store.rootDirectory.appendingPathComponent("manifest.json")
            if FileManager.default.fileExists(atPath: manifestSrc.path) {
                let manifestDst = backupDir.appendingPathComponent("manifest.json")
                if FileManager.default.fileExists(atPath: manifestDst.path) {
                    try FileManager.default.removeItem(at: manifestDst)
                }
                try FileManager.default.copyItem(at: manifestSrc, to: manifestDst)
            }

            let files = (try? FileManager.default.contentsOfDirectory(at: store.notesDirectory, includingPropertiesForKeys: nil)) ?? []
            var copiedCount = 0
            for file in files {
                let dst = notesBackup.appendingPathComponent(file.lastPathComponent)
                if FileManager.default.fileExists(atPath: dst.path) {
                    try? FileManager.default.removeItem(at: dst)
                }
                try FileManager.default.copyItem(at: file, to: dst)
                copiedCount += 1
            }

            lastBackupDate = Date()
            statusMessage = "Backed up \(copiedCount) notes to \(url.lastPathComponent)"
            AppLogManager.shared.log(.info, category: "BACKUP", "Backed up \(copiedCount) notes to \(url.lastPathComponent)")
        } catch {
            statusMessage = "Backup error: \(error.localizedDescription)"
            AppLogManager.shared.log(.error, category: "BACKUP", "Backup error: \(error.localizedDescription)")
        }
    }

    public func restoreFromBackup(into store: VeritasLibraryStore) -> Int {
        guard let url = resolveBookmarkedURL() else {
            statusMessage = "Choose a backup folder first."
            return 0
        }
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }

        let notesBackup = url.appendingPathComponent("VeritasBackup/Notes", isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(at: notesBackup, includingPropertiesForKeys: nil) else {
            statusMessage = "No VeritasBackup/Notes folder found."
            return 0
        }

        var restored = 0
        for file in files where file.pathExtension == "json" {
            let dst = store.notesDirectory.appendingPathComponent(file.lastPathComponent)
            if FileManager.default.fileExists(atPath: dst.path) {
                try? FileManager.default.removeItem(at: dst)
            }
            if (try? FileManager.default.copyItem(at: file, to: dst)) != nil {
                restored += 1
            }
        }
        statusMessage = "Restored \(restored) notes"
        return restored
    }

    private func resolveBookmarkedURL() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else { return nil }
        var stale = false
        do {
            let url = try URL(
                resolvingBookmarkData: data,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            )
            if stale {
                savePickedFolderBookmark(url: url)
            }
            return url
        } catch {
            AppLogManager.shared.log(.warning, category: "BACKUP", "Saved folder bookmark could not resolve: \(error.localizedDescription)")
            return nil
        }
    }

    private func restoreSavedFolderDisplayName() {
        if let url = resolveBookmarkedURL() {
            destinationName = url.lastPathComponent
            statusMessage = "Connected to \(url.lastPathComponent)"
        }
    }
}

/// SwiftUI wrapper around UIDocumentPickerViewController for picking Files/iCloud Drive/Google Drive folders.
public struct FolderPickerView: UIViewControllerRepresentable {
    public let onPick: (URL) -> Void

    public init(onPick: @escaping (URL) -> Void) {
        self.onPick = onPick
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }

    public func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }

    public func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    public final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void
        init(onPick: @escaping (URL) -> Void) { self.onPick = onPick }

        public func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let first = urls.first {
                onPick(first)
            }
        }
    }
}
