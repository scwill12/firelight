import ABSKit
import Foundation
import Observation

/// The user's playlists and the library's collections.
///
/// Both are server-side, so they follow the listener to every device, but the
/// two differ in who may change them (see `ListModels.swift`): any account can
/// keep playlists, while collections are shared and editing one needs a
/// permission an invited account does not have. Anything the server refuses
/// comes back as a sentence the listener can act on, never a status code.
@MainActor
@Observable
public final class ListsController {
    public enum Kind: String, Sendable, CaseIterable, Hashable {
        case playlist
        case collection
    }

    /// One list, reduced to what the screens draw. Titles and covers come from
    /// the library cache by id, so a list renders without the network.
    public struct Entry: Identifiable, Sendable, Hashable {
        public let id: String
        public let kind: Kind
        public let name: String
        public let itemIDs: [String]
        public let libraryID: String?
    }

    public private(set) var playlists: [Entry] = []
    public private(set) var collections: [Entry] = []
    public private(set) var isLoading = false
    /// True when the last load failed and there is nothing older to show.
    public private(set) var loadFailed = false
    /// The last action's failure, in words, for the screen to show once.
    public var message: String?

    /// What a first playlist is called when someone just wants somewhere to
    /// put books. Audiobookshelf has no "want to read", and a playlist is the
    /// closest thing it keeps per person.
    public static var suggestedName: String { L("Want to read") }
    public nonisolated static let nameLimit = 100

    @ObservationIgnored private let clientProvider: @MainActor () -> ABSClient?

    public init(client: @escaping @MainActor () -> ABSClient?) {
        self.clientProvider = client
    }

    // MARK: - Reading

    public func entries(of kind: Kind) -> [Entry] {
        switch kind {
        case .playlist: playlists
        case .collection: collections
        }
    }

    public func reload() async {
        guard let client = clientProvider() else {
            loadFailed = playlists.isEmpty && collections.isEmpty
            return
        }
        isLoading = true
        defer { isLoading = false }

        // Fetched independently: a server that refuses collections to this
        // account should not hide the playlists that loaded fine.
        var failures = 0
        do {
            playlists = try await client.playlists().map(Self.entry(from:))
        } catch { failures += 1 }
        do {
            collections = try await client.collections().map(Self.entry(from:))
        } catch { failures += 1 }
        loadFailed = failures == 2 && playlists.isEmpty && collections.isEmpty
    }

    public func lists(containing itemID: String) -> [Entry] {
        (playlists + collections).filter { $0.itemIDs.contains(itemID) }
    }

    public func contains(itemID: String, in entry: Entry) -> Bool {
        entry.itemIDs.contains(itemID)
    }

    // MARK: - Changing

    /// Adds the book if it is not in the list, removes it if it is.
    @discardableResult
    public func toggle(itemID: String, in entry: Entry) async -> Bool {
        contains(itemID: itemID, in: entry)
            ? await remove(itemID: itemID, from: entry)
            : await add(itemID: itemID, to: entry)
    }

    @discardableResult
    public func add(itemID: String, to entry: Entry) async -> Bool {
        await perform(entry.kind) { client in
            switch entry.kind {
            case .playlist:
                Self.entry(from: try await client.addToPlaylist(id: entry.id, itemID: itemID))
            case .collection:
                Self.entry(from: try await client.addToCollection(id: entry.id, bookID: itemID))
            }
        }
    }

    @discardableResult
    public func remove(itemID: String, from entry: Entry) async -> Bool {
        await perform(entry.kind) { client in
            switch entry.kind {
            case .playlist:
                Self.entry(from: try await client.removeFromPlaylist(id: entry.id, itemID: itemID))
            case .collection:
                Self.entry(from: try await client.removeFromCollection(id: entry.id, bookID: itemID))
            }
        }
    }

    /// Makes a list holding one book. A collection cannot exist empty, which
    /// is why creation always takes a first book.
    @discardableResult
    public func create(kind: Kind, name: String, firstItemID: String, libraryID: String) async -> Bool {
        guard let cleaned = Self.cleanedName(name) else {
            message = L("A list needs a name.")
            return false
        }
        return await perform(kind) { client in
            switch kind {
            case .playlist:
                Self.entry(from: try await client.createPlaylist(libraryID: libraryID, name: cleaned, itemIDs: [firstItemID]))
            case .collection:
                Self.entry(from: try await client.createCollection(libraryID: libraryID, name: cleaned, bookIDs: [firstItemID]))
            }
        }
    }

    @discardableResult
    public func rename(_ entry: Entry, to name: String) async -> Bool {
        guard let cleaned = Self.cleanedName(name) else {
            message = L("A list needs a name.")
            return false
        }
        guard cleaned != entry.name else { return true }
        return await perform(entry.kind) { client in
            switch entry.kind {
            case .playlist: Self.entry(from: try await client.renamePlaylist(id: entry.id, name: cleaned))
            case .collection: Self.entry(from: try await client.renameCollection(id: entry.id, name: cleaned))
            }
        }
    }

    public func delete(_ entry: Entry) async {
        guard let client = clientProvider() else {
            message = Self.offlineMessage
            return
        }
        do {
            switch entry.kind {
            case .playlist: try await client.deletePlaylist(id: entry.id)
            case .collection: try await client.deleteCollection(id: entry.id)
            }
            apply(removing: entry)
        } catch {
            message = Self.describe(error, kind: entry.kind)
        }
    }

    // MARK: - Pure helpers

    /// Trims, strips control characters and caps the length. `nil` for a name
    /// the server would refuse for being empty.
    public nonisolated static func cleanedName(_ raw: String) -> String? {
        let scalars = raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        let text = String(String.UnicodeScalarView(scalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        return String(text.prefix(nameLimit))
    }

    nonisolated static func entry(from playlist: ABSPlaylist) -> Entry {
        Entry(
            id: playlist.id, kind: .playlist, name: playlist.name,
            itemIDs: playlist.items.map(\.libraryItemId), libraryID: playlist.libraryId
        )
    }

    nonisolated static func entry(from collection: ABSCollection) -> Entry {
        Entry(
            id: collection.id, kind: .collection, name: collection.name,
            itemIDs: collection.books.map(\.id), libraryID: collection.libraryId
        )
    }

    nonisolated static let offlineMessage = L("You're offline. Lists live on your server.")

    nonisolated static func describe(_ error: Error, kind: Kind) -> String {
        switch error as? APIError {
        case .forbidden:
            // Collections are shared with everyone, so the server only lets
            // accounts with the update permission change them.
            kind == .collection
                ? L("Your account isn't allowed to change collections. Ask whoever runs the server, or use a playlist instead.")
                : L("Your account isn't allowed to do that.")
        case .unreachable:
            offlineMessage
        case .notFound:
            L("That list no longer exists. It may have been deleted on another device.")
        default:
            L("That didn't work. Try again.")
        }
    }

    // MARK: - Plumbing

    private func perform(_ kind: Kind, _ work: (ABSClient) async throws -> Entry) async -> Bool {
        guard let client = clientProvider() else {
            message = Self.offlineMessage
            return false
        }
        do {
            apply(try await work(client))
            return true
        } catch {
            message = Self.describe(error, kind: kind)
            return false
        }
    }

    /// Folds one server answer into the local copy. An emptied playlist comes
    /// back with no items because the server deletes it, so it is dropped
    /// rather than shown as a list with nothing in it.
    private func apply(_ entry: Entry) {
        switch entry.kind {
        case .playlist:
            playlists = Self.replacing(entry, in: playlists, dropIfEmpty: true)
        case .collection:
            collections = Self.replacing(entry, in: collections, dropIfEmpty: false)
        }
    }

    private func apply(removing entry: Entry) {
        switch entry.kind {
        case .playlist: playlists.removeAll { $0.id == entry.id }
        case .collection: collections.removeAll { $0.id == entry.id }
        }
    }

    nonisolated static func replacing(_ entry: Entry, in list: [Entry], dropIfEmpty: Bool) -> [Entry] {
        var result = list
        if dropIfEmpty && entry.itemIDs.isEmpty {
            result.removeAll { $0.id == entry.id }
        } else if let index = result.firstIndex(where: { $0.id == entry.id }) {
            result[index] = entry
        } else {
            result.append(entry)
        }
        return result
    }
}
