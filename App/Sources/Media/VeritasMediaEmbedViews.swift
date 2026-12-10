import SwiftUI
import UIKit
import PhotosUI
import AVFoundation
import AVKit
import WebKit
import UniformTypeIdentifiers
import Combine
import DocumentModel

public extension Notification.Name {
    static let veritasStopMediaEmbed = Notification.Name("VeritasStopMediaEmbed")
}

private enum VeritasMediaControlHelpers {
    static let speedRates: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0]

    static func formatSpeed(_ rate: Double) -> String {
        if abs(rate - Double(Int(rate))) < 0.01 {
            return "\(Int(rate))x"
        }
        if abs(rate * 10.0 - Double(Int((rate * 10.0).rounded()))) < 0.01 {
            return String(format: "%.1fx", rate)
        }
        return String(format: "%.2fx", rate)
    }

    static func shouldStop(notificationObject obj: Any?, embedID: UUID?) -> Bool {
        guard let obj else { return true }
        guard let embedID else { return false }
        if let id = obj as? UUID { return id == embedID }
        if let ids = obj as? Set<UUID> { return ids.contains(embedID) }
        return false
    }
}

// MARK: - Embed Web Article Sheet

public struct EmbedWebArticleSheet: View {
    public let palette: VeritasThemePalette
    public let onEmbed: (String, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var urlText = ""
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
    @State private var videoURLText = ""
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

public struct VeritasInlineWebView: View {
    public let url: URL
    public let embedID: UUID?
    public let enableInlineVideoControls: Bool
    public let pageZoom: CGFloat
    public let onRequestFullscreen: (() -> Void)?

    @State private var webViewRef: WKWebView?
    @State private var isPlaying = false
    @State private var isMuted = false
    @State private var playbackSpeed: Double = 1.0
    @State private var captionsEnabled = false
    @State private var currentTime: Double = 0
    @State private var duration: Double = 0
    @State private var showControls = true
    @State private var hideTask: DispatchWorkItem?

    private var isYouTubeVideo: Bool {
        Self.youtubeVideoID(from: url) != nil
    }

    public init(
        url: URL,
        embedID: UUID? = nil,
        enableInlineVideoControls: Bool = false,
        pageZoom: CGFloat = 1.0,
        onRequestFullscreen: (() -> Void)? = nil
    ) {
        self.url = url
        self.embedID = embedID
        self.enableInlineVideoControls = enableInlineVideoControls
        self.pageZoom = pageZoom
        self.onRequestFullscreen = onRequestFullscreen
    }

    public var body: some View {
        ZStack(alignment: .bottom) {
            VeritasRawWebView(
                url: url,
                pageZoom: isYouTubeVideo ? 1.0 : pageZoom,
                onWebViewReady: { wv in
                    webViewRef = wv
                },
                onYouTubeState: { playing, muted, time, dur in
                    let wasPlaying = isPlaying
                    isPlaying = playing
                    isMuted = muted
                    currentTime = time
                    if dur > 0 { duration = dur }
                    if playing && !wasPlaying {
                        if abs(playbackSpeed - 1.0) > 0.01 {
                            sendYTCommand("setPlaybackRate", args: "[\(playbackSpeed)]")
                        }
                        if captionsEnabled {
                            webViewRef?.evaluateJavaScript("if(window.veritasYTSetCaptions){window.veritasYTSetCaptions(true);}", completionHandler: nil)
                        }
                    }
                    if playing && showControls {
                        scheduleAutoHide()
                    }
                }
            )

            if enableInlineVideoControls && isYouTubeVideo {
                // Transparent top tap region so tapping video toggles auto-hiding controls cleanly
                VStack(spacing: 0) {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture {
                            toggleControlsOverlay()
                        }

                    if showControls {
                        mediaControlBar
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .veritasStopMediaEmbed)) { note in
            if VeritasMediaControlHelpers.shouldStop(notificationObject: note.object, embedID: embedID) {
                stopAndCleanupWebView()
            }
        }
        .onDisappear {
            stopAndCleanupWebView()
        }
    }

    private func stopAndCleanupWebView() {
        hideTask?.cancel()
        hideTask = nil
        isPlaying = false
        guard let wv = webViewRef else { return }
        wv.evaluateJavaScript("if(window.veritasYTStopAll){window.veritasYTStopAll();}", completionHandler: nil)
        wv.stopLoading()
        wv.loadHTMLString("", baseURL: nil)
        webViewRef = nil
    }

    private var mediaControlBar: some View {
        VStack(spacing: 4) {
            if duration > 1 {
                HStack(spacing: 6) {
                    Text(Self.formatTime(currentTime))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.92))
                    Slider(
                        value: Binding(
                            get: { min(currentTime, duration) },
                            set: { t in
                                currentTime = t
                                sendYTCommand("seekTo", args: "[\(t), true]")
                                resetAutoHideTimer()
                            }
                        ),
                        in: 0...max(duration, 1)
                    )
                    .tint(.white)
                    Text(Self.formatTime(duration))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.75))
                }
            }

            HStack(spacing: 6) {
                Button {
                    let target = max(0, currentTime - 10)
                    currentTime = target
                    sendYTCommand("seekTo", args: "[\(target), true]")
                    resetAutoHideTimer()
                } label: {
                    Image(systemName: "gobackward.10")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 26, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    if isPlaying {
                        sendYTCommand("pauseVideo", args: "[]")
                        isPlaying = false
                        hideTask?.cancel()
                        showControls = true
                    } else {
                        sendYTCommand("playVideo", args: "[]")
                        if abs(playbackSpeed - 1.0) > 0.01 {
                            sendYTCommand("setPlaybackRate", args: "[\(playbackSpeed)]")
                        }
                        isPlaying = true
                        scheduleAutoHide()
                    }
                } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    let target = duration > 1 ? min(duration, currentTime + 10) : (currentTime + 10)
                    currentTime = target
                    sendYTCommand("seekTo", args: "[\(target), true]")
                    resetAutoHideTimer()
                } label: {
                    Image(systemName: "goforward.10")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 26, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer(minLength: 2)

                Menu {
                    ForEach(VeritasMediaControlHelpers.speedRates, id: \.self) { rate in
                        Button {
                            playbackSpeed = rate
                            sendYTCommand("setPlaybackRate", args: "[\(rate)]")
                            resetAutoHideTimer()
                        } label: {
                            if abs(playbackSpeed - rate) < 0.01 {
                                Label(VeritasMediaControlHelpers.formatSpeed(rate), systemImage: "checkmark")
                            } else {
                                Text(VeritasMediaControlHelpers.formatSpeed(rate))
                            }
                        }
                    }
                } label: {
                    Text(VeritasMediaControlHelpers.formatSpeed(playbackSpeed))
                        .font(.system(size: 11, weight: .bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(0.18), in: Capsule())
                        .frame(minWidth: 32, minHeight: 28)
                        .contentShape(Rectangle())
                }

                Button {
                    captionsEnabled.toggle()
                    webViewRef?.evaluateJavaScript(
                        "if(window.veritasYTSetCaptions){window.veritasYTSetCaptions(\(captionsEnabled ? "true" : "false"));}",
                        completionHandler: nil
                    )
                    resetAutoHideTimer()
                } label: {
                    Image(systemName: captionsEnabled ? "captions.bubble.fill" : "captions.bubble")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(captionsEnabled ? Color.yellow : Color.white)
                        .frame(width: 26, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    if isMuted {
                        sendYTCommand("unMute", args: "[]")
                    } else {
                        sendYTCommand("mute", args: "[]")
                    }
                    isMuted.toggle()
                    resetAutoHideTimer()
                } label: {
                    Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 26, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if let onRequestFullscreen {
                    Button {
                        onRequestFullscreen()
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 26, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            LinearGradient(
                colors: [Color.black.opacity(0.05), Color.black.opacity(0.78)],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    private func toggleControlsOverlay() {
        withAnimation(.easeInOut(duration: 0.20)) {
            showControls.toggle()
        }
        if showControls && isPlaying {
            scheduleAutoHide()
        } else if !showControls {
            hideTask?.cancel()
        }
    }

    private func resetAutoHideTimer() {
        if !showControls {
            withAnimation(.easeInOut(duration: 0.18)) { showControls = true }
        }
        if isPlaying {
            scheduleAutoHide()
        }
    }

    private func scheduleAutoHide() {
        hideTask?.cancel()
        let item = DispatchWorkItem {
            guard isPlaying else { return }
            withAnimation(.easeInOut(duration: 0.25)) {
                showControls = false
            }
        }
        hideTask = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: item)
    }

    private func sendYTCommand(_ funcName: String, args: String) {
        let js = "if (window.veritasYTCommand) { window.veritasYTCommand('\(funcName)', \(args)); }"
        webViewRef?.evaluateJavaScript(js, completionHandler: nil)
    }

    fileprivate static func formatTime(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded()))
        let m = s / 60
        let rem = s % 60
        return String(format: "%d:%02d", m, rem)
    }

    public static func youtubeVideoID(from raw: URL) -> String? {
        guard let comps = URLComponents(url: raw, resolvingAgainstBaseURL: false) else { return nil }
        let host = (comps.host ?? "").lowercased()
        if host.contains("youtu.be") {
            let vid = comps.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return vid.isEmpty ? nil : vid
        }
        if host.contains("youtube.com") || host.contains("youtube-nocookie.com") {
            if comps.path == "/watch", let v = comps.queryItems?.first(where: { $0.name == "v" })?.value, !v.isEmpty {
                return v
            }
            let parts = comps.path.split(separator: "/").map(String.init)
            if parts.count >= 2 && ["embed", "shorts", "live", "v"].contains(parts[0]) {
                return parts[1]
            }
        }
        return nil
    }

    /// Converts watch/youtu.be/shorts links into clean inline embed URLs so YouTube plays inside the note card.
    public static func normalizedEmbedURL(_ raw: URL) -> URL {
        if let vid = youtubeVideoID(from: raw),
           let u = URL(string: "https://www.youtube.com/embed/\(vid)?playsinline=1&rel=0") {
            return u
        }
        return raw
    }
}

@MainActor
private final class VeritasAdBlockerManager {
    static let shared = VeritasAdBlockerManager()

    private static let ruleIdentifier = "VeritasMediaAdBlockerV3"
    private var cachedRuleList: WKContentRuleList?
    private var isLoadingRuleList = false
    private var pendingCompletions: [@MainActor (WKContentRuleList?) -> Void] = []

    nonisolated static let blockedHostSubstrings: [String] = [
        "doubleclick.net",
        "googlesyndication.com",
        "googleadservices.com",
        "adservice.google.",
        "imasdk.googleapis.com",
        "adtrafficquality.google",
        "fundingchoicesmessages.google.com",
        "consent.youtube.com",
        "amazon-adsystem.com",
        "taboola.com",
        "outbrain.com",
        "criteo.com",
        "criteo.net",
        "adnxs.com",
        "pubmatic.com",
        "rubiconproject.com",
        "openx.net",
        "casalemedia.com",
        "mediavine.com",
        "adthrive.com",
        "raptive.com",
        "ezoic.net",
        "mgid.com",
        "revcontent.com",
        "zedo.com",
        "adroll.com",
        "scorecardresearch.com",
        "quantserve.com",
        "quantcast.com",
        "adsafeprotected.com",
        "moatads.com",
        "doubleverify.com",
        "media.net",
        "sharethrough.com",
        "triplelift.com",
        "33across.com",
        "spotxchange.com",
        "smaato.net",
        "yieldmo.com",
        "teads.tv",
        "bidswitch.net",
        "demdex.net",
        "krxd.net",
        "bluekai.com",
        "tapad.com",
        "adform.net",
        "smartadserver.com",
        "serving-sys.com",
        "buysellads.com",
        "carbonads.com",
        "popads.net",
        "popcash.net",
        "propellerads.com",
        "ads-twitter.com",
        "analytics.tiktok.com",
        "cookiebot.com",
        "onetrust.com",
        "cookielaw.org",
        "consensu.org",
        "trustarc.com",
        "bounceexchange.com",
        "wunderkind.co",
        "optinmonster.com",
        "connatix.com",
        "aniview.com",
        "primis.tech",
        "jwpltx.com",
        "addthis.com",
        "sharethis.com"
    ]

    private init() {
        ensureRuleList { _ in }
    }

    func ensureRuleList(completion: @escaping @MainActor (WKContentRuleList?) -> Void) {
        if let cached = cachedRuleList {
            completion(cached)
            return
        }
        pendingCompletions.append(completion)
        guard !isLoadingRuleList else { return }
        isLoadingRuleList = true

        guard let ruleStore = WKContentRuleListStore.default() else {
            flushPending(with: nil)
            return
        }
        ruleStore.lookUpContentRuleList(forIdentifier: Self.ruleIdentifier) { [weak self] existing, _ in
            guard let self else { return }
            if let existing {
                self.cachedRuleList = existing
                self.flushPending(with: existing)
                return
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                let compiled = try? await ruleStore.compileContentRuleList(
                    forIdentifier: Self.ruleIdentifier,
                    encodedContentRuleList: Self.contentBlockerRulesJSON()
                )
                self.cachedRuleList = compiled
                self.flushPending(with: compiled)
            }
        }
    }

    private func flushPending(with list: WKContentRuleList?) {
        isLoadingRuleList = false
        let callbacks = pendingCompletions
        pendingCompletions.removeAll()
        for cb in callbacks {
            cb(list)
        }
    }

    func installUserScripts(into controller: WKUserContentController) {
        let earlyScript = WKUserScript(
            source: Self.earlyAdBlockerJS,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        let domCleanupScript = WKUserScript(
            source: Self.domAdCleanupJS,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false
        )
        controller.addUserScript(earlyScript)
        controller.addUserScript(domCleanupScript)
    }

    nonisolated static func shouldBlockNavigation(url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        for blocked in blockedHostSubstrings where host.contains(blocked) {
            return true
        }
        let path = url.path.lowercased()
        if path.contains("/pagead/") || path.contains("/ptracking") || path.contains("/api/stats/ads") {
            return true
        }
        return false
    }

    private static func contentBlockerRulesJSON() -> String {
        let hostBlocks: [(String, String)] = [
            ("doubleclick", ".*://([^/]*\\.)?doubleclick\\.net/.*"),
            ("googlesyndication", ".*://([^/]*\\.)?googlesyndication\\.com/.*"),
            ("googleadservices", ".*://([^/]*\\.)?googleadservices\\.com/.*"),
            ("googletagmanager", ".*://([^/]*\\.)?googletagmanager\\.com/.*"),
            ("googleanalytics", ".*://([^/]*\\.)?google-analytics\\.com/.*"),
            ("adservicegoogle", ".*://([^/]*\\.)?adservice\\.google\\.[a-z.]+/.*"),
            ("amazonadsystem", ".*://([^/]*\\.)?amazon-adsystem\\.com/.*"),
            ("taboola", ".*://([^/]*\\.)?taboola\\.com/.*"),
            ("outbrain", ".*://([^/]*\\.)?outbrain\\.com/.*"),
            ("criteo", ".*://([^/]*\\.)?criteo\\.(com|net)/.*"),
            ("adnxs", ".*://([^/]*\\.)?adnxs\\.com/.*"),
            ("pubmatic", ".*://([^/]*\\.)?pubmatic\\.com/.*"),
            ("rubicon", ".*://([^/]*\\.)?rubiconproject\\.com/.*"),
            ("openx", ".*://([^/]*\\.)?openx\\.net/.*"),
            ("casalemedia", ".*://([^/]*\\.)?casalemedia\\.com/.*"),
            ("mediavine", ".*://([^/]*\\.)?mediavine\\.com/.*"),
            ("adthrive", ".*://([^/]*\\.)?(adthrive|raptive)\\.com/.*"),
            ("ezoic", ".*://([^/]*\\.)?ezoic\\.(com|net)/.*"),
            ("mgid", ".*://([^/]*\\.)?mgid\\.com/.*"),
            ("revcontent", ".*://([^/]*\\.)?revcontent\\.com/.*"),
            ("adroll", ".*://([^/]*\\.)?adroll\\.com/.*"),
            ("scorecard", ".*://([^/]*\\.)?scorecardresearch\\.com/.*"),
            ("quantserve", ".*://([^/]*\\.)?quantserve\\.com/.*"),
            ("chartbeat", ".*://([^/]*\\.)?chartbeat\\.(com|net)/.*"),
            ("ias", ".*://([^/]*\\.)?(adsafeprotected|moatads|doubleverify)\\.com/.*"),
            ("medianet", ".*://([^/]*\\.)?media\\.net/.*"),
            ("programmatic", ".*://([^/]*\\.)?(sharethrough|triplelift|33across|yieldmo|bidswitch|bluekai|demdex|krxd|rlcdn|tapad|adform|smartadserver|serving-sys|buysellads|carbonads|popads|popcash|propellerads)\\.(com|net|tv)/.*"),
            ("smaato", ".*://([^/]*\\.)?smaato\\.net/.*"),
            ("socialtrackers", ".*://([^/]*\\.)?(connect\\.facebook\\.net|analytics\\.tiktok\\.com|static\\.ads-twitter\\.com|snap\\.licdn\\.com)/.*"),
            ("ytads", ".*://([^/]*\\.)?youtube(-nocookie)?\\.com/(pagead|api/stats/ads|ptracking|get_midroll_info|youtubei/v1/log_event|youtubei/v1/att).*"),
            ("imasdk", ".*://([^/]*\\.)?(imasdk\\.googleapis\\.com|adtrafficquality\\.google|fundingchoicesmessages\\.google\\.com)/.*"),
            ("consent", ".*://([^/]*\\.)?(cookiebot\\.com|onetrust\\.com|cookielaw\\.org|consensu\\.org|trustarc\\.com|quantcast\\.com|consent\\.youtube\\.com)/.*"),
            ("overlaynags", ".*://([^/]*\\.)?(bounceexchange\\.com|wunderkind\\.co|optinmonster\\.com|sumo\\.com|connatix\\.com|aniview\\.com|primis\\.tech|jwpltx\\.com|addthis\\.com|sharethis\\.com)/.*"),
            ("adsubdomains", ".*://(ads|adserver|adservice|track|tracker|telemetry)\\.[^/]+/.*"),
            ("adpaths", ".*://[^/]+/(pagead|adsense|adserver|prebid|gpt/pubads|safeframe)/.*")
        ]

        var rules: [[String: Any]] = hostBlocks.map { _, regex in
            [
                "trigger": ["url-filter": regex],
                "action": ["type": "block"]
            ]
        }

        let cssSelector = [
            "ins.adsbygoogle",
            "[id^='google_ads_']",
            "[id*='google_ads_iframe']",
            "[class*='ad-slot']",
            "[class*='ad-banner']",
            "[class*='ad-container']",
            "[class*='advertisement']",
            "[class*='sponsored-']",
            "[data-ad-slot]",
            "[data-google-query-id]",
            ".taboola-widget",
            "#taboola-below-article-thumbnails",
            ".OUTBRAIN",
            ".ob-widget",
            "[id*='onetrust']",
            ".fc-consent-root",
            "[class*='cookie-banner']",
            "[class*='consent-banner']",
            "[class*='newsletter-popup']",
            "[class*='subscribe-modal']",
            ".ytp-ad-module",
            ".ytp-ad-overlay-container",
            ".ytp-ad-player-overlay",
            ".ytp-paid-content-overlay",
            "#player-ads",
            "ytd-ad-slot-renderer",
            "ytd-promoted-sparkles-web-renderer",
            "ytm-promoted-sparkles-web-renderer"
        ].joined(separator: ", ")

        rules.append([
            "trigger": ["url-filter": ".*"],
            "action": ["type": "css-display-none", "selector": cssSelector]
        ])

        guard let data = try? JSONSerialization.data(withJSONObject: rules, options: []),
              let json = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return json
    }

    private static let earlyAdBlockerJS = """
    (function() {
      try {
        window.open = function() { return null; };
      } catch(e) {}
      try {
        var styleId = 'veritas-adblock-style';
        var css = [
          'ins.adsbygoogle, [id^="google_ads_"], [id*="google_ads_iframe"],',
          '[data-ad-slot], [data-google-query-id], [data-testid*="ad-"],',
          '.adsbygoogle, .ad-banner, .ad-slot, .ad-wrapper, .ad-container,',
          '.advertisement, .sponsored-content, .promoted-link,',
          '.taboola-widget, [id^="taboola-"], .OUTBRAIN, .ob-widget,',
          '[class*="sticky-ad"], [class*="StickyAd"], [id*="sticky-ad"],',
          '[class*="floating-ad"], [class*="interstitial-ad"],',
          '[class*="cookie-banner"], [class*="consent-banner"], [class*="gdpr-"],',
          '[id*="onetrust"], .fc-consent-root, [class*="sp_message_container"],',
          '[class*="newsletter-modal"], [class*="subscribe-modal"],',
          '.ytp-ad-module, .ytp-ad-overlay-container, .ytp-ad-image-overlay,',
          '.ytp-ad-player-overlay, .ytp-paid-content-overlay, #player-ads, ytd-ad-slot-renderer,',
          'ytd-companion-slot-renderer, .ytd-banner-promo-renderer, ytm-promoted-sparkles-web-renderer',
          '{ display: none !important; visibility: hidden !important; height: 0 !important; min-height: 0 !important; pointer-events: none !important; }'
        ].join(' ');
        var inject = function() {
          if (document.getElementById(styleId)) return;
          var s = document.createElement('style');
          s.id = styleId;
          s.textContent = css;
          (document.head || document.documentElement).appendChild(s);
        };
        if (document.documentElement) { inject(); }
        else { document.addEventListener('DOMContentLoaded', inject, { once: true }); }
      } catch(e) {}
    })();
    """

    private static let domAdCleanupJS = """
    (function() {
      var wasYTAdActive = false;
      var savedMuteBeforeAd = false;
      function cleanYouTubeAds() {
        try {
          var player = document.querySelector('.html5-video-player');
          var isAd = player && (player.classList.contains('ad-showing') || player.classList.contains('ad-interrupting'));
          var v = player ? player.querySelector('video') : null;
          if (isAd && v) {
            if (!wasYTAdActive) {
              savedMuteBeforeAd = v.muted;
              wasYTAdActive = true;
            }
            v.muted = true;
            try { v.playbackRate = 16; } catch(e) {}
            if (isFinite(v.duration) && v.duration > 0 && v.currentTime < v.duration - 0.1) {
              v.currentTime = v.duration - 0.05;
            }
          } else if (wasYTAdActive && v) {
            wasYTAdActive = false;
            v.muted = savedMuteBeforeAd;
            try { v.playbackRate = 1; } catch(e) {}
          }
          var skipSelectors = [
            '.ytp-ad-skip-button',
            '.ytp-skip-ad-button',
            '.ytp-ad-skip-button-modern',
            '.ytp-ad-skip-button-slot button',
            '.ytp-ad-overlay-close-button',
            '.ytp-ad-feedback-dialog-confirm-button'
          ];
          skipSelectors.forEach(function(sel) {
            document.querySelectorAll(sel).forEach(function(btn) {
              try { btn.click(); } catch(e) {}
            });
          });
        } catch(e) {}
      }

      function cleanArticleOverlays() {
        try {
          var host = location.hostname || '';
          if (host.indexOf('youtube') !== -1) return;
          var badIframe = /doubleclick|googlesyndication|adnxs|taboola|outbrain|criteo|pubmatic|rubiconproject|openx|amazon-adsystem|mgid|revcontent|connatix|aniview|imasdk/i;
          document.querySelectorAll('iframe').forEach(function(frame) {
            var src = (frame.getAttribute('src') || '') + ' ' + (frame.id || '');
            if (badIframe.test(src)) {
              frame.remove();
            }
          });
          // Ensure transparent pages remain legible on dark canvas paper
          var htmlBg = getComputedStyle(document.documentElement).backgroundColor;
          var bodyBg = document.body ? getComputedStyle(document.body).backgroundColor : 'rgba(0, 0, 0, 0)';
          if ((htmlBg === 'rgba(0, 0, 0, 0)' || htmlBg === 'transparent') &&
              (bodyBg === 'rgba(0, 0, 0, 0)' || bodyBg === 'transparent')) {
            document.documentElement.style.backgroundColor = '#ffffff';
          }
          // Unlock vertical scrolling if any consent/newsletter/overlay script froze html or body
          if (getComputedStyle(document.documentElement).overflowY === 'hidden' ||
              (document.body && getComputedStyle(document.body).overflowY === 'hidden')) {
            document.documentElement.style.setProperty('overflow-y', 'auto', 'important');
            if (document.body) {
              document.body.style.setProperty('overflow-y', 'auto', 'important');
              if (getComputedStyle(document.body).position === 'fixed') {
                document.body.style.setProperty('position', 'static', 'important');
              }
            }
          }
        } catch(e) {}
      }

      function sweep() {
        cleanYouTubeAds();
        cleanArticleOverlays();
      }

      sweep();
      try {
        var obs = new MutationObserver(function() { sweep(); });
        obs.observe(document.documentElement || document.body, { childList: true, subtree: true });
      } catch(e) {}
      setInterval(cleanYouTubeAds, 250);
    })();
    """
}

private struct VeritasRawWebView: UIViewRepresentable {
    let url: URL
    let pageZoom: CGFloat
    let onWebViewReady: (WKWebView) -> Void
    let onYouTubeState: (Bool, Bool, Double, Double) -> Void

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        let controller = config.userContentController
        controller.add(WeakYTMessageHandler(target: context.coordinator), name: "ytState")
        VeritasAdBlockerManager.shared.installUserScripts(into: controller)

        let isYT = VeritasInlineWebView.youtubeVideoID(from: url) != nil
        let wv = WKWebView(frame: .zero, configuration: config)
        wv.isOpaque = !isYT
        wv.backgroundColor = isYT ? .clear : .white
        wv.scrollView.backgroundColor = isYT ? .clear : .white
        wv.scrollView.contentInsetAdjustmentBehavior = .never
        wv.scrollView.isScrollEnabled = !isYT
        wv.scrollView.bounces = !isYT
        wv.scrollView.alwaysBounceVertical = !isYT
        wv.scrollView.delaysContentTouches = false
        wv.scrollView.minimumZoomScale = 1.0
        wv.scrollView.maximumZoomScale = 1.0
        if !isYT {
            wv.pageZoom = max(0.35, min(3.0, pageZoom))
        }
        wv.navigationDelegate = context.coordinator
        wv.uiDelegate = context.coordinator
        DispatchQueue.main.async {
            onWebViewReady(wv)
        }
        let coordinator = context.coordinator
        coordinator.pendingURL = url
        VeritasAdBlockerManager.shared.ensureRuleList { [weak wv] ruleList in
            guard let wv else { return }
            if let ruleList {
                wv.configuration.userContentController.add(ruleList)
            }
            coordinator.ruleListReady = true
            let effectiveURL = coordinator.pendingURL ?? url
            if coordinator.lastLoaded != effectiveURL.absoluteString {
                loadTarget(effectiveURL, in: wv, coordinator: coordinator)
            }
        }
        return wv
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        let isYT = VeritasInlineWebView.youtubeVideoID(from: url) != nil
        if !isYT {
            let clamped = max(0.35, min(3.0, pageZoom))
            if abs(uiView.pageZoom - clamped) > 0.01 {
                uiView.pageZoom = clamped
            }
        }
        context.coordinator.pendingURL = url
        guard context.coordinator.ruleListReady else { return }
        let sig = url.absoluteString
        if context.coordinator.lastLoaded != sig {
            loadTarget(url, in: uiView, coordinator: context.coordinator)
        }
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.lastLoaded = ""
        coordinator.pendingURL = nil
        uiView.navigationDelegate = nil
        uiView.uiDelegate = nil
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "ytState")
        uiView.evaluateJavaScript("if(window.veritasYTStopAll){window.veritasYTStopAll();}", completionHandler: nil)
        uiView.stopLoading()
        uiView.loadHTMLString("", baseURL: nil)
    }

    private func loadTarget(_ targetURL: URL, in wv: WKWebView, coordinator: Coordinator) {
        coordinator.lastLoaded = targetURL.absoluteString
        if let vid = VeritasInlineWebView.youtubeVideoID(from: targetURL) {
            // Wrap YouTube iframe in HTTPS baseURL with strict-origin referrer + JS API hooks to eliminate Error 153 and allow custom auto-hiding media controls
            let html = """
            <!doctype html>
            <html>
            <head>
            <meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no">
            <meta name="referrer" content="strict-origin-when-cross-origin">
            <style>html,body{margin:0;padding:0;width:100%;height:100%;background:#000;overflow:hidden;}iframe{width:100%;height:100%;border:0;}</style>
            </head>
            <body>
            <iframe id="ytplayer" src="https://www.youtube.com/embed/\(vid)?enablejsapi=1&playsinline=1&rel=0&modestbranding=1&controls=0&iv_load_policy=3&cc_load_policy=0&cc_lang_pref=en&origin=https://veritasnotes.app" referrerpolicy="strict-origin-when-cross-origin" allow="accelerometer; autoplay; clipboard-write; encrypted-media; gyroscope; picture-in-picture; fullscreen" allowfullscreen></iframe>
            <script src="https://www.youtube.com/iframe_api"></script>
            <script>
            var ytPlayer = null;
            var ytPollTimer = null;
            window.onYouTubeIframeAPIReady = function() {
              try {
                ytPlayer = new YT.Player('ytplayer', {
                  events: {
                    onStateChange: function() { postState(); },
                    onReady: function() { postState(); }
                  }
                });
              } catch(e) {}
            };
            function postState() {
              if (!window.webkit || !window.webkit.messageHandlers || !window.webkit.messageHandlers.ytState) return;
              var playing = false, muted = false, ct = 0, dur = 0;
              try {
                if (ytPlayer && typeof ytPlayer.getPlayerState === 'function') {
                  playing = (ytPlayer.getPlayerState() === 1);
                  muted = ytPlayer.isMuted ? ytPlayer.isMuted() : false;
                  ct = ytPlayer.getCurrentTime ? ytPlayer.getCurrentTime() : 0;
                  dur = ytPlayer.getDuration ? ytPlayer.getDuration() : 0;
                }
              } catch(e) {}
              window.webkit.messageHandlers.ytState.postMessage({playing: playing, muted: muted, time: ct, duration: dur});
            }
            ytPollTimer = setInterval(postState, 500);
            window.veritasYTCommand = function(fn, args) {
              try {
                if (ytPlayer && typeof ytPlayer[fn] === 'function') {
                  ytPlayer[fn].apply(ytPlayer, args || []);
                }
              } catch(e) {}
              try {
                var iframe = document.getElementById('ytplayer');
                if (iframe && iframe.contentWindow) {
                  iframe.contentWindow.postMessage(JSON.stringify({event:'command', func:fn, args:args||[]}), '*');
                }
              } catch(e) {}
            };
            window.veritasYTSetCaptions = function(on) {
              try {
                if (ytPlayer) {
                  if (on) {
                    if (typeof ytPlayer.loadModule === 'function') { ytPlayer.loadModule('captions'); ytPlayer.loadModule('cc'); }
                    setTimeout(function() {
                      try {
                        var list = (ytPlayer.getOption && ytPlayer.getOption('captions', 'tracklist')) || [];
                        if (list && list.length > 0) {
                          ytPlayer.setOption('captions', 'track', list[0]);
                        } else if (typeof ytPlayer.setOption === 'function') {
                          ytPlayer.setOption('captions', 'track', {languageCode: 'en'});
                        }
                      } catch(e) {}
                    }, 180);
                  } else {
                    if (typeof ytPlayer.setOption === 'function') { ytPlayer.setOption('captions', 'track', {}); }
                    if (typeof ytPlayer.unloadModule === 'function') { ytPlayer.unloadModule('captions'); ytPlayer.unloadModule('cc'); }
                  }
                }
              } catch(e) {}
            };
            window.veritasYTStopAll = function() {
              try { if (ytPollTimer) { clearInterval(ytPollTimer); ytPollTimer = null; } } catch(e) {}
              try { if (ytPlayer && ytPlayer.stopVideo) ytPlayer.stopVideo(); } catch(e) {}
              try { if (ytPlayer && ytPlayer.destroy) ytPlayer.destroy(); } catch(e) {}
              try {
                document.querySelectorAll('video,audio').forEach(function(m) {
                  try { m.pause(); m.muted = true; m.src = ''; } catch(e) {}
                });
                var iframe = document.getElementById('ytplayer');
                if (iframe) { iframe.src = 'about:blank'; }
              } catch(e) {}
              ytPlayer = null;
            };
            </script>
            </body>
            </html>
            """
            wv.loadHTMLString(html, baseURL: URL(string: "https://veritasnotes.app"))
            return
        }
        var req = URLRequest(url: VeritasInlineWebView.normalizedEmbedURL(targetURL))
        req.setValue("https://veritasnotes.app/", forHTTPHeaderField: "Referer")
        wv.load(req)
    }

    func makeCoordinator() -> Coordinator { Coordinator(onYouTubeState: onYouTubeState) }

    private final class WeakYTMessageHandler: NSObject, WKScriptMessageHandler {
        weak var target: Coordinator?
        init(target: Coordinator) { self.target = target }
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            target?.userContentController(userContentController, didReceive: message)
        }
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
        var lastLoaded: String = ""
        var pendingURL: URL?
        var ruleListReady = false
        let onYouTubeState: (Bool, Bool, Double, Double) -> Void

        init(onYouTubeState: @escaping (Bool, Bool, Double, Double) -> Void) {
            self.onYouTubeState = onYouTubeState
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            if let navURL = navigationAction.request.url,
               VeritasAdBlockerManager.shouldBlockNavigation(url: navURL) {
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            // Suppress popup ad windows; only allow explicit main-frame non-ad links
            if navigationAction.targetFrame == nil,
               let navURL = navigationAction.request.url,
               navigationAction.navigationType == .linkActivated,
               !VeritasAdBlockerManager.shouldBlockNavigation(url: navURL) {
                webView.load(navigationAction.request)
            }
            return nil
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "ytState", let dict = message.body as? [String: Any] else { return }
            let playing = (dict["playing"] as? Bool) ?? false
            let muted = (dict["muted"] as? Bool) ?? false
            let t = (dict["time"] as? Double) ?? 0
            let dur = (dict["duration"] as? Double) ?? 0
            DispatchQueue.main.async {
                self.onYouTubeState(playing, muted, t, dur)
            }
        }
    }
}

public struct VeritasInlineVideoView: View {
    public let videoURL: URL
    public let embedID: UUID?
    public let onRequestFullscreen: (() -> Void)?

    @State private var player: AVPlayer
    @State private var isPlaying = false
    @State private var isMuted = false
    @State private var playbackSpeed: Double = 1.0
    @State private var captionsEnabled = false
    @State private var currentTime: Double = 0
    @State private var duration: Double = 0
    @State private var isScrubbing = false
    @State private var showControls = true
    @State private var hideWorkItem: DispatchWorkItem?
    @State private var timeObserver: Any?

    public init(videoURL: URL, embedID: UUID? = nil, onRequestFullscreen: (() -> Void)? = nil) {
        self.videoURL = videoURL
        self.embedID = embedID
        self.onRequestFullscreen = onRequestFullscreen
        self._player = State(initialValue: AVPlayer(url: videoURL))
    }

    public var body: some View {
        ZStack {
            AVPlayerLayerSurfaceView(player: player)
                .background(Color.black)

            // Tap video surface to toggle controls on/off
            Color.black.opacity(0.001)
                .contentShape(Rectangle())
                .onTapGesture {
                    toggleControls()
                }

            if showControls {
                VStack(spacing: 0) {
                    Spacer()

                    Button {
                        togglePlayPause()
                    } label: {
                        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(Color.black.opacity(0.55), in: Circle())
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    VStack(spacing: 4) {
                        HStack(spacing: 6) {
                            Text(VeritasInlineWebView.formatTime(currentTime))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.white.opacity(0.92))
                            Slider(
                                value: Binding(
                                    get: { min(currentTime, max(duration, 1)) },
                                    set: { newSec in
                                        isScrubbing = true
                                        currentTime = newSec
                                        player.seek(to: CMTime(seconds: newSec, preferredTimescale: 600)) { _ in
                                            isScrubbing = false
                                        }
                                        resetAutoHide()
                                    }
                                ),
                                in: 0...max(duration, 1)
                            )
                            .tint(.white)
                            Text(VeritasInlineWebView.formatTime(duration))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.white.opacity(0.75))
                        }

                        HStack(spacing: 6) {
                            Button {
                                seekBy(-10)
                            } label: {
                                Image(systemName: "gobackward.10")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 26, height: 28)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button {
                                togglePlayPause()
                            } label: {
                                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 28, height: 28)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button {
                                seekBy(10)
                            } label: {
                                Image(systemName: "goforward.10")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 26, height: 28)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Spacer(minLength: 2)

                            Menu {
                                ForEach(VeritasMediaControlHelpers.speedRates, id: \.self) { rate in
                                    Button {
                                        playbackSpeed = rate
                                        if isPlaying {
                                            player.rate = Float(rate)
                                        }
                                        resetAutoHide()
                                    } label: {
                                        if abs(playbackSpeed - rate) < 0.01 {
                                            Label(VeritasMediaControlHelpers.formatSpeed(rate), systemImage: "checkmark")
                                        } else {
                                            Text(VeritasMediaControlHelpers.formatSpeed(rate))
                                        }
                                    }
                                }
                            } label: {
                                Text(VeritasMediaControlHelpers.formatSpeed(playbackSpeed))
                                    .font(.system(size: 11, weight: .bold).monospacedDigit())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3)
                                    .background(Color.white.opacity(0.18), in: Capsule())
                                    .frame(minWidth: 32, minHeight: 28)
                                    .contentShape(Rectangle())
                            }

                            Button {
                                captionsEnabled.toggle()
                                applyCaptions(enabled: captionsEnabled)
                                resetAutoHide()
                            } label: {
                                Image(systemName: captionsEnabled ? "captions.bubble.fill" : "captions.bubble")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(captionsEnabled ? Color.yellow : Color.white)
                                    .frame(width: 26, height: 28)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button {
                                isMuted.toggle()
                                player.isMuted = isMuted
                                resetAutoHide()
                            } label: {
                                Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 26, height: 28)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if let onRequestFullscreen {
                                Button {
                                    onRequestFullscreen()
                                } label: {
                                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .frame(width: 26, height: 28)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        LinearGradient(
                            colors: [Color.black.opacity(0.05), Color.black.opacity(0.80)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                }
                .transition(.opacity)
            }
        }
        .onAppear {
            attachTimeObserver()
        }
        .onReceive(NotificationCenter.default.publisher(for: .veritasStopMediaEmbed)) { note in
            if VeritasMediaControlHelpers.shouldStop(notificationObject: note.object, embedID: embedID) {
                stopAndCleanupPlayer()
            }
        }
        .onDisappear {
            stopAndCleanupPlayer()
        }
    }

    private func stopAndCleanupPlayer() {
        hideWorkItem?.cancel()
        hideWorkItem = nil
        if let obs = timeObserver {
            player.removeTimeObserver(obs)
            timeObserver = nil
        }
        player.pause()
        player.replaceCurrentItem(with: nil)
        isPlaying = false
    }

    private func applyCaptions(enabled: Bool) {
        guard let item = player.currentItem else { return }
        Task { @MainActor in
            guard let group = try? await item.asset.loadMediaSelectionGroup(for: .legible) else { return }
            if enabled {
                let preferred = group.options.first(where: { opt in
                    opt.locale?.language.languageCode?.identifier == Locale.current.language.languageCode?.identifier
                }) ?? group.options.first
                item.select(preferred, in: group)
            } else {
                item.select(nil, in: group)
            }
        }
    }

    private func togglePlayPause() {
        if isPlaying {
            player.pause()
            isPlaying = false
            hideWorkItem?.cancel()
            showControls = true
        } else {
            if duration > 0 && currentTime >= duration - 0.15 {
                player.seek(to: .zero)
                currentTime = 0
            }
            player.play()
            if abs(playbackSpeed - 1.0) > 0.01 {
                player.rate = Float(playbackSpeed)
            }
            isPlaying = true
            scheduleAutoHide()
        }
    }

    private func seekBy(_ delta: Double) {
        let target = max(0, min(max(duration, currentTime + delta), currentTime + delta))
        currentTime = target
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600))
        resetAutoHide()
    }

    private func toggleControls() {
        withAnimation(.easeInOut(duration: 0.20)) {
            showControls.toggle()
        }
        if showControls && isPlaying {
            scheduleAutoHide()
        } else if !showControls {
            hideWorkItem?.cancel()
        }
    }

    private func resetAutoHide() {
        if !showControls {
            withAnimation(.easeInOut(duration: 0.18)) { showControls = true }
        }
        if isPlaying {
            scheduleAutoHide()
        }
    }

    private func scheduleAutoHide() {
        hideWorkItem?.cancel()
        let item = DispatchWorkItem {
            guard isPlaying else { return }
            withAnimation(.easeInOut(duration: 0.25)) {
                showControls = false
            }
        }
        hideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: item)
    }

    private func attachTimeObserver() {
        guard timeObserver == nil else { return }
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { t in
            if !isScrubbing {
                currentTime = max(0, t.seconds.isFinite ? t.seconds : 0)
            }
            if let itemDur = player.currentItem?.duration.seconds, itemDur.isFinite, itemDur > 0 {
                duration = itemDur
                if itemDur > 0 && currentTime >= itemDur - 0.1 && player.timeControlStatus == .paused {
                    isPlaying = false
                    showControls = true
                }
            }
        }
    }
}

private struct AVPlayerLayerSurfaceView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerLayerHostView {
        let v = PlayerLayerHostView()
        v.playerLayer.player = player
        v.playerLayer.videoGravity = .resizeAspect
        return v
    }

    func updateUIView(_ uiView: PlayerLayerHostView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
    }

    final class PlayerLayerHostView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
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
            VeritasInlineWebView(url: url, enableInlineVideoControls: true)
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
            VeritasInlineVideoView(videoURL: videoURL)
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
