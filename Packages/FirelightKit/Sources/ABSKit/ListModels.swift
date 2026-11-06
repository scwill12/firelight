import Foundation

// Playlists and collections.
//
// Checked against `PlaylistController.js` and `CollectionController.js` on
// `advplyr/audiobookshelf` master. They look alike and are not:
//
// - A **playlist** belongs to one user and only that user can see it. Any
//   account may make one. It is the right home for a personal "Want to read".
// - A **collection** belongs to the library and everyone with access sees it.
//   Changing one needs the `update` permission, deleting one needs `delete`,
//   and the server answers 403 when an account lacks it.
//
// Two traps in the source, both handled by callers:
// - Removing the last item from a playlist **deletes the playlist**, and the
//   response still carries it with an empty `items`.
// - Creating a collection needs at least one book; creating a playlist does
//   not.
//
// Only the ids are decoded. Both payloads embed whole expanded library items,
// which are large and which the local cache already has; titles and covers
// are looked up there, so a list renders offline.

public struct ABSPlaylist: Sendable, Hashable, Codable, Identifiable {
    public struct Item: Sendable, Hashable, Codable {
        public let libraryItemId: String
        /// Set only for a podcast episode.
        public let episodeId: String?

        public init(libraryItemId: String, episodeId: String? = nil) {
            self.libraryItemId = libraryItemId
            self.episodeId = episodeId
        }
    }

    public let id: String
    public let libraryId: String?
    public let name: String
    public let description: String?
    public let items: [Item]

    public init(id: String, libraryId: String?, name: String, description: String? = nil, items: [Item]) {
        self.id = id
        self.libraryId = libraryId
        self.name = name
        self.description = description
        self.items = items
    }

    private enum CodingKeys: String, CodingKey { case id, libraryId, name, description, items }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        libraryId = try container.decodeIfPresent(String.self, forKey: .libraryId)
        name = try container.decode(String.self, forKey: .name)
        description = try container.decodeIfPresent(String.self, forKey: .description)
        items = try container.decodeIfPresent([Item].self, forKey: .items) ?? []
    }
}

public struct ABSCollection: Sendable, Hashable, Codable, Identifiable {
    public struct Book: Sendable, Hashable, Codable {
        public let id: String
    }

    public let id: String
    public let libraryId: String?
    public let name: String
    public let description: String?
    public let books: [Book]

    public init(id: String, libraryId: String?, name: String, description: String? = nil, books: [Book]) {
        self.id = id
        self.libraryId = libraryId
        self.name = name
        self.description = description
        self.books = books
    }

    private enum CodingKeys: String, CodingKey { case id, libraryId, name, description, books }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        libraryId = try container.decodeIfPresent(String.self, forKey: .libraryId)
        name = try container.decode(String.self, forKey: .name)
        description = try container.decodeIfPresent(String.self, forKey: .description)
        books = try container.decodeIfPresent([Book].self, forKey: .books) ?? []
    }
}

struct ABSPlaylistsResponse: Sendable, Decodable { let playlists: [ABSPlaylist] }
struct ABSCollectionsResponse: Sendable, Decodable { let collections: [ABSCollection] }

// MARK: - Requests

extension ABSEndpoint {
    public static func playlists() -> HTTPRequest {
        HTTPRequest(path: "/api/playlists")
    }

    public static func createPlaylist(libraryID: String, name: String, itemIDs: [String]) throws -> HTTPRequest {
        struct Item: Encodable { let libraryItemId: String }
        struct Body: Encodable {
            let libraryId: String
            let name: String
            let items: [Item]
        }
        return HTTPRequest(
            method: .post,
            path: "/api/playlists",
            body: try ABSJSON.encoder.encode(
                Body(libraryId: libraryID, name: name, items: itemIDs.map(Item.init))
            )
        )
    }

    public static func renamePlaylist(id: String, name: String) throws -> HTTPRequest {
        struct Body: Encodable { let name: String }
        return HTTPRequest(
            method: .patch,
            path: "/api/playlists/\(id)",
            body: try ABSJSON.encoder.encode(Body(name: name))
        )
    }

    public static func deletePlaylist(id: String) -> HTTPRequest {
        HTTPRequest(method: .delete, path: "/api/playlists/\(id)")
    }

    public static func addToPlaylist(id: String, itemID: String) throws -> HTTPRequest {
        struct Body: Encodable { let libraryItemId: String }
        return HTTPRequest(
            method: .post,
            path: "/api/playlists/\(id)/item",
            body: try ABSJSON.encoder.encode(Body(libraryItemId: itemID))
        )
    }

    public static func removeFromPlaylist(id: String, itemID: String) -> HTTPRequest {
        HTTPRequest(method: .delete, path: "/api/playlists/\(id)/item/\(itemID)")
    }

    public static func collections() -> HTTPRequest {
        HTTPRequest(path: "/api/collections")
    }

    public static func createCollection(libraryID: String, name: String, bookIDs: [String]) throws -> HTTPRequest {
        struct Body: Encodable {
            let libraryId: String
            let name: String
            let books: [String]
        }
        return HTTPRequest(
            method: .post,
            path: "/api/collections",
            body: try ABSJSON.encoder.encode(Body(libraryId: libraryID, name: name, books: bookIDs))
        )
    }

    public static func renameCollection(id: String, name: String) throws -> HTTPRequest {
        struct Body: Encodable { let name: String }
        return HTTPRequest(
            method: .patch,
            path: "/api/collections/\(id)",
            body: try ABSJSON.encoder.encode(Body(name: name))
        )
    }

    public static func deleteCollection(id: String) -> HTTPRequest {
        HTTPRequest(method: .delete, path: "/api/collections/\(id)")
    }

    /// The book's id travels in the body here, but in the *path* to remove one.
    public static func addToCollection(id: String, bookID: String) throws -> HTTPRequest {
        struct Body: Encodable { let id: String }
        return HTTPRequest(
            method: .post,
            path: "/api/collections/\(id)/book",
            body: try ABSJSON.encoder.encode(Body(id: bookID))
        )
    }

    public static func removeFromCollection(id: String, bookID: String) -> HTTPRequest {
        HTTPRequest(method: .delete, path: "/api/collections/\(id)/book/\(bookID)")
    }
}

// MARK: - Client

extension ABSClient {
    public func playlists() async throws -> [ABSPlaylist] {
        try await http.send(ABSEndpoint.playlists(), decoding: ABSPlaylistsResponse.self).playlists
    }

    public func createPlaylist(libraryID: String, name: String, itemIDs: [String]) async throws -> ABSPlaylist {
        try await http.send(
            try ABSEndpoint.createPlaylist(libraryID: libraryID, name: name, itemIDs: itemIDs),
            decoding: ABSPlaylist.self
        )
    }

    public func renamePlaylist(id: String, name: String) async throws -> ABSPlaylist {
        try await http.send(try ABSEndpoint.renamePlaylist(id: id, name: name), decoding: ABSPlaylist.self)
    }

    public func deletePlaylist(id: String) async throws {
        try await http.send(ignoringBody: ABSEndpoint.deletePlaylist(id: id))
    }

    public func addToPlaylist(id: String, itemID: String) async throws -> ABSPlaylist {
        try await http.send(try ABSEndpoint.addToPlaylist(id: id, itemID: itemID), decoding: ABSPlaylist.self)
    }

    public func removeFromPlaylist(id: String, itemID: String) async throws -> ABSPlaylist {
        try await http.send(ABSEndpoint.removeFromPlaylist(id: id, itemID: itemID), decoding: ABSPlaylist.self)
    }

    public func collections() async throws -> [ABSCollection] {
        try await http.send(ABSEndpoint.collections(), decoding: ABSCollectionsResponse.self).collections
    }

    public func createCollection(libraryID: String, name: String, bookIDs: [String]) async throws -> ABSCollection {
        try await http.send(
            try ABSEndpoint.createCollection(libraryID: libraryID, name: name, bookIDs: bookIDs),
            decoding: ABSCollection.self
        )
    }

    public func renameCollection(id: String, name: String) async throws -> ABSCollection {
        try await http.send(try ABSEndpoint.renameCollection(id: id, name: name), decoding: ABSCollection.self)
    }

    public func deleteCollection(id: String) async throws {
        try await http.send(ignoringBody: ABSEndpoint.deleteCollection(id: id))
    }

    public func addToCollection(id: String, bookID: String) async throws -> ABSCollection {
        try await http.send(try ABSEndpoint.addToCollection(id: id, bookID: bookID), decoding: ABSCollection.self)
    }

    public func removeFromCollection(id: String, bookID: String) async throws -> ABSCollection {
        try await http.send(ABSEndpoint.removeFromCollection(id: id, bookID: bookID), decoding: ABSCollection.self)
    }
}
