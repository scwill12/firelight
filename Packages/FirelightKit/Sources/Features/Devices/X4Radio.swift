import CoreBluetooth
import Foundation
import Observation
import ReadAlongKit

/// The Bluetooth link to an X4 Pro, with the phone as central.
///
/// One saved reader. Pairing is not Bluetooth bonding (the service needs no
/// encryption): it is the phone choosing which reader to talk to and
/// remembering it, so that it reconnects by itself whenever the reader is in
/// range with a book open.
///
/// Everything runs on the main queue, which is the queue the central is given,
/// so the delegate callbacks are already where the `@MainActor` state lives.
@MainActor
@Observable
public final class X4Radio: NSObject {
    public struct Reader: Identifiable, Hashable, Sendable {
        public let id: UUID
        public let name: String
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
    public private(set) var saved: Reader?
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
    @ObservationIgnored private var wantsConnection = false
    /// A scan asked for before Bluetooth finished starting; begun as soon as it does.
    @ObservationIgnored private var wantsScan = false
    @ObservationIgnored private var sequence: UInt8 = 0
    @ObservationIgnored private let defaults: UserDefaults

    private static let savedIDKey = "firelight.x4.peripheral"
    private static let savedNameKey = "firelight.x4.name"
    private static let restoreKey = "com.colewilliams.firelight.x4"

    private let serviceID = CBUUID(string: ReadAlongGATT.service)
    private let commandID = CBUUID(string: ReadAlongGATT.command)
    private let eventID = CBUUID(string: ReadAlongGATT.event)
    private let fileID = CBUUID(string: ReadAlongGATT.file)

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        super.init()
        if let id = defaults.string(forKey: Self.savedIDKey).flatMap(UUID.init(uuidString:)) {
            saved = Reader(id: id, name: defaults.string(forKey: Self.savedNameKey) ?? "X4 Pro")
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

    /// Looks for readers advertising the read-along service.
    public func scan() {
        activate()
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
        defaults.set(reader.id.uuidString, forKey: Self.savedIDKey)
        defaults.set(reader.name, forKey: Self.savedNameKey)
        saved = reader
        stopScan()
        connect()
    }

    public func forget() {
        disconnect()
        defaults.removeObject(forKey: Self.savedIDKey)
        defaults.removeObject(forKey: Self.savedNameKey)
        saved = nil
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
            let name = found.value.name ?? localName.value ?? "X4 Pro"
            let reader = Reader(id: found.value.identifier, name: name)
            if !discovered.contains(reader) { discovered.append(reader) }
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
