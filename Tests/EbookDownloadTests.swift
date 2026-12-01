import Foundation
import Testing
@testable import DownloadKit

@Suite("Putting a downloaded ebook in place")
struct EbookDownloadTests {
    private func scratch() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ebook-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    @Test func aFinishedDownloadIsMovedToItsDestination() throws {
        let directory = try scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let temporary = directory.appendingPathComponent("tmp.download")
        try Data("EPUBDATA".utf8).write(to: temporary)
        let destination = directory.appendingPathComponent("books/deep/folder/book.epub")

        try BackgroundEbookDownloader.install(from: temporary, to: destination, status: 200)

        #expect(try Data(contentsOf: destination) == Data("EPUBDATA".utf8))
        #expect(!FileManager.default.fileExists(atPath: temporary.path))
    }

    @Test func anOldCopyIsReplacedNotLeftBeside() throws {
        let directory = try scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("book.epub")
        try Data("OLD".utf8).write(to: destination)
        let temporary = directory.appendingPathComponent("new.download")
        try Data("NEW".utf8).write(to: temporary)

        try BackgroundEbookDownloader.install(from: temporary, to: destination, status: nil)
        #expect(try Data(contentsOf: destination) == Data("NEW".utf8))
    }

    @Test func anErrorPageIsNotSavedAsABook() throws {
        let directory = try scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let temporary = directory.appendingPathComponent("tmp.download")
        try Data("<html>401</html>".utf8).write(to: temporary)
        let destination = directory.appendingPathComponent("book.epub")

        #expect(throws: BackgroundEbookDownloader.Failure.badResponse(status: 401)) {
            try BackgroundEbookDownloader.install(from: temporary, to: destination, status: 401)
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    @Test func anEmptyDownloadIsRefused() throws {
        let directory = try scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let temporary = directory.appendingPathComponent("empty.download")
        try Data().write(to: temporary)
        #expect(throws: BackgroundEbookDownloader.Failure.unusableFile) {
            try BackgroundEbookDownloader.install(
                from: temporary, to: directory.appendingPathComponent("book.epub"), status: 200
            )
        }
    }
}
