import Foundation

/// A place in an EPUB that survives any change of layout.
///
/// The X4 Pro paginates a book itself, so a page number means nothing across
/// the two devices. What both sides can agree on is where the text is: which
/// reading-order document (`spine`), and how many visible characters into it
/// (`offset`).
///
/// `offset` is the device's own unit, not an invention. The firmware counts
/// the Unicode code points of the XML character data inside `<body>`, leaving
/// out `head`, `style`, `script`, `title` and `rp`, and records that count for
/// every page it lays out. `VisibleTextScanner` reproduces the same count from
/// the XHTML. The rules are in `docs/read-along.md` in the firmware repository.
///
/// The spine index is the reading-order index (0 is the first item in the
/// OPF's `<spine>`), the same numbering Readium and the firmware both use.
public struct TextPosition: Sendable, Hashable, Comparable, Codable {
    public var spine: UInt16
    public var offset: UInt32

    public init(spine: UInt16, offset: UInt32) {
        self.spine = spine
        self.offset = offset
    }

    public static let start = TextPosition(spine: 0, offset: 0)

    public static func < (lhs: TextPosition, rhs: TextPosition) -> Bool {
        (lhs.spine, lhs.offset) < (rhs.spine, rhs.offset)
    }

    /// Bytes on the wire and in a map entry's position fields.
    public static let wireSize = 6

    func write(to writer: inout ByteWriter) {
        writer.u16(spine)
        writer.u32(offset)
    }

    static func read(from reader: inout ByteReader) -> TextPosition? {
        guard let spine = reader.u16(), let offset = reader.u32() else { return nil }
        return TextPosition(spine: spine, offset: offset)
    }
}

// MARK: - Little-endian bytes

/// Everything on the wire and on the SD card is little-endian, because the
/// ESP32 is and a struct can then be read in place.
struct ByteWriter {
    private(set) var bytes: [UInt8] = []

    init(capacity: Int = 0) { bytes.reserveCapacity(capacity) }

    mutating func u8(_ value: UInt8) { bytes.append(value) }

    mutating func u16(_ value: UInt16) {
        bytes.append(UInt8(truncatingIfNeeded: value))
        bytes.append(UInt8(truncatingIfNeeded: value >> 8))
    }

    mutating func u32(_ value: UInt32) {
        for shift in stride(from: 0, to: 32, by: 8) {
            bytes.append(UInt8(truncatingIfNeeded: value >> UInt32(shift)))
        }
    }
}

struct ByteReader {
    private let bytes: [UInt8]
    private(set) var index: Int

    init(_ bytes: [UInt8], at index: Int = 0) {
        self.bytes = bytes
        self.index = index
    }

    var remaining: Int { bytes.count - index }

    mutating func u8() -> UInt8? {
        guard remaining >= 1 else { return nil }
        defer { index += 1 }
        return bytes[index]
    }

    mutating func u16() -> UInt16? {
        guard remaining >= 2 else { return nil }
        defer { index += 2 }
        return UInt16(bytes[index]) | UInt16(bytes[index + 1]) << 8
    }

    mutating func u32() -> UInt32? {
        guard remaining >= 4 else { return nil }
        defer { index += 4 }
        var value: UInt32 = 0
        for offset in 0..<4 { value |= UInt32(bytes[index + offset]) << UInt32(8 * offset) }
        return value
    }
}
