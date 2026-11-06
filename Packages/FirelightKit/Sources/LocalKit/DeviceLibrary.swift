import Foundation

/// Firelight with no server at all: books and audiobooks that are already on
/// the device.
///
/// The same idea as the demo library, pointed at the listener's own files. A
/// `URLProtocol` claims one reserved host and answers the Audiobookshelf API
/// from a catalogue on disk, so the library, the player, the reader, bookmarks
/// and progress all run their ordinary code — there is no second "offline
/// mode" for every screen to be taught about.
///
/// The one thing it differs from the demo in is that it is *not* read-only:
/// positions, bookmarks and imports are written back to the catalogue.
public enum DeviceLibrary {
    /// A reserved TLD that cannot resolve, so a request that escaped the
    /// protocol would fail loudly rather than reach a stranger.
    public static let host = "device.firelight.invalid"
    public static let baseURL = URL(string: "https://\(host)")!

    public static let libraryID = "device-library"
    public static let serverName = "On this device"
    public static let username = "device"
    public static let password = "device"

    /// Recognised by address, never by id: it is added through the ordinary
    /// `addServer`, which mints its own.
    public static func isDeviceLibrary(url: URL) -> Bool {
        guard let candidate = url.host() else { return false }
        // A subdomain counts too: it lets tests give each library its own host
        // and run side by side, where one global library would race.
        return candidate == host || candidate.hasSuffix("." + host)
    }
}

/// Where each library lives, for the one place that cannot be handed it: a
/// `URLProtocol` is constructed by the system.
///
/// Keyed by host. The app registers one library under `DeviceLibrary.host` at
/// launch; tests register their own under a host of their own, so they do not
/// trample each other or the app's.
public enum DeviceLibraryRegistry {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var libraries: [String: LocalLibrary] = [:]

    public static func library(forHost host: String?) -> LocalLibrary? {
        lock.lock(); defer { lock.unlock() }
        return host.flatMap { libraries[$0] }
    }

    public static var current: LocalLibrary? { library(forHost: DeviceLibrary.host) }

    public static func register(_ library: LocalLibrary?, forHost host: String = DeviceLibrary.host) {
        lock.lock(); defer { lock.unlock() }
        libraries[host] = library
    }
}
