import ABSKit
import DesignSystem
import Foundation
import Observation
import Persistence

/// Drives the library screens.
///
/// Cache first, always: `load()` fills the screen from SwiftData with no
/// network at all, and `refresh()` quietly updates it afterwards. That order is
/// what makes the app open instantly and keep working on a plane.
@MainActor
@Observable
public final class LibraryController {
    public private(set) var libraries: [LibrarySummary] = []
    public private(set) var shelves: [SmartShelf] = []
    public private(set) var currentItem: LibraryItemSummary?
    public private(set) var itemCount = 0

    public var selectedLibraryID: String? {
        didSet {
            guard oldValue != selectedLibraryID else { return }
            Task { await load() }
        }
    }

    /// True only on a first sync with nothing cached — otherwise a refresh is
    /// invisible, because the screen already has content.
    public private(set) var isLoadingFromScratch = false
    public private(set) var isRefreshing = false
    public private(set) var refreshError: String?
    public private(set) var lastRefreshedAt: Date?

    /// Who the authors are, so their names can have faces. Empty until the
    /// first refresh, and for a server (the sample library, files on this
    /// device) that has no author records.
    public private(set) var authorDirectory = AuthorDirectory.empty

    @ObservationIgnored private let authorStore = AuthorDirectoryStore.standard()
    @ObservationIgnored private var authorDirectoryServerID: UUID?
    @ObservationIgnored private let store: LibraryStore?
    @ObservationIgnored private let session: SessionController
    @ObservationIgnored private let shelfBuilder = SmartShelfBuilder()
    @ObservationIgnored private let spotlight = SpotlightIndexer()
    @ObservationIgnored private var refreshTask: Task<Void, Never>?

    public init(session: SessionController, persistence: PersistenceController?) {
        self.session = session
        self.store = persistence.map { LibraryStore(modelContainer: $0.container) }
    }

    private var serverID: UUID? { session.activeServer?.id }

    // MARK: - Cache

    public func load() async {
        guard let store, let serverID else {
            libraries = []
            shelves = []
            currentItem = nil
            return
        }
        if authorDirectoryServerID != serverID {
            authorDirectoryServerID = serverID
            authorDirectory = authorStore.load(serverID: serverID)
        }
        do {
            libraries = try await store.libraries(serverID: serverID)
            if selectedLibraryID == nil {
                selectedLibraryID = libraries.first?.id
            }
            itemCount = try await store.itemCount(serverID: serverID)
            let items = try await store.items(serverID: serverID, libraryID: selectedLibraryID)
            currentItem = shelfBuilder.currentItem(from: items)
            shelves = shelfBuilder.shelves(from: items).map(combinedEditions)
            lastRefreshedAt = libraries.first { $0.id == selectedLibraryID }?.lastRefreshedAt
        } catch {
            // A cache read failing is not worth a banner; the refresh will say so.
            libraries = []
            shelves = []
        }
    }

    public func items(sort: LibrarySort = .title, descending: Bool = false) async -> [LibraryItemSummary] {
        guard let store, let serverID else { return [] }
        return (try? await store.items(
            serverID: serverID,
            libraryID: selectedLibraryID,
            sort: sort,
            descending: descending
        )) ?? []
    }

    /// Every item on the server, in every library — what a format filter
    /// searches for counterparts in.
    public func allItems() async -> [LibraryItemSummary] {
        guard let store, let serverID else { return [] }
        return (try? await store.items(serverID: serverID)) ?? []
    }

    public func item(id: String) async -> LibraryItemSummary? {
        guard let store, let serverID else { return nil }
        return try? await store.item(serverID: serverID, itemID: id)
    }

    /// The same book in every format the library holds it in.
    public func edition(of item: LibraryItemSummary) async -> EditionSet {
        guard let store, let serverID else { return EditionSet(item: item, companions: []) }
        let companions = (try? await store.companions(serverID: serverID, of: item)) ?? []
        return EditionSet(item: item, companions: companions)
    }

    /// Whether lists show an audiobook and its ebook as one entry. On by
    /// default; the one place that reads it is `displayed(_:)`.
    public static let combineEditionsKey = "firelight.combineEditions"

    public var combinesEditions: Bool {
        UserDefaults.standard.object(forKey: Self.combineEditionsKey) as? Bool ?? true
    }

    /// Shows an audiobook and its ebook once on a shelf. Not the shelves that
    /// are about *you* — what you were last in, or put down — because an ebook
    /// you are halfway through has to stay findable as itself.
    private func combinedEditions(_ shelf: SmartShelf) -> SmartShelf {
        switch shelf.kind {
        case .recentlyPlayed, .abandoned:
            return shelf
        default:
            return SmartShelf(kind: shelf.kind, items: displayed(shelf.items))
        }
    }

    /// Applies the combine setting to a list that is about to be shown.
    ///
    /// Only display surfaces call this. The smart download rules, Spotlight
    /// and the counts work on what is really in the library, and an ebook
    /// hidden from one of them would be an ebook that silently never indexes.
    public func displayed(_ items: [LibraryItemSummary]) -> [LibraryItemSummary] {
        combinesEditions ? EditionMatching.collapse(items) : items
    }

    public func facetValues(_ facet: LibraryFacet) async -> [String] {
        guard let store, let serverID else { return [] }
        return (try? await store.facetValues(serverID: serverID, facet: facet, libraryID: selectedLibraryID)) ?? []
    }

    public func items(facet: LibraryFacet, value: String) async -> [LibraryItemSummary] {
        guard let store, let serverID else { return [] }
        return (try? await store.items(serverID: serverID, matching: facet, value: value)) ?? []
    }

    /// Searches the cache first, so results appear offline and instantly.
    /// The server is only asked when the cache has little to offer.
    public func search(_ query: String) async -> [LibraryItemSummary] {
        guard let store, let serverID else { return [] }
        let cached = (try? await store.search(serverID: serverID, query: query)) ?? []
        guard cached.count < 5, let client = session.client(), let libraryID = selectedLibraryID else {
            return cached
        }

        guard let remote = try? await client.search(libraryID: libraryID, query: query) else { return cached }
        let remoteItems = (remote.book ?? []).map(\.libraryItem) + (remote.podcast ?? []).map(\.libraryItem)
        guard !remoteItems.isEmpty else { return cached }

        try? await store.upsertItems(serverID: serverID, items: remoteItems)
        return (try? await store.search(serverID: serverID, query: query)) ?? cached
    }

    /// Everything published recently, uncapped — the home shelf shows the
    /// first few and the What's New screen shows the rest, both from this one
    /// rule so the shelf and the screen can never disagree.
    public func newReleases() async -> [LibraryItemSummary] {
        shelfBuilder.newReleases(from: await items())
    }

    public func pickForMe() async -> LibraryItemSummary? {
        shelfBuilder.pickForMe(from: await items())
    }

    // MARK: - Refresh

    public func refresh() async {
        refreshTask?.cancel()
        let task = Task { await performRefresh() }
        refreshTask = task
        await task.value
    }

    private func performRefresh() async {
        guard let store, let serverID, let client = session.client() else {
            refreshError = session.isOffline ? nil : "Not connected to a server."
            return
        }

        isLoadingFromScratch = itemCount == 0
        isRefreshing = true
        refreshError = nil
        defer {
            isRefreshing = false
            isLoadingFromScratch = false
        }

        do {
            let libraries = try await client.libraries()
            try await store.replaceLibraries(serverID: serverID, with: libraries)
            self.libraries = try await store.libraries(serverID: serverID)
            if selectedLibraryID == nil || !libraries.contains(where: { $0.id == selectedLibraryID }) {
                selectedLibraryID = libraries.first?.id
            }

            for library in libraries {
                if Task.isCancelled { return }
                let items = try await client.allLibraryItems(libraryID: library.id)
                try await store.upsertItems(serverID: serverID, items: items)
                try await store.pruneItems(
                    serverID: serverID,
                    libraryID: library.id,
                    keeping: Set(items.map(\.id))
                )
                try await store.markRefreshed(serverID: serverID, libraryID: library.id)
                // Show each library as it lands rather than after all of them.
                await load()
            }

            let progress = try await client.myProgress()
            try await store.applyProgress(serverID: serverID, progress: progress)
            await load()
            await refreshAuthors(client: client, libraries: libraries, serverID: serverID)
            await indexForSpotlight()
        } catch is CancellationError {
            return
        } catch let error as APIError {
            refreshError = error.isTransient ? nil : error.localizedDescription
        } catch {
            refreshError = "Couldn't refresh the library."
        }
    }

    /// Fetches every library's authors. Best effort: a server without author
    /// records, a library of podcasts, or a failed request leaves the last
    /// directory in place, and the list simply shows initials.
    private func refreshAuthors(client: ABSClient, libraries: [ABSLibrary], serverID: UUID) async {
        var authors: [(id: String, name: String, hasImage: Bool, numBooks: Int?)] = []
        var fetchedAny = false
        for library in libraries where !library.isPodcast {
            guard let found = try? await client.authors(libraryID: library.id) else { continue }
            fetchedAny = true
            authors += found.map { ($0.id, $0.name, $0.hasImage, $0.numBooks) }
        }
        guard fetchedAny, !Task.isCancelled else { return }
        let directory = AuthorDirectory(authors: authors)
        authorDirectory = directory
        authorStore.save(directory, serverID: serverID)
    }

    /// The id to fetch a picture of `name` with, or nil if they have none.
    public func authorImageID(forName name: String) -> String? {
        authorDirectory.imageAuthorID(forName: name)
    }

    private func indexForSpotlight() async {
        guard let store, let serverID else { return }
        // Cap it: indexing 20,000 items on every refresh would cost more than
        // it is worth, and Spotlight is for what you reach for.
        guard let items = try? await store.items(serverID: serverID, sort: .addedAt, limit: 500) else { return }
        await spotlight.index(items)
    }

    /// Covers need the active server's address and proxy headers, which change
    /// on sign-in, on an account switch and on an address switch.
    ///
    /// The token is *not* here: `CoverImageProvider` reads it per request, so
    /// a rotation can't leave the shelves full of placeholders.
    public func coverConfiguration() async -> CoverConfiguration {
        guard let server = session.activeServer, let baseURL = session.baseURL(for: server.id) else {
            return CoverConfiguration()
        }
        return CoverConfiguration(
            baseURL: baseURL,
            headers: session.customHeaders(for: server.id)
        )
    }
}
