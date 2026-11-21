import Foundation
import ReadiumShared

/// Turns an EPUB into the plain text of what the reader has already read.
///
/// Catch Me Up needs the text *before* the reader's place and nothing after
/// it, so this walks the book backwards from the current position and stops as
/// soon as it has enough. A long book is never read end to end.
public enum EPUBChapterText {
    /// One reading-order document: where it starts in the book (0...1, on the
    /// same scale Readium reports the reader's own progression) and its text.
    public struct Section: Sendable, Equatable {
        public let start: Double
        public let text: String

        public init(start: Double, text: String) {
            self.start = start
            self.text = text
        }
    }

    /// The sections the reader has reached, as chapters ready for `CatchMeUp`.
    ///
    /// `sections` must be in reading order. A section ends where the next one
    /// starts, and the last one at the end of the book. Sections with no text
    /// (a cover, a page of pictures) are dropped, so they cannot use up a
    /// slot that a real chapter should have had.
    public static func chapters(from sections: [Section]) -> [CatchMeUp.Chapter] {
        var chapters: [CatchMeUp.Chapter] = []
        for (index, section) in sections.enumerated() {
            let end = index + 1 < sections.count ? sections[index + 1].start : 1
            let text = section.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            chapters.append(CatchMeUp.Chapter(
                title: nil,
                text: text,
                startProgression: section.start,
                endProgression: max(end, section.start)
            ))
        }
        return chapters
    }

    /// Reads the text the reader has got through, newest last, until there is
    /// about `characters` of it. Returns the recent chapters, not the whole book.
    @MainActor
    public static func recentChapters(
        in publication: Publication,
        upTo progression: Double,
        characters: Int
    ) async -> [CatchMeUp.Chapter] {
        let order = publication.readingOrder
        guard !order.isEmpty else { return [] }

        // Without positions there is no honest way to say where a document
        // sits in the book, and guessing could hand the model text from past
        // the reader's place. No recap is better than a spoiler.
        guard let positions = await Self.positions(of: Handle(publication: publication)),
              positions.contains(where: { !$0.isEmpty })
        else { return [] }
        let starts = Self.starts(positions: positions, count: order.count)
        let position = min(max(progression, 0), 1)

        // Walk back from the last document the reader has entered.
        guard var index = starts.lastIndex(where: { $0 < position }) ?? (position > 0 ? 0 : nil)
        else { return [] }

        var gathered: [Section] = []
        var total = 0
        while index >= 0, total < characters {
            let text = await Self.text(of: order[index], in: publication)
            total += text.count
            gathered.append(Section(start: starts[index], text: text))
            index -= 1
        }
        gathered.reverse()

        // The next section's start closes the last one we read. Keep it, so the
        // chapter the reader is inside is cut at their place rather than whole.
        let following = index + gathered.count + 1
        if following < order.count {
            gathered.append(Section(start: starts[following], text: ""))
        }
        return chapters(from: gathered)
    }

    /// `Publication` is not `Sendable`, and this is an async call that would
    /// carry it across an isolation boundary. The wrapper is for the one call,
    /// which only reads; the compiler cannot see that. Same shape as
    /// `ReaderController.locate`.
    private struct Handle: @unchecked Sendable {
        let publication: Publication
    }

    private nonisolated static func positions(of handle: Handle) async -> [[Locator]]? {
        try? await handle.publication.positionsByReadingOrder().get()
    }

    /// Each document's start. Readium reports positions per document; the
    /// first one's total progression is where that document begins. A document
    /// with none inherits the previous one's start, so the list stays in order.
    static func starts(positions: [[Locator]], count: Int) -> [Double] {
        var starts: [Double] = []
        var previous = 0.0
        for index in 0..<count {
            let first = index < positions.count
                ? positions[index].compactMap { $0.locations.totalProgression }.min()
                : nil
            let value = max(first ?? previous, previous)
            starts.append(value)
            previous = value
        }
        return starts
    }

    @MainActor
    private static func text(of link: Link, in publication: Publication) async -> String {
        guard let html = await Self.html(of: link, in: Handle(publication: publication)) else { return "" }
        return plainText(fromHTML: html)
    }

    /// Reads one document. The `Resource` never leaves this function, which is
    /// what keeps the non-`Sendable` publication from being sent anywhere.
    private nonisolated static func html(of link: Link, in handle: Handle) async -> String? {
        guard let resource = handle.publication.get(link) else { return nil }
        return try? await resource.read().asString().get()
    }

    // MARK: - HTML to text

    /// The readable text of an XHTML document: markup removed, paragraphs kept
    /// apart, entities decoded. Small on purpose — a book's chapters use a
    /// narrow slice of HTML, and the model only needs the words.
    public static func plainText(fromHTML html: String) -> String {
        var text = html

        // Drop whole elements whose content is never prose.
        for tag in ["head", "script", "style", "svg"] {
            text = text.replacingOccurrences(
                of: "<\(tag)\\b[^>]*>[\\s\\S]*?</\(tag)>",
                with: " ",
                options: [.regularExpression, .caseInsensitive]
            )
        }
        text = text.replacingOccurrences(of: "<!--[\\s\\S]*?-->", with: " ", options: .regularExpression)

        // Block ends become paragraph breaks; line breaks stay line breaks.
        text = text.replacingOccurrences(
            of: "</(p|div|h[1-6]|li|blockquote|tr|section|article)\\s*>",
            with: "\n\n",
            options: [.regularExpression, .caseInsensitive]
        )
        text = text.replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)

        text = decodeEntities(text)

        // Collapse the whitespace the markup's own indentation left behind.
        text = text.replacingOccurrences(of: "[ \\t\\x{00A0}]+", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: " ?\\n ?", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
        "mdash": "—", "ndash": "–", "hellip": "…", "lsquo": "‘", "rsquo": "’",
        "ldquo": "“", "rdquo": "”",
    ]

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = ""
        var remainder = text[...]
        while let ampersand = remainder.firstIndex(of: "&") {
            result += remainder[remainder.startIndex..<ampersand]
            let afterAmpersand = remainder.index(after: ampersand)
            guard let semicolon = remainder[afterAmpersand...].firstIndex(of: ";"),
                  remainder.distance(from: afterAmpersand, to: semicolon) <= 8
            else {
                result.append("&")
                remainder = remainder[afterAmpersand...]
                continue
            }
            let name = String(remainder[afterAmpersand..<semicolon])
            if let decoded = namedEntities[name.lowercased()] {
                result += decoded
            } else if name.hasPrefix("#"), let scalar = Self.scalar(fromNumeric: name) {
                result.unicodeScalars.append(scalar)
            } else {
                // Unknown: leave it as the author wrote it.
                result += "&\(name);"
            }
            remainder = remainder[remainder.index(after: semicolon)...]
        }
        result += remainder
        return result
    }

    private static func scalar(fromNumeric name: String) -> Unicode.Scalar? {
        let digits = name.dropFirst()
        let value: UInt32? = if digits.first == "x" || digits.first == "X" {
            UInt32(digits.dropFirst(), radix: 16)
        } else {
            UInt32(digits, radix: 10)
        }
        return value.flatMap(Unicode.Scalar.init)
    }
}
