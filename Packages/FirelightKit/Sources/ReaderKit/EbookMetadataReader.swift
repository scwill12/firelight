import Foundation
import PDFKit
import ReadiumShared
import UIKit

/// The title, author and cover a book file carries about itself.
///
/// Used when a book is put on the device by hand, where nothing else — no
/// server, no metadata provider — knows what it is. Anything that cannot be
/// read comes back `nil` and the caller falls back to the file name, so a
/// strange file costs a prettier title, never the import.
public struct EbookMetadataSummary: Sendable {
    public var title: String?
    public var author: String?
    public var summary: String?
    /// JPEG bytes.
    public var cover: Data?

    public init(title: String? = nil, author: String? = nil, summary: String? = nil, cover: Data? = nil) {
        self.title = title
        self.author = author
        self.summary = summary
        self.cover = cover
    }
}

public enum EbookMetadataReader {
    /// Reads a book by its extension: EPUB through Readium, PDF through
    /// PDFKit, a comic by its first page.
    public nonisolated static func read(fileURL: URL) async -> EbookMetadataSummary? {
        switch fileURL.pathExtension.lowercased() {
        case "epub": return await readEPUB(fileURL)
        case "pdf": return readPDF(fileURL)
        case "cbz", "cbr": return await readComic(fileURL)
        default: return nil
        }
    }

    private nonisolated static func readEPUB(_ url: URL) async -> EbookMetadataSummary? {
        guard let publication = try? await EPUBPublicationOpener.open(fileURL: url) else { return nil }
        let metadata = publication.metadata
        let authors = metadata.authors.map { $0.name }.filter { !$0.isEmpty }
        var cover: Data?
        if case .success(let image) = await publication.cover(), let image {
            cover = jpeg(image)
        }
        return EbookMetadataSummary(
            title: metadata.title,
            author: authors.isEmpty ? nil : authors.joined(separator: ", "),
            summary: metadata.description,
            cover: cover
        )
    }

    private nonisolated static func readPDF(_ url: URL) -> EbookMetadataSummary? {
        guard let document = PDFDocument(url: url) else { return nil }
        let attributes = document.documentAttributes ?? [:]
        var cover: Data?
        if let page = document.page(at: 0) {
            cover = jpeg(page.thumbnail(of: CGSize(width: 600, height: 900), for: .mediaBox))
        }
        return EbookMetadataSummary(
            title: attributes[PDFDocumentAttribute.titleAttribute] as? String,
            author: attributes[PDFDocumentAttribute.authorAttribute] as? String,
            cover: cover
        )
    }

    private nonisolated static func readComic(_ url: URL) async -> EbookMetadataSummary? {
        guard let archive = try? await ComicArchive.open(fileURL: url) else { return nil }
        defer { archive.close() }
        let first = await archive.image(at: 0)
        return EbookMetadataSummary(cover: first.flatMap(jpeg))
    }

    private nonisolated static func jpeg(_ image: UIImage) -> Data? {
        image.jpegData(compressionQuality: 0.85)
    }
}
