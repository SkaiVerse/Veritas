import Foundation
import AVFoundation
import Speech
import Combine
import DocumentModel

/// Handles offline lecture recording, timestamped ink-sync playback, and optional offline speech transcription.
@MainActor
public final class AudioSyncManager: NSObject, ObservableObject, AVAudioRecorderDelegate, AVAudioPlayerDelegate {
    @Published public private(set) var isRecording = false
    @Published public private(set) var isPlaying = false
    @Published public private(set) var currentTimeSeconds: Double = 0
    @Published public private(set) var durationSeconds: Double = 0
    @Published public private(set) var recordingMeterLevel: Float = 0
    @Published public private(set) var activeTrackURL: URL?
    @Published public var playbackRate: Float = 1.0
    @Published public private(set) var isTranscribing = false
    @Published public private(set) var lastError: String?

    private var recorder: AVAudioRecorder?
    private var player: AVAudioPlayer?
    private var activeRecordingURL: URL?
    private var meterTimer: Timer?

    public override init() {
        super.init()
    }

    public var activeSyncTimestamp: Double? {
        if isRecording {
            return recorder?.currentTime
        }
        return nil
    }

    public func toggleRecording(in assetDirectory: URL) -> VeritasAudioTrack? {
        if isRecording {
            return stopRecording()
        } else {
            startRecording(in: assetDirectory)
            return nil
        }
    }

    public func startRecording(in assetDirectory: URL) {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
            try session.setActive(true)

            try FileManager.default.createDirectory(at: assetDirectory, withIntermediateDirectories: true)
            let filename = "Recording_\(Int(Date().timeIntervalSince1970)).m4a"
            let url = assetDirectory.appendingPathComponent(filename)

            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                AVSampleRateKey: 44100.0,
                AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
            ]
            recorder = try AVAudioRecorder(url: url, settings: settings)
            recorder?.delegate = self
            recorder?.isMeteringEnabled = true
            recorder?.record()

            activeRecordingURL = url
            currentTimeSeconds = 0
            durationSeconds = 0
            recordingMeterLevel = 0
            isRecording = true
            startTimer()
        } catch {
            lastError = error.localizedDescription
            AppLogManager.shared.log(.error, category: "AUDIO", "Recording failed: \(error.localizedDescription)")
        }
    }

    @discardableResult
    public func stopRecording() -> VeritasAudioTrack? {
        guard let recorder, let url = activeRecordingURL else { return nil }
        let dur = recorder.currentTime
        recorder.stop()
        self.recorder = nil
        isRecording = false
        recordingMeterLevel = 0
        stopTimer()

        return VeritasAudioTrack(
            filename: url.lastPathComponent,
            durationSeconds: dur,
            recordedAt: Date()
        )
    }

    public func playOrPause(url: URL, seekTo: Double? = nil) {
        if let player, player.url == url {
            player.enableRate = true
            player.rate = playbackRate
            if let seekTo {
                player.currentTime = max(0, min(seekTo, player.duration))
                currentTimeSeconds = player.currentTime
                if !player.isPlaying {
                    player.play()
                    isPlaying = true
                    startTimer()
                }
                return
            }
            if player.isPlaying {
                player.pause()
                isPlaying = false
                stopTimer()
            } else {
                player.play()
                isPlaying = true
                startTimer()
            }
            return
        }

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)

            let newPlayer = try AVAudioPlayer(contentsOf: url)
            newPlayer.delegate = self
            newPlayer.enableRate = true
            newPlayer.prepareToPlay()
            newPlayer.rate = playbackRate
            if let seekTo {
                newPlayer.currentTime = max(0, min(seekTo, newPlayer.duration))
            }
            newPlayer.play()
            self.player = newPlayer
            self.activeTrackURL = url
            self.durationSeconds = newPlayer.duration
            self.currentTimeSeconds = newPlayer.currentTime
            self.isPlaying = true
            startTimer()
        } catch {
            lastError = error.localizedDescription
            AppLogManager.shared.log(.error, category: "AUDIO", "Playback failed for \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    public func seek(to seconds: Double) {
        guard let player else { return }
        player.currentTime = max(0, min(seconds, player.duration))
        currentTimeSeconds = player.currentTime
    }

    public func skip(by deltaSeconds: Double) {
        guard let player else { return }
        seek(to: player.currentTime + deltaSeconds)
    }

    public func setPlaybackRate(_ rate: Float) {
        let clamped = min(max(rate, 0.5), 2.5)
        playbackRate = clamped
        if let player {
            player.enableRate = true
            player.rate = clamped
        }
    }

    public func cyclePlaybackRate() {
        let presets: [Float] = [1.0, 1.25, 1.5, 2.0, 0.5]
        if let idx = presets.firstIndex(where: { abs($0 - playbackRate) < 0.05 }) {
            setPlaybackRate(presets[(idx + 1) % presets.count])
        } else {
            setPlaybackRate(1.0)
        }
    }

    public func stopPlayback() {
        player?.stop()
        player = nil
        activeTrackURL = nil
        isPlaying = false
        currentTimeSeconds = 0
        stopTimer()
    }

    public func transcribeOnDevice(url: URL, localeIdentifier: String = "en-US") async -> [AudioTranscriptSegment] {
        lastError = nil
        guard FileManager.default.fileExists(atPath: url.path) else {
            lastError = "Audio recording file was not found."
            AppLogManager.shared.log(.error, category: "AUDIO", "Transcription skipped: missing file \(url.lastPathComponent)")
            return []
        }

        let authStatus = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
        guard authStatus == .authorized else {
            lastError = "Speech Recognition permission denied. Enable it in iPad Settings -> Veritas -> Speech Recognition."
            AppLogManager.shared.log(.warning, category: "AUDIO", "Speech authorization status: \(authStatus.rawValue)")
            return []
        }

        let normalized = localeIdentifier.replacingOccurrences(of: "_", with: "-")
        var candidates: [String]
        if normalized.lowercased() == "hi-latn" || normalized.lowercased() == "hinglish" {
            // Hinglish mixes conversational Hindi and English; English (India) handles Hinglish best on Apple Speech, with Hindi fallback
            candidates = ["en-IN", "hi-IN", "en-US", Locale.current.identifier.replacingOccurrences(of: "_", with: "-")]
        } else if normalized.lowercased().hasPrefix("hi") {
            candidates = ["hi-IN", "en-IN", "en-US"]
        } else {
            candidates = [normalized, "en-IN", "en-US", Locale.current.identifier.replacingOccurrences(of: "_", with: "-")]
        }
        var uniqueCandidates: [String] = []
        for c in candidates where !c.isEmpty && !uniqueCandidates.contains(c) {
            uniqueCandidates.append(c)
        }
        candidates = uniqueCandidates

        var chosenRecognizer: SFSpeechRecognizer?
        for locID in candidates {
            if let r = SFSpeechRecognizer(locale: Locale(identifier: locID)), r.supportsOnDeviceRecognition, r.isAvailable {
                chosenRecognizer = r
                break
            }
        }
        if chosenRecognizer == nil {
            for locID in candidates {
                if let r = SFSpeechRecognizer(locale: Locale(identifier: locID)), r.isAvailable {
                    chosenRecognizer = r
                    break
                }
            }
        }
        if chosenRecognizer == nil {
            for locID in candidates {
                if let r = SFSpeechRecognizer(locale: Locale(identifier: locID)) {
                    chosenRecognizer = r
                    break
                }
            }
        }

        guard let recognizer = chosenRecognizer else {
            lastError = "Speech recognizer unavailable for \(normalized). Download a Dictation language in iPad Settings -> General -> Keyboard -> Dictation Languages."
            AppLogManager.shared.log(.error, category: "AUDIO", "No available SFSpeechRecognizer for candidates: \(candidates)")
            return []
        }

        isTranscribing = true
        defer { isTranscribing = false }

        let asset = AVURLAsset(url: url)
        let durationSeconds = (try? await asset.load(.duration).seconds) ?? ((try? AVAudioPlayer(contentsOf: url))?.duration ?? 0)
        AppLogManager.shared.log(.info, category: "AUDIO", "Transcribing \(url.lastPathComponent) (\(Int(durationSeconds))s) via \(recognizer.locale.identifier) (onDeviceSupported=\(recognizer.supportsOnDeviceRecognition))")

        let chunkDurationSeconds: Double = 42.0
        var allSegments: [AudioTranscriptSegment] = []
        var lastChunkError: String? = nil

        if durationSeconds > chunkDurationSeconds + 3.0 {
            var startSec = 0.0
            var chunkIndex = 0
            while startSec < durationSeconds - 0.3 {
                let sliceDur = min(chunkDurationSeconds, durationSeconds - startSec)
                let chunkURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("veritas_chunk_\(UUID().uuidString)_\(chunkIndex).m4a")
                defer { try? FileManager.default.removeItem(at: chunkURL) }

                let exported = await Self.exportAudioClip(
                    sourceURL: url,
                    startSeconds: startSec,
                    durationSeconds: sliceDur,
                    destinationURL: chunkURL
                )
                let targetURL = exported ? chunkURL : url
                let chunkOffset = exported ? startSec : 0.0
                let chunkOutcome = await recognizeSingleAudioFile(recognizer: recognizer, fileURL: targetURL, timeOffsetSeconds: chunkOffset)
                allSegments.append(contentsOf: chunkOutcome.segments)
                if let err = chunkOutcome.errorMessage, chunkOutcome.segments.isEmpty {
                    lastChunkError = err
                }
                if !exported {
                    // Fallback whole file already attempted
                    break
                }
                startSec += chunkDurationSeconds
                chunkIndex += 1
            }
        } else {
            let single = await recognizeSingleAudioFile(recognizer: recognizer, fileURL: url, timeOffsetSeconds: 0)
            allSegments = single.segments
            lastChunkError = single.errorMessage
        }

        if allSegments.isEmpty {
            let msg = lastChunkError ?? "No speech detected in audio recording."
            lastError = msg
            AppLogManager.shared.log(.warning, category: "AUDIO", msg)
        } else {
            lastError = nil
            AppLogManager.shared.log(.info, category: "AUDIO", "Transcribed \(allSegments.count) segments across \(Int(durationSeconds))s audio")
        }
        return allSegments
    }

    private final class RecognitionPassState: @unchecked Sendable {
        private let lock = NSLock()
        private var didResume = false
        private var latestSegments: [AudioTranscriptSegment] = []
        private var task: SFSpeechRecognitionTask?
        private let continuation: CheckedContinuation<(segments: [AudioTranscriptSegment], errorMessage: String?), Never>

        init(continuation: CheckedContinuation<(segments: [AudioTranscriptSegment], errorMessage: String?), Never>) {
            self.continuation = continuation
        }

        func setTask(_ task: SFSpeechRecognitionTask?) {
            lock.lock()
            let finished = didResume
            if !finished {
                self.task = task
            }
            lock.unlock()
            if finished {
                task?.cancel()
            }
        }

        func recordSegments(_ segments: [AudioTranscriptSegment]) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !didResume else { return false }
            latestSegments = segments
            return true
        }

        func finishIfNeeded(emptyErrorMessage: String?) {
            lock.lock()
            guard !didResume else {
                lock.unlock()
                return
            }
            didResume = true
            let segs = latestSegments
            task = nil
            lock.unlock()
            continuation.resume(returning: (segs, segs.isEmpty ? emptyErrorMessage : nil))
        }

        func timeout() {
            lock.lock()
            guard !didResume else {
                lock.unlock()
                return
            }
            didResume = true
            let segs = latestSegments
            let activeTask = task
            task = nil
            lock.unlock()
            activeTask?.cancel()
            continuation.resume(returning: (segs, segs.isEmpty ? "Transcription timed out on audio chunk." : nil))
        }
    }

    private final class UnsafeSendableBox<T>: @unchecked Sendable {
        let value: T
        init(_ value: T) { self.value = value }
    }

    nonisolated private static func exportAudioClip(
        sourceURL: URL,
        startSeconds: Double,
        durationSeconds: Double,
        destinationURL: URL
    ) async -> Bool {
        let asset = AVURLAsset(url: sourceURL)
        guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            return false
        }
        let start = CMTime(seconds: startSeconds, preferredTimescale: 600)
        let dur = CMTime(seconds: durationSeconds, preferredTimescale: 600)
        exporter.timeRange = CMTimeRange(start: start, duration: dur)

        if #available(iOS 18.0, *) {
            do {
                try await exporter.export(to: destinationURL, as: .m4a)
                return FileManager.default.fileExists(atPath: destinationURL.path)
            } catch {
                return false
            }
        } else {
            exporter.outputURL = destinationURL
            exporter.outputFileType = .m4a
            let exporterBox = UnsafeSendableBox(exporter)
            let completed = await withCheckedContinuation { continuation in
                exporterBox.value.exportAsynchronously {
                    continuation.resume(returning: exporterBox.value.status == .completed)
                }
            }
            return completed && FileManager.default.fileExists(atPath: destinationURL.path)
        }
    }

    private func recognizeSingleAudioFile(
        recognizer: SFSpeechRecognizer,
        fileURL: URL,
        timeOffsetSeconds: Double
    ) async -> (segments: [AudioTranscriptSegment], errorMessage: String?) {
        if recognizer.supportsOnDeviceRecognition {
            let offlineResult = await runRecognitionPass(
                recognizer: recognizer,
                fileURL: fileURL,
                timeOffsetSeconds: timeOffsetSeconds,
                requireOnDevice: true
            )
            if !offlineResult.segments.isEmpty {
                return offlineResult
            }
        }
        return await runRecognitionPass(
            recognizer: recognizer,
            fileURL: fileURL,
            timeOffsetSeconds: timeOffsetSeconds,
            requireOnDevice: false
        )
    }

    private func runRecognitionPass(
        recognizer: SFSpeechRecognizer,
        fileURL: URL,
        timeOffsetSeconds: Double,
        requireOnDevice: Bool
    ) async -> (segments: [AudioTranscriptSegment], errorMessage: String?) {
        let req = SFSpeechURLRecognitionRequest(url: fileURL)
        req.requiresOnDeviceRecognition = requireOnDevice
        req.shouldReportPartialResults = true
        req.taskHint = .dictation

        return await withCheckedContinuation { continuation in
            let state = RecognitionPassState(continuation: continuation)

            DispatchQueue.main.asyncAfter(deadline: .now() + 45.0) {
                state.timeout()
            }

            let createdTask = recognizer.recognitionTask(with: req) { result, error in
                if let result {
                    let mapped = result.bestTranscription.segments.map { seg in
                        AudioTranscriptSegment(
                            startSeconds: timeOffsetSeconds + seg.timestamp,
                            endSeconds: timeOffsetSeconds + seg.timestamp + seg.duration,
                            text: seg.substring
                        )
                    }
                    guard state.recordSegments(mapped) else { return }
                    if result.isFinal {
                        state.finishIfNeeded(emptyErrorMessage: "No speech detected in segment.")
                        return
                    }
                }
                if let error {
                    state.finishIfNeeded(emptyErrorMessage: "Transcription failed: \(error.localizedDescription)")
                }
            }
            state.setTask(createdTask)
        }
    }

    private func startTimer() {
        stopTimer()
        meterTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.isRecording, let r = self.recorder {
                    self.currentTimeSeconds = r.currentTime
                    self.durationSeconds = r.currentTime
                    r.updateMeters()
                    let db = r.averagePower(forChannel: 0)
                    self.recordingMeterLevel = max(0, min(1, (db + 55.0) / 55.0))
                } else if self.isPlaying, let p = self.player {
                    self.currentTimeSeconds = p.currentTime
                    self.durationSeconds = p.duration
                }
            }
        }
    }

    private func stopTimer() {
        meterTimer?.invalidate()
        meterTimer = nil
    }

    nonisolated public func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            self?.isPlaying = false
            self?.stopTimer()
        }
    }
}
