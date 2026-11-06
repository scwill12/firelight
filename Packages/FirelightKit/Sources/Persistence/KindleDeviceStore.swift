import Foundation

/// One Kindle, with a name on it.
///
/// A household has several, and "which one?" is a question about a person
/// rather than an address — nobody recognises their own `@kindle.com` string,
/// let alone anyone else's.
public struct KindleDevice: Sendable, Hashable, Codable, Identifiable {
    public let id: UUID
    /// Whose it is: "Cole's Kindle", "Mum", "The kids' Paperwhite".
    public var name: String
    public var address: String

    public init(id: UUID = UUID(), name: String, address: String) {
        self.id = id
        self.name = name
        self.address = address
    }

    /// Trimmed, and never empty: an unnamed device falls back to the part of
    /// the address before the `@`, which is at least recognisable.
    public var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let local = address.split(separator: "@").first.map(String.init) ?? address
        return local.isEmpty ? address : local
    }
}

/// The Kindles this person sends books to.
///
/// Defaults-backed for the reason `ReadingEditionStore` sets out: a handful of
/// names and addresses is not worth a schema version, and this project's
/// migration plan covers two stores at once, so adding a model to one forces a
/// no-op bump on the other. `@unchecked` because `UserDefaults` is thread-safe
/// but unmarked, and this type holds no mutable state of its own.
public struct KindleDeviceStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private static let devicesKey = "firelight.kindle.devices"
    private static let lastUsedKey = "firelight.kindle.lastUsed"
    /// What a single-address version of Firelight wrote.
    static let legacyAddressKey = "firelight.kindleAddress"

    public init(defaults: UserDefaults? = nil) {
        self.defaults = defaults ?? AppGroup.defaults ?? .standard
    }

    /// Every saved Kindle, in the order they were added.
    public func devices() -> [KindleDevice] {
        guard let data = defaults.data(forKey: Self.devicesKey),
              let decoded = try? JSONDecoder().decode([KindleDevice].self, from: data)
        else { return [] }
        return decoded
    }

    /// Adds a device, or replaces the one with the same id.
    public func save(_ device: KindleDevice) {
        var all = devices()
        if let index = all.firstIndex(where: { $0.id == device.id }) {
            all[index] = device
        } else {
            all.append(device)
        }
        write(all)
    }

    public func remove(id: UUID) {
        write(devices().filter { $0.id != id })
        if lastUsedID == id { lastUsedID = nil }
    }

    /// The one to offer first next time. Sending to the same Kindle twice
    /// running is far more likely than switching.
    public var lastUsedID: UUID? {
        get { defaults.string(forKey: Self.lastUsedKey).flatMap(UUID.init(uuidString:)) }
        nonmutating set {
            if let newValue {
                defaults.set(newValue.uuidString, forKey: Self.lastUsedKey)
            } else {
                defaults.removeObject(forKey: Self.lastUsedKey)
            }
        }
    }

    /// Which device to select when the sheet opens: the last one used, else
    /// the only one, else nothing.
    public func preferred() -> KindleDevice? {
        let all = devices()
        if let lastUsedID, let match = all.first(where: { $0.id == lastUsedID }) { return match }
        return all.count == 1 ? all.first : all.first
    }

    /// Moves the single address an earlier version saved into the list.
    ///
    /// Runs once and leaves the old key in place: a version that still reads
    /// it keeps working, and the guard below means a second run cannot
    /// duplicate the entry.
    @discardableResult
    public func adoptLegacyAddress(named name: String) -> KindleDevice? {
        guard let legacy = defaults.string(forKey: Self.legacyAddressKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !legacy.isEmpty
        else { return nil }
        guard !devices().contains(where: { $0.address.caseInsensitiveCompare(legacy) == .orderedSame })
        else { return nil }

        let device = KindleDevice(name: name, address: legacy)
        save(device)
        lastUsedID = device.id
        return device
    }

    private func write(_ devices: [KindleDevice]) {
        guard let data = try? JSONEncoder().encode(devices) else { return }
        defaults.set(data, forKey: Self.devicesKey)
    }
}
