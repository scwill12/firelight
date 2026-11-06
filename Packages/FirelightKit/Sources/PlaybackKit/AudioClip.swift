@preconcurrency import AVFoundation
import Foundation

/// Cutting a short piece of a downloaded book to share.
///
/// Planning is pure and tested; exporting is AVFoundation and is not. The two
/// are split so the part that can be wrong in a way a listener would notice —
/// which file, from where, for how long, across a file boundary — can be
/// checked without an audio device.
public enum AudioClip {
    /// A clip is a few sentences to send a friend, not the book. The cap is
    /// also what keeps "share" from becoming "copy the audiobook".
    public static let defaultLength: TimeInterval = 30
    public static let maxLength: TimeInterval = 60

    public struct Segment: Sendable, Hashable {
        public let url: URL
        /// Seconds into this file, not into the book.
        public let sourceStart: TimeInterval
        public let duration: TimeInterval
    }

    public enum ClipError: Error, Equatable {
        case nothingToExport
        case exportFailed
    }

    /// Which pieces of which files make up `length` seconds from `start`.
    ///
    /// A book is often many files and a clip near a boundary spans two, so the
    /// result is a list. A start past the end, or inside a gap, yields none.
    public static func segments(
        in tracks: [AudioEngine.ResolvedTrack],
        from start: TimeInterval,
        length: TimeInterval = defaultLength
    ) -> [Segment] {
        guard start.isFinite, length.isFinite, length > 0 else { return [] }
        let from = max(0, start)
        let to = from + min(length, maxLength)

        return tracks
            .sorted { $0.offset < $1.offset }
            .compactMap { track -> Segment? in
                let trackEnd = track.offset + track.duration
                let lower = max(from, track.offset)
                let upper = min(to, trackEnd)
                guard upper - lower > 0.001 else { return nil }
                return Segment(url: track.url, sourceStart: lower - track.offset, duration: upper - lower)
            }
    }

    /// Writes the clip as an `.m4a` in the temporary directory and returns it.
    ///
    /// Everything AVFoundation is created and consumed inside this one
    /// function: its track and composition types are not `Sendable`, so they
    /// must never be handed across an actor boundary.
    public static func export(segments: [Segment], fileName: String) async throws -> URL {
        guard !segments.isEmpty else { throw ClipError.nothingToExport }

        let composition = AVMutableComposition()
        guard let target = composition.addMutableTrack(
            withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid
        ) else { throw ClipError.exportFailed }

        var cursor = CMTime.zero
        for segment in segments {
            let asset = AVURLAsset(url: segment.url)
            guard let source = try await asset.loadTracks(withMediaType: .audio).first else {
                throw ClipError.exportFailed
            }
            let range = CMTimeRange(
                start: CMTime(seconds: segment.sourceStart, preferredTimescale: 600),
                duration: CMTime(seconds: segment.duration, preferredTimescale: 600)
            )
            try target.insertTimeRange(range, of: source, at: cursor)
            cursor = CMTimeAdd(cursor, range.duration)
        }

        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("FirelightClips", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent(fileName)
        try? FileManager.default.removeItem(at: destination)

        guard let session = AVAssetExportSession(
            asset: composition, presetName: AVAssetExportPresetAppleM4A
        ) else { throw ClipError.exportFailed }
        try await session.export(to: destination, as: .m4a)
        return destination
    }
}
