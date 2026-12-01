import Foundation

/// When each sentence of an ebook is spoken in its audiobook.
///
/// Entries are sorted by both time and position, so either can be searched.
/// `startMs` is *book time*, the same clock `PlaybackController` keeps: it runs
/// across every file of the audiobook, not within one.
///
/// The map is also what the X4 Pro loads from its SD card, so the byte layout
/// below is a contract with the firmware (`docs/read-along.md` there). Both
/// sides interpolate with the same integer arithmetic, which is why the tests
/// here include fixed vectors the firmware's tests repeat.
public struct AlignmentMap: Sendable, Equatable {
    public struct Entry: Sendable, Hashable {
        public var startMs: UInt32
        public var position: TextPosition

        public init(startMs: UInt32, position: TextPosition) {
            self.startMs = startMs
            self.position = position
        }
    }

    public struct Flags: OptionSet, Sendable, Hashable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }

        /// Sentence times were estimated from text length, not measured from
        /// a synchronised text. The device may say so.
        public static let estimated = Flags(rawValue: 1 << 0)
        /// Built from, and tested against, what the narrator actually said.
        /// The reader ignores this bit; it is for the phone and the person.
        public static let checked = Flags(rawValue: 1 << 1)
    }

    public enum Failure: Error, Equatable {
        case tooShort
        case badMagic
        case unsupportedVersion(UInt8)
        case truncated
        case badChecksum
        case notSorted(index: Int)
    }

    public static let currentVersion: UInt8 = 1
    public static let magic: [UInt8] = Array("FLAL".utf8)
    static let headerSize = 24
    static let entrySize = 12

    public let flags: Flags
    /// Length of the audiobook in book time.
    public let durationMs: UInt32
    /// Size of the EPUB the map was made for. The device refuses a map whose
    /// book is a different size, which catches an edition swapped on the card.
    public let epubBytes: UInt32
    public let entries: [Entry]

    /// - Throws: `Failure.notSorted` when time or position runs backwards.
    public init(flags: Flags = [], durationMs: UInt32, epubBytes: UInt32, entries: [Entry]) throws {
        for index in entries.indices.dropFirst() {
            let previous = entries[index - 1]
            let current = entries[index]
            guard current.startMs >= previous.startMs, current.position >= previous.position else {
                throw Failure.notSorted(index: index)
            }
        }
        self.flags = flags
        self.durationMs = durationMs
        self.epubBytes = epubBytes
        self.entries = entries
    }

    public var isEmpty: Bool { entries.isEmpty }

    /// A fingerprint of the whole map: the CRC-32 that ends its file. The phone says which map it is using by
    /// this, and a reader holding another one knows not to trust it.
    public var checksum: UInt32 {
        let data = encoded()
        return data.suffix(4).enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << (8 * UInt32($1.offset)) }
    }

    /// The same map with different flags. Entries are already known to be in order.
    public func with(flags newFlags: Flags) -> AlignmentMap {
        (try? AlignmentMap(flags: newFlags, durationMs: durationMs, epubBytes: epubBytes, entries: entries)) ?? self
    }

    // MARK: - Lookup

    /// Where the text is at a moment of the audio.
    ///
    /// Between two sentences in the same document the offset is interpolated
    /// linearly, so the answer moves smoothly through a long sentence. Before
    /// the first entry it is the first position; after the last, the last.
    public func position(atMs time: UInt32) -> TextPosition? {
        guard let first = entries.first, let last = entries.last else { return nil }
        if time <= first.startMs { return first.position }
        if time >= last.startMs { return last.position }

        // Last entry that starts at or before `time`.
        let index = lastIndex(where: { $0.startMs <= time })
        let lower = entries[index]
        let upper = entries[index + 1]
        guard lower.position.spine == upper.position.spine, upper.startMs > lower.startMs else {
            return lower.position
        }
        let span = UInt64(upper.startMs - lower.startMs)
        let into = UInt64(time - lower.startMs)
        let distance = UInt64(upper.position.offset - lower.position.offset)
        let moved = UInt32(distance * into / span)
        return TextPosition(spine: lower.position.spine, offset: lower.position.offset + moved)
    }

    /// When a place in the text is spoken: the inverse of `position(atMs:)`.
    public func time(at position: TextPosition) -> UInt32? {
        guard let first = entries.first, let last = entries.last else { return nil }
        if position <= first.position { return first.startMs }
        if position >= last.position {
            // The first entry at the final position, not the last: the book
            // should not seek past the sentence the reader is on.
            return entries.first(where: { $0.position == last.position })?.startMs ?? last.startMs
        }

        let index = lastIndex(where: { $0.position <= position })
        let lower = entries[index]
        let upper = entries[index + 1]
        guard lower.position.spine == upper.position.spine, upper.position.offset > lower.position.offset else {
            // Several entries can share a position; the earliest one is the
            // moment that text begins.
            return entries.first(where: { $0.position == lower.position })?.startMs ?? lower.startMs
        }
        let span = UInt64(upper.position.offset - lower.position.offset)
        let into = UInt64(position.offset - lower.position.offset)
        let distance = UInt64(upper.startMs - lower.startMs)
        return lower.startMs + UInt32(distance * into / span)
    }

    /// Index of the last entry for which `predicate` holds. The predicate must
    /// be true for a prefix of the entries and false after, which both time and
    /// position guarantee. Returns 0 when it is true for none.
    private func lastIndex(where predicate: (Entry) -> Bool) -> Int {
        var low = 0
        var high = entries.count - 1
        var found = 0
        while low <= high {
            let middle = (low + high) / 2
            if predicate(entries[middle]) {
                found = middle
                low = middle + 1
            } else {
                high = middle - 1
            }
        }
        return found
    }

    // MARK: - Bytes

    /// Layout, little-endian:
    ///
    ///     header, 24 bytes
    ///       0  "FLAL"
    ///       4  u8   version (1)
    ///       5  u8   flags (bit 0: estimated)
    ///       6  u16  reserved, 0
    ///       8  u32  entry count
    ///      12  u32  audiobook duration, ms
    ///      16  u32  EPUB size, bytes
    ///      20  u32  reserved, 0
    ///     entries, 12 bytes each
    ///       0  u32  start, ms of book time
    ///       4  u32  offset, visible code points into the spine item
    ///       8  u16  spine index
    ///      10  u16  reserved, 0
    ///     trailer
    ///       u32  CRC-32 (IEEE) of everything before it
    public func encoded() -> Data {
        var writer = ByteWriter(capacity: Self.headerSize + entries.count * Self.entrySize + 4)
        for byte in Self.magic { writer.u8(byte) }
        writer.u8(Self.currentVersion)
        writer.u8(flags.rawValue)
        writer.u16(0)
        writer.u32(UInt32(entries.count))
        writer.u32(durationMs)
        writer.u32(epubBytes)
        writer.u32(0)
        for entry in entries {
            writer.u32(entry.startMs)
            writer.u32(entry.position.offset)
            writer.u16(entry.position.spine)
            writer.u16(0)
        }
        writer.u32(CRC32.checksum(writer.bytes))
        return Data(writer.bytes)
    }

    public init(decoding data: Data) throws {
        let bytes = [UInt8](data)
        guard bytes.count >= Self.headerSize + 4 else { throw Failure.tooShort }
        guard Array(bytes[0..<4]) == Self.magic else { throw Failure.badMagic }
        var reader = ByteReader(bytes, at: 4)
        guard let version = reader.u8(), let rawFlags = reader.u8(), reader.u16() != nil,
              let count = reader.u32(), let duration = reader.u32(), let epubBytes = reader.u32(),
              reader.u32() != nil
        else { throw Failure.tooShort }
        guard version == Self.currentVersion else { throw Failure.unsupportedVersion(version) }

        let (entryBytes, overflow) = Int(count).multipliedReportingOverflow(by: Self.entrySize)
        guard !overflow, bytes.count == Self.headerSize + entryBytes + 4 else { throw Failure.truncated }

        let checkedLength = bytes.count - 4
        var trailer = ByteReader(bytes, at: checkedLength)
        guard let stored = trailer.u32(), stored == CRC32.checksum(bytes[0..<checkedLength]) else {
            throw Failure.badChecksum
        }

        var entries: [Entry] = []
        entries.reserveCapacity(Int(count))
        for _ in 0..<Int(count) {
            guard let start = reader.u32(), let offset = reader.u32(), let spine = reader.u16(),
                  reader.u16() != nil
            else { throw Failure.truncated }
            entries.append(Entry(startMs: start, position: TextPosition(spine: spine, offset: offset)))
        }
        try self.init(flags: Flags(rawValue: rawFlags), durationMs: duration, epubBytes: epubBytes, entries: entries)
    }
}

// MARK: - CRC-32

/// CRC-32/ISO-HDLC, the one zlib and the firmware's table-driven routine use.
enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 {
            value = value & 1 == 1 ? (value >> 1) ^ 0xEDB8_8320 : value >> 1
        }
        return value
    }

    static func checksum<S: Sequence>(_ bytes: S) -> UInt32 where S.Element == UInt8 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in bytes {
            crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return ~crc
    }
}
