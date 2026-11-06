import Foundation

/// How a title is *shown*. Never how it is stored, searched or matched: the
/// cache keeps what the server said, and `EditionMatching` has its own, more
/// aggressive, folding.
///
/// Audiobook publishers put the edition in the title. "Iron Gold (Dramatized
/// Adaptation)" is a book called Iron Gold, in a particular edition, and on a
/// shelf the edition pushes the real name off the end of the line as "Iron
/// Gold (Dramatiz…". Moving it to a caption keeps both.
public enum TitleCleaning {
    public struct Parts: Sendable, Equatable {
        public let title: String
        /// The edition note, without its brackets, or nil.
        public let note: String?
    }

    /// Words that make a bracketed ending an edition note rather than part of
    /// the name. A bracket that holds anything else — "(Book One)", "(1984)",
    /// "[Redacted]" — is left exactly where it is.
    private static let editionWords: Set<String> = [
        "unabridged", "abridged", "dramatized", "dramatised", "adaptation",
        "audiobook", "audio", "ebook", "epub", "novel", "movie", "tie-in",
        "edition", "annotated", "illustrated", "special", "anniversary",
        "revised", "updated", "reissue", "graphicaudio", "full-cast", "full",
        "cast", "performance", "radio", "drama", "production",
    ]

    public static func parts(of title: String) -> Parts {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let closers: [Character: Character] = ["(": ")", "[": "]"]
        guard let last = trimmed.last, closers.values.contains(last),
              let openIndex = trimmed.lastIndex(where: { closers.keys.contains($0) }),
              closers[trimmed[openIndex]] == last
        else { return Parts(title: trimmed, note: nil) }

        let inner = trimmed[trimmed.index(after: openIndex)..<trimmed.index(before: trimmed.endIndex)]
        let words = inner.lowercased()
            .split(whereSeparator: { !$0.isLetter && $0 != "-" })
            .map(String.init)
        // Every word must be an edition word, so "(A Novel of Mars)" survives.
        guard !words.isEmpty, words.allSatisfy(editionWords.contains) else {
            return Parts(title: trimmed, note: nil)
        }

        let head = trimmed[..<openIndex].trimmingCharacters(in: .whitespacesAndNewlines)
        // Never reduce a title to nothing.
        guard !head.isEmpty else { return Parts(title: trimmed, note: nil) }
        return Parts(title: head, note: inner.trimmingCharacters(in: .whitespaces))
    }
}

public extension LibraryItemSummary {
    /// The name to show, with a trailing edition note moved out of the way.
    var displayTitle: String { TitleCleaning.parts(of: title).title }
    /// "Dramatized Adaptation", or nil.
    var editionNote: String? { TitleCleaning.parts(of: title).note }
}
