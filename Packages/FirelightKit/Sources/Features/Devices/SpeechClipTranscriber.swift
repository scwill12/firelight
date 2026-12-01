import AVFoundation
import Foundation
import ReadAlongKit
import Speech

/// Listens to short stretches of an audiobook with Apple's on-device speech
/// recogniser.
///
/// Each call cuts the stretch out of the right audio file into a small temporary
/// recording (so a streamed book fetches a few seconds, not a file), reads it
/// back as text with the time of every word, and deletes it. Nothing leaves the
/// phone: recognition is forced on-device, and a language that cannot be
/// recognised on-device is reported rather than quietly sent to a server.
public struct SpeechClipTranscriber: ClipTranscriber {
    public struct Track: Sendable, Equatable {
        public var url: URL
        /// Book time, in seconds, at which this file begins.
        public var offset: TimeInterval
        public var duration: TimeInterval

        public init(url: URL, offset: TimeInterval, duration: TimeInterval) {
            self.url = url
            self.offset = offset
            self.duration = duration
        }
    }

    public enum Failure: Error, Equatable, LocalizedError {
        case notAuthorised
        case languageUnavailable(String)
        case noAudioAt(UInt32)
        case exportFailed
        case recognitionFailed

        public var errorDescription: String? {
            switch self {
            case .notAuthorised: "Speech recognition is not allowed."
            case .languageUnavailable(let language): "Speech recognition for \(language) is not available on this device."
            case .noAudioAt: "No audio file covers that moment."
            case .exportFailed: "Could not read that part of the audio."
            case .recognitionFailed: "The recogniser did not answer."
            }
        }
    }

    private let tracks: [Track]
    private let localeIdentifier: String
    private let directory: URL

    public init(tracks: [Track], locale: Locale = .current, directory: URL = FileManager.default.temporaryDirectory) {
        self.tracks = tracks.sorted { $0.offset < $1.offset }
        self.localeIdentifier = locale.identifier
        self.directory = directory
    }

    // MARK: - Asking first

    /// Whether the person has allowed speech recognition, asking if they have not been asked.
    public static func requestAuthorisation() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return true
        case .denied, .restricted: return false
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
            }
        @unknown default: return false
        }
    }

    /// Whether this device can recognise `locale` without a network.
    public static func canRecogniseOnDevice(locale: Locale = .current) -> Bool {
        SFSpeechRecognizer(locale: locale)?.supportsOnDeviceRecognition ?? false
    }

    // MARK: - ClipTranscriber

    public func words(startMs: UInt32, lengthMs: UInt32) async throws -> [TimedWord] {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else { throw Failure.notAuthorised }
        let start = Double(startMs) / 1000
        guard let track = tracks.last(where: { $0.offset <= start }), start < track.offset + track.duration else {
            throw Failure.noAudioAt(startMs)
        }
        // A clip never crosses into the next file; the last words of a file are one clip's loss.
        let length = min(Double(lengthMs) / 1000, track.offset + track.duration - start)
        guard length >= 3 else { return [] }

        let clip = try await cut(track: track, from: start - track.offset, length: length)
        defer { try? FileManager.default.removeItem(at: clip) }
        return try await recognise(clip)
    }

    // MARK: - Cutting

    private func cut(track: Track, from seconds: Double, length: Double) async throws -> URL {
        // Exact timing matters for a cut taken from the middle of a variable-bit-rate file, but
        // establishing it means reading the whole file, which a streamed book must not do.
        let options: [String: Any]? = track.url.isFileURL ? [AVURLAssetPreferPreciseDurationAndTimingKey: true] : nil
        let asset = AVURLAsset(url: track.url, options: options)
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw Failure.exportFailed
        }
        let output = directory.appendingPathComponent("firelight-clip-\(UUID().uuidString).m4a")
        export.timeRange = CMTimeRange(
            start: CMTime(seconds: seconds, preferredTimescale: 600),
            duration: CMTime(seconds: length, preferredTimescale: 600)
        )
        do {
            try await export.export(to: output, as: .m4a)
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw Failure.exportFailed
        }
        return output
    }

    // MARK: - Recognising

    private func recognise(_ file: URL) async throws -> [TimedWord] {
        let locale = Locale(identifier: localeIdentifier)
        guard let recogniser = SFSpeechRecognizer(locale: locale), recogniser.supportsOnDeviceRecognition else {
            throw Failure.languageUnavailable(locale.identifier)
        }
        let request = SFSpeechURLRecognitionRequest(url: file)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.addsPunctuation = false

        let gate = Gate()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[TimedWord], Error>) in
                // Cancelling the recognition task is not documented to call the handler, so
                // cancellation resumes the continuation itself.
                gate.setCancellationResume { continuation.resume(throwing: CancellationError()) }
                let task = recogniser.recognitionTask(with: request) { result, error in
                    if let result, result.isFinal {
                        let words = result.bestTranscription.segments.map {
                            TimedWord(text: $0.substring, startMs: UInt32(max($0.timestamp, 0) * 1000))
                        }
                        gate.finish { continuation.resume(returning: words) }
                    } else if error != nil {
                        // A clip with no speech in it ends in an error, not an empty result.
                        gate.finish { continuation.resume(returning: []) }
                    }
                }
                gate.setTask(task)
            }
        } onCancel: {
            gate.cancel()
        }
    }

    /// Makes sure a continuation is resumed exactly once, and lets cancellation reach the recognition task.
    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var finished = false
        private var cancelled = false
        private var task: SFSpeechRecognitionTask?
        private var cancellationResume: (() -> Void)?

        func setTask(_ task: SFSpeechRecognitionTask) {
            lock.lock()
            self.task = task
            let alreadyCancelled = cancelled
            lock.unlock()
            if alreadyCancelled { task.cancel() }
        }

        func setCancellationResume(_ resume: @escaping () -> Void) {
            lock.lock()
            cancellationResume = resume
            let alreadyCancelled = cancelled
            lock.unlock()
            if alreadyCancelled { finish(resume) }
        }

        func finish(_ resume: () -> Void) {
            lock.lock()
            let first = !finished
            finished = true
            lock.unlock()
            if first { resume() }
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let task = task
            let resume = cancellationResume
            lock.unlock()
            task?.cancel()
            if let resume { finish(resume) }
        }
    }
}
