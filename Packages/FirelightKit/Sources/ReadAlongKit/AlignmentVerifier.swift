import Foundation

/// Listens to short clips of an audiobook and finds them in its ebook.
///
/// This is what turns a guess into a measurement. An estimate says "about here";
/// a clip of speech that matches a passage of the text says "exactly here, at
/// this second". Enough of them, spread across the book, leave only a few
/// seconds of guessing between neighbours, and the ones held back say how many.
public protocol ClipTranscriber: Sendable {
    /// What is said in `lengthMs` of the audiobook starting at book time `startMs`.
    func words(startMs: UInt32, lengthMs: UInt32) async throws -> [TimedWord]
}

public enum AlignmentVerifier {
    /// A clip to listen to.
    public struct Clip: Sendable, Equatable {
        public var startMs: UInt32
        public var lengthMs: UInt32

        public init(startMs: UInt32, lengthMs: UInt32) {
            self.startMs = startMs
            self.lengthMs = lengthMs
        }
    }

    public struct Progress: Sendable, Equatable {
        public var clipsDone: Int
        public var clipsTotal: Int
        public var clipsMatched: Int
    }

    /// Where to listen: a little after each chapter starts, and evenly in between.
    ///
    /// Chapter edges are where an estimate is most likely to be wrong, and the
    /// narrator is speaking a few seconds after a start and just before an end. The even
    /// spacing bounds how long any stretch goes unmeasured. A clip near the end
    /// pins the last stretch, and one at the very start pins the first.
    public static func plan(
        durationMs: UInt32,
        chapterStartsMs: [UInt32],
        spacingMs: UInt32 = 150_000,
        clipMs: UInt32 = 20_000,
        chapterLeadMs: UInt32 = 6_000
    ) -> [Clip] {
        guard durationMs > clipMs else { return [] }
        let last = durationMs - clipMs
        var starts = Set<UInt32>()
        var time: UInt32 = 0
        while time <= last {
            starts.insert(time)
            let next = time &+ spacingMs
            if next < time { break }
            time = next
        }
        starts.insert(last)
        for chapter in chapterStartsMs {
            let lead = chapter &+ chapterLeadMs
            if lead <= last { starts.insert(lead) }
            // And the last words before it ends, so whatever sits between two
            // chapters (music, a pause, an announcement) is bracketed by
            // measurements on both sides instead of smeared over the text.
            if chapter > clipMs + 1_500 { starts.insert(chapter - clipMs - 1_500) }
        }
        // Two clips closer than a clip's length are one clip heard twice.
        var kept: [UInt32] = []
        for start in starts.sorted() where kept.last.map({ start >= $0 + clipMs }) ?? true {
            kept.append(start)
        }
        return kept.map { Clip(startMs: $0, lengthMs: clipMs) }
    }

    public struct Output: Sendable {
        public var map: AlignmentMap
        public var report: AlignmentReport
    }

    /// - Parameters:
    ///   - estimate: the map made without listening. It says roughly where to look.
    ///   - chapterAnchors: matched chapter starts; used only where they agree with what was heard.
    ///   - progress: called after every clip.
    public static func run(
        documents: [AlignmentBuilder.Document],
        estimate: AlignmentMap,
        chapterAnchors: [AlignmentBuilder.Anchor],
        chapterStartsMs: [UInt32] = [],
        clips: [Clip],
        transcriber: any ClipTranscriber,
        durationMs: UInt32,
        epubBytes: UInt32,
        window: AlignmentBuilder.Window = (0, 1),
        refinerSettings: AlignmentRefiner.Settings = AlignmentRefiner.Settings(),
        progress: @Sendable (Progress) -> Void = { _ in }
    ) async throws -> Output {
        let book = BookWords(documents: documents)
        let matcher = TranscriptMatcher(book: book)
        var fixes: [Fix] = []
        var matchedClips = 0
        // The most recent confirmed place, to aim the next search near it.
        var latest: (timeMs: UInt32, wordIndex: Int)?

        for (number, clip) in clips.enumerated() {
            try Task.checkCancellation()
            // A clip the recogniser cannot read is a gap, not a failure of the whole run.
            let heard = (try? await transcriber.words(startMs: clip.startMs, lengthMs: clip.lengthMs)) ?? []

            if let match = matcher.match(
                words: heard,
                clipStartMs: clip.startMs,
                searchRange: searchRange(
                    around: clip.startMs, estimate: estimate, book: book, latest: latest, wide: false
                )
            ) ?? matcher.match(
                words: heard,
                clipStartMs: clip.startMs,
                searchRange: searchRange(
                    around: clip.startMs, estimate: estimate, book: book, latest: latest, wide: true
                )
            ) {
                matchedClips += 1
                for point in [match.first, match.last] where point.wordIndex < book.count {
                    fixes.append(Fix(
                        timeMs: point.timeMs, wordIndex: point.wordIndex,
                        position: book.positions[point.wordIndex], clip: number
                    ))
                }
                latest = (match.last.timeMs, match.last.wordIndex)
            }
            progress(Progress(clipsDone: number + 1, clipsTotal: clips.count, clipsMatched: matchedClips))
        }

        do {
            let result = try AlignmentRefiner.refine(
                fixes: fixes, clipsTried: clips.count, chapterAnchors: chapterAnchors,
                chapterStartsMs: chapterStartsMs, documents: documents, durationMs: durationMs, epubBytes: epubBytes,
                window: window, settings: refinerSettings
            )
            return Output(map: result.map, report: result.report)
        } catch AlignmentRefiner.Failure.notEnoughMatches {
            // Nothing trustworthy was found: keep the estimate, and say the books do not agree.
            let report = AlignmentReport(
                verdict: .notTheSameBook, clipsTried: clips.count, clipsMatched: matchedClips,
                anchorsUsed: 0, heldOut: 0, medianErrorMs: nil, worstErrorMs: nil, longestGapMs: durationMs
            )
            return Output(map: estimate, report: report)
        }
    }

    /// Words to search for a clip. Near the last confirmed place when there is
    /// one, otherwise around what the estimate says, and never narrower than
    /// the estimate could be wrong by.
    static func searchRange(
        around timeMs: UInt32, estimate: AlignmentMap, book: BookWords,
        latest: (timeMs: UInt32, wordIndex: Int)?, wide: Bool
    ) -> Range<Int> {
        guard book.count > 0 else { return 0..<0 }
        if wide { return 0..<book.count }
        // Speech runs at roughly 2 to 3 words a second; allow for 1 to 6.
        if let latest, timeMs >= latest.timeMs, timeMs - latest.timeMs <= 600_000 {
            let seconds = Int((timeMs - latest.timeMs) / 1000)
            let lower = min(max(latest.wordIndex + seconds - 200, 0), book.count)
            let upper = min(max(latest.wordIndex + seconds * 6 + 400, lower), book.count)
            // Empty when the last match was near the end of the text and the audio has run on past it;
            // the caller then falls back to searching everything.
            return lower..<upper
        }
        guard let position = estimate.position(atMs: timeMs), let index = book.index(at: position) else {
            return 0..<book.count
        }
        let slack = 15_000
        return max(index - slack, 0)..<min(index + slack, book.count)
    }
}
