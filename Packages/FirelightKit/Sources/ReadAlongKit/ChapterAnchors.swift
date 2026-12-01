import Foundation

/// Pins an estimated alignment where the audiobook and the ebook are known to
/// agree: the start of each chapter.
///
/// Spreading sentences evenly over the whole recording drifts, because an
/// ebook carries text nobody reads aloud (a table of contents, a copyright
/// page) and an audiobook carries sound with no text (a long intro). Chapter
/// starts are where the two can be matched by name, so each match is an
/// anchor, and the drift can build up only between one chapter and the next.
public enum ChapterAnchors {
    public struct AudioChapter: Sendable, Equatable {
        public var title: String
        public var startMs: UInt32

        public init(title: String, startMs: UInt32) {
            self.title = title
            self.startMs = startMs
        }
    }

    /// One line of the ebook's table of contents, resolved to a place in the text.
    public struct ContentsEntry: Sendable, Equatable {
        public var title: String
        public var position: TextPosition

        public init(title: String, position: TextPosition) {
            self.title = title
            self.position = position
        }
    }

    /// Matches audio chapters to contents entries, in order, and returns one
    /// anchor per match. Both lists must be in book order.
    public static func anchors(audio: [AudioChapter], contents: [ContentsEntry]) -> [AlignmentBuilder.Anchor] {
        var matched = byTitle(audio: audio, contents: contents)
        // Titles that never agree ("Track 01") but come in equal numbers: pair them by position.
        if matched.count * 3 < audio.count, audio.count == contents.count, audio.count > 2 {
            matched = zip(audio, contents).map {
                AlignmentBuilder.Anchor(position: $1.position, timeMs: $0.startMs)
            }
        }
        return enforceOrder(matched)
    }

    private static func byTitle(audio: [AudioChapter], contents: [ContentsEntry]) -> [AlignmentBuilder.Anchor] {
        var result: [AlignmentBuilder.Anchor] = []
        var cursor = 0
        for chapter in audio {
            guard !normalise(chapter.title).isEmpty else { continue }
            var index = cursor
            while index < contents.count {
                if titlesMatch(chapter.title, contents[index].title) {
                    result.append(.init(position: contents[index].position, timeMs: chapter.startMs))
                    cursor = index + 1
                    break
                }
                index += 1
            }
        }
        return result
    }

    /// Drops anything that would run backwards, so the builder never sees an impossible set.
    private static func enforceOrder(_ anchors: [AlignmentBuilder.Anchor]) -> [AlignmentBuilder.Anchor] {
        var kept: [AlignmentBuilder.Anchor] = []
        for anchor in anchors {
            if let last = kept.last, anchor.position <= last.position || anchor.timeMs < last.timeMs { continue }
            kept.append(anchor)
        }
        return kept
    }

    static func titlesMatch(_ first: String, _ second: String) -> Bool {
        let a = normalise(first)
        let b = normalise(second)
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a == b { return true }
        if min(a.count, b.count) >= 4, a.contains(b) || b.contains(a) { return true }

        // "Chapter 5" against "5. The Crossing": the same number, and one side says nothing else.
        if let x = firstNumber(first), let y = firstNumber(second), x == y {
            let rest = { (text: String) in
                normalise(text.filter { !$0.isNumber })
                    .replacingOccurrences(of: "chapter", with: "")
                    .replacingOccurrences(of: "part", with: "")
                    .replacingOccurrences(of: "book", with: "")
            }
            return rest(first).isEmpty || rest(second).isEmpty
        }
        return false
    }

    /// Lower-case letters and digits only, so punctuation and spacing never decide a match.
    static func normalise(_ title: String) -> String {
        String(title.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    static func firstNumber(_ title: String) -> Int? {
        var digits = ""
        for character in title {
            if character.isNumber, character.isASCII {
                digits.append(character)
            } else if !digits.isEmpty {
                break
            }
        }
        return Int(digits)
    }
}
