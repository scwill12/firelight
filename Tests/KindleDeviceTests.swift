import Foundation
import Testing
@testable import Persistence

@Suite("The Kindles in the house")
struct KindleDeviceStoreTests {
    private func store() -> (KindleDeviceStore, UserDefaults, String) {
        let suite = "firelight.tests.kindles.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        return (KindleDeviceStore(defaults: defaults), defaults, suite)
    }

    @Test("A device survives a round trip")
    func roundTrip() {
        let (store, defaults, suite) = store()
        defer { defaults.removePersistentDomain(forName: suite) }

        let device = KindleDevice(name: "Mum", address: "mum@kindle.com")
        store.save(device)
        #expect(store.devices() == [device])
    }

    @Test("Saving the same id edits rather than duplicates")
    func editsInPlace() {
        let (store, defaults, suite) = store()
        defer { defaults.removePersistentDomain(forName: suite) }

        var device = KindleDevice(name: "Mum", address: "mum@kindle.com")
        store.save(device)
        device.name = "Mum's Paperwhite"
        store.save(device)

        #expect(store.devices().count == 1)
        #expect(store.devices().first?.name == "Mum's Paperwhite")
    }

    @Test("Removing a device also forgets it was the last used")
    func removingClearsLastUsed() {
        let (store, defaults, suite) = store()
        defer { defaults.removePersistentDomain(forName: suite) }

        let device = KindleDevice(name: "Mine", address: "me@kindle.com")
        store.save(device)
        store.lastUsedID = device.id
        store.remove(id: device.id)

        #expect(store.devices().isEmpty)
        #expect(store.lastUsedID == nil)
    }

    @Test("The last one used is offered first")
    func prefersTheLastUsed() {
        let (store, defaults, suite) = store()
        defer { defaults.removePersistentDomain(forName: suite) }

        let first = KindleDevice(name: "Mine", address: "me@kindle.com")
        let second = KindleDevice(name: "Mum", address: "mum@kindle.com")
        store.save(first)
        store.save(second)
        store.lastUsedID = second.id

        #expect(store.preferred() == second)
    }

    @Test("An address saved before Kindles had names is adopted, once")
    func adoptsTheLegacyAddress() {
        let (store, defaults, suite) = store()
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set("old@kindle.com", forKey: KindleDeviceStore.legacyAddressKey)

        let adopted = store.adoptLegacyAddress(named: "My Kindle")
        #expect(adopted?.address == "old@kindle.com")
        #expect(store.devices().count == 1)
        #expect(store.lastUsedID == adopted?.id)

        // A second launch must not add it again.
        #expect(store.adoptLegacyAddress(named: "My Kindle") == nil)
        #expect(store.devices().count == 1)
    }

    @Test("Nothing to adopt when no earlier address was saved")
    func nothingToAdopt() {
        let (store, defaults, suite) = store()
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(store.adoptLegacyAddress(named: "My Kindle") == nil)
        #expect(store.devices().isEmpty)
    }

    @Test("An unnamed Kindle still shows something recognisable")
    func fallsBackToTheLocalPart() {
        #expect(KindleDevice(name: "  ", address: "cole_42@kindle.com").displayName == "cole_42")
        #expect(KindleDevice(name: "Mum", address: "mum@kindle.com").displayName == "Mum")
    }
}
