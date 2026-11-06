import Foundation
import SwiftData
import Testing
@testable import ABSKit
@testable import Persistence

private func entry(
    _ id: String,
    _ title: String,
    author: String? = "Pierce Brown",
    audio: Bool,
    ebook: Bool,
    library: String = "lib-1",
    mediaType: String = "book"
) -> LibraryItemSummary {
    LibraryItemSummary(
        id: id, serverID: UUID(), libraryID: library, title: title, sortTitle: title,
        subtitle: nil, author: author, narrator: nil, seriesName: nil, seriesBaseName: nil,
        seriesSequence: nil, genres: [], publishedYear: nil, releasedAt: nil,
        releasePrecision: nil, summary: nil, duration: audio ? 3600 : 0, sizeBytes: 0,
        numChapters: 0, ebookFormat: ebook ? "epub" : nil, hasAudio: audio, coverPath: nil,
        mediaType: mediaType, isMissing: false, addedAt: .distantPast, updatedAt: .distantPast,
        progressCurrentTime: 0, progressFraction: 0, isFinished: false,
        progressLastUpdate: nil, progressStartedAt: nil, isHiddenFromContinue: false
    )
}

@Suite("Edition keys")
struct EditionKeyTests {
    @Test("The same book in two formats gets the same key")
    func sameBook() {
        #expect(
            EditionMatching.key(title: "Red Rising", author: "Pierce Brown")
                == EditionMatching.key(title: "Red Rising", author: "Pierce Brown")
        )
        #expect(!EditionMatching.key(title: "Red Rising", author: "Pierce Brown").isEmpty)
    }

    @Test("Case, accents and punctuation do not matter")
    func foldsText() {
        let plain = EditionMatching.key(title: "Wuthering Heights", author: "Emily Bronte")
        #expect(EditionMatching.key(title: "WUTHERING  HEIGHTS!", author: "Emily Brontë") == plain)
    }

    @Test("A subtitle, series tag or format tag is ignored")
    func ignoresDecoration() {
        let base = EditionMatching.key(title: "Dune", author: "Frank Herbert")
        #expect(EditionMatching.key(title: "Dune: Book One", author: "Frank Herbert") == base)
        #expect(EditionMatching.key(title: "Dune (Unabridged)", author: "Frank Herbert") == base)
        #expect(EditionMatching.key(title: "Dune - Special Edition", author: "Frank Herbert") == base)
        #expect(EditionMatching.key(title: "Dune [Audiobook]", author: "Frank Herbert") == base)
    }

    @Test("A leading or trailing article does not matter")
    func ignoresArticles() {
        let base = EditionMatching.key(title: "The Hobbit", author: "J.R.R. Tolkien")
        #expect(EditionMatching.key(title: "Hobbit, The", author: "J.R.R. Tolkien") == base)
        #expect(EditionMatching.key(title: "Hobbit", author: "J.R.R. Tolkien") == base)
    }

    @Test("A one-word title that is an article is left alone")
    func articleOnlyTitle() {
        #expect(!EditionMatching.key(title: "The", author: "Some Author").isEmpty)
    }

    @Test("The author's name written either way round gives one surname")
    func authorOrder() {
        let forward = EditionMatching.key(title: "Red Rising", author: "Pierce Brown")
        #expect(EditionMatching.key(title: "Red Rising", author: "Brown, Pierce") == forward)
    }

    @Test("Only the first of several authors counts, so a co-author does not split a match")
    func firstAuthorWins() {
        let base = EditionMatching.key(title: "Good Omens", author: "Terry Pratchett")
        #expect(EditionMatching.key(title: "Good Omens", author: "Terry Pratchett, Neil Gaiman") == base)
        #expect(EditionMatching.key(title: "Good Omens", author: "Terry Pratchett & Neil Gaiman") == base)
        #expect(EditionMatching.key(title: "Good Omens", author: "Terry Pratchett and Neil Gaiman") == base)
    }

    @Test("A suffix is not mistaken for the surname")
    func suffixes() {
        #expect(
            EditionMatching.key(title: "T", author: "Martin Luther King Jr.")
                == EditionMatching.key(title: "T", author: "Martin Luther King")
        )
    }

    @Test("A different author is a different book")
    func differentAuthor() {
        #expect(
            EditionMatching.key(title: "Red Rising", author: "Pierce Brown")
                != EditionMatching.key(title: "Red Rising", author: "Someone Else")
        )
    }

    @Test("A different title is a different book")
    func differentTitle() {
        #expect(
            EditionMatching.key(title: "Red Rising", author: "Pierce Brown")
                != EditionMatching.key(title: "Golden Son", author: "Pierce Brown")
        )
    }

    @Test("Without an author or a title there is no key, so nothing joins on a title alone")
    func emptyKeys() {
        #expect(EditionMatching.key(title: "Red Rising", author: nil).isEmpty)
        #expect(EditionMatching.key(title: "Red Rising", author: "  ").isEmpty)
        #expect(EditionMatching.key(title: "", author: "Pierce Brown").isEmpty)
        #expect(EditionMatching.key(title: "!!!", author: "Pierce Brown").isEmpty)
    }
}

@Suite("Collapsing editions in a list")
struct EditionCollapseTests {
    @Test("An ebook-only item is absorbed by its audiobook, which keeps its place")
    func absorbsEbook() {
        let list = [
            entry("a", "Aardvark", audio: true, ebook: false),
            entry("rr-audio", "Red Rising", audio: true, ebook: false),
            entry("rr-ebook", "Red Rising", audio: false, ebook: true, library: "lib-2"),
            entry("z", "Zebra", audio: true, ebook: false),
        ]
        #expect(EditionMatching.collapse(list).map(\.id) == ["a", "rr-audio", "z"])
    }

    @Test("An ebook with no audiobook stays")
    func loneEbookStays() {
        let list = [entry("e", "Only Ebook", audio: false, ebook: true)]
        #expect(EditionMatching.collapse(list).map(\.id) == ["e"])
    }

    @Test("An item that already has both formats is untouched")
    func combinedItemStays() {
        let list = [entry("both", "Red Rising", audio: true, ebook: true)]
        #expect(EditionMatching.collapse(list).map(\.id) == ["both"])
    }

    @Test("Two different books by the same author are not merged")
    func differentBooksStay() {
        let list = [
            entry("rr-audio", "Red Rising", audio: true, ebook: false),
            entry("gs-ebook", "Golden Son", audio: false, ebook: true),
        ]
        #expect(EditionMatching.collapse(list).map(\.id) == ["rr-audio", "gs-ebook"])
    }

    @Test("A different author with the same title is not merged")
    func sameTitleDifferentAuthor() {
        let list = [
            entry("one", "Red Rising", author: "Pierce Brown", audio: true, ebook: false),
            entry("two", "Red Rising", author: "Someone Else", audio: false, ebook: true),
        ]
        #expect(EditionMatching.collapse(list).count == 2)
    }

    @Test("Items with no author are never merged")
    func noAuthorNeverMerges() {
        let list = [
            entry("one", "Untitled", author: nil, audio: true, ebook: false),
            entry("two", "Untitled", author: nil, audio: false, ebook: true),
        ]
        #expect(EditionMatching.collapse(list).count == 2)
    }

    @Test("Two audiobook editions both stay, and the ebook is absorbed once")
    func twoAudioEditions() {
        let list = [
            entry("a1", "Red Rising", audio: true, ebook: false),
            entry("a2", "Red Rising", audio: true, ebook: false),
            entry("e", "Red Rising", audio: false, ebook: true),
        ]
        #expect(EditionMatching.collapse(list).map(\.id) == ["a1", "a2"])
    }

    @Test("Podcasts are never touched")
    func podcastsStay() {
        let list = [
            entry("p1", "Show", audio: true, ebook: false, mediaType: "podcast"),
            entry("p2", "Show", audio: false, ebook: true, mediaType: "podcast"),
        ]
        #expect(EditionMatching.collapse(list).count == 2)
    }

    @Test("An empty list stays empty")
    func emptyList() {
        #expect(EditionMatching.collapse([]).isEmpty)
    }
}

@Suite("One book across items")
struct EditionSetTests {
    private let audio = entry("audio", "Red Rising", audio: true, ebook: false)
    private let ebook = entry("ebook", "Red Rising", audio: false, ebook: true, library: "lib-2")

    @Test("Tapping the audiobook finds its ebook")
    func fromAudio() {
        let set = EditionSet(item: audio, companions: [ebook])
        #expect(set.audio?.id == "audio")
        #expect(set.ebook?.id == "ebook")
        #expect(set.primary.id == "audio")
        #expect(set.hasBothFormats)
        #expect(set.isSplitAcrossItems)
    }

    @Test("Tapping the ebook still heads the page with the audiobook")
    func fromEbook() {
        let set = EditionSet(item: ebook, companions: [audio])
        #expect(set.primary.id == "audio")
        #expect(set.audio?.id == "audio")
        #expect(set.ebook?.id == "ebook")
    }

    @Test("A single item with both formats is not split")
    func combinedItem() {
        let both = entry("both", "Red Rising", audio: true, ebook: true)
        let set = EditionSet(item: both, companions: [])
        #expect(set.hasBothFormats)
        #expect(!set.isSplitAcrossItems)
        #expect(set.audio?.id == "both" && set.ebook?.id == "both")
    }

    @Test("An item's own format beats a companion's")
    func ownFormatWins() {
        let both = entry("both", "Red Rising", audio: true, ebook: true)
        let set = EditionSet(item: both, companions: [ebook])
        #expect(set.ebook?.id == "both")
    }

    @Test("With no companion there is only what the item has")
    func alone() {
        let set = EditionSet(item: audio, companions: [])
        #expect(set.audio != nil && set.ebook == nil)
        #expect(!set.hasBothFormats)
    }

    @Test("The item itself is never its own companion")
    func ignoresSelf() {
        let set = EditionSet(item: audio, companions: [audio])
        #expect(set.ebook == nil)
    }
}

@Suite("Finding companions in the cache")
struct EditionStoreTests {
    private func makeStore() throws -> LibraryStore {
        let container = try ModelContainer(
            for: Schema(versionedSchema: CurrentSchema.self),
            configurations: ModelConfiguration(
                schema: Schema(versionedSchema: CurrentSchema.self),
                isStoredInMemoryOnly: true,
                cloudKitDatabase: .none
            )
        )
        return LibraryStore(modelContainer: container)
    }

    private func payload(_ id: String, library: String, title: String, tracks: Int, ebook: String) -> ABSLibraryItem {
        let json = """
        {"id":"\(id)","libraryId":"\(library)","mediaType":"book","addedAt":1600000000000,
         "updatedAt":1600000000000,"isMissing":false,"size":100,
         "media":{"id":"bk-\(id)","coverPath":"","numTracks":\(tracks),"numChapters":0,
         "duration":\(tracks > 0 ? 3600 : 0),"size":100,"ebookFormat":"\(ebook)",
         "metadata":{"title":"\(title)","titleIgnorePrefix":"\(title)","subtitle":"",
         "authorName":"Pierce Brown","narratorName":"","seriesName":"","genres":[],
         "publishedYear":"","description":""}}}
        """
        return try! ABSJSON.decoder.decode(ABSLibraryItem.self, from: Data(json.utf8))
    }

    @Test("An ebook in another library is found as the audiobook's companion")
    func crossLibrary() async throws {
        let store = try makeStore()
        let serverID = UUID()
        try await store.upsertItems(serverID: serverID, items: [
            payload("audio", library: "lib-audio", title: "Red Rising", tracks: 12, ebook: ""),
            payload("ebook", library: "lib-ebooks", title: "Red Rising", tracks: 0, ebook: "epub"),
            payload("other", library: "lib-ebooks", title: "Golden Son", tracks: 0, ebook: "epub"),
        ])

        let audio = try #require(try await store.item(serverID: serverID, itemID: "audio"))
        let companions = try await store.companions(serverID: serverID, of: audio)
        #expect(companions.map(\.id) == ["ebook"])

        let set = EditionSet(item: audio, companions: companions)
        #expect(set.ebook?.id == "ebook")
        #expect(set.ebook?.libraryID == "lib-ebooks")
    }

    @Test("Another server's items are never companions")
    func otherServer() async throws {
        let store = try makeStore()
        let serverID = UUID()
        try await store.upsertItems(serverID: serverID, items: [
            payload("audio", library: "lib-1", title: "Red Rising", tracks: 12, ebook: ""),
        ])
        try await store.upsertItems(serverID: UUID(), items: [
            payload("ebook", library: "lib-1", title: "Red Rising", tracks: 0, ebook: "epub"),
        ])
        let audio = try #require(try await store.item(serverID: serverID, itemID: "audio"))
        #expect(try await store.companions(serverID: serverID, of: audio).isEmpty)
    }

    @Test("A book with no counterpart has no companions")
    func none() async throws {
        let store = try makeStore()
        let serverID = UUID()
        try await store.upsertItems(serverID: serverID, items: [
            payload("audio", library: "lib-1", title: "Red Rising", tracks: 12, ebook: ""),
        ])
        let audio = try #require(try await store.item(serverID: serverID, itemID: "audio"))
        #expect(try await store.companions(serverID: serverID, of: audio).isEmpty)
    }

    @Test("A title edited on the server is rematched on the next refresh")
    func rematchesAfterRename() async throws {
        let store = try makeStore()
        let serverID = UUID()
        try await store.upsertItems(serverID: serverID, items: [
            payload("audio", library: "lib-1", title: "Red Risng", tracks: 12, ebook: ""),
            payload("ebook", library: "lib-2", title: "Red Rising", tracks: 0, ebook: "epub"),
        ])
        var audio = try #require(try await store.item(serverID: serverID, itemID: "audio"))
        #expect(try await store.companions(serverID: serverID, of: audio).isEmpty)

        try await store.upsertItems(serverID: serverID, items: [
            payload("audio", library: "lib-1", title: "Red Rising", tracks: 12, ebook: ""),
        ])
        audio = try #require(try await store.item(serverID: serverID, itemID: "audio"))
        #expect(try await store.companions(serverID: serverID, of: audio).map(\.id) == ["ebook"])
    }
}
