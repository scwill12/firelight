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
    public struct Clip: Sendable, Equatable, Codable {
        public var startMs: UInt32
        public var lengthMs: UInt32

        public init(startMs: UInt32, lengthMs: UInt32) {
            self.startMs = startMs
            self.lengthMs = lengthMs
        }
    }

    /// Everything a check has found so far, saved after each clip so a check that is interrupted
    /// (the phone locks, the app is closed, the system runs out of patience) carries on from where it
    /// stopped instead of starting again.
    public struct Checkpoint: Sendable, Equatable, Codable {
        /// The clips that will be listened to, fixed when the check began so a resumed one follows the same plan.
        public var plan: [Clip]
        public var attempted: [Clip]
        public var fixes: [Fix]
        public var matchedClips: Int

        public init(plan: [Clip], attempted: [Clip] = [], fixes: [Fix] = [], matchedClips: Int = 0) {
            self.plan = plan
            self.attempted = attempted
            self.fixes = fixes
            self.matchedClips = matchedClips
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
        gapFilling: Bool = true,
        resumingFrom checkpoint: Checkpoint? = nil,
        onCheckpoint: @Sendable (Checkpoint) -> Void = { _ in },
        progress: @Sendable (Progress) -> Void = { _ in }
    ) async throws -> Output {
        let book = BookWords(documents: documents)
        let matcher = TranscriptMatcher(book: book)
        // A resumed check follows the plan it began with, and does not listen to a clip twice.
        let clips = checkpoint?.plan ?? clips
        var fixes: [Fix] = checkpoint?.fixes ?? []
        var matchedClips = checkpoint?.matchedClips ?? 0
        var attempted: [Clip] = checkpoint?.attempted ?? []
        let alreadyHeard = Set(attempted.map(\.startMs))

        /// The nearest confirmed place at or before a moment, to aim the search near it.
        func confirmed(before time: UInt32) -> (timeMs: UInt32, wordIndex: Int)? {
            fixes.filter { $0.timeMs <= time }.max { $0.timeMs < $1.timeMs }.map { ($0.timeMs, $0.wordIndex) }
        }

        func listen(to clip: Clip, planned: Int) async throws {
            try Task.checkCancellation()
            let number = attempted.count
            attempted.append(clip)
            // A clip the recogniser cannot read is a gap, not a failure of the whole run. A request to
            // stop is not a clip failing, and must end the run.
            var heard: [TimedWord] = []
            do {
                heard = try await transcriber.words(startMs: clip.startMs, lengthMs: clip.lengthMs)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                heard = []
            }
            let latest = confirmed(before: clip.startMs)
            if let match = matcher.match(
                words: heard, clipStartMs: clip.startMs,
                searchRange: searchRange(around: clip.startMs, estimate: estimate, book: book, latest: latest, wide: false)
            ) ?? matcher.match(
                words: heard, clipStartMs: clip.startMs,
                searchRange: searchRange(around: clip.startMs, estimate: estimate, book: book, latest: latest, wide: true)
            ) {
                matchedClips += 1
                for point in [match.first, match.last] where point.wordIndex < book.count {
                    fixes.append(Fix(
                        timeMs: point.timeMs, wordIndex: point.wordIndex,
                        position: book.positions[point.wordIndex], clip: number
                    ))
                }
            }
            progress(Progress(clipsDone: attempted.count, clipsTotal: max(planned, attempted.count), clipsMatched: matchedClips))
            onCheckpoint(Checkpoint(plan: clips, attempted: attempted, fixes: fixes, matchedClips: matchedClips))
        }

        for clip in clips where !alreadyHeard.contains(clip.startMs) { try await listen(to: clip, planned: clips.count) }

        // A stretch where several clips in a row could not be matched (a noisy recording, a
        // passage the recogniser misheard) leaves the map to guess across it. Listen again inside
        // any long stretch, at places not tried before, until it is short or the budget is spent.
        if gapFilling {
            let clipLength = clips.first?.lengthMs ?? 20_000
            let budget = max(30, clips.count * 2 / 5)
            // A resumed check has already spent part of the budget on a second look.
            var spent = max(attempted.count - clips.count, 0)
            for round in 0..<2 where spent < budget {
                let times = fixes.map(\.timeMs).sorted()
                var wanted: [Clip] = []
                for (low, high) in zip(times, times.dropFirst()) where high - low > Self.longGapMs {
                    let pieces = max(Int((high - low) / Self.refineSpacingMs), 1)
                    for step in 1...pieces {
                        // Second round looks a third of a clip away from where the first did.
                        let nudge = round == 0 ? 0 : clipLength / 3
                        let start = low + UInt32(UInt64(high - low) * UInt64(step) / UInt64(pieces + 1)) + nudge
                        guard start &+ clipLength <= durationMs else { continue }
                        let overlaps = (attempted + wanted).contains {
                            ($0.startMs > start ? $0.startMs - start : start - $0.startMs) < clipLength
                        }
                        if !overlaps { wanted.append(Clip(startMs: start, lengthMs: clipLength)) }
                    }
                }
                wanted.sort { $0.startMs < $1.startMs }
                let room = budget - spent
                if wanted.count > room { wanted = Array(wanted.prefix(room)) }
                if wanted.isEmpty { break }
                let planned = attempted.count + wanted.count
                for clip in wanted {
                    try await listen(to: clip, planned: planned)
                    spent += 1
                }
            }
        }

        do {
            let result = try AlignmentRefiner.refine(
                fixes: fixes, clipsTried: attempted.count, chapterAnchors: chapterAnchors,
                chapterStartsMs: chapterStartsMs, documents: documents, durationMs: durationMs, epubBytes: epubBytes,
                window: window, settings: refinerSettings
            )
            return Output(map: result.map, report: result.report)
        } catch AlignmentRefiner.Failure.notEnoughMatches {
            // Nothing trustworthy was found: keep the estimate, and say the books do not agree.
            let report = AlignmentReport(
                verdict: .notTheSameBook, clipsTried: attempted.count, clipsMatched: matchedClips,
                anchorsUsed: 0, heldOut: 0, medianErrorMs: nil, worstErrorMs: nil, longestGapMs: durationMs
            )
            return Output(map: estimate, report: report)
        }
    }

    /// A stretch with no measurement this long is worth listening to again.
    static let longGapMs: UInt32 = 240_000
    /// How far apart the second look's clips are placed inside such a stretch.
    static let refineSpacingMs: UInt32 = 120_000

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
