import Foundation

/// Who the authors are, by name, so a name on a book can be given a face.
///
/// A book carries its authors as text. The server keeps them as records with
/// an id and, sometimes, a picture; the two meet only by name, so the match is
/// by name folded the same way everywhere else in the app folds it — case and
/// accents do not matter.
///
/// It is a value type that can be written to disk, because the author list is
/// only fetched when the library refreshes and a name with no picture on a
/// plane is a worse list than one with its pictures cached.
public struct AuthorDirectory: Sendable, Equatable, Codable {
    public struct Entry: Sendable, Equatable, Codable {
        public let id: String
        public let name: String
        public let hasImage: Bool
        public let numBooks: Int?

        public init(id: String, name: String, hasImage: Bool, numBooks: Int? = nil) {
            self.id = id
            self.name = name
            self.hasImage = hasImage
            self.numBooks = numBooks
        }
    }

    public private(set) var entries: [String: Entry]

    public static let empty = AuthorDirectory(entries: [:])

    public init(entries: [String: Entry]) {
        self.entries = entries
    }

    public init(authors: [(id: String, name: String, hasImage: Bool, numBooks: Int?)]) {
        var built: [String: Entry] = [:]
        for author in authors {
            let key = Self.key(author.name)
            guard !key.isEmpty else { continue }
            let entry = Entry(id: author.id, name: author.name, hasImage: author.hasImage, numBooks: author.numBooks)
            // The same name in two libraries: prefer the record that has a
            // picture, then the one with more books.
            if let existing = built[key] {
                if existing.hasImage != entry.hasImage {
                    if entry.hasImage { built[key] = entry }
                } else if (entry.numBooks ?? 0) > (existing.numBooks ?? 0) {
                    built[key] = entry
                }
            } else {
                built[key] = entry
            }
        }
        self.entries = built
    }

    public func entry(forName name: String) -> Entry? {
        entries[Self.key(name)]
    }

    /// The id to fetch a picture with, or nil when there is no picture.
    public func imageAuthorID(forName name: String) -> String? {
        guard let entry = entry(forName: name), entry.hasImage else { return nil }
        return entry.id
    }

    public var isEmpty: Bool { entries.isEmpty }

    static func key(_ name: String) -> String {
        name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }
}

/// Keeps the directory on disk, one file per server.
///
/// Application Support, excluded from backup: it is a cache of the server and
/// is rebuilt by the next refresh, so it has no business in an iCloud backup.
public struct AuthorDirectoryStore: Sendable {
    private let folder: URL

    public init(folder: URL) {
        self.folder = folder
    }

    public static func standard() -> AuthorDirectoryStore {
        let base = (try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )) ?? FileManager.default.temporaryDirectory
        return AuthorDirectoryStore(folder: base.appending(path: "AuthorDirectory", directoryHint: .isDirectory))
    }

    private func file(for serverID: UUID) -> URL {
        folder.appending(path: "\(serverID.uuidString).json")
    }

    public func load(serverID: UUID) -> AuthorDirectory {
        guard let data = try? Data(contentsOf: file(for: serverID)),
              let directory = try? JSONDecoder().decode(AuthorDirectory.self, from: data)
        else { return .empty }
        return directory
    }

    public func save(_ directory: AuthorDirectory, serverID: UUID) {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var url = file(for: serverID)
            try JSONEncoder().encode(directory).write(to: url, options: .atomic)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
        } catch {
            // A directory that did not save is rebuilt by the next refresh.
        }
    }
}
