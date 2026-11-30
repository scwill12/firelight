import Foundation
import ReadAlongKit
import ReadiumShared
import ReadiumStreamer

/// Reads an EPUB's reading order and the visible text of each document, the
/// way the X4 Pro numbers them, so an alignment map can be made for it.
///
/// The reading order is the OPF `<spine>` taken in full, in file order, because
/// that is what the firmware indexes. Readium's own `readingOrder` leaves out
/// non-linear items, which would shift every later index by one.
public enum EPUBSpineText {
    public enum Failure: Error, Equatable {
        case unreadable
        case noPackage
    }

    /// Everything in the OPF the map needs: where each spine item is.
    struct Package: Equatable {
        /// Paths inside the archive, in spine order.
        var spinePaths: [String]
    }

    /// Opens the book and scans each document in its spine.
    public static func documents(fileURL: URL) async throws -> [AlignmentBuilder.Document] {
        guard let url = FileURL(url: fileURL) else { throw Failure.unreadable }
        let retriever = AssetRetriever(httpClient: DefaultHTTPClient())
        guard case .container(let asset) = try await retriever.retrieve(url: url).get() else {
            throw Failure.unreadable
        }
        let container = asset.container
        defer { container.close() }

        func read(_ path: String) async -> Data? {
            guard let url = AnyURL(string: path), let resource = container[url] else { return nil }
            return try? await resource.read().get()
        }

        guard let containerXML = await read("META-INF/container.xml"),
              let packagePath = packagePath(inContainerXML: containerXML),
              let opf = await read(packagePath),
              let package = parsePackage(opf: opf, packagePath: packagePath)
        else { throw Failure.noPackage }

        let scanner = VisibleTextScanner()
        var documents: [AlignmentBuilder.Document] = []
        for (index, path) in package.spinePaths.enumerated() {
            // A missing document still takes its number: the index must stay
            // aligned with the firmware's, which counts the itemref, not the file.
            let text = await read(path).map { scanner.scan($0) }
                ?? VisibleTextScanner.Result(text: [], idOffsets: [:], blockBoundaries: [])
            documents.append(AlignmentBuilder.Document(spine: UInt16(clamping: index), text: text))
        }
        return documents
    }

    // MARK: - Parsing

    /// `<rootfile full-path="OEBPS/content.opf">`.
    static func packagePath(inContainerXML data: Data) -> String? {
        let parser = ElementCollector(wanted: ["rootfile"])
        parser.run(data)
        return parser.elements.first?["full-path"]
    }

    /// Spine items in order, as archive paths.
    static func parsePackage(opf data: Data, packagePath: String) -> Package? {
        let parser = ElementCollector(wanted: ["item", "itemref"])
        parser.run(data)

        var hrefByID: [String: String] = [:]
        for element in parser.elements where element["_name"] == "item" {
            if let id = element["id"], let href = element["href"] { hrefByID[id] = href }
        }
        let base = (packagePath as NSString).deletingLastPathComponent
        var paths: [String] = []
        for element in parser.elements where element["_name"] == "itemref" {
            guard let idref = element["idref"], let href = hrefByID[idref] else { continue }
            let decoded = href.removingPercentEncoding ?? href
            let withoutFragment = decoded.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
                .first.map(String.init) ?? decoded
            paths.append(normalise(base.isEmpty ? withoutFragment : "\(base)/\(withoutFragment)"))
        }
        return paths.isEmpty ? nil : Package(spinePaths: paths)
    }

    /// Resolves `.` and `..` in an archive path.
    static func normalise(_ path: String) -> String {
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
}
