import Foundation

/// Checks that the reader and the phone count the text the same way.
///
/// Everything in the map is a position: a document and a number of visible
/// characters into it. The reader turns that number into a page with its own
/// count, the phone made it with another implementation of the same rule, and
/// if they ever disagree (an entity one side expands and the other does not) the
/// page is wrong by however far the difference has grown, and nothing else in
/// the system can see it. So each time the reader draws a page it also says
/// what the first two words are, and the phone looks at its own text where that
/// page begins.
public struct PageTextCheck: Sendable {
    public enum Outcome: Sendable, Equatable {
        /// One of the reader's words is where the phone's text has it.
        case agrees
        /// Neither is. The two count the text differently.
        case disagrees
        /// Nothing to compare: the page began with a picture, or there is no text for that document.
        case unknown
    }

    /// The same hash the firmware computes: FNV-1a over the word's ASCII letters
    /// and digits, lower-cased, skipping everything else. Zero when nothing was left to hash.
    public static func wordHash<S: Sequence>(_ scalars: S) -> UInt32 where S.Element == Unicode.Scalar {
        var hash: UInt32 = 2_166_136_261
        var any = false
        for scalar in scalars {
            var value = scalar.value
            guard value < 128 else { continue }
            if value >= 65, value <= 90 { value += 32 }
            guard (value >= 97 && value <= 122) || (value >= 48 && value <= 57) else { continue }
            hash = (hash ^ value) &* 16_777_619
            any = true
        }
        return any ? hash : 0
    }

    /// For each document, where each whitespace-separated word begins and its hash.
    private let words: [UInt16: [(start: UInt32, hash: UInt32)]]

    public init(documents: [AlignmentBuilder.Document]) {
        var byDocument: [UInt16: [(start: UInt32, hash: UInt32)]] = [:]
        for document in documents {
            var list: [(start: UInt32, hash: UInt32)] = []
            let text = document.text.text
            var index = 0
            while index < text.count {
                while index < text.count, text[index].properties.isWhitespace { index += 1 }
                let start = index
                while index < text.count, !text[index].properties.isWhitespace { index += 1 }
                guard index > start else { continue }
                let word = text[start..<index]
                let hash = Self.wordHash(word)
                if hash != 0 { list.append((UInt32(start), hash)) }
                // "well-known" may be laid out as "well-" then "known" across two lines.
                var partStart = start
                for position in start..<index where Self.isDash(text[position]) {
                    if position > partStart {
                        let part = Self.wordHash(text[partStart..<position])
                        if part != 0, partStart != start { list.append((UInt32(partStart), part)) }
                    }
                    partStart = position + 1
                }
                if partStart > start, partStart < index {
                    let tail = Self.wordHash(text[partStart..<index])
                    if tail != 0 { list.append((UInt32(partStart), tail)) }
                }
            }
            byDocument[document.spine] = list
        }
        words = byDocument
    }

    private static func isDash(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "-" || scalar == "\u{2010}" || scalar == "\u{2011}" || scalar == "\u{2013}" || scalar == "\u{2014}"
    }

    /// How far before and after the reported offset a word may begin and still count.
    /// A page starts at a line, which may begin with a few characters of
    /// whitespace or an opening quote; sixty characters after it is a dozen words.
    private static let before: UInt32 = 12
    /// The first word of a page must begin soon after the offset, the second a little later.
    private static let afterFirst: UInt32 = 30
    private static let afterSecond: UInt32 = 60

    public func check(_ page: DeviceMessage.PageText) -> Outcome {
        guard page.first != 0 || page.second != 0, let list = words[page.position.spine], !list.isEmpty else {
            return .unknown
        }
        let offset = UInt64(page.position.offset)   // from the radio: never trust it not to be huge
        let low = offset > UInt64(Self.before) ? offset - UInt64(Self.before) : 0
        // Binary search for the first word at or after `low`.
        var lower = 0
        var upper = list.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if UInt64(list[middle].start) < low { lower = middle + 1 } else { upper = middle }
        }
        var index = lower
        while index < list.count, UInt64(list[index].start) <= offset + UInt64(Self.afterSecond) {
            let word = list[index]
            if page.first != 0, word.hash == page.first, UInt64(word.start) <= offset + UInt64(Self.afterFirst) {
                return .agrees
            }
            if page.second != 0, word.hash == page.second { return .agrees }
            index += 1
        }
        return .disagrees
    }
}

/// A running tally of how the reader's pages have compared with the phone's text.
public struct PageAgreement: Sendable, Equatable {
    public enum Verdict: Sendable, Equatable {
        /// Not enough pages seen yet to say.
        case unknown
        case agrees
        /// Several of the latest pages did not match.
        case disagrees
    }

    private var recent: [Bool] = []
    public private(set) var checked = 0
    public private(set) var agreed = 0

    private static let window = 8
    private static let enough = 3

    public init() {}

    public mutating func record(_ outcome: PageTextCheck.Outcome) {
        guard outcome != .unknown else { return }
        let ok = outcome == .agrees
        checked += 1
        if ok { agreed += 1 }
        recent.append(ok)
        if recent.count > Self.window { recent.removeFirst(recent.count - Self.window) }
    }

    /// Disagreement is called when at least half of the last few pages failed,
    /// which one odd page (a drop cap, a hyphenated word at the top) cannot do alone.
    public var verdict: Verdict {
        guard recent.count >= Self.enough else { return .unknown }
        let failures = recent.filter { !$0 }.count
        return failures * 2 >= recent.count ? .disagrees : .agrees
    }
}
