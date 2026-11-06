import Foundation
import Testing
@testable import ABSKit
@testable import DesignSystem
@testable import Persistence

@Suite("Title cleaning")
struct TitleCleaningTests {
    @Test("A trailing edition note is moved out of the title")
    func movesEditionNote() {
        let parts = TitleCleaning.parts(of: "Iron Gold (Dramatized Adaptation)")
        #expect(parts.title == "Iron Gold")
        #expect(parts.note == "Dramatized Adaptation")
        #expect(TitleCleaning.parts(of: "Dune [Unabridged]").title == "Dune")
        #expect(TitleCleaning.parts(of: "Fourth Wing (Unabridged)").note == "Unabridged")
    }

    @Test("A bracket that is part of the name stays")
    func keepsRealBrackets() {
        for title in ["Red Rising (Book One)", "Nineteen Eighty-Four (1984)", "Cosmos (A Novel of Mars)", "[REC]"] {
            let parts = TitleCleaning.parts(of: title)
            #expect(parts.title == title, "\(title) was changed")
            #expect(parts.note == nil)
        }
    }

    @Test("A title is never reduced to nothing")
    func neverEmpty() {
        let parts = TitleCleaning.parts(of: "(Unabridged)")
        #expect(parts.title == "(Unabridged)")
        #expect(parts.note == nil)
    }

    @Test("Only a trailing bracket counts")
    func onlyTrailing() {
        #expect(TitleCleaning.parts(of: "(Unabridged) Dune").title == "(Unabridged) Dune")
    }

    @Test("Whitespace around the title is trimmed")
    func trims() {
        #expect(TitleCleaning.parts(of: "  Dune (Unabridged) ").title == "Dune")
    }
}

@Suite("Author directory")
struct AuthorDirectoryTests {
    private func directory() -> AuthorDirectory {
        AuthorDirectory(authors: [
            (id: "a1", name: "Pierce Brown", hasImage: true, numBooks: 8),
            (id: "a2", name: "Rebecca Yarros", hasImage: false, numBooks: 4),
            (id: "a3", name: "Emily Brontë", hasImage: true, numBooks: 1),
        ])
    }

    @Test("A name finds its author, ignoring case and accents")
    func findsByName() {
        let dir = directory()
        #expect(dir.imageAuthorID(forName: "pierce brown") == "a1")
        #expect(dir.imageAuthorID(forName: "Emily Bronte") == "a3")
        #expect(dir.imageAuthorID(forName: "  Pierce   Brown ") == "a1")
    }

    @Test("An author with no picture has no image id but is still known")
    func noPicture() {
        let dir = directory()
        #expect(dir.imageAuthorID(forName: "Rebecca Yarros") == nil)
        #expect(dir.entry(forName: "Rebecca Yarros")?.id == "a2")
    }

    @Test("An unknown name has nothing")
    func unknown() {
        #expect(directory().entry(forName: "Nobody") == nil)
        #expect(AuthorDirectory.empty.isEmpty)
    }

    @Test("The same name in two libraries keeps the one with a picture")
    func prefersPicture() {
        let dir = AuthorDirectory(authors: [
            (id: "x1", name: "Frank Herbert", hasImage: false, numBooks: 9),
            (id: "x2", name: "Frank Herbert", hasImage: true, numBooks: 1),
        ])
        #expect(dir.imageAuthorID(forName: "Frank Herbert") == "x2")
    }

    @Test("It survives a round trip through its file")
    func roundTrips() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = AuthorDirectoryStore(folder: folder)
        let server = UUID()
        #expect(store.load(serverID: server).isEmpty)
        store.save(directory(), serverID: server)
        #expect(store.load(serverID: server) == directory())
        #expect(store.load(serverID: UUID()).isEmpty, "another server's file was read")
    }

    @Test("The author list decodes with or without pagination")
    func decodesBothShapes() throws {
        let plain = Data(#"{"authors":[{"id":"a","name":"A","imagePath":"/x.jpg","numBooks":2}]}"#.utf8)
        let paged = Data(#"{"results":[{"id":"b","name":"B","imagePath":null}],"total":1}"#.utf8)
        let a = try JSONDecoder().decode(ABSLibraryAuthorList.self, from: plain).authors
        let b = try JSONDecoder().decode(ABSLibraryAuthorList.self, from: paged).authors
        #expect(a.first?.hasImage == true)
        #expect(b.first?.hasImage == false)
        // An empty string is "no picture", like every other absent field.
        let blank = Data(#"{"authors":[{"id":"c","name":"C","imagePath":""}]}"#.utf8)
        #expect(try JSONDecoder().decode(ABSLibraryAuthorList.self, from: blank).authors.first?.hasImage == false)
    }
}

@Suite("Cover and author image addresses")
struct ImageAddressTests {
    private let configuration = CoverConfiguration(baseURL: URL(string: "https://abs.example.com/sub")!)

    @Test("A cover is asked for at a phone's size")
    func coverIsSized() throws {
        let url = try #require(configuration.sizedCoverURL(itemID: "item1"))
        #expect(url.absoluteString == "https://abs.example.com/sub/api/items/item1/cover?width=600")
    }

    @Test("The cache identity does not carry the size")
    func identityIsUnsized() throws {
        let url = try #require(configuration.coverURL(itemID: "item1"))
        #expect(url.query == nil)
    }

    @Test("An author's picture is smaller than a cover")
    func authorImageIsSized() throws {
        let url = try #require(configuration.sizedAuthorImageURL(authorID: "au1"))
        #expect(url.absoluteString == "https://abs.example.com/sub/api/authors/au1/image?width=240")
    }

    @Test("Initials skip titles and suffixes")
    func initials() {
        #expect(AuthorAvatar.initials(of: "Pierce Brown") == "PB")
        #expect(AuthorAvatar.initials(of: "Homer") == "H")
        #expect(AuthorAvatar.initials(of: "Dr. Jane Q Public Jr.") == "JP")
        #expect(AuthorAvatar.initials(of: "") == "")
    }
}
