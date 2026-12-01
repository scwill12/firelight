import Foundation

/// What the player is doing, as the X4 Pro needs to hear it.
public struct PlaybackState: Sendable, Equatable {
    /// Book time, in milliseconds, at the moment the message was made.
    public var audioMs: UInt32
    /// Where the text is at that moment, from the alignment map.
    public var position: TextPosition
    /// Playback rate, quantised to hundredths on the wire.
    public var rate: Double

    public init(audioMs: UInt32, position: TextPosition, rate: Double) {
        self.audioMs = audioMs
        self.position = position
        self.rate = rate
    }

    /// Rate as sent: hundredths, clamped to what a player allows.
    var rateCentis: UInt16 { UInt16(min(max((rate * 100).rounded(), 25), 1000)) }
}

/// Phone to device, written to the command characteristic (write without response).
///
/// Every message fits in 20 bytes, the default ATT payload, so none depends on
/// a larger MTU having been negotiated.
public enum PhoneMessage: Sendable, Equatable {
    /// First message of a session: which book it is about, and which map the phone is using
    /// (its checksum, 0 for none), so a reader holding a different one can tell.
    case hello(epubBytes: UInt32, mapChecksum: UInt32 = 0)
    case play(PlaybackState)
    case pause(PlaybackState)
    case seek(PlaybackState)
    case heartbeat(PlaybackState)
    /// Ask for the page the reader is showing.
    case `where`
    /// Go to the place in the state message just sent, even when the audio is paused.
    case goTo
    case bye

    public static let protocolVersion: UInt8 = 1

    enum Code {
        static let hello: UInt8 = 0x01
        static let play: UInt8 = 0x10
        static let pause: UInt8 = 0x11
        static let seek: UInt8 = 0x12
        static let heartbeat: UInt8 = 0x13
        static let `where`: UInt8 = 0x14
        static let goTo: UInt8 = 0x15
        static let bye: UInt8 = 0x1F
    }

    /// `seq` counts messages from the phone, wrapping at 256; the device uses
    /// it to drop a message that arrives behind a newer one.
    public func encoded(seq: UInt8) -> Data {
        var writer = ByteWriter(capacity: 14)
        switch self {
        case .hello(let epubBytes, let mapChecksum):
            writer.u8(Code.hello)
            writer.u8(seq)
            writer.u8(Self.protocolVersion)
            writer.u32(epubBytes)
            writer.u32(mapChecksum)
        case .play(let state): Self.write(Code.play, seq, state, to: &writer)
        case .pause(let state): Self.write(Code.pause, seq, state, to: &writer)
        case .seek(let state): Self.write(Code.seek, seq, state, to: &writer)
        case .heartbeat(let state): Self.write(Code.heartbeat, seq, state, to: &writer)
        case .where:
            writer.u8(Code.where)
            writer.u8(seq)
        case .goTo:
            writer.u8(Code.goTo)
            writer.u8(seq)
        case .bye:
            writer.u8(Code.bye)
            writer.u8(seq)
        }
        return Data(writer.bytes)
    }

    private static func write(_ code: UInt8, _ seq: UInt8, _ state: PlaybackState, to writer: inout ByteWriter) {
        writer.u8(code)
        writer.u8(seq)
        writer.u32(state.audioMs)
        state.position.write(to: &writer)
        writer.u16(state.rateCentis)
    }

    /// Reads a message back. The phone never receives these, so this exists
    /// for tests and for tools that watch the link.
    public static func decode(_ data: Data) -> (seq: UInt8, message: PhoneMessage)? {
        var reader = ByteReader([UInt8](data))
        guard let code = reader.u8(), let seq = reader.u8() else { return nil }
        func state() -> PlaybackState? {
            guard let audio = reader.u32(), let position = TextPosition.read(from: &reader),
                  let centis = reader.u16() else { return nil }
            return PlaybackState(audioMs: audio, position: position, rate: Double(centis) / 100)
        }
        switch code {
        case Code.hello:
            guard let version = reader.u8(), version == protocolVersion, let bytes = reader.u32() else { return nil }
            // The original 7-byte hello carried no checksum.
            return (seq, .hello(epubBytes: bytes, mapChecksum: reader.u32() ?? 0))
        case Code.play: return state().map { (seq, .play($0)) }
        case Code.pause: return state().map { (seq, .pause($0)) }
        case Code.seek: return state().map { (seq, .seek($0)) }
        case Code.heartbeat: return state().map { (seq, .heartbeat($0)) }
        case Code.where: return (seq, .where)
        case Code.goTo: return (seq, .goTo)
        case Code.bye: return (seq, .bye)
        default: return nil
        }
    }
}

/// What the X4 Pro reports about itself.
public struct DeviceStatus: Sendable, Equatable {
    public struct Flags: OptionSet, Sendable, Equatable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }

        /// The alignment map for the open book loaded and passed its checks.
        public static let mapLoaded = Flags(rawValue: 1 << 0)
        /// The book open on the device is the one the phone named.
        public static let bookMatches = Flags(rawValue: 1 << 1)
        /// The device is turning pages by itself.
        public static let following = Flags(rawValue: 1 << 2)
        /// The link dropped and the device stopped guessing; it shows a marker.
        public static let frozen = Flags(rawValue: 1 << 3)
        /// The map on the device is not the one the phone is using, so the device follows the phone's own positions.
        public static let mapStale = Flags(rawValue: 1 << 4)
    }

    public var flags: Flags
    /// 0...100, or nil when the device does not know.
    public var batteryPercent: Int?

    public init(flags: Flags, batteryPercent: Int?) {
        self.flags = flags
        self.batteryPercent = batteryPercent
    }
}

/// Device to phone, notified on the event characteristic.
public enum DeviceMessage: Sendable, Equatable {
    public enum Reason: UInt8, Sendable {
        /// The reader turned the page with a button.
        case pageTurn = 0
        /// The reader tapped a sentence.
        case tap = 1
        /// The answer to a `where` request.
        case report = 2
    }

    case status(DeviceStatus)
    case position(TextPosition, reason: Reason)
    case fileAck(FileAck)
    /// The first words of the page the reader has just drawn.
    case pageText(PageText)

    /// What the reader says about a page, so the phone can check the two agree.
    public struct PageText: Sendable, Equatable {
        public var position: TextPosition
        /// `PageTextCheck.wordHash` of the first and second word on the page; 0 when there was nothing to hash.
        public var first: UInt32
        public var second: UInt32

        public init(position: TextPosition, first: UInt32, second: UInt32) {
            self.position = position
            self.first = first
            self.second = second
        }
    }

    enum Code {
        static let pageText: UInt8 = 0x82
        static let position: UInt8 = 0x80
        static let status: UInt8 = 0x81
        static let fileAck: UInt8 = 0x90
    }

    public static func decode(_ data: Data) -> DeviceMessage? {
        var reader = ByteReader([UInt8](data))
        guard let code = reader.u8() else { return nil }
        switch code {
        case Code.position:
            guard reader.u8() != nil, let reason = reader.u8(),
                  let position = TextPosition.read(from: &reader) else { return nil }
            return .position(position, reason: Reason(rawValue: reason) ?? .pageTurn)
        case Code.status:
            guard let version = reader.u8(), version == PhoneMessage.protocolVersion,
                  let flags = reader.u8(), let battery = reader.u8() else { return nil }
            return .status(DeviceStatus(
                flags: DeviceStatus.Flags(rawValue: flags),
                batteryPercent: battery <= 100 ? Int(battery) : nil
            ))
        case Code.pageText:
            guard reader.u8() != nil, let position = TextPosition.read(from: &reader),
                  let first = reader.u32(), let second = reader.u32() else { return nil }
            return .pageText(PageText(position: position, first: first, second: second))
        case Code.fileAck:
            guard let id = reader.u8(), let raw = reader.u8(), let status = FileAck.Status(rawValue: raw),
                  let next = reader.u32() else { return nil }
            return .fileAck(FileAck(id: id, status: status, next: next))
        default:
            return nil
        }
    }

    /// The device's side of the wire, for tests and a simulated device.
    public func encoded(seq: UInt8) -> Data {
        var writer = ByteWriter(capacity: 16)
        switch self {
        case .position(let position, let reason):
            writer.u8(Code.position)
            writer.u8(seq)
            writer.u8(reason.rawValue)
            position.write(to: &writer)
        case .pageText(let page):
            writer.u8(Code.pageText)
            writer.u8(0)
            page.position.write(to: &writer)
            writer.u32(page.first)
            writer.u32(page.second)
        case .fileAck(let ack):
            writer.u8(Code.fileAck)
            writer.u8(ack.id)
            writer.u8(ack.status.rawValue)
            writer.u32(ack.next)
        case .status(let status):
            writer.u8(Code.status)
            writer.u8(PhoneMessage.protocolVersion)
            writer.u8(status.flags.rawValue)
            writer.u8(UInt8(status.batteryPercent.map { min(max($0, 0), 100) } ?? 255))
        }
        return Data(writer.bytes)
    }
}

/// The service and characteristics the X4 Pro advertises.
public enum ReadAlongGATT {
    public static let service = "A4C8E80B-333A-48AE-AD83-328A72EF517C"
    /// Phone to device, write without response.
    public static let command = "A4C8E80B-333A-48AE-AD83-328A72EF517D"
    /// Device to phone, notify.
    public static let event = "A4C8E80B-333A-48AE-AD83-328A72EF517E"
    /// Phone to device, file frames, write without response. Present only while the reader is receiving.
    public static let file = "A4C8E80B-333A-48AE-AD83-328A72EF517F"
}
