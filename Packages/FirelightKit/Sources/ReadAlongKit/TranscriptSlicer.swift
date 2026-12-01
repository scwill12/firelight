import Foundation

/// A whole transcript, or the parts of one, that already exists: made by a
/// server that listened to the book, rather than by the phone clip by clip.
public struct RemoteTranscript: Sendable, Equatable {
    /// Every word, in book time (milliseconds from the start of the audiobook).
    public var words: [TimedWord]
    /// When the server only listened to parts of the book, which parts. Nil
    /// means it transcribed all of it.
    public var windows: [AlignmentVerifier.Clip]?

    public init(words: [TimedWord], windows: [AlignmentVerifier.Clip]? = nil) {
        self.words = words
        self.windows = windows
    }
}

/// Answers `ClipTranscriber` from a transcript that is already in hand.
public struct TranscriptSlicer: ClipTranscriber {
    private let words: [TimedWord]

    public init(_ transcript: RemoteTranscript) {
        words = transcript.words.sorted { $0.startMs < $1.startMs }
    }

    public func words(startMs: UInt32, lengthMs: UInt32) async throws -> [TimedWord] {
        let end = startMs &+ lengthMs
        // First word at or after the start.
        var low = 0
        var high = words.count
        while low < high {
            let middle = (low + high) / 2
            if words[middle].startMs < startMs { low = middle + 1 } else { high = middle }
        }
        var slice: [TimedWord] = []
        var index = low
        while index < words.count, words[index].startMs < end {
            slice.append(TimedWord(text: words[index].text, startMs: words[index].startMs - startMs))
            index += 1
        }
        return slice
    }

    /// Where to listen when the whole book was transcribed: much more often
    /// than the phone could afford to, because a lookup costs nothing.
    public static func plan(durationMs: UInt32, chapterStartsMs: [UInt32]) -> [AlignmentVerifier.Clip] {
        AlignmentVerifier.plan(
            durationMs: durationMs, chapterStartsMs: chapterStartsMs,
            spacingMs: 45_000, clipMs: 30_000
        )
    }
}
