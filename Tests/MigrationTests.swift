import Foundation
import SwiftData
import Testing
@testable import Persistence

/// The failure mode a schema change has that nothing else catches.
///
/// Every other test in this suite uses one in-memory container with one
/// configuration, which cannot see any of this. The app opens two containers
/// on disk, and the thing that went wrong went wrong *while opening them* —
/// `Duplicate version checksums detected`, raised as an uncaught
/// `NSException`, which terminates the app at launch where no `catch` can
/// intervene. These tests open the real stores on disk so that a schema change
/// which cannot be opened fails here instead of on a device.
@Suite("Schema migrations")
struct MigrationTests {
    private func temporaryStoreURL() throws -> URL {
        let directory = URL.temporaryDirectory
            .appending(path: "firelight-migration-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appending(path: "Firelight.store")
    }

    private func remove(_ storeURL: URL) {
        try? FileManager.default.removeItem(at: storeURL.deletingLastPathComponent())
    }

    private func openLocal(at storeURL: URL) throws -> ModelContainer {
        try ModelContainer(
            for: Schema(CurrentSchema.localModels),
            configurations: PersistenceController.localConfiguration(storeURL: storeURL)
        )
    }

    private func openSynced(at storeURL: URL) throws -> ModelContainer {
        // CloudKit needs an entitlement and a signed-in account, neither of
        // which a test has. Nothing here is about CloudKit.
        try ModelContainer(
            for: Schema(CurrentSchema.syncedModels),
            configurations: PersistenceController.syncedConfiguration(
                storeURL: storeURL,
                syncsWithCloudKit: false
            )
        )
    }

    @Test("Both stores open on disk, which is what the app actually does")
    func bothStoresOpen() throws {
        let storeURL = try temporaryStoreURL()
        defer { remove(storeURL) }

        let local = try openLocal(at: storeURL)
        let synced = try openSynced(at: storeURL)
        #expect(local.configurations.count == 1)
        #expect(synced.configurations.count == 1)
    }

    @Test("A store written by one launch reopens on the next")
    func reopensAnExistingStore() throws {
        let storeURL = try temporaryStoreURL()
        defer { remove(storeURL) }

        let released = Date(timeIntervalSince1970: 1_700_000_000)
        let serverID = UUID()
        do {
            let context = ModelContext(try openLocal(at: storeURL))
            context.insert(CachedItem(
                serverID: serverID,
                itemID: "item-1",
                libraryID: "lib-1",
                title: "A Book",
                sortTitle: "Book, A",
                releasedAt: released,
                releasePrecisionRaw: PublicationDate.Precision.day.rawValue
            ))
            try context.save()
        }

        // A second open of the same files is the step that fails when the
        // schema and the store disagree.
        let context = ModelContext(try openLocal(at: storeURL))
        let fetched = try context.fetch(FetchDescriptor<CachedItem>())
        #expect(fetched.count == 1)
        #expect(fetched.first?.releasedAt == released)
        #expect(fetched.first?.releasePrecisionRaw == "day")
    }

    @Test("A highlight survives a reopen of its own store")
    func syncedStoreRoundTrips() throws {
        let storeURL = try temporaryStoreURL()
        defer { remove(storeURL) }

        do {
            let context = ModelContext(try openSynced(at: storeURL))
            context.insert(HighlightRecord(
                serverID: UUID(),
                itemID: "item-1",
                text: "A passage worth keeping.",
                colorRaw: "yellow",
                locatorJSON: "{}",
                progression: 0.5
            ))
            try context.save()
        }

        let context = ModelContext(try openSynced(at: storeURL))
        #expect(try context.fetch(FetchDescriptor<HighlightRecord>()).count == 1)
    }

    @Test("The cache and the highlights are in separate files")
    func separateFiles() throws {
        let storeURL = try temporaryStoreURL()
        defer { remove(storeURL) }

        let local = PersistenceController.localConfiguration(storeURL: storeURL)
        let synced = PersistenceController.syncedConfiguration(storeURL: storeURL, syncsWithCloudKit: false)
        #expect(local.url != synced.url)
        #expect(local.name != synced.name)
    }

    @Test("Nothing in the library cache syncs to iCloud")
    func cacheNeverSyncs() throws {
        let storeURL = try temporaryStoreURL()
        defer { remove(storeURL) }

        // `cloudKitDatabase` defaults to `.automatic`, which switches CloudKit
        // on for every configuration the moment the app has the entitlement —
        // including this one, which CloudKit rejects outright, taking the whole
        // container down with it.
        let database = PersistenceController.localConfiguration(storeURL: storeURL).cloudKitDatabase
        #expect(String(describing: database) == String(describing: ModelConfiguration.CloudKitDatabase.none))
    }

    @Test("The two stores between them hold every model in the schema")
    func storesCoverTheSchema() {
        let split = (CurrentSchema.localModels + CurrentSchema.syncedModels)
            .map { String(describing: $0) }
            .sorted()
        let all = CurrentSchema.models.map { String(describing: $0) }.sorted()
        #expect(split == all)
    }

    @Test("Nothing is in both stores at once")
    func storesDoNotOverlap() {
        let local = Set(CurrentSchema.localModels.map { String(describing: $0) })
        let synced = Set(CurrentSchema.syncedModels.map { String(describing: $0) })
        #expect(local.isDisjoint(with: synced))
    }
}
