import Foundation

/// Reading an EPUB's package file and table of contents, without opening the
/// archive: everything here works on bytes already read out of it, so it can
/// be tested without a book.
public enum EPUBPackage {
    /// Everything in the OPF the map needs.
    public struct Package: Equatable, Sendable {
        /// Paths inside the archive, in spine order.
        public var spinePaths: [String]
        /// The EPUB 3 navigation document, if the package has one.
        public var navigationPath: String?
        /// The EPUB 2 NCX, if the package names one.
        public var ncxPath: String?

        public init(spinePaths: [String], navigationPath: String? = nil, ncxPath: String? = nil) {
            self.spinePaths = spinePaths
            self.navigationPath = navigationPath
            self.ncxPath = ncxPath
        }
    }

    /// A line of the table of contents, before it is placed in the text.
    public struct RawEntry: Equatable, Sendable {
        public var title: String
        /// Archive path, resolved against the contents file's folder.
        public var path: String
        public var fragment: String?

        public init(title: String, path: String, fragment: String? = nil) {
            self.title = title
            self.path = path
            self.fragment = fragment
        }
    }

    /// Finds each entry's document, and the offset of its fragment inside it.
    public static func place(
        _ entries: [RawEntry], spinePaths: [String], documents: [AlignmentBuilder.Document]
    ) -> [ChapterAnchors.ContentsEntry] {
        entries.compactMap { entry in
            guard let index = spinePaths.firstIndex(of: entry.path), index < documents.count else { return nil }
            let offset = entry.fragment.flatMap { documents[index].text.idOffsets[$0] } ?? 0
            return ChapterAnchors.ContentsEntry(
                title: entry.title,
                position: TextPosition(spine: UInt16(clamping: index), offset: offset)
            )
        }
    }

    /// `<rootfile full-path="OEBPS/content.opf">`.
    public static func packagePath(inContainerXML data: Data) -> String? {
        let parser = ElementCollector(wanted: ["rootfile"])
        parser.run(data)
        return parser.elements.first?["full-path"]
    }

    /// Spine items in order, as archive paths.
    public static func parsePackage(opf data: Data, packagePath: String) -> Package? {
        let parser = ElementCollector(wanted: ["item", "itemref", "spine"])
        parser.run(data)

        var hrefByID: [String: String] = [:]
        var navHref: String?
        for element in parser.elements where element["_name"] == "item" {
            if let id = element["id"], let href = element["href"] {
                hrefByID[id] = href
                if element["properties"]?.split(separator: " ").contains("nav") == true { navHref = href }
            }
        }
        let ncxID = parser.elements.first { $0["_name"] == "spine" }?["toc"]
        let base = (packagePath as NSString).deletingLastPathComponent
        func resolve(_ href: String) -> String {
            let decoded = href.removingPercentEncoding ?? href
            return normalise(base.isEmpty ? decoded : "\(base)/\(decoded)")
        }
        var paths: [String] = []
        for element in parser.elements where element["_name"] == "itemref" {
            guard let idref = element["idref"], let href = hrefByID[idref] else { continue }
            let decoded = href.removingPercentEncoding ?? href
            let withoutFragment = decoded.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
                .first.map(String.init) ?? decoded
            paths.append(normalise(base.isEmpty ? withoutFragment : "\(base)/\(withoutFragment)"))
        }
        guard !paths.isEmpty else { return nil }
        return Package(
            spinePaths: paths,
            navigationPath: navHref.map(resolve),
            ncxPath: ncxID.flatMap { hrefByID[$0] }.map(resolve)
        )
    }

    // MARK: - Table of contents

    /// The `<nav epub:type="toc">` of an EPUB 3 navigation document.
    public static func parseNavigation(_ data: Data, path: String) -> [RawEntry] {
        let html = String(decoding: data, as: UTF8.self)
        let lower = html.lowercased()
        // The toc nav, or failing that the first nav.
        var start = lower.range(of: #"<nav[^>]*epub:type\s*=\s*["'][^"']*\btoc\b"#, options: .regularExpression)?.lowerBound
        if start == nil { start = lower.range(of: "<nav")?.lowerBound }
        guard let start, let end = lower.range(of: "</nav>", range: start..<lower.endIndex)?.upperBound else { return [] }
        let section = String(html[start..<end])

        let base = (path as NSString).deletingLastPathComponent
        var entries: [RawEntry] = []
        let pattern = #"<a\b[^>]*?href\s*=\s*["']([^"']*)["'][^>]*>(.*?)</a>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators, .caseInsensitive])
        else { return [] }
        let range = NSRange(section.startIndex..., in: section)
        for match in regex.matches(in: section, range: range) {
            guard let hrefRange = Range(match.range(at: 1), in: section),
                  let titleRange = Range(match.range(at: 2), in: section) else { continue }
            let title = plainTitle(String(section[titleRange]))
            if let entry = rawEntry(title: title, href: String(section[hrefRange]), base: base) { entries.append(entry) }
        }
        return entries
    }

    /// The `navMap` of an EPUB 2 NCX, in document order.
    public static func parseNCX(_ data: Data, path: String) -> [RawEntry] {
        let collector = NCXCollector()
        let parser = XMLParser(data: data)
        parser.delegate = collector
        parser.parse()
        let base = (path as NSString).deletingLastPathComponent
        return collector.entries.compactMap { rawEntry(title: $0.title, href: $0.src, base: base) }
    }

    private static func rawEntry(title: String, href: String, base: String) -> RawEntry? {
        guard !title.isEmpty, !href.isEmpty else { return nil }
        let parts = href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let file = String(parts[0]).removingPercentEncoding ?? String(parts[0])
        guard !file.isEmpty else { return nil }
        let fragment = parts.count > 1 ? String(parts[1]).removingPercentEncoding ?? String(parts[1]) : nil
        return RawEntry(
            title: title,
            path: normalise(base.isEmpty ? file : "\(base)/\(file)"),
            fragment: fragment?.isEmpty == true ? nil : fragment
        )
    }

    private static func plainTitle(_ html: String) -> String {
        let stripped = html.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        return decodeEntities(stripped)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private final class NCXCollector: NSObject, XMLParserDelegate {
        private(set) var entries: [(title: String, src: String)] = []
        private var inLabel = false
        private var inText = false
        private var label = ""
        private var pendingTitle = ""

        func parser(
            _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
            qualifiedName: String?, attributes attributeDict: [String: String]
        ) {
            switch elementName.split(separator: ":").last.map(String.init) ?? elementName {
            case "navPoint": pendingTitle = ""
            case "navLabel": inLabel = true; label = ""
            case "text" where inLabel: inText = true
            case "content":
                if let src = attributeDict["src"] {
                    entries.append((pendingTitle.trimmingCharacters(in: .whitespacesAndNewlines), src))
                }
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inText { label += string }
        }

        func parser(
            _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?
        ) {
            switch elementName.split(separator: ":").last.map(String.init) ?? elementName {
            case "text": inText = false
            case "navLabel":
                inLabel = false
                pendingTitle = label.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            default: break
            }
        }
    }

    /// Resolves `.` and `..` in an archive path.
    public static func normalise(_ path: String) -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == "..", !parts.isEmpty { parts.removeLast(); continue }
            parts.append(part)
        }
        return parts.joined(separator: "/")
    }

    /// Collects the attributes of the named elements, in document order, with
    /// the element's own name under `_name`. Names are matched without any
    /// namespace prefix.
    private final class ElementCollector: NSObject, XMLParserDelegate {
        private let wanted: Set<String>
        private(set) var elements: [[String: String]] = []

        init(wanted: Set<String>) { self.wanted = wanted }

        func run(_ data: Data) {
            let parser = XMLParser(data: data)
            parser.delegate = self
            parser.shouldProcessNamespaces = false
            parser.parse()
        }

        func parser(
            _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
            qualifiedName: String?, attributes attributeDict: [String: String]
        ) {
            let local = elementName.split(separator: ":").last.map(String.init) ?? elementName
            guard wanted.contains(local) else { return }
            var attributes = attributeDict
            attributes["_name"] = local
            elements.append(attributes)
        }
    }

    /// Entities in a title: the device's table, and numeric references.
    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = ""
        var remainder = text[...]
        while let ampersand = remainder.firstIndex(of: "&") {
            result += remainder[remainder.startIndex..<ampersand]
            let after = remainder.index(after: ampersand)
            guard let semicolon = remainder[after...].firstIndex(of: ";"),
                  remainder.distance(from: after, to: semicolon) <= 10
            else {
                result.append("&")
                remainder = remainder[after...]
                continue
            }
            let name = String(remainder[after..<semicolon])
            if name.hasPrefix("#") {
                let digits = name.dropFirst()
                let value: UInt32? = digits.first == "x" || digits.first == "X"
                    ? UInt32(digits.dropFirst(), radix: 16)
                    : UInt32(digits, radix: 10)
                result.unicodeScalars.append(value.flatMap(Unicode.Scalar.init) ?? "\u{FFFD}")
            } else if let value = HTMLEntityTable.values[name] {
                result += value
            } else {
                result += "&\(name);"
            }
            remainder = remainder[remainder.index(after: semicolon)...]
        }
        result += remainder
        return result
    }
}
