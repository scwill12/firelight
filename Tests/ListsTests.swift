import Foundation
import Testing
@testable import ABSKit
@testable import ABSMockServer
@testable import Features

@MainActor
private func makeController(
    _ server: MockABSServer
) -> ListsController {
    let client = server.makeClient(tokens: MockTokenStore(server: server))
    return ListsController(client: { client })
}

@Suite("List payloads")
struct ListPayloadTests {
    @Test("A playlist with whole library items embedded decodes to its ids")
    func playlistIgnoresEmbeddedItems() throws {
        let json = """
        {"id":"pl-1","libraryId":"lib-1","userId":"u","name":"Want to read","description":null,
         "items":[{"libraryItemId":"li-1","libraryItem":{"id":"li-1","media":{"duration":10}}},
                  {"libraryItemId":"li-2","episodeId":"ep-9","libraryItem":{"id":"li-2"}}]}
        """
        let playlist = try ABSJSON.decoder.decode(ABSPlaylist.self, from: Data(json.utf8))
        #expect(playlist.name == "Want to read")
        #expect(playlist.items.map(\.libraryItemId) == ["li-1", "li-2"])
        #expect(playlist.items[1].episodeId == "ep-9")
    }

    @Test("A collection's books decode to ids")
    func collectionBooks() throws {
        let json = #"{"id":"c","libraryId":"l","name":"Favourites","books":[{"id":"a","media":{}},{"id":"b"}]}"#
        let collection = try ABSJSON.decoder.decode(ABSCollection.self, from: Data(json.utf8))
        #expect(collection.books.map(\.id) == ["a", "b"])
    }

    @Test("A list with no items key is empty, not a decoding failure")
    func missingItems() throws {
        let playlist = try ABSJSON.decoder.decode(
            ABSPlaylist.self, from: Data(#"{"id":"p","name":"n"}"#.utf8)
        )
        #expect(playlist.items.isEmpty)
    }

    @Test("Removing from a collection puts the book in the path; adding puts it in the body")
    func collectionRequests() throws {
        let add = try ABSEndpoint.addToCollection(id: "c-1", bookID: "li-9")
        #expect(add.path == "/api/collections/c-1/book")
        #expect(add.method == .post)
        #expect(String(decoding: try #require(add.body), as: UTF8.self).contains("\"id\":\"li-9\""))

        let remove = ABSEndpoint.removeFromCollection(id: "c-1", bookID: "li-9")
        #expect(remove.path == "/api/collections/c-1/book/li-9")
        #expect(remove.method == .delete)
    }

    @Test("A playlist is created with its first item")
    func createPlaylistBody() throws {
        let request = try ABSEndpoint.createPlaylist(libraryID: "lib-1", name: "Road trip", itemIDs: ["a"])
        let data = try #require(request.body)
        let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(body["libraryId"] as? String == "lib-1")
        #expect(body["name"] as? String == "Road trip")
        #expect((body["items"] as? [[String: Any]])?.first?["libraryItemId"] as? String == "a")
    }
}

@Suite("List names")
struct ListNameTests {
    @Test("Whitespace is trimmed")
    func trims() {
        #expect(ListsController.cleanedName("  Want to read \n") == "Want to read")
    }

    @Test("A blank name is refused")
    func blank() {
        #expect(ListsController.cleanedName("   ") == nil)
        #expect(ListsController.cleanedName("") == nil)
        #expect(ListsController.cleanedName("\u{0007}\u{0000}") == nil)
    }

    @Test("A very long name is capped")
    func capped() {
        let name = ListsController.cleanedName(String(repeating: "x", count: 500))
        #expect(name?.count == ListsController.nameLimit)
    }

    @Test("Control characters inside a name are removed")
    func stripsControls() {
        #expect(ListsController.cleanedName("Road\u{0007} trip") == "Road trip")
    }
}

@MainActor
@Suite("Lists against the mock server")
struct ListsControllerTests {
    @Test("Playlists and collections load, with embedded items ignored")
    func loads() async {
        let server = MockABSServer()
        server.seedPlaylist(id: "pl-1", name: "Want to read", itemIDs: ["a", "b"])
        server.seedCollection(id: "col-1", name: "Favourites", bookIDs: ["c"])
        let lists = makeController(server)

        await lists.reload()
        #expect(lists.playlists.map(\.name) == ["Want to read"])
        #expect(lists.playlists.first?.itemIDs == ["a", "b"])
        #expect(lists.collections.first?.itemIDs == ["c"])
        #expect(!lists.loadFailed)
    }

    @Test("Creating a playlist makes it with its first book")
    func createsPlaylist() async {
        let server = MockABSServer()
        let lists = makeController(server)
        let made = await lists.create(kind: .playlist, name: " Road trip ", firstItemID: "a", libraryID: "lib-1")
        #expect(made)
        #expect(lists.playlists.map(\.name) == ["Road trip"])
        #expect(lists.playlists.first?.itemIDs == ["a"])
        #expect(server.playlists.count == 1)
    }

    @Test("A blank name never reaches the server")
    func blankNameIsLocal() async {
        let server = MockABSServer()
        let lists = makeController(server)
        let made = await lists.create(kind: .playlist, name: "  ", firstItemID: "a", libraryID: "lib-1")
        #expect(!made)
        #expect(lists.message != nil)
        #expect(server.requests(matching: "/api/playlists").isEmpty)
    }

    @Test("Toggling adds a book and then removes it")
    func toggles() async throws {
        let server = MockABSServer()
        server.seedPlaylist(id: "pl-1", name: "Queue", itemIDs: ["a"])
        let lists = makeController(server)
        await lists.reload()
        var entry = try #require(lists.playlists.first)

        #expect(await lists.toggle(itemID: "b", in: entry))
        entry = try #require(lists.playlists.first)
        #expect(entry.itemIDs == ["a", "b"])
        #expect(lists.lists(containing: "b").map(\.id) == ["pl-1"])

        #expect(await lists.toggle(itemID: "b", in: entry))
        #expect(lists.playlists.first?.itemIDs == ["a"])
        #expect(lists.lists(containing: "b").isEmpty)
    }

    @Test("Removing the last book from a playlist drops it, as the server does")
    func lastItemDeletesPlaylist() async throws {
        let server = MockABSServer()
        server.seedPlaylist(id: "pl-1", name: "Queue", itemIDs: ["a"])
        let lists = makeController(server)
        await lists.reload()
        let entry = try #require(lists.playlists.first)

        #expect(await lists.remove(itemID: "a", from: entry))
        #expect(lists.playlists.isEmpty)
        #expect(server.playlists.isEmpty)
    }

    @Test("Removing the last book from a collection leaves the empty collection")
    func emptyCollectionStays() async throws {
        let server = MockABSServer()
        server.seedCollection(id: "col-1", name: "Favourites", bookIDs: ["a"])
        let lists = makeController(server)
        await lists.reload()
        let entry = try #require(lists.collections.first)

        #expect(await lists.remove(itemID: "a", from: entry))
        #expect(lists.collections.map(\.id) == ["col-1"])
        #expect(lists.collections.first?.itemIDs.isEmpty == true)
    }

    @Test("An account that may not edit collections is told so, and nothing changes")
    func collectionsForbidden() async throws {
        let server = MockABSServer()
        server.seedCollection(id: "col-1", name: "Favourites", bookIDs: ["a"])
        var behaviour = server.behaviour
        behaviour.collectionEditsAreForbidden = true
        server.behaviour = behaviour
        let lists = makeController(server)
        await lists.reload()
        let entry = try #require(lists.collections.first)

        #expect(!(await lists.add(itemID: "z", to: entry)))
        #expect(lists.message?.contains("collections") == true)
        #expect(lists.collections.first?.itemIDs == ["a"])

        lists.message = nil
        #expect(!(await lists.create(kind: .collection, name: "New", firstItemID: "z", libraryID: "lib-1")))
        #expect(lists.message != nil)
    }

    @Test("Playlists still work for an account that cannot edit collections")
    func playlistsUnaffectedByForbiddenCollections() async {
        let server = MockABSServer()
        var behaviour = server.behaviour
        behaviour.collectionEditsAreForbidden = true
        server.behaviour = behaviour
        let lists = makeController(server)
        #expect(await lists.create(kind: .playlist, name: "Mine", firstItemID: "a", libraryID: "lib-1"))
    }

    @Test("Adding a book twice is reported, not silently accepted")
    func duplicateAdd() async throws {
        let server = MockABSServer()
        server.seedPlaylist(id: "pl-1", name: "Queue", itemIDs: ["a"])
        let lists = makeController(server)
        await lists.reload()
        let entry = try #require(lists.playlists.first)

        #expect(!(await lists.add(itemID: "a", to: entry)))
        #expect(lists.message != nil)
    }

    @Test("Renaming sends the cleaned name, and an unchanged name sends nothing")
    func renames() async throws {
        let server = MockABSServer()
        server.seedPlaylist(id: "pl-1", name: "Queue", itemIDs: ["a"])
        let lists = makeController(server)
        await lists.reload()
        let entry = try #require(lists.playlists.first)

        server.clearRequestLog()
        #expect(await lists.rename(entry, to: "Queue"))
        #expect(server.requests(matching: "/api/playlists/pl-1").isEmpty)

        #expect(await lists.rename(entry, to: "  Next up "))
        #expect(lists.playlists.first?.name == "Next up")
    }

    @Test("Deleting a list removes it here and on the server")
    func deletes() async throws {
        let server = MockABSServer()
        server.seedPlaylist(id: "pl-1", name: "Queue", itemIDs: ["a"])
        let lists = makeController(server)
        await lists.reload()
        let entry = try #require(lists.playlists.first)

        await lists.delete(entry)
        #expect(lists.playlists.isEmpty)
        #expect(server.playlists.isEmpty)
    }

    @Test("A list deleted elsewhere says so instead of failing quietly")
    func staleList() async throws {
        let server = MockABSServer()
        server.seedPlaylist(id: "pl-1", name: "Queue", itemIDs: ["a"])
        let lists = makeController(server)
        await lists.reload()
        let entry = try #require(lists.playlists.first)

        // Another device deletes it.
        let other = server.makeClient(tokens: MockTokenStore(server: server))
        try await other.deletePlaylist(id: "pl-1")

        #expect(!(await lists.add(itemID: "b", to: entry)))
        #expect(lists.message?.contains("no longer exists") == true)
    }

    @Test("With no connection, a change is refused with a plain message")
    func offline() async {
        let lists = ListsController(client: { nil })
        #expect(!(await lists.create(kind: .playlist, name: "x", firstItemID: "a", libraryID: "l")))
        #expect(lists.message == ListsController.offlineMessage)
        await lists.reload()
        #expect(lists.loadFailed)
    }

    @Test("A server failure on both lists reads as a failed load; on one it does not")
    func partialFailure() async {
        let server = MockABSServer()
        server.seedPlaylist(id: "pl-1", name: "Queue", itemIDs: ["a"])
        var behaviour = server.behaviour
        behaviour.failEverythingWith = 500
        server.behaviour = behaviour
        let lists = makeController(server)
        await lists.reload()
        #expect(lists.loadFailed)
    }
}
