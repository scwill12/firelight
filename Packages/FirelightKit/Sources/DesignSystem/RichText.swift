import Foundation

/// Turning the HTML Audiobookshelf stores in descriptions into text.
///
/// Publishers' descriptions arrive as HTML — `<b>`, `<i>`, `<br>`, `<p>` —
/// and drawing them as they are shows the listener the tags. A web view is far
/// too heavy for a paragraph, and `NSAttributedString`'s HTML importer is slow,
/// main-thread-only and brings its own serif font. So this reads the small
/// subset that descriptions really use and drops everything else.
///
/// Pure, so every case below is a test and not a thing to notice on a book.
public enum HTMLText {
    /// Plain text: tags gone, entities decoded, paragraphs kept.
    public static func plain(_ html: String) -> String {
        String(attributed(html).characters)
    }

    /// Text with bold and italic kept. Everything else — headings, links,
    /// scripts — is reduced to its words.
    public static func attributed(_ html: String) -> AttributedString {
        var result = AttributedString()
        var bold = 0
        var italic = 0
        var skipDepth = 0           // inside <script> or <style>
        var needsBreak = false      // a block ended; the next text starts a new paragraph
        var listDepth = 0

        func append(_ text: String) {
            guard !text.isEmpty, skipDepth == 0 else { return }
            if needsBreak, !result.characters.isEmpty {
                result.append(AttributedString("\n\n"))
            }
            needsBreak = false
            var piece = AttributedString(text)
            var intent: InlinePresentationIntent = []
            if bold > 0 { intent.insert(.stronglyEmphasized) }
            if italic > 0 { intent.insert(.emphasized) }
            if !intent.isEmpty { piece.inlinePresentationIntent = intent }
            result.append(piece)
        }

        var index = html.startIndex
        var buffer = ""

        func flush() {
            append(decodeEntities(collapseWhitespace(buffer)))
            buffer = ""
        }

        while index < html.endIndex {
            let character = html[index]
            guard character == "<", let close = html[index...].firstIndex(of: ">") else {
                buffer.append(character)
                index = html.index(after: index)
                continue
            }
            let rawTag = String(html[html.index(after: index)..<close])
            index = html.index(after: close)

            // A lone "<" in prose ("a < b") has no tag name; keep it as text.
            guard let tag = Tag(rawTag) else {
                buffer.append("<" + rawTag + ">")
                continue
            }
            flush()

            switch tag.name {
            case "script", "style":
                skipDepth += tag.isClosing ? -1 : (tag.isSelfClosing ? 0 : 1)
                skipDepth = max(skipDepth, 0)
            case "b", "strong":
                bold = max(0, bold + (tag.isClosing ? -1 : 1))
            case "i", "em":
                italic = max(0, italic + (tag.isClosing ? -1 : 1))
            case "br":
                if skipDepth == 0 { result.append(AttributedString("\n")) }
            case "p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote":
                needsBreak = !result.characters.isEmpty
                if tag.name.hasPrefix("h") { bold = max(0, bold + (tag.isClosing ? -1 : 1)) }
            case "ul", "ol":
                listDepth = max(0, listDepth + (tag.isClosing ? -1 : 1))
                needsBreak = !result.characters.isEmpty
            case "li":
                if !tag.isClosing {
                    if !result.characters.isEmpty, !result.characters.last.map({ $0 == "\n" })! {
                        result.append(AttributedString("\n"))
                    }
                    needsBreak = false
                    append("• ")
                }
            default:
                break
            }
        }
        flush()

        return trimmed(result)
    }

    // MARK: - Pieces

    private struct Tag {
        let name: String
        let isClosing: Bool
        let isSelfClosing: Bool

        init?(_ raw: String) {
            // A tag name follows "<" immediately. "a < b" has a space there,
            // which makes it a comparison in prose, not a tag.
            guard let first = raw.first, !first.isWhitespace else { return nil }
            var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, !text.hasPrefix("!"), !text.hasPrefix("?") else {
                // A comment or doctype: not text, and not a tag we act on.
                if text.hasPrefix("!") || text.hasPrefix("?") { name = ""; isClosing = false; isSelfClosing = false; return }
                return nil
            }
            isClosing = text.hasPrefix("/")
            if isClosing { text.removeFirst() }
            isSelfClosing = text.hasSuffix("/")
            let word = text.prefix { $0.isLetter || $0.isNumber }
            guard !word.isEmpty, word.first!.isLetter else { return nil }
            name = word.lowercased()
        }
    }

    private static func collapseWhitespace(_ text: String) -> String {
        // HTML treats a run of whitespace, newlines included, as one space.
        var output = ""
        var lastWasSpace = false
        for character in text {
            if character.isWhitespace {
                if !lastWasSpace { output.append(" ") }
                lastWasSpace = true
            } else {
                output.append(character)
                lastWasSpace = false
            }
        }
        return output
    }

    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
        "ndash": "–", "mdash": "—", "hellip": "…", "lsquo": "‘", "rsquo": "’",
        "ldquo": "“", "rdquo": "”", "copy": "©", "eacute": "é", "egrave": "è",
        "aacute": "á", "agrave": "à", "uuml": "ü", "ouml": "ö", "auml": "ä",
    ]

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var output = ""
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            guard character == "&",
                  let semicolon = text[index...].prefix(12).firstIndex(of: ";")
            else {
                output.append(character)
                index = text.index(after: index)
                continue
            }
            let name = String(text[text.index(after: index)..<semicolon])
            if let decoded = decode(entity: name) {
                output.append(decoded)
                index = text.index(after: semicolon)
            } else {
                output.append(character)
                index = text.index(after: index)
            }
        }
        return output
    }

    private static func decode(entity name: String) -> String? {
        if name.hasPrefix("#") {
            let digits = name.dropFirst()
            let value = digits.lowercased().hasPrefix("x")
                ? UInt32(digits.dropFirst(), radix: 16)
                : UInt32(digits, radix: 10)
            return value.flatMap(Unicode.Scalar.init).map { String(Character($0)) }
        }
        return namedEntities[name]
    }

    /// Leading and trailing whitespace off, without losing the styling of
    /// what is left.
    private static func trimmed(_ text: AttributedString) -> AttributedString {
        var result = text
        while let first = result.characters.first, first.isWhitespace {
            result.characters.removeFirst()
        }
        while let last = result.characters.last, last.isWhitespace {
            result.characters.removeLast()
        }
        return result
    }
}
