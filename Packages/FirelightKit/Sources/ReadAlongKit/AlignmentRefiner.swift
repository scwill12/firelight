import Foundation

/// How well a map, built from what was heard, agrees with clips it was not built from.
public struct AlignmentReport: Sendable, Equatable, Codable {
    public enum Verdict: String, Sendable, Equatable, Codable {
        /// Held-back clips land within seconds of where the map says.
        case verified
        /// Built from real matches, but held-back clips disagree by more than a few seconds.
        case approximate
        /// Too little of the audio could be found in the text. A different edition, an abridgement, or no usable speech.
        case notTheSameBook
    }

    public var verdict: Verdict
    public var clipsTried: Int
    public var clipsMatched: Int
    public var anchorsUsed: Int
    public var heldOut: Int
    /// Median and worst gap, in milliseconds, between where a held-back clip really was and where the map puts it.
    public var medianErrorMs: UInt32?
    public var worstErrorMs: UInt32?
    /// The longest stretch of the audio with no measured point inside it.
    public var longestGapMs: UInt32
    /// Nine in ten held-back clips landed within this. Absent in reports saved before it existed.
    public var p90ErrorMs: UInt32?
    /// Set when every word of the book was lined up with a full transcript: how many words found a
    /// match, out of how many. Nil for a map built from sampled clips.
    public var wordsMatched: Int?
    public var wordsTotal: Int?

    public init(
        verdict: Verdict, clipsTried: Int, clipsMatched: Int, anchorsUsed: Int, heldOut: Int,
        medianErrorMs: UInt32?, worstErrorMs: UInt32?, longestGapMs: UInt32, p90ErrorMs: UInt32? = nil,
        wordsMatched: Int? = nil, wordsTotal: Int? = nil
    ) {
        self.p90ErrorMs = p90ErrorMs
        self.wordsMatched = wordsMatched
        self.wordsTotal = wordsTotal
        self.verdict = verdict
        self.clipsTried = clipsTried
        self.clipsMatched = clipsMatched
        self.anchorsUsed = anchorsUsed
        self.heldOut = heldOut
        self.medianErrorMs = medianErrorMs
        self.worstErrorMs = worstErrorMs
        self.longestGapMs = longestGapMs
    }
}

/// Turns fixes into a map and says how far to trust it.
public enum AlignmentRefiner {
    public struct Settings: Sendable, Equatable {
        /// Every n-th matched clip is kept back from the map and used to test it.
        public var holdOutEvery = 4
        /// Held-back clips must land this close for a map to be called verified.
        // A page of the reader holds a minute or more of narration, so errors of this size
        // move a page turn by a fraction of a page. These are a choice, not a measurement.
        public var verifiedWorstMs: UInt32 = 20_000
        public var verifiedP90Ms: UInt32 = 10_000
        public var verifiedMedianMs: UInt32 = 4_000
        /// Fewest held-back clips (not fixes: each clip gives two) a verdict of `verified` needs to rest on.
        public var minimumHeldOut = 3
        /// Below this fraction of clips matched, the books are called different.
        public var minimumMatchedFraction = 0.25
        /// Fewest measured points a map is built from at all.
        public var minimumAnchors = 3
        /// A clip this close to a chapter edge is never held back: what sits
        /// between two chapters (music, a pause) is exactly what a held-back
        /// neighbour could not be expected to predict.
        public var protectedRadiusMs: UInt32 = 45_000

        public init() {}
    }

    public struct Result: Sendable {
        public var map: AlignmentMap
        public var report: AlignmentReport
    }

    public enum Failure: Error, Equatable {
        case notEnoughMatches
    }

    public static func refine(
        fixes: [Fix],
        clipsTried: Int,
        chapterAnchors: [AlignmentBuilder.Anchor],
        chapterStartsMs: [UInt32] = [],
        documents: [AlignmentBuilder.Document],
        durationMs: UInt32,
        epubBytes: UInt32,
        window: AlignmentBuilder.Window = (0, 1),
        settings: Settings = Settings()
    ) throws -> Result {
        let clipsMatched = Set(fixes.map(\.clip)).count

        // Keep some matched clips back. They never touch the test map, so the
        // error measured on them is an honest one.
        func nearChapterEdge(_ clip: Int) -> Bool {
            let times = fixes.filter { $0.clip == clip }.map(\.timeMs)
            return chapterStartsMs.contains { edge in
                times.contains { ($0 > edge ? $0 - edge : edge - $0) <= settings.protectedRadiusMs }
            }
        }
        let matchedClips = Array(Set(fixes.map(\.clip))).sorted().filter { !nearChapterEdge($0) }
        let heldClips = Set(matchedClips.enumerated().compactMap { index, clip in
            settings.holdOutEvery > 0 && index % settings.holdOutEvery == settings.holdOutEvery - 1 ? clip : nil
        })
        let building = fixes.filter { !heldClips.contains($0.clip) }
        let held = fixes.filter { heldClips.contains($0.clip) }

        func buildMap(from source: [Fix]) throws -> (map: AlignmentMap, anchors: [AlignmentBuilder.Anchor]) {
            let consistent = increasingChain(source)
            guard consistent.count >= settings.minimumAnchors else { throw Failure.notEnoughMatches }
            let measured = consistent.map { AlignmentBuilder.Anchor(position: $0.position, timeMs: $0.timeMs) }
            var anchors = merging(chapterAnchors: chapterAnchors, into: measured)
            // Text before the first measurement is dropped by the builder, so without this
            // the opening of the book (everything before the first clip that could be
            // matched, such as credits read first) would be missing from the map.
            if let leading = leadingAnchor(before: anchors, documents: documents, durationMs: durationMs) {
                anchors.insert(leading, at: 0)
            }
            let map = try AlignmentBuilder.estimated(
                documents: documents, durationMs: durationMs, epubBytes: epubBytes, window: window, anchors: anchors
            )
            return (map, anchors)
        }

        // The test map has not seen the held-back clips; the map that ships has. So the
        // error below describes a map that knew less than the one shipped. That makes it
        // a conservative figure when every match is right; it is not a proven bound, since
        // adding a clip can also change which matches are kept.
        let tested = try buildMap(from: building)
        let shipped = held.isEmpty ? tested : try buildMap(from: fixes)
        let map = tested.map
        let anchors = shipped.anchors

        // How far does the map put each held-back clip from where it really was?
        var errors: [UInt32] = []
        var heldClipsTested = Set<Int>()
        for fix in held {
            guard let predicted = map.time(at: fix.position) else { continue }
            errors.append(predicted > fix.timeMs ? predicted - fix.timeMs : fix.timeMs - predicted)
            heldClipsTested.insert(fix.clip)
        }
        errors.sort()
        let median = errors.isEmpty ? nil : errors[errors.count / 2]
        let worst = errors.last
        let p90 = errors.isEmpty ? nil : errors[min(errors.count - 1, errors.count * 9 / 10)]

        let times = [0] + anchors.map(\.timeMs) + [durationMs]
        let longestGap = zip(times, times.dropFirst()).map { $1 >= $0 ? $1 - $0 : 0 }.max() ?? durationMs

        let verdict: AlignmentReport.Verdict
        if Double(clipsMatched) < settings.minimumMatchedFraction * Double(max(clipsTried, 1)) {
            verdict = .notTheSameBook
        } else if heldClipsTested.count >= settings.minimumHeldOut,
                  let median, let worst, let p90,
                  median <= settings.verifiedMedianMs, p90 <= settings.verifiedP90Ms,
                  worst <= settings.verifiedWorstMs {
            verdict = .verified
        } else {
            verdict = .approximate
        }

        let report = AlignmentReport(
            verdict: verdict, clipsTried: clipsTried, clipsMatched: clipsMatched,
            anchorsUsed: anchors.count, heldOut: heldClipsTested.count,
            medianErrorMs: median, worstErrorMs: worst, longestGapMs: longestGap, p90ErrorMs: p90
        )
        // Only a map the held-back clips agreed with stops calling itself an estimate.
        let flags: AlignmentMap.Flags = verdict == .verified ? [.checked] : [.estimated, .checked]
        return Result(map: shipped.map.with(flags: flags), report: report)
    }

    /// Total visible characters before `position`, counting every document in order.
    private static func charsBefore(_ position: TextPosition, documents: [AlignmentBuilder.Document]) -> UInt64? {
        var running: UInt64 = 0
        for document in documents {
            if document.spine == position.spine {
                return running + UInt64(min(position.offset, document.text.count))
            }
            running += UInt64(document.text.count)
        }
        return nil
    }

    /// A point at the very start of the text, placed by running the first measured
    /// speed backwards, so the book's opening is in the map. Nil when the first
    /// measurement already is the start, or nothing sensible can be said.
    static func leadingAnchor(
        before anchors: [AlignmentBuilder.Anchor], documents: [AlignmentBuilder.Document], durationMs: UInt32
    ) -> AlignmentBuilder.Anchor? {
        guard let first = anchors.first,
              let start = documents.first(where: { $0.text.count > 0 }),
              let firstChars = charsBefore(first.position, documents: documents),
              let startChars = charsBefore(TextPosition(spine: start.spine, offset: 0), documents: documents),
              firstChars > startChars
        else { return nil }
        let startPosition = TextPosition(spine: start.spine, offset: 0)
        guard startPosition < first.position else { return nil }

        // Narration speed: from the first measurement to one at least two minutes later, so a
        // fraction of a second of timing noise in either does not become a minute of error when
        // the speed is run backwards over a long opening. Failing that, the furthest one there is.
        var msPerChar: Double?
        let baseline: UInt32 = 120_000
        var candidates = anchors.dropFirst().filter { $0.timeMs > first.timeMs }
        if let far = candidates.first(where: { $0.timeMs - first.timeMs >= baseline }) {
            candidates = [far]
        } else if let last = candidates.last {
            candidates = [last]
        } else {
            candidates = []
        }
        if let other = candidates.first, let otherChars = charsBefore(other.position, documents: documents),
           otherChars > firstChars {
            msPerChar = Double(other.timeMs - first.timeMs) / Double(otherChars - firstChars)
        }
        let total = documents.reduce(UInt64(0)) { $0 + UInt64($1.text.count) }
        let rate = msPerChar ?? (total > 0 ? Double(durationMs) / Double(total) : 0)
        let before = Double(firstChars - startChars) * rate
        let time = max(Double(first.timeMs) - before, 0)
        return AlignmentBuilder.Anchor(position: startPosition, timeMs: UInt32(min(time, Double(first.timeMs))))
    }

    /// The largest set of fixes in which text and time both move forward.
    /// A fix that matched the wrong passage cannot be part of one unless the
    /// fixes after it are wrong in the same direction.
    static func increasingChain(_ fixes: [Fix]) -> [Fix] {
        let sorted = fixes.sorted { ($0.timeMs, $0.wordIndex) < ($1.timeMs, $1.wordIndex) }
        guard !sorted.isEmpty else { return [] }
        var tails: [Int] = []
        var previous = [Int](repeating: -1, count: sorted.count)
        for (index, fix) in sorted.enumerated() {
            var low = 0
            var high = tails.count
            while low < high {
                let middle = (low + high) / 2
                if sorted[tails[middle]].wordIndex < fix.wordIndex { low = middle + 1 } else { high = middle }
            }
            if low > 0 { previous[index] = tails[low - 1] }
            if low == tails.count { tails.append(index) } else { tails[low] = index }
        }
        var chain: [Fix] = []
        var cursor = tails.last ?? -1
        while cursor >= 0 {
            chain.append(sorted[cursor])
            cursor = previous[cursor]
        }
        // Equal times can still repeat a position; the builder wants each step to advance.
        var result: [Fix] = []
        for fix in chain.reversed() {
            if let last = result.last, fix.position <= last.position { continue }
            result.append(fix)
        }
        return result
    }

    /// Chapter titles are a good guess and a fix is a measurement, so a chapter
    /// anchor is kept only where it sits between two measurements it agrees with.
    static func merging(
        chapterAnchors: [AlignmentBuilder.Anchor], into measured: [AlignmentBuilder.Anchor]
    ) -> [AlignmentBuilder.Anchor] {
        var all = measured
        for chapter in chapterAnchors {
            let before = measured.last { $0.timeMs <= chapter.timeMs }
            let after = measured.first { $0.timeMs >= chapter.timeMs }
            if let before, chapter.position <= before.position { continue }
            if let after, chapter.position >= after.position { continue }
            // Before the first measurement a chapter anchor would claim a place
            // nothing has confirmed, and text before it would be dropped on its word.
            guard before != nil else { continue }
            all.append(chapter)
        }
        all.sort { ($0.timeMs, $0.position) < ($1.timeMs, $1.position) }
        var result: [AlignmentBuilder.Anchor] = []
        for anchor in all {
            if let last = result.last, anchor.position <= last.position || anchor.timeMs < last.timeMs { continue }
            result.append(anchor)
        }
        return result
    }
}
