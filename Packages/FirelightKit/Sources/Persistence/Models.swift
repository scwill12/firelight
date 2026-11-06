import Foundation
import SwiftData

/// How the store's shape is allowed to change.
///
/// There is **no `SchemaMigrationPlan`**, and that is deliberate. The app had
/// one — a ladder of `SchemaV1` to `SchemaV7`, one per feature that added a
/// table, every stage `.lightweight` — and it was a fiction that cost a
/// session to see through.
///
/// A `VersionedSchema` returns live Swift types. `SchemaV2.models` named
/// `CachedItem.self`, which is *today's* `CachedItem`, not the two-field thing
/// it was when v2 shipped. So the versions were never historical shapes; the
/// only thing distinguishing one from the next was which types appeared in
/// the list. Add a field to `CachedItem` and every version's checksum moves
/// together, which is why v6 and v7 — identical lists — collapsed into one
/// version as far as SwiftData was concerned, and why the plan was then
/// rejected with `Duplicate version checksums detected`. That arrives as an
/// uncaught `NSException` while the container opens, so the app terminates at
/// launch and no `catch` can intervene. It had been latent for two releases:
/// the plan is only validated when a migration has actual work to do.
///
/// Dropping it loses nothing. Every stage was `.lightweight`, which is exactly
/// what SwiftData does on its own when no plan is given: add a column, drop a
/// column, add a table. The ladder was documentation wearing a load-bearing
/// costume.
///
/// **The day a change is not lightweight** — renaming an attribute whose data
/// must survive, splitting one field into two, changing a type — a real plan
/// is needed, and a real plan means versioned *model definitions*, not
/// versioned lists of the current ones: a `SchemaV8` enum with its own
/// `@Model` types frozen inside it, and a `.custom` stage that maps old to
/// new. Anything less is this bug again.
///
/// Until then: adding an optional or defaulted property, or a whole new model,
/// needs nothing here. `CurrentSchema` below is the one list to keep right.

/// Schema v7 adds a book's publication date to the library cache, and splits
/// the store in two.
///
/// Highlights are the only thing in the app the user *wrote*; everything else
/// is a cache of the server or can be rebuilt from it, and syncing a library
/// cache through iCloud would be both pointless and slow. They get their own
/// store, and their own container — see `PersistenceController` for why the
/// two cannot share a migration plan.
///
/// The publication date is what makes "new releases" mean what a reader means
/// by it rather than when the file reached the server. Additive, and the cache
/// is refetched on the next refresh anyway, so the fields simply arrive empty.
public enum SchemaV7: VersionedSchema {
    public static var versionIdentifier: Schema.Version { Schema.Version(7, 0, 0) }

    public static var models: [any PersistentModel.Type] {
        [
            ServerRecord.self, UserRecord.self, CachedLibrary.self, CachedItem.self,
            JournalEntryRecord.self, DownloadRecord.self, DownloadedFile.self,
            HighlightRecord.self, CachedEpisode.self,
        ]
    }

    /// The models that stay on this device.
    public static var localModels: [any PersistentModel.Type] {
        [
            ServerRecord.self, UserRecord.self, CachedLibrary.self, CachedItem.self,
            JournalEntryRecord.self, DownloadRecord.self, DownloadedFile.self,
            CachedEpisode.self,
        ]
    }

    /// The models that follow the user between their devices.
    public static var syncedModels: [any PersistentModel.Type] {
        [HighlightRecord.self]
    }
}

/// The schema the app currently opens.
public typealias CurrentSchema = SchemaV7

/// The private iCloud container. Must exist in the developer portal, and be
/// listed in the app's entitlements, or the container falls back to local-only.
public enum CloudKitContainer {
    public static let identifier = "iCloud.com.colewilliams.firelight"
}

/// A server the user has added. Addresses and display name only — tokens,
/// custom headers and trusted certificates live in the Keychain, keyed by `id`.
@Model
public final class ServerRecord {
    #Index<ServerRecord>([\.id])
    @Attribute(.unique) public var id: UUID
    public var displayName: String
    public var localURLString: String?
    public var remoteURLString: String
    /// Last version reported by `GET /status`, used to build the feature table
    /// before the first network call of a session.
    public var serverVersionString: String?
    public var lastConnectedAt: Date?
    /// Which address answered last, so the next launch tries that one first.
    public var lastActiveAddressRaw: String?
    public var addedAt: Date

    public init(
        id: UUID = UUID(),
        displayName: String,
        localURLString: String? = nil,
        remoteURLString: String,
        serverVersionString: String? = nil,
        lastConnectedAt: Date? = nil,
        lastActiveAddressRaw: String? = nil,
        addedAt: Date = .now
    ) {
        self.id = id
        self.displayName = displayName
        self.localURLString = localURLString
        self.remoteURLString = remoteURLString
        self.serverVersionString = serverVersionString
        self.lastConnectedAt = lastConnectedAt
        self.lastActiveAddressRaw = lastActiveAddressRaw
        self.addedAt = addedAt
    }
}

/// One signed-in ABS account on one server. A household can have several.
@Model
public final class UserRecord {
    /// `serverID` + ABS user id. ABS user ids are only unique within a server.
    @Attribute(.unique) public var compositeID: String
    public var serverID: UUID
    public var absUserID: String
    public var username: String
    public var accountType: String?
    public var defaultLibraryID: String?
    public var lastSignedInAt: Date
    /// The account the app is currently acting as.
    public var isActive: Bool

    public init(
        serverID: UUID,
        absUserID: String,
        username: String,
        accountType: String? = nil,
        defaultLibraryID: String? = nil,
        lastSignedInAt: Date = .now,
        isActive: Bool = false
    ) {
        self.compositeID = "\(serverID.uuidString):\(absUserID)"
        self.serverID = serverID
        self.absUserID = absUserID
        self.username = username
        self.accountType = accountType
        self.defaultLibraryID = defaultLibraryID
        self.lastSignedInAt = lastSignedInAt
        self.isActive = isActive
    }
}
