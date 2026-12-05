import SwiftUI
import UIKit
import PhotosUI
import AVFoundation
import AVKit
import WebKit
import UniformTypeIdentifiers
import DocumentModel

// MARK: - Embed Web Article Sheet

public struct EmbedWebArticleSheet: View {
    public let palette: VeritasThemePalette
    public let onEmbed: (String, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var urlText = "https://"
    @State private var titleText = ""

    public init(palette: VeritasThemePalette, onEmbed: @escaping (String, String) -> Void) {
        self.palette = palette
        self.onEmbed = onEmbed
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section("Article Link") {
                    TextField("https://example.com/article", text: $urlText)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Card Title (optional)", text: $titleText)
                }
                Section {
                    Text("Places a clickable reading card directly onto your note canvas. Tap anytime to open it right inside Veritas.")
                        .font(.footnote)
                        .foregroundStyle(palette.secondaryText)
                }
            }
            .navigationTitle("Embed Web Article")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Embed") {
                        var cleaned = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !cleaned.lowercased().hasPrefix("http") {
                            cleaned = "https://\(cleaned)"
                        }
                        let host = URL(string: cleaned)?.host ?? cleaned
                        let finalTitle = titleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? host
                            : titleText.trimmingCharacters(in: .whitespacesAndNewlines)
                        onEmbed(cleaned, finalTitle)
                        dismiss()
                    }
                    .disabled(urlText.trimmingCharacters(in: .whitespacesAndNewlines).count < 5)
                }
            }
        }
        .preferredColorScheme(palette.isDark ? .dark : .light)
    }
}

// MARK: - Embed Video Sheet (URL or Photo/File Picker)

public struct EmbedVideoSheet: View {
    public let palette: VeritasThemePalette
    public let onEmbedURL: (String, String) -> Void
    public let onPickPhotoVideo: (URL, String) -> Void
    public let onBrowseFilesVideo: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var videoURLText = "https://"
    @State private var videoTitle = ""
    @State private var pickerItem: PhotosPickerItem?
    @State private var isImporting = false
    @State private var importError: String?

    public init(
        palette: VeritasThemePalette,
        onEmbedURL: @escaping (String, String) -> Void,
        onPickPhotoVideo: @escaping (URL, String) -> Void,
        onBrowseFilesVideo: @escaping () -> Void
    ) {
        self.palette = palette
        self.onEmbedURL = onEmbedURL
        self.onPickPhotoVideo = onPickPhotoVideo
        self.onBrowseFilesVideo = onBrowseFilesVideo
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section("From Device") {
                    PhotosPicker(selection: $pickerItem, matching: .videos) {
                        Label(isImporting ? "Importing Video..." : "Choose Video from Photos", systemImage: "film")
                    }
                    .disabled(isImporting)

                    Button {
                        dismiss()
                        onBrowseFilesVideo()
                    } label: {
                        Label("Import Video File from Files", systemImage: "folder")
                    }
                }

                Section("From Web / YouTube URL") {
                    TextField("https://youtu.be/... or video link", text: $videoURLText)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Video Title (optional)", text: $videoTitle)

                    Button("Embed Video Link") {
                        var cleaned = videoURLText.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !cleaned.lowercased().hasPrefix("http") {
                            cleaned = "https://\(cleaned)"
                        }
                        let host = URL(string: cleaned)?.host ?? "Video Link"
                        let title = videoTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? host
                            : videoTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                        onEmbedURL(cleaned, title)
                        dismiss()
                    }
                    .disabled(videoURLText.trimmingCharacters(in: .whitespacesAndNewlines).count < 5)
                }
            }
            .navigationTitle("Embed Video")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .onChange(of: pickerItem) { _, item in
                guard let item else { return }
                Task { await loadVideo(item) }
            }
            .alert("Video Import Error", isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
                Button("OK") { importError = nil }
            } message: {
                Text(importError ?? "")
            }
        }
        .preferredColorScheme(palette.isDark ? .dark : .light)
    }

    private func loadVideo(_ item: PhotosPickerItem) async {
        defer { isImporting = false; pickerItem = nil }
        isImporting = true
        do {
            if let data = try await item.loadTransferable(type: Data.self) {
                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("PickedVideo_\(UUID().uuidString.prefix(8)).mp4")
                try data.write(to: tmp, options: .atomic)
                onPickPhotoVideo(tmp, "Embedded Video")
                dismiss()
            } else {
                importError = "Could not load video data from Photo Library."
            }
        } catch {
            importError = error.localizedDescription
        }
    }
}

public struct VideoFileDocumentPicker: UIViewControllerRepresentable {
    public let onPick: (URL) -> Void

    public init(onPick: @escaping (URL) -> Void) {
        self.onPick = onPick
    }

    public func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    public func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.movie, .mpeg4Movie, .quickTimeMovie, .video], asCopy: true)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    public func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    public final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void
        init(onPick: @escaping (URL) -> Void) { self.onPick = onPick }

        public func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let first = urls.first { onPick(first) }
        }
    }
}

// MARK: - Inline Reader & Video Player Views + Fallback Sheets

public struct VeritasInlineWebView: UIViewRepresentable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        let wv = WKWebView(frame: .zero, configuration: config)
        wv.isOpaque = false
        wv.backgroundColor = .clear
        wv.scrollView.contentInsetAdjustmentBehavior = .never
        wv.load(URLRequest(url: Self.normalizedEmbedURL(url)))
        return wv
    }

    public func updateUIView(_ uiView: WKWebView, context: Context) {
        let target = Self.normalizedEmbedURL(url)
        if uiView.url?.absoluteString != target.absoluteString && context.coordinator.lastLoaded != target.absoluteString {
            context.coordinator.lastLoaded = target.absoluteString
            uiView.load(URLRequest(url: target))
        }
    }

    public func makeCoordinator() -> Coordinator { Coordinator() }

    public final class Coordinator {
        var lastLoaded: String = ""
    }

    /// Converts watch/youtu.be links into clean inline embed URLs so YouTube plays inside the note card.
    public static func normalizedEmbedURL(_ raw: URL) -> URL {
        let str = raw.absoluteString
        if let comps = URLComponents(url: raw, resolvingAgainstBaseURL: false) {
            let host = (comps.host ?? "").lowercased()
            if host.contains("youtu.be") {
                let vid = raw.lastPathComponent
                if !vid.isEmpty, let u = URL(string: "https://www.youtube.com/embed/\(vid)?playsinline=1") {
                    return u
                }
            } else if host.contains("youtube.com"), comps.path == "/watch",
                      let vid = comps.queryItems?.first(where: { $0.name == "v" })?.value, !vid.isEmpty,
                      let u = URL(string: "https://www.youtube.com/embed/\(vid)?playsinline=1") {
                return u
            }
        }
        _ = str
        return raw
    }
}

public struct VeritasInlineVideoView: View {
    public let videoURL: URL
    @State private var player: AVPlayer

    public init(videoURL: URL) {
        self.videoURL = videoURL
        self._player = State(initialValue: AVPlayer(url: videoURL))
    }

    public var body: some View {
        VideoPlayer(player: player)
            .onDisappear {
                player.pause()
            }
    }
}

public struct EmbeddedWebViewerSheet: View {
    public let title: String
    public let url: URL
    @Environment(\.dismiss) private var dismiss

    public init(title: String, url: URL) {
        self.title = title
        self.url = url
    }

    public var body: some View {
        NavigationStack {
            VeritasInlineWebView(url: url)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                    ToolbarItem(placement: .navigationBarLeading) {
                        Link(destination: url) {
                            Image(systemName: "safari")
                        }
                    }
                }
        }
    }
}

public struct EmbeddedAVPlayerSheet: View {
    public let title: String
    public let videoURL: URL
    @Environment(\.dismiss) private var dismiss

    public init(title: String, videoURL: URL) {
        self.title = title
        self.videoURL = videoURL
    }

    public var body: some View {
        NavigationStack {
            VideoPlayer(player: AVPlayer(url: videoURL))
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
    }
}

public enum VeritasVideoThumbnailHelper {
    public static func generateThumbnailJPEG(for videoURL: URL) -> Data? {
        let asset = AVAsset(url: videoURL)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 640, height: 420)
        if let cg = try? gen.copyCGImage(at: CMTime(seconds: 0.4, preferredTimescale: 600), actualTime: nil) {
            return UIImage(cgImage: cg).jpegData(compressionQuality: 0.85)
        }
        return nil
    }
}
