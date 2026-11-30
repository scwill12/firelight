import Foundation

/// Finds where sentences begin in a document's visible text.
///
/// Good enough to be a unit of timing, not a linguist: the map only has to put
/// a page turn within a sentence of the right place, so an occasional missed
/// or extra split costs nothing. The rules are the ones that matter in prose:
/// a sentence ends at `.`, `!`, `?` or `…` (plus any closing quote or bracket)
/// followed by a space, never inside a block, and not after an abbreviation or
/// an initial.
public enum SentenceSplitter {
    private static let terminators: Set<Unicode.Scalar> = [".", "!", "?", "…"]
    private static let closers: Set<Unicode.Scalar> = ["\"", "'", "”", "’", ")", "]", "»", "›"]
    private static let abbreviations: Set<String> = [
        "mr", "mrs", "ms", "dr", "st", "jr", "sr", "vs", "etc", "prof", "mt", "gen", "col", "capt",
        "lt", "sgt", "rev", "hon", "no", "fig", "e.g", "i.e", "approx", "inc", "ltd", "co",
    ]

    /// Offsets of the first character of each sentence, ascending.
    public static func starts(in text: [Unicode.Scalar], blockBoundaries: [UInt32]) -> [UInt32] {
        guard !text.isEmpty else { return [] }
        var starts: [UInt32] = []
        let boundaries = Set(blockBoundaries)

        var index = 0
        var atSentenceStart = true
        while index < text.count {
            let scalar = text[index]
            if boundaries.contains(UInt32(index)) { atSentenceStart = true }

            if atSentenceStart {
                if scalar.properties.isWhitespace {
                    index += 1
                    continue
                }
                starts.append(UInt32(index))
                atSentenceStart = false
            }

            if terminators.contains(scalar), endsSentence(text, terminatorAt: index) {
                index += 1
                while index < text.count, closers.contains(text[index]) { index += 1 }
                atSentenceStart = true
                continue
            }
            index += 1
        }
        return starts
    }

    private static func endsSentence(_ text: [Unicode.Scalar], terminatorAt index: Int) -> Bool {
        // `...` and `?!` are one ending, decided at the last mark.
        var next = index + 1
        if next < text.count, terminators.contains(text[next]) { return false }
        while next < text.count, closers.contains(text[next]) { next += 1 }
        // A sentence ends before whitespace, or at the end of the text.
        guard next >= text.count || text[next].properties.isWhitespace else { return false }

        if text[index] == "." {
            // The word the full stop belongs to.
            var wordStart = index
            while wordStart > 0, !text[wordStart - 1].properties.isWhitespace,
                  !closers.contains(text[wordStart - 1]), text[wordStart - 1] != "(" {
                wordStart -= 1
            }
            let word = String(String.UnicodeScalarView(text[wordStart..<index])).lowercased()
            if abbreviations.contains(word) { return false }
            // An initial: one capital letter, as in "J. R. R. Tolkien".
            if word.unicodeScalars.count == 1, let letter = word.unicodeScalars.first,
               letter.properties.isAlphabetic, text[wordStart].properties.isUppercase {
                return false
            }
            // A lower-case word next means the stop was not the end.
            var after = next
            while after < text.count, text[after].properties.isWhitespace { after += 1 }
            if after < text.count, text[after].properties.isLowercase { return false }
        }
        return true
    }
}
