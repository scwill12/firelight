import Foundation

/// What the reader says about a file it is receiving.
public struct FileAck: Sendable, Equatable {
    public enum Status: UInt8, Sendable {
        /// BEGIN accepted; send from the start.
        case ready = 0
        /// Everything before `next` is written.
        case progress = 1
        /// Size and checksum matched and the file is in place.
        case done = 2
        case badChecksum = 3
        case storageError = 4
        /// The name, size or kind was not acceptable.
        case refused = 5
        /// A gap, or END arrived early: send again from `next`.
        case resend = 6
    }

    public var id: UInt8
    public var status: Status
    public var next: UInt32

    public init(id: UInt8, status: Status, next: UInt32) {
        self.id = id
        self.status = status
        self.next = next
    }
}

/// Sending one file to the reader over Bluetooth, as a stream of frames with
/// a sliding window. Pure: the caller asks for the next frame whenever the
/// radio can take one, and feeds acknowledgements back in.
///
/// The byte layout is in the firmware's `docs/read-along.md`.
public struct FileSender: Sendable {
    public enum Kind: UInt8, Sendable {
        case book = 0
        case map = 1
    }

    public enum Phase: Sendable, Equatable {
        /// BEGIN is out (or about to be) and the reader has not said ready.
        case beginning
        case sending
        /// Every byte and END are out; waiting for the verdict.
        case finishing
        case done
        case failed(FileAck.Status)
    }

    /// Bytes allowed in flight beyond the last acknowledged offset. The reader
    /// acknowledges every 8 KB, so this is two windows.
    public static let window = 16 * 1024
    /// Frame header: type, id, offset.
    static let dataHeader = 6

    public let kind: Kind
    public let name: String
    public let id: UInt8
    public private(set) var phase: Phase = .beginning
    public private(set) var sentOffset = 0
    public private(set) var ackedOffset = 0

    private let data: Data
    private let chunk: Int
    private var beginSent = false
    private var endSent = false

    /// - Parameters:
    ///   - maxWrite: the largest single write the link allows, bytes.
    public init(kind: Kind, name: String, data: Data, id: UInt8, maxWrite: Int) {
        self.kind = kind
        self.name = name
        self.data = data
        self.id = id
        // A write is a header plus payload; 244 is the largest the reader takes.
        self.chunk = max(16, min(maxWrite, 247) - Self.dataHeader)
    }

    public var totalBytes: Int { data.count }

    /// 0...1, by what the reader has confirmed.
    public var progress: Double {
        guard !data.isEmpty else { return 0 }
        return phase == .done ? 1 : Double(ackedOffset) / Double(data.count)
    }

    /// The next frame to write, or nil when the window is full or the reader must speak first.
    public mutating func nextFrame() -> Data? {
        switch phase {
        case .beginning:
            guard !beginSent else { return nil }
            beginSent = true
            return beginFrame()
        case .sending:
            if sentOffset < data.count {
                guard sentOffset - ackedOffset < Self.window else { return nil }
                let end = min(sentOffset + chunk, data.count)
                var writer = ByteWriter(capacity: Self.dataHeader + end - sentOffset)
                writer.u8(0x21)
                writer.u8(id)
                writer.u32(UInt32(sentOffset))
                var frame = Data(writer.bytes)
                frame.append(data[sentOffset..<end])
                sentOffset = end
                return frame
            }
            guard !endSent else { return nil }
            endSent = true
            phase = .finishing
            return Data([0x22, id])
        case .finishing, .done, .failed:
            return nil
        }
    }

    public mutating func handle(_ ack: FileAck) {
        guard ack.id == id else { return }
        switch ack.status {
        case .ready:
            if phase == .beginning { phase = .sending }
        case .progress:
            ackedOffset = max(ackedOffset, min(Int(ack.next), data.count))
        case .resend:
            let next = min(Int(ack.next), data.count)
            sentOffset = next
            ackedOffset = next
            endSent = false
            phase = .sending
        case .done:
            ackedOffset = data.count
            phase = .done
        case .badChecksum, .storageError, .refused:
            phase = .failed(ack.status)
        }
    }

    /// Nothing has been heard for a while: say BEGIN again, or send again from
    /// the last acknowledged byte. Harmless if the reader was only slow.
    public mutating func retransmit() {
        switch phase {
        case .beginning:
            beginSent = false
        case .sending, .finishing:
            sentOffset = ackedOffset
            endSent = false
            phase = .sending
        case .done, .failed:
            break
        }
    }

    public func abortFrame() -> Data { Data([0x23, id]) }

    private func beginFrame() -> Data {
        let nameBytes = Array(name.utf8.prefix(96))
        var writer = ByteWriter(capacity: 12 + nameBytes.count)
        writer.u8(0x20)
        writer.u8(id)
        writer.u8(kind.rawValue)
        writer.u32(UInt32(data.count))
        writer.u32(CRC32.checksum(data))
        writer.u8(UInt8(nameBytes.count))
        for byte in nameBytes { writer.u8(byte) }
        return Data(writer.bytes)
    }
}
