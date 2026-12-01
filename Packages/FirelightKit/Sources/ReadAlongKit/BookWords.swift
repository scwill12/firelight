import Foundation

/// The words of a book, normalised the way a speech recogniser's output is,
/// each remembering where it sits in the text.
///
/// Matching what was *said* against what was *printed* needs both sides in one
/// form: lower case, no accents, no punctuation. "Don't" and "dont" are one
/// word; "well-known" is two, because recognisers differ on whether to join it
/// and splitting on both sides makes that stop mattering.
public struct BookWords: Sendable {
    /// One hash per word. Hashes are only compared inside one process, so the
    /// per-launch seed of `Hashable` is fine.
    public let hashes: [Int]
    /// Where each word begins.
    public let positions: [TextPosition]

    public var count: Int { hashes.count }

    public init(documents: [AlignmentBuilder.Document]) {
        var hashes: [Int] = []
        var positions: [TextPosition] = []
        for document in documents {
            for word in Self.words(in: document.text.text) {
                hashes.append(word.hash)
                positions.append(TextPosition(spine: document.spine, offset: word.start))
            }
        }
        self.hashes = hashes
        self.positions = positions
    }

    /// Index of the last word that begins at or before `position`, or nil for an empty book.
    public func index(at position: TextPosition) -> Int? {
        guard !positions.isEmpty else { return nil }
        var low = 0
        var high = positions.count - 1
        var found = 0
        while low <= high {
            let middle = (low + high) / 2
            if positions[middle] <= position {
                found = middle
                low = middle + 1
            } else {
                high = middle - 1
            }
        }
        return found
    }

    // MARK: - Tokenising

    /// The normalised words of spoken or printed text, in order.
    public static func normalisedWords(in text: String) -> [String] {
        words(in: Array(text.unicodeScalars)).map(\.text)
    }

    struct Word {
        var text: String
        var start: UInt32
        var hash: Int { text.hashValue }
    }

    static func words(in scalars: [Unicode.Scalar]) -> [Word] {
        var result: [Word] = []
        var current = String.UnicodeScalarView()
        var start: UInt32 = 0

        func flush() {
            guard !current.isEmpty else { return }
            let folded = String(current)
                .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            if !folded.isEmpty { result.append(Word(text: folded, start: start)) }
            current = String.UnicodeScalarView()
        }

        for (index, scalar) in scalars.enumerated() {
            if scalar.properties.isAlphabetic || scalar.properties.numericType != nil {
                if current.isEmpty { start = UInt32(index) }
                current.append(scalar)
            } else if isApostrophe(scalar), !current.isEmpty {
                // "don't" is one word; an apostrophe is dropped, not a break.
                continue
            } else {
                flush()
            }
        }
        flush()
        return result
    }

    private static func isApostrophe(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "'" || scalar == "\u{2019}" || scalar == "\u{02BC}"
    }
}
