import Foundation

// Authors.
//
// Checked against `LibraryController.getAuthors` and `AuthorController.getImage`
// on `advplyr/audiobookshelf` master. Without `limit` and `page`, the list
// comes back as `{ "authors": [...] }`; with them, as `{ "results": [...] }`.
// Firelight never paginates it, because it wants every name to match against.
//
// `imagePath` is a path on the *server's* disk, never something to fetch: it
// is only useful as "is there a picture at all". The picture itself is
// `GET /api/authors/:id/image`, which can be resized with `width`/`height`.

public struct ABSLibraryAuthor: Sendable, Hashable, Codable, Identifiable {
    public let id: String
    public let name: String
    public let imagePath: String?
    public let numBooks: Int?

    public var hasImage: Bool { !(imagePath ?? "").isEmpty }

    public init(id: String, name: String, imagePath: String? = nil, numBooks: Int? = nil) {
        self.id = id
        self.name = name
        self.imagePath = imagePath
        self.numBooks = numBooks
    }
}

public struct ABSLibraryAuthorList: Sendable, Decodable {
    public let authors: [ABSLibraryAuthor]

    private enum CodingKeys: String, CodingKey { case authors, results }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        authors = try container.decodeIfPresent([ABSLibraryAuthor].self, forKey: .authors)
            ?? container.decodeIfPresent([ABSLibraryAuthor].self, forKey: .results)
            ?? []
    }
}
