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
        var durationSeconds = (try? await asset.load(.duration).seconds) ?? 0
        if !durationSeconds.isFinite || durationSeconds <= 0.05 {
            if let file = try? AVAudioFile(forReading: url), file.processingFormat.sampleRate > 0 {
                durationSeconds = Double(file.length) / file.processingFormat.sampleRate
            } else {
                durationSeconds = (try? AVAudioPlayer(contentsOf: url))?.duration ?? 0
            }
        }
        AppLogManager.shared.log(.info, category: "AUDIO", "Transcribing \(url.lastPathComponent) (\(Int(durationSeconds))s) via \(recognizer.locale.identifier) (onDeviceSupported=\(recognizer.supportsOnDeviceRecognition))")

        let chunkDurationSeconds: Double = 15.0
        let chunkOverlapSeconds: Double = 0.5
        let chunkStepSeconds = max(5.0, chunkDurationSeconds - chunkOverlapSeconds)
        var rawWordSegments: [AudioTranscriptSegment] = []
        var lastChunkError: String? = nil

        if durationSeconds > chunkDurationSeconds + 1.5 {
            var startSec = 0.0
            var chunkIndex = 0
            var anySliceExported = false
            while startSec < durationSeconds - 0.15 {
                let sliceDur = min(chunkDurationSeconds, durationSeconds - startSec)
                if sliceDur < 0.15 { break }
                let pcmURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("veritas_chunk_\(UUID().uuidString)_\(chunkIndex).caf")
                let m4aURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("veritas_chunk_\(UUID().uuidString)_\(chunkIndex).m4a")
                defer {
                    try? FileManager.default.removeItem(at: pcmURL)
                    try? FileManager.default.removeItem(at: m4aURL)
                }

                var sliceURL: URL? = nil
                if Self.exportPCMAudioSlice(
                    sourceURL: url,
                    startSeconds: startSec,
                    durationSeconds: sliceDur,
                    destinationURL: pcmURL
                ) {
                    sliceURL = pcmURL
                } else if await Self.exportAudioClip(
                    sourceURL: url,
                    startSeconds: startSec,
                    durationSeconds: sliceDur,
                    destinationURL: m4aURL
                ) {
                    sliceURL = m4aURL
                }

                if let readyURL = sliceURL {
                    anySliceExported = true
                    let chunkOutcome = await recognizeSingleAudioFile(
                        recognizer: recognizer,
                        fileURL: readyURL,
                        timeOffsetSeconds: startSec
                    )
                    if !chunkOutcome.segments.isEmpty {
                        Self.mergeChunkSegments(chunkOutcome.segments, into: &rawWordSegments)
                    } else if let err = chunkOutcome.errorMessage {
                        lastChunkError = err
                    }
                    AppLogManager.shared.log(.debug, category: "AUDIO", "Chunk \(chunkIndex) [\(Int(startSec))s..\(Int(startSec + sliceDur))s] -> \(chunkOutcome.segments.count) words")
                } else {
                    AppLogManager.shared.log(.warning, category: "AUDIO", "Failed exporting audio slice \(chunkIndex) [\(Int(startSec))s..\(Int(startSec + sliceDur))s]")
                }

                startSec += chunkStepSeconds
                chunkIndex += 1
            }

            if !anySliceExported {
                let wholeOutcome = await recognizeSingleAudioFile(recognizer: recognizer, fileURL: url, timeOffsetSeconds: 0)
                rawWordSegments = wholeOutcome.segments
                lastChunkError = wholeOutcome.errorMessage
            }
        } else {
            let single = await recognizeSingleAudioFile(recognizer: recognizer, fileURL: url, timeOffsetSeconds: 0)
            rawWordSegments = single.segments
            lastChunkError = single.errorMessage
        }

        let allSegments = Self.groupTranscriptSegments(rawWordSegments)
        if allSegments.isEmpty {
            let msg = lastChunkError ?? "No speech detected in audio recording."
            lastError = msg
            AppLogManager.shared.log(.warning, category: "AUDIO", msg)
        } else {
            lastError = nil
            AppLogManager.shared.log(.info, category: "AUDIO", "Transcribed \(rawWordSegments.count) words -> \(allSegments.count) lines across \(Int(durationSeconds))s audio")
        }
        return allSegments
    }

    private final class RecognitionPassState: @unchecked Sendable {
        private let lock = NSLock()
        private var didResume = false
        private var committedSegments: [AudioTranscriptSegment] = []
        private var currentUtteranceSegments: [AudioTranscriptSegment] = []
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

        func recordSegments(_ segments: [AudioTranscriptSegment], isFinal: Bool) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !didResume else { return false }

            if segments.isEmpty {
                if isFinal && !currentUtteranceSegments.isEmpty {
                    committedSegments.append(contentsOf: currentUtteranceSegments)
                    currentUtteranceSegments = []
                }
                return true
            }

            if let prevFirst = currentUtteranceSegments.first?.startSeconds,
               let prevLast = currentUtteranceSegments.last?.endSeconds,
               let newFirst = segments.first?.startSeconds {
                // Apple's on-device dictation resets bestTranscription across pauses; preserve prior speech.
                let jumpedForward = newFirst > prevFirst + 0.65
                let afterPrevEnd = newFirst >= prevLast - 0.25
                let sharplyShortened = segments.count * 2 <= currentUtteranceSegments.count
                if jumpedForward && (afterPrevEnd || sharplyShortened) {
                    committedSegments.append(contentsOf: currentUtteranceSegments)
                }
            }

            currentUtteranceSegments = segments
            if isFinal {
                committedSegments.append(contentsOf: currentUtteranceSegments)
                currentUtteranceSegments = []
            }
            return true
        }

        private func combinedSegmentsLocked() -> [AudioTranscriptSegment] {
            var merged = committedSegments + currentUtteranceSegments
            merged.sort { $0.startSeconds < $1.startSeconds }
            var deduped: [AudioTranscriptSegment] = []
            deduped.reserveCapacity(merged.count)
            for seg in merged {
                if let last = deduped.last,
                   abs(seg.startSeconds - last.startSeconds) < 0.18,
                   seg.text.caseInsensitiveCompare(last.text) == .orderedSame {
                    continue
                }
                deduped.append(seg)
            }
            return deduped
        }

        func finishIfNeeded(emptyErrorMessage: String?) {
            lock.lock()
            guard !didResume else {
                lock.unlock()
                return
            }
            didResume = true
            let segs = combinedSegmentsLocked()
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
            let segs = combinedSegmentsLocked()
            let activeTask = task
            task = nil
            lock.unlock()
            activeTask?.cancel()
            continuation.resume(returning: (segs, segs.isEmpty ? "Transcription timed out on audio chunk." : nil))
        }
    }

    nonisolated private static func mergeChunkSegments(
        _ newSegments: [AudioTranscriptSegment],
        into accumulated: inout [AudioTranscriptSegment]
    ) {
        let sorted = newSegments.sorted { $0.startSeconds < $1.startSeconds }
        let cutoffEnd = accumulated.last?.endSeconds ?? -1.0
        for seg in sorted {
            let trimmed = seg.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let midpoint = (seg.startSeconds + max(seg.startSeconds, seg.endSeconds)) * 0.5
            if cutoffEnd >= 0 && midpoint <= cutoffEnd - 0.08 {
                if let last = accumulated.last,
                   last.text.caseInsensitiveCompare(trimmed) == .orderedSame || abs(seg.startSeconds - last.startSeconds) < 0.28 {
                    continue
                }
                if midpoint <= cutoffEnd - 0.18 {
                    continue
                }
            }
            accumulated.append(AudioTranscriptSegment(
                startSeconds: seg.startSeconds,
                endSeconds: max(seg.startSeconds + 0.05, seg.endSeconds),
                text: trimmed
            ))
        }
    }

    nonisolated private static func groupTranscriptSegments(_ rawWords: [AudioTranscriptSegment]) -> [AudioTranscriptSegment] {
        guard !rawWords.isEmpty else { return [] }
        let sorted = rawWords.sorted { $0.startSeconds < $1.startSeconds }
        var lines: [AudioTranscriptSegment] = []
        var bufStart = sorted[0].startSeconds
        var bufEnd = sorted[0].endSeconds
        var words: [String] = [sorted[0].text]

        func flush() {
            guard !words.isEmpty else { return }
            let uniqueStart: Double
            if let prev = lines.last, bufStart <= prev.startSeconds {
                uniqueStart = prev.startSeconds + 0.001
            } else {
                uniqueStart = bufStart
            }
            lines.append(AudioTranscriptSegment(
                startSeconds: uniqueStart,
                endSeconds: max(uniqueStart + 0.05, bufEnd),
                text: words.joined(separator: " ")
            ))
            words.removeAll(keepingCapacity: true)
        }

        for word in sorted.dropFirst() {
            let gap = word.startSeconds - bufEnd
            let span = word.endSeconds - bufStart
            let lastWordEndedSentence = words.last?.last.map { ".?!।".contains($0) } ?? false
            if gap > 0.65 || span > 5.5 || words.count >= 8 || lastWordEndedSentence {
                flush()
                bufStart = word.startSeconds
            }
            bufEnd = max(bufEnd, word.endSeconds)
            words.append(word.text)
        }
        flush()
        return lines
    }

    nonisolated private static func exportPCMAudioSlice(
        sourceURL: URL,
        startSeconds: Double,
        durationSeconds: Double,
        destinationURL: URL
    ) -> Bool {
        do {
            let inFile = try AVAudioFile(forReading: sourceURL)
            let format = inFile.processingFormat
            let sampleRate = format.sampleRate
            guard sampleRate > 0, inFile.length > 0 else { return false }

            let startFrame = min(inFile.length, max(0, AVAudioFramePosition((startSeconds * sampleRate).rounded())))
            let totalTargetFrames = min(
                inFile.length - startFrame,
                AVAudioFramePosition((durationSeconds * sampleRate).rounded())
            )
            guard totalTargetFrames > 0 else { return false }

            inFile.framePosition = startFrame
            let outFile = try AVAudioFile(
                forWriting: destinationURL,
                settings: format.settings,
                commonFormat: format.commonFormat,
                interleaved: format.isInterleaved
            )
            let chunkCap: AVAudioFrameCount = 32768
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunkCap) else {
                return false
            }

            var remaining = totalTargetFrames
            while remaining > 0 {
                let toRead = AVAudioFrameCount(min(AVAudioFramePosition(chunkCap), remaining))
                try inFile.read(into: buffer, frameCount: toRead)
                if buffer.frameLength == 0 { break }
                try outFile.write(from: buffer)
                remaining -= AVAudioFramePosition(buffer.frameLength)
            }
            return FileManager.default.fileExists(atPath: destinationURL.path)
        } catch {
            AppLogManager.shared.log(.debug, category: "AUDIO", "PCM slice export skipped: \(error.localizedDescription)")
            return false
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
                    guard state.recordSegments(mapped, isFinal: result.isFinal) else { return }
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
