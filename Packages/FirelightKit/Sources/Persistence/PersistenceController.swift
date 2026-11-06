import Foundation
import SwiftData

/// Owns the SwiftData containers. Injected, never a singleton, so tests get an
/// in-memory store and previews get a seeded one.
///
/// **Two containers, not one container with two configurations.** They hold
/// unrelated things on different terms: the cache is a copy of the server that
/// can be thrown away and refetched, and the highlights are the user's own
/// writing, mirrored to their private iCloud database.
///
/// Under one container they shared a single schema, so every field added to
/// the cache was also a schema change for the user's iCloud-synced highlights.
/// A CloudKit schema is append-only once it has shipped, so that coupling
/// would eventually have meant padding `HighlightRecord` with fields nobody
/// wanted, permanently, to keep the cache moving. Separating them removes the
/// coupling instead. `MigrationTests` holds the line.
public struct PersistenceController: Sendable {
    /// The cache of the server, the offline progress journal and the download
    /// records. Migrated automatically; see `Models.swift` for why there is no
    /// migration plan.
    public let container: ModelContainer
    /// Highlights, and nothing else.
    ///
    /// No migration plan. Every attribute of a CloudKit-backed model has to be
    /// optional or defaulted, which means every change one can ever make to it
    /// is additive — exactly what SwiftData's automatic lightweight migration
    /// already handles. A version ladder here would buy nothing and cost the
    /// coupling described above.
    public let syncedContainer: ModelContainer

    public init(container: ModelContainer, syncedContainer: ModelContainer? = nil) {
        self.container = container
        self.syncedContainer = syncedContainer ?? container
    }

    /// The real stores, in the shared App Group container.
    public static func shared(syncsWithCloudKit: Bool = true) throws -> PersistenceController {
        let storeURL = try AppGroup.storeURL()

        let container: ModelContainer
        do {
            container = try ModelContainer(
                for: Schema(CurrentSchema.localModels),
                configurations: localConfiguration(storeURL: storeURL)
            )
        } catch {
            throw PersistenceError.storeUnavailable(String(describing: type(of: error)))
        }

        return PersistenceController(
            container: container,
            syncedContainer: try openSyncedContainer(near: storeURL, syncsWithCloudKit: syncsWithCloudKit)
        )
    }

    /// The library cache's configuration.
    ///
    /// `cloudKitDatabase` defaults to `.automatic`, which switches CloudKit on
    /// the moment the app has the iCloud entitlement — including for this
    /// store, which CloudKit rejects outright. It must say `.none` explicitly.
    public static func localConfiguration(storeURL: URL) -> ModelConfiguration {
        ModelConfiguration(
            "local",
            schema: Schema(CurrentSchema.localModels),
            url: storeURL,
            cloudKitDatabase: .none
        )
    }

    public static func syncedConfiguration(storeURL: URL, syncsWithCloudKit: Bool) -> ModelConfiguration {
        ModelConfiguration(
            "synced",
            schema: Schema(CurrentSchema.syncedModels),
            url: storeURL.deletingLastPathComponent().appending(path: "FirelightSynced.store"),
            cloudKitDatabase: syncsWithCloudKit
                ? .private(CloudKitContainer.identifier)
                : .none
        )
    }

    /// A missing iCloud entitlement, or a signed-out account, should cost the
    /// user their sync — not their highlights, and not their app.
    private static func openSyncedContainer(
        near storeURL: URL,
        syncsWithCloudKit: Bool
    ) throws -> ModelContainer {
        do {
            return try ModelContainer(
                for: Schema(CurrentSchema.syncedModels),
                configurations: syncedConfiguration(storeURL: storeURL, syncsWithCloudKit: syncsWithCloudKit)
            )
        } catch {
            guard syncsWithCloudKit else {
                throw PersistenceError.storeUnavailable(String(describing: type(of: error)))
            }
            return try openSyncedContainer(near: storeURL, syncsWithCloudKit: false)
        }
    }

    /// For tests and previews. Nothing touches disk, and nothing syncs.
    ///
    /// One container for everything here, which is why the in-memory store
    /// cannot see the checksum collision the real pair ran into — see
    /// `MigrationTests`.
    public static func inMemory() throws -> PersistenceController {
        let configuration = ModelConfiguration(
            schema: Schema(versionedSchema: CurrentSchema.self),
            isStoredInMemoryOnly: true,
            cloudKitDatabase: .none
        )
        return PersistenceController(
            container: try ModelContainer(
                for: Schema(versionedSchema: CurrentSchema.self),
                configurations: configuration
            )
        )
    }
}
