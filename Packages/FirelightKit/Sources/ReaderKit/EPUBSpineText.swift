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

    /// The book as the map builder wants it.
    public struct Book: Sendable {
        public var documents: [AlignmentBuilder.Document]
        public var contents: [ChapterAnchors.ContentsEntry]
    }

    /// Opens the book and scans each document in its spine.
    public static func documents(fileURL: URL) async throws -> [AlignmentBuilder.Document] {
        try await book(fileURL: fileURL).documents
    }

    /// The documents, and the table of contents placed in them.
    public static func book(fileURL: URL) async throws -> Book {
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
              let packagePath = EPUBPackage.packagePath(inContainerXML: containerXML),
              let opf = await read(packagePath),
              let package = EPUBPackage.parsePackage(opf: opf, packagePath: packagePath)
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

        var raw: [EPUBPackage.RawEntry] = []
        if let nav = package.navigationPath, let data = await read(nav) {
            raw = EPUBPackage.parseNavigation(data, path: nav)
        }
        if raw.isEmpty, let ncx = package.ncxPath, let data = await read(ncx) {
            raw = EPUBPackage.parseNCX(data, path: ncx)
        }
        return Book(documents: documents, contents: EPUBPackage.place(raw, spinePaths: package.spinePaths, documents: documents))
    }
}
