import Foundation

/// The visible text of one XHTML document, counted the way the X4 Pro counts it.
///
/// The firmware numbers every code point of character data inside `<body>`,
/// leaving out `head`, `style`, `script`, `title` and `rp`. That number is what
/// a `TextPosition.offset` is, so this scanner has to agree with the device
/// character for character, including the unglamorous cases:
///
/// - the whitespace between tags counts, because the XML parser reports it;
/// - `\r\n` and a lone `\r` are one newline (XML line-ending normalisation);
/// - a named entity counts as the code points of its value, a numeric
///   reference as one, and an entity the device does not know as its literal
///   characters, ampersand and semicolon included.
///
/// It reads markup itself rather than through `XMLParser`, which stops at the
/// first undefined entity (`&nbsp;` in an EPUB 2 book) where the device carries on.
public struct VisibleTextScanner: Sendable {
    public struct Result: Sendable, Equatable {
        /// Every counted code point, so `text[offset]` is what the device calls `offset`.
        public var text: [Unicode.Scalar]
        /// Where each element with an `id` begins, for resolving `file.xhtml#id`.
        public var idOffsets: [String: UInt32]
        /// Offsets at which a block of text starts or ends. A sentence never
        /// spans one. Sorted, no duplicates, always contains 0 for non-empty text.
        public var blockBoundaries: [UInt32]

        public var count: UInt32 { UInt32(text.count) }

        public init(text: [Unicode.Scalar], idOffsets: [String: UInt32], blockBoundaries: [UInt32]) {
            self.text = text
            self.idOffsets = idOffsets
            self.blockBoundaries = blockBoundaries
        }
    }

    private static let nonVisible: Set<String> = ["head", "style", "script", "title", "rp"]
    private static let blocks: Set<String> = [
        "p", "div", "li", "ul", "ol", "dl", "dt", "dd", "blockquote", "section", "article", "aside",
        "h1", "h2", "h3", "h4", "h5", "h6", "tr", "td", "th", "table", "pre", "hr", "br", "figure",
        "figcaption", "header", "footer", "nav", "body", "address", "caption",
    ]

    public init() {}

    public func scan(_ data: Data) -> Result {
        scan(String(decoding: data, as: UTF8.self))
    }

    public func scan(_ source: String) -> Result {
        var state = State()
        let scalars = Array(source.unicodeScalars)
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            if scalar == "<" {
                index = state.consumeMarkup(scalars, from: index)
            } else if scalar == "&", state.countsText {
                index = state.consumeEntity(scalars, from: index)
            } else {
                state.character(scalar)
                index += 1
            }
        }
        var boundaries = state.boundaries
        if !state.text.isEmpty { boundaries.insert(0) }
        return Result(
            text: state.text,
            idOffsets: state.ids,
            blockBoundaries: boundaries.sorted()
        )
    }

    // MARK: - State

    private struct State {
        var text: [Unicode.Scalar] = []
        var ids: [String: UInt32] = [:]
        var boundaries: Set<UInt32> = []
        var insideBody = false
        var hiddenDepth = 0
        var afterCarriageReturn = false

        var countsText: Bool { insideBody && hiddenDepth == 0 }
        var offset: UInt32 { UInt32(text.count) }

        mutating func character(_ scalar: Unicode.Scalar) {
            guard countsText else { return }
            if scalar == "\n", afterCarriageReturn {
                afterCarriageReturn = false
                return
            }
            afterCarriageReturn = scalar == "\r"
            text.append(scalar == "\r" ? "\n" : scalar)
        }

        mutating func append(_ string: String) {
            for scalar in string.unicodeScalars { text.append(scalar) }
            afterCarriageReturn = false
        }

        mutating func consumeEntity(_ scalars: [Unicode.Scalar], from start: Int) -> Int {
            // `&` plus up to 15 more characters, ended by `;`.
            var end = start + 1
            let limit = min(scalars.count, start + 16)
            while end < limit, scalars[end] != ";", scalars[end] != "<", scalars[end] != "&",
                  !scalars[end].properties.isWhitespace {
                end += 1
            }
            guard end < limit, scalars[end] == ";" else {
                // Not an entity after all: the ampersand is just a character.
                character("&")
                return start + 1
            }
            let name = String(String.UnicodeScalarView(scalars[(start + 1)..<end]))
            if name.hasPrefix("#") {
                let digits = name.dropFirst()
                let value: UInt32? = digits.first == "x" || digits.first == "X"
                    ? UInt32(digits.dropFirst(), radix: 16)
                    : UInt32(digits, radix: 10)
                text.append(value.flatMap(Unicode.Scalar.init) ?? "\u{FFFD}")
                afterCarriageReturn = false
            } else if let value = HTMLEntityTable.values[name] {
                append(value)
            } else {
                append("&\(name);")
            }
            return end + 1
        }

        mutating func consumeMarkup(_ scalars: [Unicode.Scalar], from start: Int) -> Int {
            func has(_ prefix: String, at index: Int) -> Bool {
                let wanted = Array(prefix.unicodeScalars)
                guard index + wanted.count <= scalars.count else { return false }
                return Array(scalars[index..<(index + wanted.count)]) == wanted
            }
            func find(_ marker: String, from index: Int) -> Int? {
                var cursor = index
                while cursor < scalars.count {
                    if has(marker, at: cursor) { return cursor + marker.unicodeScalars.count }
                    cursor += 1
                }
                return nil
            }

            if has("<!--", at: start) { return find("-->", from: start + 4) ?? scalars.count }
            if has("<![CDATA[", at: start) {
                let bodyStart = start + 9
                let end = find("]]>", from: bodyStart)
                let bodyEnd = (end ?? scalars.count + 3) - 3
                if countsText {
                    for scalar in scalars[bodyStart..<min(bodyEnd, scalars.count)] { character(scalar) }
                }
                return end ?? scalars.count
            }
            if has("<?", at: start) { return find("?>", from: start + 2) ?? scalars.count }
            if has("<!", at: start) { return endOfDeclaration(scalars, from: start + 2) }

            // An ordinary tag. Find its end, skipping quoted attribute values,
            // which may legitimately contain `>`.
            var cursor = start + 1
            var quote: Unicode.Scalar?
            while cursor < scalars.count {
                let scalar = scalars[cursor]
                if let open = quote {
                    if scalar == open { quote = nil }
                } else if scalar == "\"" || scalar == "'" {
                    quote = scalar
                } else if scalar == ">" {
                    break
                }
                cursor += 1
            }
            let tag = String(String.UnicodeScalarView(scalars[(start + 1)..<min(cursor, scalars.count)]))
            handleTag(tag)
            return min(cursor + 1, scalars.count)
        }

        /// A DOCTYPE may carry an internal subset in brackets, which can
        /// itself contain `>`.
        private func endOfDeclaration(_ scalars: [Unicode.Scalar], from start: Int) -> Int {
            var cursor = start
            var depth = 0
            while cursor < scalars.count {
                switch scalars[cursor] {
                case "[": depth += 1
                case "]": depth -= 1
                case ">" where depth <= 0: return cursor + 1
                default: break
                }
                cursor += 1
            }
            return scalars.count
        }

        private mutating func handleTag(_ tag: String) {
            var body = Substring(tag)
            let isClosing = body.hasPrefix("/")
            if isClosing { body = body.dropFirst() }
            let selfClosing = body.hasSuffix("/")
            if selfClosing { body = body.dropLast() }

            let name = String(body.prefix { !$0.isWhitespace && $0 != "/" }).lowercased()
            // The name may carry a namespace prefix, `xhtml:p`.
            let local = name.split(separator: ":").last.map(String.init) ?? name
            guard !local.isEmpty else { return }

            if isClosing {
                if hiddenDepth > 0 { hiddenDepth -= 1 }
                if countsText, VisibleTextScanner.blocks.contains(local) { boundaries.insert(offset) }
                afterCarriageReturn = false
                return
            }

            if local == "body" { insideBody = true }
            if insideBody {
                if countsText, VisibleTextScanner.blocks.contains(local) { boundaries.insert(offset) }
                if countsText, let id = attribute("id", in: String(body)) { ids[id] = offset }
                // An element that opens and closes at once nets out to nothing.
                if !selfClosing, hiddenDepth > 0 || VisibleTextScanner.nonVisible.contains(local) {
                    hiddenDepth += 1
                }
            }
            afterCarriageReturn = false
        }

        private func attribute(_ name: String, in tag: String) -> String? {
            var cursor = tag.startIndex
            while let found = tag.range(of: name, range: cursor..<tag.endIndex) {
                cursor = found.upperBound
                let precededByBoundary = found.lowerBound == tag.startIndex
                    || tag[tag.index(before: found.lowerBound)].isWhitespace
                guard precededByBoundary else { continue }
                var after = found.upperBound
                while after < tag.endIndex, tag[after].isWhitespace { after = tag.index(after: after) }
                guard after < tag.endIndex, tag[after] == "=" else { continue }
                after = tag.index(after: after)
                while after < tag.endIndex, tag[after].isWhitespace { after = tag.index(after: after) }
                guard after < tag.endIndex, tag[after] == "\"" || tag[after] == "'" else { continue }
                let quote = tag[after]
                let valueStart = tag.index(after: after)
                guard let valueEnd = tag[valueStart...].firstIndex(of: quote) else { return nil }
                return String(tag[valueStart..<valueEnd])
            }
            return nil
        }
    }
}
