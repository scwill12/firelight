import CoreBluetooth
import Foundation
import Observation
import ReadAlongKit

/// The Bluetooth link to an X4 Pro, with the phone as central.
///
/// One saved reader per kind of device (an X4 Pro, a Kindle running Shelfbound),
/// one of them active at a time. Both speak the same service, so one radio
/// carries either; `use(_:)` says which. Pairing is not Bluetooth bonding (the service needs no
/// encryption): it is the phone choosing which reader to talk to and
/// remembering it, so that it reconnects by itself whenever the reader is in
/// range with a book open.
///
/// Everything runs on the main queue, which is the queue the central is given,
/// so the delegate callbacks are already where the `@MainActor` state lives.
@MainActor
@Observable
public final class X4Radio: NSObject {
    /// Which kind of reader. Told apart by the name it advertises, because
    /// both offer the same service.
    public enum Kind: String, CaseIterable, Sendable {
        case x4
        case kindle

        public init(advertisedName name: String) {
            self = name.lowercased().contains("shelfbound") ? .kindle : .x4
        }

        var defaultName: String { self == .kindle ? "Kindle" : "X4 Pro" }
        /// The x4 keys are the original ones, so a reader paired before there
        /// were two kinds is still paired.
        var idKey: String { self == .x4 ? "firelight.x4.peripheral" : "firelight.kindle.peripheral" }
        var nameKey: String { self == .x4 ? "firelight.x4.name" : "firelight.kindle.name" }
    }

    public struct Reader: Identifiable, Hashable, Sendable {
        public let id: UUID
        public let name: String

        public var kind: Kind { Kind(advertisedName: name) }
    }

    public enum State: Equatable, Sendable {
        /// Bluetooth is off, or Firelight has no permission to use it.
        case unavailable(Reason)
        case idle
        case scanning
        case connecting
        case connected

        public enum Reason: Equatable, Sendable { case off, notAllowed, unsupported }
    }

    public private(set) var state: State = .idle
    public private(set) var discovered: [Reader] = []
    /// The reader of the active kind, if it has been paired.
    public var saved: Reader? { savedReaders[active] }
    public private(set) var active: Kind = .x4
    @ObservationIgnored private var scanKind: Kind?
    /// Battery and flags the reader last reported.
    public private(set) var status: DeviceStatus?

    /// A message from the reader.
    @ObservationIgnored public var onMessage: (@MainActor (DeviceMessage) -> Void)?
    /// The link became usable, or stopped being.
    @ObservationIgnored public var onLink: (@MainActor (ReadAlongSession.Link) -> Void)?

    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var peripheral: CBPeripheral?
    @ObservationIgnored private var command: CBCharacteristic?
    @ObservationIgnored private var events: CBCharacteristic?
    @ObservationIgnored private var fileCharacteristic: CBCharacteristic?
    private var savedReaders: [Kind: Reader] = [:]
    @ObservationIgnored private var wantsConnection = false
    /// A scan asked for before Bluetooth finished starting; begun as soon as it does.
    @ObservationIgnored private var wantsScan = false
    @ObservationIgnored private var sequence: UInt8 = 0
    @ObservationIgnored private let defaults: UserDefaults

    private static let activeKey = "firelight.readalong.active"
    private static let restoreKey = "com.colewilliams.firelight.x4"

    private let serviceID = CBUUID(string: ReadAlongGATT.service)
    private let commandID = CBUUID(string: ReadAlongGATT.command)
    private let eventID = CBUUID(string: ReadAlongGATT.event)
    private let fileID = CBUUID(string: ReadAlongGATT.file)

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        super.init()
        for kind in Kind.allCases {
            if let id = defaults.string(forKey: kind.idKey).flatMap(UUID.init(uuidString:)) {
                savedReaders[kind] = Reader(id: id, name: defaults.string(forKey: kind.nameKey) ?? kind.defaultName)
            }
        }
        if let raw = defaults.string(forKey: Self.activeKey), let kind = Kind(rawValue: raw), savedReaders[kind] != nil {
            active = kind
        } else if let first = Kind.allCases.first(where: { savedReaders[$0] != nil }) {
            active = first
        }
    }

    // MARK: - Public

    /// Creates the central, which is what asks for Bluetooth permission. Nothing
    /// touches Bluetooth before the first call, so a person who never uses the
    /// feature is never asked.
    public func activate() {
        guard central == nil else { return }
        central = CBCentralManager(
            delegate: self, queue: .main,
            options: [CBCentralManagerOptionRestoreIdentifierKey: Self.restoreKey]
        )
    }

    /// The reader paired for a kind, whether or not it is the active one.
    public func saved(for kind: Kind) -> Reader? { savedReaders[kind] }

    /// The kinds with a reader paired, the one in use first, so a menu lists
    /// only what the person can actually connect to.
    public var pairedKinds: [Kind] {
        Kind.allCases.filter { savedReaders[$0] != nil }.sorted { $0 == active && $1 != active }
    }

    /// Makes `kind` the reader the radio talks to. A link to the other kind is dropped first.
    public func use(_ kind: Kind) {
        guard kind != active else { return }
        disconnect()
        active = kind
        defaults.set(kind.rawValue, forKey: Self.activeKey)
    }

    /// Looks for readers advertising the read-along service. With a kind, only
    /// readers of that kind are listed, so the Kindle's screen never offers an X4.
    public func scan(for kind: Kind? = nil) {
        activate()
        scanKind = kind
        discovered = []
        wantsScan = true
        // A central made a moment ago is still starting; the state callback begins the scan.
        guard central?.state == .poweredOn else { return }
        beginScan()
    }

    private func beginScan() {
        central?.scanForPeripherals(withServices: [serviceID], options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        state = .scanning
    }

    public func stopScan() {
        wantsScan = false
        central?.stopScan()
        if state == .scanning { state = peripheral == nil ? .idle : .connecting }
    }

    /// Picks a reader and remembers it.
    public func pair(_ reader: Reader) {
        let kind = reader.kind
        defaults.set(reader.id.uuidString, forKey: kind.idKey)
        defaults.set(reader.name, forKey: kind.nameKey)
        savedReaders[kind] = reader
        stopScan()
        use(kind)
        connect()
    }

    /// Forgets the reader of a kind (the active one by default).
    public func forget(_ kind: Kind? = nil) {
        let kind = kind ?? active
        if kind == active { disconnect() }
        defaults.removeObject(forKey: kind.idKey)
        defaults.removeObject(forKey: kind.nameKey)
        savedReaders[kind] = nil
        if kind == active, let other = Kind.allCases.first(where: { savedReaders[$0] != nil }) {
            active = other
            defaults.set(other.rawValue, forKey: Self.activeKey)
        }
    }

    /// Connects to the saved reader, and keeps trying: CoreBluetooth holds a
    /// connection request open with no timeout, so the reader is picked up
    /// whenever it starts advertising.
    public func connect() {
        activate()
        wantsConnection = true
        guard let saved, central?.state == .poweredOn else { return }
        if peripheral?.identifier == saved.id, peripheral?.state != .disconnected { return }
        guard let known = central?.retrievePeripherals(withIdentifiers: [saved.id]).first else {
            // Not known to this phone any more; look for it again.
            central?.scanForPeripherals(withServices: [serviceID])
            return
        }
        peripheral = known
        known.delegate = self
        state = .connecting
        central?.connect(known)
    }

    public func disconnect() {
        wantsConnection = false
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        resetLink()
        state = .idle
    }

    /// Writes one message without waiting for an answer. False if the link is not up.
    @discardableResult
    public func send(_ message: PhoneMessage) -> Bool {
        guard let peripheral, let command, state == .connected else { return false }
        let data = message.encoded(seq: sequence)
        sequence &+= 1
        peripheral.writeValue(data, for: command, type: .withoutResponse)
        return true
    }

    /// Writes one file frame if the link can take it right now. The caller asks
    /// again later when this says no; CoreBluetooth drops a write it was not ready for.
    public func writeFile(_ frame: Data) -> Bool {
        guard let peripheral, let fileCharacteristic, state == .connected,
              peripheral.canSendWriteWithoutResponse else { return false }
        peripheral.writeValue(frame, for: fileCharacteristic, type: .withoutResponse)
        return true
    }

    /// The largest single write the link takes, in bytes.
    public var maximumWriteLength: Int {
        peripheral?.maximumWriteValueLength(for: .withoutResponse) ?? 20
    }

    public var canSendFiles: Bool { fileCharacteristic != nil }
    public var canWriteFile: Bool { state == .connected && peripheral?.canSendWriteWithoutResponse == true }

    // MARK: - Private

    private func resetLink() {
        peripheral = nil
        command = nil
        events = nil
        fileCharacteristic = nil
        status = nil
    }

    private func linkLost() {
        let wasConnected = state == .connected
        command = nil
        events = nil
        fileCharacteristic = nil
        status = nil
        if wasConnected { onLink?(.disconnected) }
        if wantsConnection, let peripheral {
            state = .connecting
            central?.connect(peripheral)
        } else {
            state = .idle
        }
    }
}

// MARK: - Central

/// CoreBluetooth hands its objects to delegate methods that Swift cannot prove are on the main
/// actor, though the central is created on the main queue and so they are. The box carries a
/// value across that gap; it is only ever opened inside `MainActor.assumeIsolated`.
private struct OnMain<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

extension X4Radio: CBCentralManagerDelegate {
    nonisolated public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let central = OnMain(central)
        MainActor.assumeIsolated {
            switch central.value.state {
            case .poweredOn:
                if state == .unavailable(.off) || state == .unavailable(.notAllowed) { state = .idle }
                if wantsScan { beginScan() } else if wantsConnection || saved != nil { connect() }
            case .unauthorized:
                state = .unavailable(.notAllowed)
            case .unsupported:
                state = .unavailable(.unsupported)
            default:
                let wasConnected = state == .connected
                state = .unavailable(.off)
                if wasConnected { onLink?(.disconnected) }
                resetLink()
            }
        }
    }

    nonisolated public func centralManager(
        _ central: CBCentralManager, willRestoreState dict: [String: Any]
    ) {
        let restored = OnMain((dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral]) ?? [])
        MainActor.assumeIsolated {
            if let first = restored.value.first(where: { $0.identifier == saved?.id }) {
                peripheral = first
                first.delegate = self
                wantsConnection = true
            }
        }
    }

    nonisolated public func centralManager(
        _ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any], rssi RSSI: NSNumber
    ) {
        let central = OnMain(central)
        let found = OnMain(peripheral)
        let localName = OnMain(advertisementData[CBAdvertisementDataLocalNameKey] as? String)
        MainActor.assumeIsolated {
            let name = found.value.name ?? localName.value ?? (scanKind ?? .x4).defaultName
            let reader = Reader(id: found.value.identifier, name: name)
            if (scanKind == nil || reader.kind == scanKind), !discovered.contains(reader) { discovered.append(reader) }
            // A saved reader found while looking for it: take it.
            if state != .scanning, reader.id == saved?.id, wantsConnection {
                central.value.stopScan()
                connect()
            }
        }
    }

    nonisolated public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        let connected = OnMain(peripheral)
        MainActor.assumeIsolated {
            connected.value.discoverServices([serviceID])
        }
    }

    nonisolated public func centralManager(
        _ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?
    ) {
        MainActor.assumeIsolated { linkLost() }
    }

    nonisolated public func centralManager(
        _ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?
    ) {
        MainActor.assumeIsolated { linkLost() }
    }
}

// MARK: - Peripheral

extension X4Radio: CBPeripheralDelegate {
    nonisolated public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        let peripheral = OnMain(peripheral)
        MainActor.assumeIsolated {
            guard let service = peripheral.value.services?.first(where: { $0.uuid == serviceID }) else { return }
            peripheral.value.discoverCharacteristics([commandID, eventID, fileID], for: service)
        }
    }

    nonisolated public func peripheral(
        _ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?
    ) {
        let peripheral = OnMain(peripheral)
        let service = OnMain(service)
        MainActor.assumeIsolated {
            for characteristic in service.value.characteristics ?? [] {
                if characteristic.uuid == commandID { command = characteristic }
                if characteristic.uuid == eventID { events = characteristic }
                if characteristic.uuid == fileID { fileCharacteristic = characteristic }
            }
            if let events { peripheral.value.setNotifyValue(true, for: events) }
        }
    }

    nonisolated public func peripheral(
        _ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?
    ) {
        let characteristic = OnMain(characteristic)
        MainActor.assumeIsolated {
            guard characteristic.value.uuid == eventID, characteristic.value.isNotifying, command != nil else { return }
            state = .connected
            onLink?(.ready)
        }
    }

    nonisolated public func peripheral(
        _ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?
    ) {
        let characteristic = OnMain(characteristic)
        MainActor.assumeIsolated {
            guard characteristic.value.uuid == eventID, let data = characteristic.value.value,
                  let message = DeviceMessage.decode(data) else { return }
            if case .status(let status) = message { self.status = status }
            onMessage?(message)
        }
    }
}
