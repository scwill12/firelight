import Foundation

/// Lines a complete transcript of an audiobook up with the words of its ebook,
/// so every word of the book has a time.
///
/// This is what makes a page turn land when the last word of a page is said,
/// rather than within a few seconds of it. The method is the one text
/// differencing tools use for long files, applied to words and time:
///
/// 1. Find runs of words that occur **exactly once** in the book and exactly once
///    in the transcript. Such a run can only be one place, so it is a certain match.
/// 2. Keep the largest set of those matches that stay in order (a recogniser never
///    reads a book backwards), which also drops any false one.
/// 3. Look inside each gap between two matches and repeat with shorter runs,
///    which are unique within a gap even when they are not unique in the book.
///
/// What no run could place (a number spoken as words, a footnote nobody read) is
/// spread evenly between its matched neighbours by letters, which is as good as
/// the narrator's pace allows. The report says how much was matched, so a book
/// that was only half read does not look as precise as one read in full.
public enum FullAligner {
    public struct Settings: Sendable, Equatable {
        /// Run lengths to try, longest first.
        public var runLengths = [8, 5, 3, 2, 1]
        /// Runs of two words or fewer are trusted only inside a gap this small, in words.
        public var shortRunMaxGap = 2_000
        /// How far an entry may sit from the straight line between its neighbours before it is kept.
        public var toleranceMs: UInt32 = 250
        /// Longest stretch of words one simplified segment may cover.
        public var maxSegmentWords = 400
        /// Below this share of the book's words matched, the books are called different.
        public var minimumCoverage = 0.4
        /// A verdict of `verified` needs at least this share matched.
        public var verifiedCoverage = 0.85

        public init() {}
    }

    public struct Output: Sendable {
        public var map: AlignmentMap
        public var report: AlignmentReport
    }

    public enum Failure: Error, Equatable {
        case noText
        case noTranscript
    }

    public static func align(
        transcript: [TimedWord],
        documents: [AlignmentBuilder.Document],
        durationMs: UInt32,
        epubBytes: UInt32,
        settings: Settings = Settings()
    ) throws -> Output {
        let book = BookWords(documents: documents)
        guard book.count > 0 else { throw Failure.noText }

        // The transcript in the book's own terms: one entry per normalised word.
        var heardHashes: [Int] = []
        var heardTimes: [UInt32] = []
        for word in transcript.sorted(by: { $0.startMs < $1.startMs }) {
            for piece in BookWords.normalisedWords(in: word.text) {
                heardHashes.append(piece.hashValue)
                heardTimes.append(word.startMs)
            }
        }
        guard heardHashes.count >= 3 else { throw Failure.noTranscript }

        let matches = match(book: book.hashes, heard: heardHashes, settings: settings)
        let matchedCount = matches.reduce(0) { $0 + ($1 >= 0 ? 1 : 0) }
        let coverage = Double(matchedCount) / Double(book.count)

        // A few random words matching by chance is not a book.
        guard coverage >= settings.minimumCoverage else {
            let report = AlignmentReport(
                verdict: .notTheSameBook, clipsTried: 0, clipsMatched: 0, anchorsUsed: matchedCount, heldOut: 0,
                medianErrorMs: nil, worstErrorMs: nil, longestGapMs: durationMs, p90ErrorMs: nil,
                wordsMatched: matchedCount, wordsTotal: book.count
            )
            let estimate = try AlignmentBuilder.estimated(documents: documents, durationMs: durationMs, epubBytes: epubBytes)
            return Output(map: estimate, report: report)
        }

        let times = wordTimes(
            book: book, documents: documents, matches: matches, heardTimes: heardTimes, durationMs: durationMs
        )
        let entries = simplify(book: book, times: times, settings: settings)
        let map = try AlignmentMap(flags: [.checked], durationMs: durationMs, epubBytes: epubBytes, entries: entries)

        // How well does the line between matches predict a stretch it was not told about?
        let errors = blockErrors(book: book, matches: matches, heardTimes: heardTimes)
        let sorted = errors.sorted()
        let median = sorted.isEmpty ? nil : sorted[sorted.count / 2]
        let p90 = sorted.isEmpty ? nil : sorted[min(sorted.count - 1, sorted.count * 9 / 10)]
        let worst = sorted.last
        let gap = longestGapMs(matches: matches, heardTimes: heardTimes)

        let verdict: AlignmentReport.Verdict =
            coverage >= settings.verifiedCoverage && (median ?? .max) <= 500 && (p90 ?? .max) <= 1_500
                ? .verified : .approximate
        let report = AlignmentReport(
            verdict: verdict, clipsTried: 0, clipsMatched: 0, anchorsUsed: matchedCount, heldOut: sorted.count,
            medianErrorMs: median, worstErrorMs: worst, longestGapMs: gap, p90ErrorMs: p90,
            wordsMatched: matchedCount, wordsTotal: book.count
        )
        return Output(map: verdict == .verified ? map : map.with(flags: [.checked, .estimated]), report: report)
    }

    // MARK: - Matching

    /// For each word of the book, the index of the transcript word it was matched to, or -1.
    static func match(book: [Int], heard: [Int], settings: Settings) -> [Int32] {
        var matches = [Int32](repeating: -1, count: book.count)
        struct Segment {
            var book: Range<Int>
            var heard: Range<Int>
            var level: Int
        }
        var stack = [Segment(book: 0..<book.count, heard: 0..<heard.count, level: 0)]

        while let segment = stack.popLast() {
            guard !segment.book.isEmpty, !segment.heard.isEmpty else { continue }
            var level = segment.level
            while level < settings.runLengths.count {
                let length = settings.runLengths[level]
                if length <= 2 {
                    // Short runs repeat all over a book; they are trustworthy only in a small gap
                    // where both sides cover about the same amount of text.
                    let small = segment.book.count <= settings.shortRunMaxGap && segment.heard.count <= settings.shortRunMaxGap
                    let ratio = Double(segment.heard.count) / Double(segment.book.count)
                    guard small, ratio >= 0.5, ratio <= 2 else { level += 1; continue }
                }
                let chain = uniqueRuns(book: book, heard: heard, in: segment.book, and: segment.heard, length: length)
                if chain.isEmpty { level += 1; continue }

                var bookCursor = segment.book.lowerBound
                var heardCursor = segment.heard.lowerBound
                for pair in chain {
                    for step in 0..<length { matches[pair.book + step] = Int32(pair.heard + step) }
                    stack.append(Segment(
                        book: bookCursor..<pair.book, heard: heardCursor..<pair.heard, level: level
                    ))
                    bookCursor = pair.book + length
                    heardCursor = pair.heard + length
                }
                stack.append(Segment(
                    book: bookCursor..<segment.book.upperBound, heard: heardCursor..<segment.heard.upperBound, level: level
                ))
                break
            }
        }
        return matches
    }

    /// Runs of `length` words that are unique on both sides of a segment and agree,
    /// reduced to the largest set that keeps the book's order and the transcript's.
    private static func uniqueRuns(
        book: [Int], heard: [Int], in bookRange: Range<Int>, and heardRange: Range<Int>, length: Int
    ) -> [(book: Int, heard: Int)] {
        guard bookRange.count >= length, heardRange.count >= length else { return [] }

        func key(_ values: [Int], _ index: Int) -> Int {
            var hasher = Hasher()
            for offset in 0..<length { hasher.combine(values[index + offset]) }
            return hasher.finalize()
        }

        // -1 marks a run seen more than once.
        var bookRuns: [Int: Int] = [:]
        for index in bookRange.lowerBound...(bookRange.upperBound - length) {
            let hash = key(book, index)
            bookRuns[hash] = bookRuns[hash] == nil ? index : -1
        }
        var heardRuns: [Int: Int] = [:]
        for index in heardRange.lowerBound...(heardRange.upperBound - length) {
            let hash = key(heard, index)
            heardRuns[hash] = heardRuns[hash] == nil ? index : -1
        }

        var pairs: [(book: Int, heard: Int)] = []
        for (hash, bookIndex) in bookRuns where bookIndex >= 0 {
            if let heardIndex = heardRuns[hash], heardIndex >= 0 { pairs.append((bookIndex, heardIndex)) }
        }
        pairs.sort { $0.book < $1.book }
        return longestIncreasing(pairs, minimumSeparation: length)
    }

    /// Largest set of pairs with both indices increasing, and runs that do not overlap.
    private static func longestIncreasing(
        _ pairs: [(book: Int, heard: Int)], minimumSeparation: Int
    ) -> [(book: Int, heard: Int)] {
        guard !pairs.isEmpty else { return [] }
        var tails: [Int] = []
        var previous = [Int](repeating: -1, count: pairs.count)
        for (index, pair) in pairs.enumerated() {
            var low = 0
            var high = tails.count
            while low < high {
                let middle = (low + high) / 2
                if pairs[tails[middle]].heard < pair.heard { low = middle + 1 } else { high = middle }
            }
            if low > 0 { previous[index] = tails[low - 1] }
            if low == tails.count { tails.append(index) } else { tails[low] = index }
        }
        var chain: [(book: Int, heard: Int)] = []
        var cursor = tails.last ?? -1
        while cursor >= 0 {
            chain.append(pairs[cursor])
            cursor = previous[cursor]
        }
        chain.reverse()
        // Overlapping runs of one stretch are the same match seen twice; keep the first.
        var kept: [(book: Int, heard: Int)] = []
        for pair in chain {
            if let last = kept.last, pair.book < last.book + minimumSeparation || pair.heard < last.heard + minimumSeparation {
                continue
            }
            kept.append(pair)
        }
        return kept
    }

    // MARK: - Times

    /// A time for every word: the transcript's where a word matched, and a share of
    /// the stretch between its neighbours, by letters, where it did not.
    private static func wordTimes(
        book: BookWords, documents: [AlignmentBuilder.Document], matches: [Int32], heardTimes: [UInt32],
        durationMs: UInt32
    ) -> [UInt32] {
        let count = book.count
        // Letters before each word, so a long word takes longer than a short one.
        var weight = [UInt64](repeating: 0, count: count + 1)
        var wordIndex = 0
        for document in documents {
            let words = BookWords.words(in: document.text.text)
            for (position, word) in words.enumerated() {
                let next = position + 1 < words.count ? Int(words[position + 1].start) : document.text.text.count
                weight[wordIndex + 1] = weight[wordIndex] + UInt64(max(next - Int(word.start), 1))
                wordIndex += 1
            }
        }

        var times = [UInt32](repeating: 0, count: count)
        let matched = (0..<count).filter { matches[$0] >= 0 }
        guard let first = matched.first, let last = matched.last else { return times }

        func time(of index: Int) -> UInt64 { UInt64(heardTimes[Int(matches[index])]) }

        // Between two matched words. Words nobody matched are spread over the stretch by letters,
        // unless the stretch is far longer than they could take at the narrator's pace. That is a
        // pause (music, the gap before a chapter), and recognisers tend to miss the first words
        // after one, so the words go just before the next matched word and the pause sits before them.
        let bookPace = Double(max(time(of: last), time(of: first) + 1) - time(of: first))
            / Double(max(weight[last] - weight[first], 1))
        for (low, high) in zip(matched, matched.dropFirst()) {
            let start = time(of: low)
            let end = max(time(of: high), start)
            let span = weight[high] - weight[low]
            let expected = Double(span) * bookPace
            let pause = Double(end - start) > expected * 2 + 3_000
            for index in low...high {
                if span == 0 {
                    times[index] = UInt32(start)
                } else if pause {
                    // Across a chapter boundary the words before it belong to the speech before the
                    // pause, and the words after it to the speech after.
                    let crossesChapter = book.positions[low].spine != book.positions[high].spine
                    if crossesChapter, book.positions[index].spine == book.positions[low].spine {
                        let placed = Double(start) + Double(weight[index] - weight[low]) * bookPace
                        times[index] = UInt32(min(placed, Double(end)))
                    } else {
                        let placed = Double(end) - Double(weight[high] - weight[index]) * bookPace
                        times[index] = UInt32(max(placed, Double(start)))
                    }
                } else {
                    times[index] = UInt32(start + (end - start) * (weight[index] - weight[low]) / span)
                }
            }
        }
        // Narration speed near each end of the matched stretch, in milliseconds per letter, so the
        // words outside it can be placed as if the narrator carried on at the same pace.
        func pace(from low: Int, to high: Int) -> Double? {
            guard high > low, weight[high] > weight[low] else { return nil }
            let elapsed = Double(time(of: high)) - Double(time(of: low))
            return elapsed > 0 ? elapsed / Double(weight[high] - weight[low]) : nil
        }
        let sample = 200
        let overall = Double(durationMs) / Double(max(weight[count], 1))

        // Before the first match. Where running the pace backwards stays inside the recording the
        // words are placed there; text the narrator never read (a foreword, a table of contents)
        // would land before the start, so it is held at time zero, and the map shows the start of
        // the narration rather than the front matter.
        let firstTime = Double(time(of: first))
        let backwards = pace(from: first, to: matched[min(sample, matched.count - 1)]) ?? overall
        for index in 0..<first {
            let placed = firstTime - Double(weight[first] - weight[index]) * backwards
            times[index] = UInt32(max(placed, 0))
        }
        // After the last match, likewise forwards, up to the end of the recording.
        let lastTime = Double(time(of: last))
        let forwards = pace(from: matched[max(matched.count - 1 - sample, 0)], to: last) ?? overall
        if last + 1 < count {
            for index in (last + 1)..<count {
                let placed = lastTime + Double(weight[index] - weight[last]) * forwards
                times[index] = UInt32(min(max(placed, lastTime), Double(max(durationMs, UInt32(lastTime)))))
            }
        }
        return times
    }

    // MARK: - Entries

    /// Keeps only the words a reader of the map needs: those where the line to the next one would be wrong.
    /// Every document's first word is kept, since the map interpolates only inside one document.
    private static func simplify(book: BookWords, times: [UInt32], settings: Settings) -> [AlignmentMap.Entry] {
        let count = book.count
        var entries: [AlignmentMap.Entry] = []
        var anchor = 0
        entries.append(.init(startMs: times[0], position: book.positions[0]))
        while anchor < count - 1 {
            var end = anchor + 1
            let spine = book.positions[anchor].spine
            // Extend while every word in between stays near the line from the anchor to `end`.
            while end + 1 < count, end + 1 - anchor <= settings.maxSegmentWords,
                  book.positions[end + 1].spine == spine,
                  fits(anchor: anchor, end: end + 1, book: book, times: times, tolerance: settings.toleranceMs) {
                end += 1
            }
            entries.append(.init(startMs: times[end], position: book.positions[end]))
            anchor = end
        }
        // Times must never run backwards, whatever the matches did.
        var floor: UInt32 = 0
        for index in entries.indices {
            floor = max(floor, entries[index].startMs)
            entries[index].startMs = floor
        }
        return entries
    }

    private static func fits(anchor: Int, end: Int, book: BookWords, times: [UInt32], tolerance: UInt32) -> Bool {
        let start = book.positions[anchor]
        let finish = book.positions[end]
        guard finish.offset > start.offset else { return false }
        let span = UInt64(finish.offset - start.offset)
        let total = UInt64(times[end] >= times[anchor] ? times[end] - times[anchor] : 0)
        for index in (anchor + 1)..<end {
            let predicted = UInt64(times[anchor]) + total * UInt64(book.positions[index].offset - start.offset) / span
            let actual = UInt64(times[index])
            if (predicted > actual ? predicted - actual : actual - predicted) > UInt64(tolerance) { return false }
        }
        return true
    }

    // MARK: - Checking

    /// Hides a run of matched words, predicts it from the match before and after, and measures the miss.
    /// Done all through the book, it says how a stretch that could not be matched is likely to be placed.
    private static func blockErrors(book: BookWords, matches: [Int32], heardTimes: [UInt32]) -> [UInt32] {
        let matched = (0..<book.count).filter { matches[$0] >= 0 }
        let block = 30
        guard matched.count > block * 3 else { return [] }
        var errors: [UInt32] = []
        var start = block
        while start + block * 2 < matched.count {
            let before = matched[start - 1]
            let after = matched[start + block]
            let t0 = UInt64(heardTimes[Int(matches[before])])
            let t1 = max(UInt64(heardTimes[Int(matches[after])]), t0)
            let span = Double(after - before)
            for offset in stride(from: 0, to: block, by: 5) {
                let index = matched[start + offset]
                let predicted = Double(t0) + Double(t1 - t0) * Double(index - before) / max(span, 1)
                let actual = Double(heardTimes[Int(matches[index])])
                errors.append(UInt32(abs(predicted - actual)))
            }
            start += block * 8
        }
        return errors
    }

    private static func longestGapMs(matches: [Int32], heardTimes: [UInt32]) -> UInt32 {
        var previous: UInt32?
        var longest: UInt32 = 0
        for match in matches where match >= 0 {
            let time = heardTimes[Int(match)]
            if let previous, time > previous { longest = max(longest, time - previous) }
            previous = time
        }
        return longest
    }
}
