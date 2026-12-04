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
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeIdentifier)),
              recognizer.supportsOnDeviceRecognition else {
            return []
        }

        let authStatus = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
        guard authStatus == .authorized else { return [] }

        isTranscribing = true
        defer { isTranscribing = false }

        let req = SFSpeechURLRecognitionRequest(url: url)
        req.requiresOnDeviceRecognition = true
        req.shouldReportPartialResults = false

        return await withCheckedContinuation { continuation in
            var didResume = false
            recognizer.recognitionTask(with: req) { result, error in
                if didResume { return }
                if error != nil {
                    didResume = true
                    continuation.resume(returning: [])
                    return
                }
                if let result, result.isFinal {
                    didResume = true
                    let segs = result.bestTranscription.segments.map { seg in
                        AudioTranscriptSegment(
                            startSeconds: seg.timestamp,
                            endSeconds: seg.timestamp + seg.duration,
                            text: seg.substring
                        )
                    }
                    continuation.resume(returning: segs)
                }
            }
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
