import Foundation

/// One word a recogniser heard, with when it was said.
public struct TimedWord: Sendable, Equatable, Codable {
    public var text: String
    /// Milliseconds from the start of the clip.
    public var startMs: UInt32

    public init(text: String, startMs: UInt32) {
        self.text = text
        self.startMs = startMs
    }
}

/// A moment of the audio and the place in the book the narrator is reading at it.
public struct Fix: Sendable, Equatable, Codable {
    public var timeMs: UInt32
    public var wordIndex: Int
    public var position: TextPosition
    /// Which clip of the sampling plan this came from.
    public var clip: Int

    public init(timeMs: UInt32, wordIndex: Int, position: TextPosition, clip: Int) {
        self.timeMs = timeMs
        self.wordIndex = wordIndex
        self.position = position
        self.clip = clip
    }
}

/// Finds a few seconds of recognised speech in the printed text.
///
/// Recognisers are good, not perfect: they drop a word, mishear another, write
/// "1984" where the book has "nineteen eighty-four". So nothing here needs a
/// whole clip to agree. Three consecutive words that appear in the book vote
/// for a *diagonal* (book index minus transcript index), and the clip is placed
/// where most votes agree. It is accepted only when enough of the clip is
/// explained and no second place in the search window explains it nearly as well,
/// because a book repeats itself ("he said that he would") and a wrong match
/// that looks plausible is worse than none.
public struct TranscriptMatcher: Sendable {
    public struct Settings: Sendable, Equatable {
        /// Fewest transcript words that must be explained by the match.
        public var minimumMatchedWords = 9
        /// Fraction of the clip's words that must be explained.
        public var minimumMatchedFraction = 0.5
        /// The best place must have at least this many times the votes of any
        /// place not next to it.
        public var uniquenessRatio = 2.0

        public init() {}
    }

    /// Where the matched stretch begins and ends.
    public struct Match: Sendable, Equatable {
        public var first: (timeMs: UInt32, wordIndex: Int)
        public var last: (timeMs: UInt32, wordIndex: Int)
        public var matchedWords: Int
        public var transcriptWords: Int

        public static func == (lhs: Match, rhs: Match) -> Bool {
            lhs.first == rhs.first && lhs.last == rhs.last
                && lhs.matchedWords == rhs.matchedWords && lhs.transcriptWords == rhs.transcriptWords
        }
    }

    private let book: BookWords
    private let settings: Settings
    /// Hash of three consecutive words -> where they begin, ascending.
    private let trigrams: [Int: [Int32]]

    public init(book: BookWords, settings: Settings = Settings()) {
        self.book = book
        self.settings = settings
        var index: [Int: [Int32]] = [:]
        let hashes = book.hashes
        if hashes.count >= 3 {
            index.reserveCapacity(hashes.count)
            for position in 0..<(hashes.count - 2) {
                index[Self.key(hashes[position], hashes[position + 1], hashes[position + 2]), default: []]
                    .append(Int32(truncatingIfNeeded: position))
            }
        }
        trigrams = index
    }

    private static func key(_ a: Int, _ b: Int, _ c: Int) -> Int {
        var hasher = Hasher()
        hasher.combine(a)
        hasher.combine(b)
        hasher.combine(c)
        return hasher.finalize()
    }

    /// - Parameters:
    ///   - words: what was heard, in order, with clip-relative times.
    ///   - clipStartMs: where the clip begins in book time.
    ///   - searchRange: the stretch of the book's words to look in.
    public func match(words: [TimedWord], clipStartMs: UInt32, searchRange: Range<Int>) -> Match? {
        // Normalise the transcript the way the book was, so "Don't" and "dont" agree.
        var heard: [(hash: Int, startMs: UInt32)] = []
        for word in words {
            for piece in BookWords.normalisedWords(in: word.text) {
                heard.append((piece.hashValue, word.startMs))
            }
        }
        guard heard.count >= 3 else { return nil }

        let lower = max(searchRange.lowerBound, 0)
        let upper = min(searchRange.upperBound, book.count)
        guard lower < upper else { return nil }

        // Every (transcript index, book index) pair of agreeing trigrams.
        var pairs: [(heard: Int, book: Int)] = []
        for i in 0..<(heard.count - 2) {
            let key = Self.key(heard[i].hash, heard[i + 1].hash, heard[i + 2].hash)
            guard let places = trigrams[key] else { continue }
            for place in places {
                let index = Int(place)
                if index >= lower, index < upper { pairs.append((i, index)) }
            }
        }
        guard !pairs.isEmpty else { return nil }

        // Vote on the diagonal, in buckets so a dropped word does not split the vote.
        let bucketWidth = 8
        var votes: [Int: Int] = [:]
        for pair in pairs {
            votes[Self.bucket(pair.book - pair.heard, width: bucketWidth), default: 0] += 1
        }
        guard let best = votes.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }) else { return nil }
        let nearBest = (best.key - 1)...(best.key + 1)
        let rival = votes.filter { !nearBest.contains($0.key) }.values.max() ?? 0
        let bestVotes = (best.key - 1...best.key + 1).reduce(0) { $0 + (votes[$1] ?? 0) }
        guard Double(bestVotes) >= settings.uniquenessRatio * Double(rival) else { return nil }

        // The agreeing pairs, kept in an order the text could really have.
        let chosen = pairs.filter { nearBest.contains(Self.bucket($0.book - $0.heard, width: bucketWidth)) }
            // Book index descending within one transcript word, so a strictly increasing run can
            // use at most one place per word without discarding a valid chain.
            .sorted { $0.heard != $1.heard ? $0.heard < $1.heard : $0.book > $1.book }
        let chain = Self.longestIncreasing(chosen)
        guard let firstPair = chain.first, let lastPair = chain.last else { return nil }

        // Words explained: each trigram covers three, overlapping ones count once.
        var covered = Set<Int>()
        for pair in chain { covered.formUnion(pair.heard..<(pair.heard + 3)) }
        let matched = covered.count
        guard matched >= settings.minimumMatchedWords,
              Double(matched) >= settings.minimumMatchedFraction * Double(heard.count)
        else { return nil }

        func time(_ heardIndex: Int) -> UInt32 { clipStartMs &+ heard[heardIndex].startMs }
        return Match(
            first: (time(firstPair.heard), firstPair.book),
            last: (time(lastPair.heard + 2), lastPair.book + 2),
            matchedWords: matched,
            transcriptWords: heard.count
        )
    }

    private static func bucket(_ diagonal: Int, width: Int) -> Int {
        // Floor division, so negative diagonals bucket the same way as positive ones.
        diagonal >= 0 ? diagonal / width : -((-diagonal + width - 1) / width)
    }

    /// Longest run with both indices strictly increasing.
    static func longestIncreasing(_ pairs: [(heard: Int, book: Int)]) -> [(heard: Int, book: Int)] {
        guard !pairs.isEmpty else { return [] }
        var tails: [Int] = []          // index into `pairs` of the best tail of each length
        var previous = [Int](repeating: -1, count: pairs.count)
        for (index, pair) in pairs.enumerated() {
            var low = 0
            var high = tails.count
            while low < high {
                let middle = (low + high) / 2
                if pairs[tails[middle]].book < pair.book { low = middle + 1 } else { high = middle }
            }
            if low > 0 { previous[index] = tails[low - 1] }
            if low == tails.count { tails.append(index) } else { tails[low] = index }
        }
        var chain: [(heard: Int, book: Int)] = []
        var cursor = tails.last ?? -1
        while cursor >= 0 {
            chain.append(pairs[cursor])
            cursor = previous[cursor]
        }
        return chain.reversed()
    }
}
