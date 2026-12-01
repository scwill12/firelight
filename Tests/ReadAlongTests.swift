import Foundation
import Testing
@testable import ReadAlongKit

// MARK: - Position

@Suite("Text positions")
struct TextPositionTests {
    @Test("Order is by document, then by offset into it")
    func ordering() {
        #expect(TextPosition(spine: 1, offset: 900) < TextPosition(spine: 2, offset: 0))
        #expect(TextPosition(spine: 2, offset: 4) < TextPosition(spine: 2, offset: 5))
        #expect(!(TextPosition(spine: 2, offset: 5) < TextPosition(spine: 2, offset: 5)))
    }

    @Test("A position is six little-endian bytes")
    func wire() {
        var writer = ByteWriter()
        TextPosition(spine: 0x0102, offset: 0x0A0B0C0D).write(to: &writer)
        #expect(writer.bytes == [0x02, 0x01, 0x0D, 0x0C, 0x0B, 0x0A])

        var reader = ByteReader(writer.bytes)
        #expect(TextPosition.read(from: &reader) == TextPosition(spine: 0x0102, offset: 0x0A0B0C0D))
        #expect(TextPosition.read(from: &reader) == nil)
    }
}

// MARK: - Counting visible text

@Suite("Counting visible text the way the device does")
struct VisibleTextScannerTests {
    private func scan(_ xhtml: String) -> VisibleTextScanner.Result {
        VisibleTextScanner().scan(xhtml)
    }

    private func string(_ result: VisibleTextScanner.Result) -> String {
        String(String.UnicodeScalarView(result.text))
    }

    @Test("Only the body counts")
    func bodyOnly() {
        let result = scan("<html><head><title>T</title><style>p{}</style></head><body><p>Hello</p></body></html>")
        #expect(string(result) == "Hello")
    }

    @Test("Whitespace between tags counts, because the parser reports it")
    func tagWhitespace() {
        let result = scan("<body>\n  <p>Hi</p>\n</body>")
        #expect(string(result) == "\n  Hi\n")
        #expect(result.count == 6)
    }

    @Test("CRLF and a lone CR are one newline each")
    func lineEndings() {
        #expect(string(scan("<body><p>a\r\nb</p></body>")) == "a\nb")
        #expect(string(scan("<body><p>a\rb</p></body>")) == "a\nb")
        #expect(string(scan("<body><p>a\n\nb</p></body>")) == "a\n\nb")
        #expect(string(scan("<body><p>a\r\r\nb</p></body>")) == "a\n\nb")
    }

    @Test("A named entity counts as its value, a numeric one as one code point")
    func entities() {
        #expect(string(scan("<body><p>a&amp;b</p></body>")) == "a&b")
        #expect(string(scan("<body><p>a&#8212;b&#x2014;c</p></body>")) == "a—b—c")
        #expect(scan("<body><p>x&nbsp;y</p></body>").count == 3)
        #expect(scan("<body><p>&hellip;</p></body>").count == 1)
    }

    @Test("An entity the device does not know counts as its literal characters")
    func unknownEntity() {
        let result = scan("<body><p>a&bogus;b</p></body>")
        #expect(string(result) == "a&bogus;b")
        #expect(result.count == 9)
    }

    @Test("A stray ampersand is only an ampersand")
    func strayAmpersand() {
        #expect(string(scan("<body><p>fish & chips</p></body>")) == "fish & chips")
    }

    @Test("Script, style, title and ruby parentheses are not visible, and nested content stays hidden")
    func hiddenElements() {
        let result = scan("<body><p>a<script>var x = 1;<b>no</b></script>b<rp>(</rp>c</p></body>")
        #expect(string(result) == "abc")
    }

    @Test("Comments, processing instructions and doctype add nothing")
    func nonText() {
        let result = scan("<?xml version=\"1.0\"?><!DOCTYPE html><html><body><!-- a > b --><p>x</p></body></html>")
        #expect(string(result) == "x")
    }

    @Test("A > inside an attribute value does not end the tag")
    func quotedAngle() {
        #expect(string(scan("<body><p title=\"a>b\">hi</p></body>")) == "hi")
    }

    @Test("CDATA is text")
    func cdata() {
        #expect(string(scan("<body><p><![CDATA[a<b]]>c</p></body>")) == "a<bc")
    }

    @Test("Ids are recorded where their element begins")
    func ids() {
        let result = scan("<body><p id=\"one\">Hello </p><p id='two'>World</p><span class=\"x\" id=\"three\">!</span></body>")
        #expect(result.idOffsets["one"] == 0)
        #expect(result.idOffsets["two"] == 6)
        #expect(result.idOffsets["three"] == 11)
    }

    @Test("Namespaced and upper-case tags are recognised")
    func tagNames() {
        let result = scan("<HTML><BODY><xhtml:p>a</xhtml:p><SCRIPT>no</SCRIPT></BODY></HTML>")
        #expect(string(result) == "a")
    }

    @Test("Block boundaries mark where paragraphs begin and end")
    func blocks() {
        let result = scan("<body><p>One.</p><p>Two.</p></body>")
        #expect(result.blockBoundaries == [0, 4, 8])
    }

    @Test("Invalid markup never traps")
    func garbage() {
        _ = scan("<body><p>unterminated")
        _ = scan("<body><p attr=\"unterminated")
        _ = scan("<!-- never closed")
        _ = scan("<body>&#99999999999;&#xZZ;</body>")
        _ = scan("")
    }
}

// MARK: - Sentences

@Suite("Finding sentences")
struct SentenceSplitterTests {
    private func starts(_ text: String, blocks: [UInt32] = [0]) -> [Int] {
        let scalars = Array(text.unicodeScalars)
        return SentenceSplitter.starts(in: scalars, blockBoundaries: blocks).map(Int.init)
    }

    @Test("Full stops, question marks and exclamation marks end a sentence")
    func basic() {
        #expect(starts("One. Two? Three! Four.") == [0, 5, 10, 17])
    }

    @Test("A closing quote belongs to the sentence it closes")
    func quotes() {
        #expect(starts("“Go.” He went.") == [0, 6])
    }

    @Test("Abbreviations and initials do not end a sentence")
    func abbreviations() {
        #expect(starts("Mr. Smith left. Dr. Who stayed.") == [0, 16])
        #expect(starts("J. R. R. Tolkien wrote it. Fine.") == [0, 27])
    }

    @Test("A lower-case word after a full stop means it was not the end")
    func lowercaseFollows() {
        #expect(starts("It cost 3.50 dollars. Then more.") == [0, 22])
        #expect(starts("He said so. then left.") == [0])
    }

    @Test("An ellipsis is one ending, and the sentence after it starts after it")
    func ellipsis() {
        #expect(starts("Wait... What?") == [0, 8])
    }

    @Test("A block boundary starts a sentence even without punctuation")
    func blockBoundary() {
        #expect(starts("Chapter One\nIt began.", blocks: [0, 12]) == [0, 12])
    }

    @Test("Leading and repeated whitespace is skipped")
    func whitespace() {
        #expect(starts("  \n One.   Two.") == [4, 11])
        #expect(starts("") == [])
        #expect(starts("   ") == [])
    }
}

// MARK: - The alignment map

private func makeMap(flags: AlignmentMap.Flags = [], duration: UInt32 = 100_000) throws -> AlignmentMap {
    try AlignmentMap(
        flags: flags,
        durationMs: duration,
        epubBytes: 123_456,
        entries: [
            .init(startMs: 0, position: .init(spine: 0, offset: 0)),
            .init(startMs: 10_000, position: .init(spine: 0, offset: 1_000)),
            .init(startMs: 30_000, position: .init(spine: 0, offset: 3_000)),
            .init(startMs: 30_000, position: .init(spine: 1, offset: 0)),
            .init(startMs: 50_000, position: .init(spine: 1, offset: 500)),
        ]
    )
}

@Suite("The alignment map")
struct AlignmentMapTests {
    @Test("Out-of-order entries are refused")
    func sorted() {
        #expect(throws: AlignmentMap.Failure.notSorted(index: 1)) {
            try AlignmentMap(durationMs: 10, epubBytes: 1, entries: [
                .init(startMs: 5, position: .init(spine: 0, offset: 0)),
                .init(startMs: 4, position: .init(spine: 0, offset: 10)),
            ])
        }
        #expect(throws: AlignmentMap.Failure.notSorted(index: 1)) {
            try AlignmentMap(durationMs: 10, epubBytes: 1, entries: [
                .init(startMs: 5, position: .init(spine: 0, offset: 10)),
                .init(startMs: 6, position: .init(spine: 0, offset: 9)),
            ])
        }
    }

    // These vectors are repeated, number for number, by the firmware's tests.
    @Test("Time to position, interpolating inside a document")
    func positionAtTime() throws {
        let map = try makeMap()
        #expect(map.position(atMs: 0) == .init(spine: 0, offset: 0))
        #expect(map.position(atMs: 5_000) == .init(spine: 0, offset: 500))
        #expect(map.position(atMs: 10_000) == .init(spine: 0, offset: 1_000))
        #expect(map.position(atMs: 20_000) == .init(spine: 0, offset: 2_000))
        #expect(map.position(atMs: 29_999) == .init(spine: 0, offset: 2_999))
        #expect(map.position(atMs: 40_000) == .init(spine: 1, offset: 250))
        #expect(map.position(atMs: 50_000) == .init(spine: 1, offset: 500))
        #expect(map.position(atMs: 99_000) == .init(spine: 1, offset: 500))
    }

    @Test("Time rounds down, never ahead of the narration")
    func rounding() throws {
        let map = try AlignmentMap(durationMs: 10, epubBytes: 1, entries: [
            .init(startMs: 0, position: .init(spine: 0, offset: 0)),
            .init(startMs: 3, position: .init(spine: 0, offset: 10)),
        ])
        #expect(map.position(atMs: 1) == .init(spine: 0, offset: 3))
        #expect(map.position(atMs: 2) == .init(spine: 0, offset: 6))
    }

    @Test("Position to time is the inverse")
    func timeAtPosition() throws {
        let map = try makeMap()
        #expect(map.time(at: .init(spine: 0, offset: 0)) == 0)
        #expect(map.time(at: .init(spine: 0, offset: 500)) == 5_000)
        #expect(map.time(at: .init(spine: 0, offset: 2_000)) == 20_000)
        #expect(map.time(at: .init(spine: 1, offset: 0)) == 30_000)
        #expect(map.time(at: .init(spine: 1, offset: 250)) == 40_000)
        #expect(map.time(at: .init(spine: 1, offset: 9_999)) == 50_000)
        #expect(map.time(at: .init(spine: 0, offset: 0)) == 0)
    }

    @Test("A boundary between documents has no interpolation across it")
    func acrossDocuments() throws {
        let map = try makeMap()
        // Between the last sentence of document 0 and the first of document 1 the
        // text jumps; the answer is the earlier sentence until the later begins.
        #expect(map.position(atMs: 30_000) == .init(spine: 1, offset: 0))
    }

    @Test("An empty map answers nothing")
    func empty() throws {
        let map = try AlignmentMap(durationMs: 10, epubBytes: 1, entries: [])
        #expect(map.position(atMs: 5) == nil)
        #expect(map.time(at: .start) == nil)
    }

    @Test("Round trip through bytes")
    func roundTrip() throws {
        let map = try makeMap(flags: .estimated)
        let decoded = try AlignmentMap(decoding: map.encoded())
        #expect(decoded == map)
        #expect(decoded.flags.contains(.estimated))
    }

    @Test("The byte layout is fixed")
    func layout() throws {
        let map = try AlignmentMap(flags: .estimated, durationMs: 0x01020304, epubBytes: 7, entries: [
            .init(startMs: 1, position: .init(spine: 2, offset: 3)),
        ])
        let bytes = [UInt8](map.encoded())
        #expect(bytes.count == 24 + 12 + 4)
        #expect(Array(bytes[0..<8]) == [0x46, 0x4C, 0x41, 0x4C, 1, 1, 0, 0])
        #expect(Array(bytes[8..<12]) == [1, 0, 0, 0])
        #expect(Array(bytes[12..<16]) == [4, 3, 2, 1])
        #expect(Array(bytes[16..<20]) == [7, 0, 0, 0])
        #expect(Array(bytes[24..<36]) == [1, 0, 0, 0, 3, 0, 0, 0, 2, 0, 0, 0])
    }

    @Test("CRC-32 matches the standard check value")
    func crc() {
        #expect(CRC32.checksum(Array("123456789".utf8)) == 0xCBF4_3926)
    }

    @Test("Damaged files are refused with a reason")
    func damaged() throws {
        let good = try makeMap().encoded()

        var flipped = good
        flipped[30] ^= 0x40
        #expect(throws: AlignmentMap.Failure.badChecksum) { try AlignmentMap(decoding: flipped) }

        #expect(throws: AlignmentMap.Failure.truncated) { try AlignmentMap(decoding: good.dropLast(5)) }
        #expect(throws: AlignmentMap.Failure.tooShort) { try AlignmentMap(decoding: good.prefix(10)) }

        var badMagic = good
        badMagic[0] = 0x58
        #expect(throws: AlignmentMap.Failure.badMagic) { try AlignmentMap(decoding: badMagic) }

        var future = good
        future[4] = 9
        #expect(throws: AlignmentMap.Failure.unsupportedVersion(9)) { try AlignmentMap(decoding: future) }
    }

    @Test("A count that would overflow is refused rather than trapping")
    func hugeCount() throws {
        var bytes = [UInt8](try makeMap().encoded())
        bytes.replaceSubrange(8..<12, with: [0xFF, 0xFF, 0xFF, 0xFF])
        #expect(throws: AlignmentMap.Failure.truncated) { try AlignmentMap(decoding: Data(bytes)) }
    }
}

// MARK: - Building

@Suite("Building a map")
struct AlignmentBuilderTests {
    private func document(_ spine: UInt16, _ xhtml: String) -> AlignmentBuilder.Document {
        .init(spine: spine, text: VisibleTextScanner().scan(xhtml))
    }

    @Test("Sentences are spread over the audio in proportion to their text")
    func proportional() throws {
        let documents = [
            document(0, "<body><p>Aaaa aaaa.</p><p>Bbbb bbbb.</p></body>"),
            document(1, "<body><p>Cccc cccc.</p><p>Dddd dddd.</p></body>"),
        ]
        let map = try AlignmentBuilder.estimated(documents: documents, durationMs: 40_000, epubBytes: 9)
        #expect(map.flags.contains(.estimated))
        #expect(map.entries.map(\.position) == [
            .init(spine: 0, offset: 0), .init(spine: 0, offset: 10),
            .init(spine: 1, offset: 0), .init(spine: 1, offset: 10),
        ])
        #expect(map.entries.map(\.startMs) == [0, 10_000, 20_000, 30_000])
    }

    @Test("A window leaves the foreword and the credits unaligned")
    func window() throws {
        let documents = [document(0, "<body><p>One two.</p><p>Three four.</p></body>")]
        let map = try AlignmentBuilder.estimated(
            documents: documents, durationMs: 100_000, epubBytes: 1, window: (0.1, 0.9)
        )
        #expect(map.entries.first?.startMs == 10_000)
        #expect((map.entries.last?.startMs ?? 0) < 90_000)
    }

    @Test("Anchors pin the line where text and audio are known to meet")
    func anchors() throws {
        let documents = [
            document(0, "<body><p>Aaaa aaaa.</p></body>"),
            document(1, "<body><p>Bbbb bbbb.</p></body>"),
            document(2, "<body><p>Cccc cccc.</p></body>"),
        ]
        // Without anchors chapter two would start a third of the way in.
        let anchors = [
            AlignmentBuilder.Anchor(position: .init(spine: 0, offset: 0), timeMs: 0),
            AlignmentBuilder.Anchor(position: .init(spine: 1, offset: 0), timeMs: 60_000),
        ]
        let map = try AlignmentBuilder.estimated(documents: documents, durationMs: 90_000, epubBytes: 1, anchors: anchors)
        #expect(map.entries.map(\.startMs) == [0, 60_000, 75_000])
    }

    @Test("With anchors, text before the first one is not narrated and is left out")
    func frontMatter() throws {
        let documents = [
            document(0, "<body><p>Contents. Chapter one. Chapter two.</p></body>"),
            document(1, "<body><p>Real start here.</p></body>"),
            document(2, "<body><p>Second chapter text.</p></body>"),
        ]
        let anchors = [
            AlignmentBuilder.Anchor(position: .init(spine: 1, offset: 0), timeMs: 5_000),
            AlignmentBuilder.Anchor(position: .init(spine: 2, offset: 0), timeMs: 50_000),
        ]
        let map = try AlignmentBuilder.estimated(documents: documents, durationMs: 100_000, epubBytes: 1, anchors: anchors)
        #expect(map.entries.first?.position == .init(spine: 1, offset: 0))
        #expect(map.entries.first?.startMs == 5_000)
        #expect(map.entries.contains { $0.position.spine == 0 } == false)
        #expect(map.position(atMs: 49_000)?.spine == 1)
        #expect(map.position(atMs: 51_000)?.spine == 2)
    }

    @Test("Anchors that run backwards are refused")
    func badAnchors() {
        let documents = [document(0, "<body><p>One two.</p></body>"), document(1, "<body><p>Three.</p></body>")]
        let anchor = AlignmentBuilder.Anchor(position: .init(spine: 1, offset: 0), timeMs: 200_000)
        #expect(throws: AlignmentBuilder.Failure.anchorsOutOfOrder) {
            try AlignmentBuilder.estimated(documents: documents, durationMs: 100_000, epubBytes: 1, anchors: [anchor])
        }
    }

    @Test("A book with no text, or no duration, is not mappable")
    func unmappable() {
        #expect(throws: AlignmentBuilder.Failure.noText) {
            try AlignmentBuilder.estimated(documents: [document(0, "<body></body>")], durationMs: 10, epubBytes: 1)
        }
        #expect(throws: AlignmentBuilder.Failure.noDuration) {
            try AlignmentBuilder.estimated(documents: [document(0, "<body><p>Hi.</p></body>")], durationMs: 0, epubBytes: 1)
        }
    }

    @Test("Documents with no text contribute nothing and keep their numbers")
    func emptyDocuments() throws {
        let documents = [
            document(0, "<body><img src=\"cover.jpg\"/></body>"),
            document(1, "<body><p>Real text.</p></body>"),
        ]
        let map = try AlignmentBuilder.estimated(documents: documents, durationMs: 10_000, epubBytes: 1)
        #expect(map.entries.map(\.position) == [.init(spine: 1, offset: 0)])
    }

    @Test("Measured fragments land on the offset of their element")
    func measured() throws {
        let documents = [document(0, "<body><p id=\"s1\">One. </p><p id=\"s2\">Two.</p></body>")]
        let map = try AlignmentBuilder.measured(
            fragments: [
                .init(spine: 0, textID: "s2", startMs: 4_000),
                .init(spine: 0, textID: "s1", startMs: 0),
                .init(spine: 0, textID: "missing", startMs: 9_000),
            ],
            documents: documents, durationMs: 10_000, epubBytes: 1
        )
        #expect(!map.flags.contains(.estimated))
        #expect(map.entries == [
            .init(startMs: 0, position: .init(spine: 0, offset: 0)),
            .init(startMs: 4_000, position: .init(spine: 0, offset: 5)),
        ])
    }

    @Test("A measured map with nothing placeable is refused")
    func measuredEmpty() {
        #expect(throws: AlignmentBuilder.Failure.noText) {
            try AlignmentBuilder.measured(fragments: [.init(spine: 0, textID: "x", startMs: 0)],
                                          documents: [], durationMs: 1, epubBytes: 1)
        }
    }

    @Test("A built map survives the file format")
    func endToEnd() throws {
        let documents = [document(0, "<body><p>One. Two. Three.</p></body>")]
        let map = try AlignmentBuilder.estimated(documents: documents, durationMs: 9_000, epubBytes: 1)
        #expect(try AlignmentMap(decoding: map.encoded()) == map)
    }
}

// MARK: - Messages

@Suite("The wire protocol")
struct ReadAlongMessageTests {
    private let state = PlaybackState(audioMs: 0x0001_0203, position: .init(spine: 5, offset: 70_000), rate: 1.25)

    @Test("Play is fourteen bytes, little-endian")
    func playBytes() {
        let bytes = [UInt8](PhoneMessage.play(state).encoded(seq: 9))
        #expect(bytes == [0x10, 9, 0x03, 0x02, 0x01, 0x00, 5, 0, 0x70, 0x11, 0x01, 0x00, 125, 0])
    }

    @Test("Every phone message round-trips and fits in twenty bytes")
    func roundTrips() {
        let messages: [PhoneMessage] = [
            .hello(epubBytes: 4_321_000), .play(state), .pause(state), .seek(state), .heartbeat(state), .bye,
        ]
        for (index, message) in messages.enumerated() {
            let data = message.encoded(seq: UInt8(index))
            #expect(data.count <= 20)
            let decoded = PhoneMessage.decode(data)
            #expect(decoded?.seq == UInt8(index))
            #expect(decoded?.message == message)
        }
    }

    @Test("Rates are quantised to hundredths and clamped")
    func rates() {
        let slow = PlaybackState(audioMs: 0, position: .start, rate: 0.5)
        let odd = PlaybackState(audioMs: 0, position: .start, rate: 1.754)
        let wild = PlaybackState(audioMs: 0, position: .start, rate: 99)
        #expect(PhoneMessage.decode(PhoneMessage.play(slow).encoded(seq: 0))?.message == .play(slow))
        #expect(PhoneMessage.decode(PhoneMessage.play(odd).encoded(seq: 0))?.message
            == .play(PlaybackState(audioMs: 0, position: .start, rate: 1.75)))
        #expect(PhoneMessage.decode(PhoneMessage.play(wild).encoded(seq: 0))?.message
            == .play(PlaybackState(audioMs: 0, position: .start, rate: 10)))
    }

    @Test("Garbage decodes to nothing")
    func garbage() {
        #expect(PhoneMessage.decode(Data()) == nil)
        #expect(PhoneMessage.decode(Data([0x10])) == nil)
        #expect(PhoneMessage.decode(Data([0x10, 0, 1, 2])) == nil)
        #expect(PhoneMessage.decode(Data([0xEE, 0])) == nil)
        #expect(DeviceMessage.decode(Data()) == nil)
        #expect(DeviceMessage.decode(Data([0x80, 0, 0])) == nil)
        #expect(DeviceMessage.decode(Data([0x42])) == nil)
    }

    @Test("Device messages round-trip")
    func device() {
        let position = DeviceMessage.position(.init(spine: 3, offset: 1_234), reason: .tap)
        #expect(DeviceMessage.decode(position.encoded(seq: 4)) == position)
        #expect(position.encoded(seq: 4).count == 9)

        let status = DeviceMessage.status(.init(flags: [.mapLoaded, .bookMatches], batteryPercent: 64))
        #expect(DeviceMessage.decode(status.encoded(seq: 0)) == status)
        let unknown = DeviceMessage.status(.init(flags: [], batteryPercent: nil))
        #expect(DeviceMessage.decode(unknown.encoded(seq: 0)) == unknown)
    }

    @Test("The service and characteristics are distinct")
    func uuids() {
        let all = [ReadAlongGATT.service, ReadAlongGATT.command, ReadAlongGATT.event]
        #expect(Set(all).count == 3)
        for uuid in all { #expect(UUID(uuidString: uuid) != nil) }
    }
}

// MARK: - The session

@Suite("The phone's read-along session")
struct ReadAlongSessionTests {
    private func session(map: AlignmentMap? = nil) throws -> ReadAlongSession {
        ReadAlongSession(map: try map ?? makeMap(), epubBytes: 55)
    }

    private func sent(_ actions: [ReadAlongSession.Action]) -> [PhoneMessage] {
        actions.compactMap { if case .send(let message) = $0 { message } else { nil } }
    }

    private func playing(at ms: UInt32, rate: Double = 1) -> ReadAlongSession.Player {
        .init(isPlaying: true, bookTimeMs: ms, rate: rate)
    }

    @Test("Nothing is sent until the link is up")
    func silentWhileDisconnected() throws {
        var session = try session()
        #expect(session.handle(.player(playing(at: 0), .started), now: 0).isEmpty)
        #expect(session.handle(.tick, now: 5_000).isEmpty)
    }

    @Test("Connecting says hello, then where things stand")
    func connect() throws {
        var session = try session()
        _ = session.handle(.player(playing(at: 5_000, rate: 1.5), .started), now: 0)
        let messages = sent(session.handle(.link(.ready), now: 100))
        #expect(messages.count == 2)
        #expect(messages.first == .hello(epubBytes: 55, mapChecksum: try makeMap().checksum))
        #expect(messages.last == .play(.init(audioMs: 5_000, position: .init(spine: 0, offset: 500), rate: 1.5)))
    }

    @Test("Connecting with the book paused sends the position without starting the clock")
    func connectPaused() throws {
        var session = try session()
        _ = session.handle(.player(.init(isPlaying: false, bookTimeMs: 20_000, rate: 1), .paused), now: 0)
        let messages = sent(session.handle(.link(.ready), now: 0))
        #expect(messages.last == .pause(.init(audioMs: 20_000, position: .init(spine: 0, offset: 2_000), rate: 1)))
    }

    @Test("Play, pause, seek and rate changes go out at once, with the rate")
    func immediate() throws {
        var session = try session()
        _ = session.handle(.link(.ready), now: 0)

        let play = sent(session.handle(.player(playing(at: 10_000, rate: 1.25), .started), now: 10))
        #expect(play == [.play(.init(audioMs: 10_000, position: .init(spine: 0, offset: 1_000), rate: 1.25))])

        let rate = sent(session.handle(.player(playing(at: 12_000, rate: 1.75), .rateChanged), now: 20))
        #expect(rate == [.seek(.init(audioMs: 12_000, position: .init(spine: 0, offset: 1_200), rate: 1.75))])

        let seek = sent(session.handle(.player(playing(at: 30_000, rate: 1.75), .seeked), now: 30))
        #expect(seek == [.seek(.init(audioMs: 30_000, position: .init(spine: 1, offset: 0), rate: 1.75))])

        let pause = sent(session.handle(
            .player(.init(isPlaying: false, bookTimeMs: 31_000, rate: 1.75), .paused), now: 40
        ))
        #expect(pause == [.pause(.init(audioMs: 31_000, position: .init(spine: 1, offset: 25), rate: 1.75))])
    }

    @Test("A seek while paused stays a pause, so the device does not start")
    func seekWhilePaused() throws {
        var session = try session()
        _ = session.handle(.link(.ready), now: 0)
        let messages = sent(session.handle(
            .player(.init(isPlaying: false, bookTimeMs: 20_000, rate: 1), .seeked), now: 1
        ))
        #expect(messages == [.pause(.init(audioMs: 20_000, position: .init(spine: 0, offset: 2_000), rate: 1))])
    }

    @Test("Heartbeats come every interval while playing, and not while paused")
    func heartbeats() throws {
        var session = try session()
        _ = session.handle(.link(.ready), now: 0)
        _ = session.handle(.player(playing(at: 0), .started), now: 0)

        #expect(session.handle(.tick, now: 1_000).isEmpty)
        #expect(sent(session.handle(.player(playing(at: 1_500), .progress), now: 1_500)).count == 1)
        #expect(session.handle(.tick, now: 2_000).isEmpty)
        #expect(sent(session.handle(.tick, now: 3_000)).count == 1)

        _ = session.handle(.player(.init(isPlaying: false, bookTimeMs: 3_000, rate: 1), .paused), now: 3_100)
        #expect(session.handle(.tick, now: 10_000).isEmpty)
    }

    @Test("Any message restarts the heartbeat timer")
    func heartbeatReset() throws {
        var session = try session()
        _ = session.handle(.link(.ready), now: 0)
        _ = session.handle(.player(playing(at: 0), .started), now: 1_400)
        #expect(session.handle(.tick, now: 2_000).isEmpty)
        #expect(sent(session.handle(.tick, now: 2_900)).count == 1)
    }

    @Test("A dropped link goes quiet, and the return repeats the state")
    func reconnect() throws {
        var session = try session()
        _ = session.handle(.link(.ready), now: 0)
        _ = session.handle(.player(playing(at: 40_000), .started), now: 0)
        _ = session.handle(.link(.disconnected), now: 1_000)
        #expect(session.handle(.tick, now: 9_000).isEmpty)
        #expect(session.handle(.player(playing(at: 49_000), .progress), now: 9_000).isEmpty)

        let messages = sent(session.handle(.link(.ready), now: 10_000))
        #expect(messages.first == .hello(epubBytes: 55, mapChecksum: try makeMap().checksum))
        #expect(messages.last == .play(.init(audioMs: 49_000, position: .init(spine: 1, offset: 475), rate: 1)))
    }

    @Test("A page turned on the device seeks the audio to that text")
    func devicePosition() throws {
        var session = try session()
        _ = session.handle(.link(.ready), now: 0)
        _ = session.handle(.player(playing(at: 1_000), .started), now: 1)
        let actions = session.handle(.device(.position(.init(spine: 0, offset: 2_000), reason: .pageTurn)), now: 5)
        #expect(actions == [.seekAudio(toMs: 20_000)])
    }

    @Test("Paused, a page turned on the device leaves the audio alone")
    func pausedDevicePosition() throws {
        var session = try session()
        _ = session.handle(.link(.ready), now: 0)
        _ = session.handle(.player(.init(isPlaying: false, bookTimeMs: 1_000, rate: 1), .paused), now: 1)
        let actions = session.handle(.device(.position(.init(spine: 0, offset: 2_000), reason: .pageTurn)), now: 5)
        #expect(actions.isEmpty)
    }

    @Test("Without a map, a device position cannot be acted on and says so")
    func noMap() throws {
        var session = ReadAlongSession(map: nil, epubBytes: 1)
        _ = session.handle(.link(.ready), now: 0)
        _ = session.handle(.player(playing(at: 0), .started), now: 0)
        let actions = session.handle(.device(.position(.init(spine: 0, offset: 5), reason: .tap)), now: 0)
        #expect(actions == [.notice(.noMap)])
        #expect(sent(session.handle(.player(playing(at: 0), .started), now: 1)).isEmpty)
    }

    @Test("A map that arrives later is used from then on")
    func lateMap() throws {
        var session = ReadAlongSession(map: nil, epubBytes: 1)
        _ = session.handle(.link(.ready), now: 0)
        _ = session.handle(.map(try makeMap()), now: 0)
        #expect(sent(session.handle(.player(playing(at: 10_000), .started), now: 1)).count == 1)
    }

    @Test("A device that has not been greeted is ignored")
    func unannounced() throws {
        var session = try session()
        #expect(session.handle(.device(.position(.init(spine: 0, offset: 5), reason: .tap)), now: 0).isEmpty)
    }

    @Test("A status that says the book is wrong is surfaced")
    func mismatch() throws {
        var session = try session()
        _ = session.handle(.link(.ready), now: 0)
        let status = DeviceStatus(flags: [.mapLoaded], batteryPercent: 80)
        let actions = session.handle(.device(.status(status)), now: 1)
        #expect(actions.contains(.notice(.bookMismatch)))
        #expect(session.deviceStatus == status)
        _ = session.handle(.link(.disconnected), now: 2)
        #expect(session.deviceStatus == nil)
    }
}

// MARK: - Sending to the reader

/// Answers every request from a closure, so the uploader runs through the real
/// URLSession stack without a network.
private final class StubReaderProtocol: URLProtocol, @unchecked Sendable {
    struct Captured: Sendable {
        var url: URL?
        var contentType: String?
        var body: Data
    }

    nonisolated(unsafe) static var respond: (@Sendable (URLRequest) -> (Int, Data))?
    nonisolated(unsafe) static var captured: Captured?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = request.httpBody ?? Data()
        // URLSession moves the body into a stream before a protocol sees it.
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 16 * 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(buffer, count: count)
            }
            stream.close()
        }
        Self.captured = Captured(url: request.url, contentType: request.value(forHTTPHeaderField: "Content-Type"), body: body)
        let (status, data) = Self.respond?(request) ?? (500, Data())
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("Sending to the reader", .serialized)
struct X4UploaderTests {
    private func uploader(host: String = "crosspoint.local") throws -> X4Uploader {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubReaderProtocol.self]
        return try X4Uploader(host: host, session: URLSession(configuration: configuration))
    }

    @Test("Only plain host names and addresses are accepted")
    func hosts() throws {
        _ = try uploader(host: "192.168.1.20")
        _ = try uploader(host: "reader.local")
        #expect(throws: X4Uploader.Failure.invalidHost("evil.com/path")) { try X4Uploader(host: "evil.com/path") }
        #expect(throws: X4Uploader.Failure.invalidHost("a b")) { try X4Uploader(host: "a b") }
        #expect(throws: X4Uploader.Failure.invalidHost("  ")) { try X4Uploader(host: "  ") }
    }

    @Test("File names keep letters and a few marks, and never come out empty")
    func names() {
        #expect(X4Uploader.fileName(for: "The Hobbit: There & Back Again", extension: "epub") == "The Hobbit There  Back Again.epub")
        #expect(X4Uploader.fileName(for: "../../etc/passwd", extension: "epub") == "etcpasswd.epub")
        #expect(X4Uploader.fileName(for: "???", extension: "align") == "Book.align")
        #expect(X4Uploader.fileName(for: "Les Misérables", extension: "epub") == "Les Misérables.epub")
        #expect(X4Uploader.fileName(for: String(repeating: "a", count: 200), extension: "epub").count == 85)
    }

    @Test("Status is accepted only from CrossPoint firmware")
    func status() async throws {
        StubReaderProtocol.respond = { _ in (200, Data(#"{"version":"2.1.0","firmwareFamily":"crosspoint","ip":"10.0.0.5","device":"X4"}"#.utf8)) }
        let status = try await uploader().status()
        #expect(status.version == "2.1.0")
        #expect(status.ip == "10.0.0.5")

        StubReaderProtocol.respond = { _ in (200, Data(#"{"hello":"world"}"#.utf8)) }
        await #expect(throws: X4Uploader.Failure.notACrossPoint) { try await uploader().status() }

        StubReaderProtocol.respond = { _ in (404, Data()) }
        await #expect(throws: X4Uploader.Failure.notACrossPoint) { try await uploader().status() }
    }

    @Test("An upload is a multipart POST with the path, the name and the bytes")
    func upload() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("x4-test-\(UUID().uuidString).epub")
        let payload = Data((0..<5_000).map { UInt8($0 % 251) })
        try payload.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        StubReaderProtocol.respond = { _ in (200, Data("File uploaded successfully".utf8)) }
        try await uploader().upload(file, as: "My Book.epub", directory: "/Books")

        let captured = try #require(StubReaderProtocol.captured)
        let components = URLComponents(url: try #require(captured.url), resolvingAgainstBaseURL: false)
        #expect(components?.host == "crosspoint.local")
        #expect(components?.path == "/upload")
        #expect(components?.queryItems?.first { $0.name == "path" }?.value == "/Books")
        #expect(components?.queryItems?.first { $0.name == "overwrite" }?.value == "1")
        let contentType = try #require(captured.contentType)
        #expect(contentType.hasPrefix("multipart/form-data; boundary="))
        let text = String(decoding: captured.body, as: UTF8.self)
        #expect(text.contains("filename=\"My Book.epub\""))
        #expect(captured.body.range(of: payload) != nil)
    }

    @Test("A refusal carries the reader's own words")
    func refused() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("x4-test-\(UUID().uuidString).epub")
        try Data("x".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        StubReaderProtocol.respond = { _ in (400, Data("File already exists: a.epub".utf8)) }
        await #expect(throws: X4Uploader.Failure.rejected(status: 400, message: "File already exists: a.epub")) {
            try await uploader().upload(file, as: "a.epub", overwrite: false)
        }
    }

    @Test("A missing file is reported before anything is sent")
    func missingFile() async throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("nope-\(UUID().uuidString)")
        await #expect(throws: X4Uploader.Failure.unreadableFile) {
            try await uploader().upload(missing, as: "a.epub")
        }
    }
}

// MARK: - Watching the player

@Suite("Watching the player")
struct PlayerObserverTests {
    private func sample(_ playing: Bool, _ position: TimeInterval, rate: Double = 1, at: TimeInterval) -> PlayerObserver.Sample {
        .init(isPlaying: playing, position: position, rate: rate, at: at)
    }

    @Test("The first sample is state, not an event")
    func first() {
        var observer = PlayerObserver()
        let (player, change) = observer.observe(sample(true, 12.5, at: 0))
        #expect(change == .progress)
        #expect(player.bookTimeMs == 12_500)
    }

    @Test("Playing and pausing are noticed")
    func startStop() {
        var observer = PlayerObserver()
        _ = observer.observe(sample(false, 10, at: 0))
        #expect(observer.observe(sample(true, 10, at: 0.25)).1 == .started)
        #expect(observer.observe(sample(true, 10.25, at: 0.5)).1 == .progress)
        #expect(observer.observe(sample(false, 10.5, at: 0.75)).1 == .paused)
    }

    @Test("A rate change is its own event")
    func rate() {
        var observer = PlayerObserver()
        _ = observer.observe(sample(true, 10, rate: 1, at: 0))
        #expect(observer.observe(sample(true, 10.25, rate: 1.5, at: 0.25)).1 == .rateChanged)
    }

    @Test("Playing at speed is not a seek, but a jump is")
    func seeks() {
        var observer = PlayerObserver()
        _ = observer.observe(sample(true, 100, rate: 2, at: 0))
        #expect(observer.observe(sample(true, 100.5, rate: 2, at: 0.25)).1 == .progress)
        #expect(observer.observe(sample(true, 160, rate: 2, at: 0.5)).1 == .seeked)
        #expect(observer.observe(sample(true, 130, rate: 2, at: 0.75)).1 == .seeked)
    }

    @Test("A scrub while paused is a seek")
    func pausedSeek() {
        var observer = PlayerObserver()
        _ = observer.observe(sample(false, 50, at: 0))
        #expect(observer.observe(sample(false, 50, at: 0.25)).1 == .progress)
        #expect(observer.observe(sample(false, 900, at: 0.5)).1 == .seeked)
    }

    @Test("A long gap between samples does not look like a seek while playing")
    func gap() {
        var observer = PlayerObserver()
        _ = observer.observe(sample(true, 10, at: 0))
        #expect(observer.observe(sample(true, 70, at: 60)).1 == .progress)
    }

    @Test("After a reset the next sample is fresh state")
    func reset() {
        var observer = PlayerObserver()
        _ = observer.observe(sample(true, 10, at: 0))
        observer.reset()
        #expect(observer.observe(sample(true, 900, at: 1)).1 == .progress)
    }

    @Test("Positions are clamped into a time the wire can carry")
    func clamping() {
        var observer = PlayerObserver()
        #expect(observer.observe(sample(false, -4, at: 0)).0.bookTimeMs == 0)
    }
}

// MARK: - Scanning the reader's code

@Suite("The reader's QR code")
struct X4ReaderCodeTests {
    @Test("The address on the File Transfer screen is accepted")
    func accepted() {
        #expect(X4ReaderCode.host(fromScanned: "http://192.168.4.192/") == "192.168.4.192")
        #expect(X4ReaderCode.host(fromScanned: " http://crosspoint.local/\n") == "crosspoint.local")
        #expect(X4ReaderCode.host(fromScanned: "http://10.0.0.7") == "10.0.0.7")
        #expect(X4ReaderCode.host(fromScanned: "http://172.20.1.2/") == "172.20.1.2")
    }

    @Test("Anything that is not a local address is refused")
    func refused() {
        #expect(X4ReaderCode.host(fromScanned: "https://192.168.4.192/") == nil)
        #expect(X4ReaderCode.host(fromScanned: "http://example.com/") == nil)
        #expect(X4ReaderCode.host(fromScanned: "http://8.8.8.8/") == nil)
        #expect(X4ReaderCode.host(fromScanned: "http://172.32.0.1/") == nil)
        #expect(X4ReaderCode.host(fromScanned: "http://192.168.4.300/") == nil)
        #expect(X4ReaderCode.host(fromScanned: "WIFI:T:WPA;S:Home;P:secret;;") == nil)
        #expect(X4ReaderCode.host(fromScanned: "") == nil)
    }
}

// MARK: - Sending files over Bluetooth

@Suite("Sending a file over Bluetooth")
struct FileSenderTests {
    private func payload(_ count: Int) -> Data { Data((0..<count).map { UInt8(($0 * 7 + 3) % 251) }) }

    /// Plays the reader's part: accepts in order, acknowledges every 8 KB, verifies at END.
    private func run(_ sender: inout FileSender, dropping: Set<Int> = [], maxFrames: Int = 10_000) -> [FileAck.Status] {
        var received = 0
        var statuses: [FileAck.Status] = []
        var dataFrame = 0
        var announced = false
        var resendAsked = false
        var guardCount = 0
        while sender.phase != .done, guardCount < maxFrames {
            guardCount += 1
            guard let frame = sender.nextFrame() else {
                if case .failed = sender.phase { break }
                sender.retransmit()
                continue
            }
            switch frame[0] {
            case 0x20:
                announced = true
                sender.handle(.init(id: sender.id, status: .ready, next: 0)); statuses.append(.ready)
            case 0x21:
                guard announced else { continue }
                dataFrame += 1
                let offset = Int(frame[2]) | Int(frame[3]) << 8 | Int(frame[4]) << 16 | Int(frame[5]) << 24
                if dropping.contains(dataFrame) { continue }
                if offset > received {
                    if !resendAsked {
                        resendAsked = true
                        sender.handle(.init(id: sender.id, status: .resend, next: UInt32(received))); statuses.append(.resend)
                    }
                } else if offset == received {
                    resendAsked = false
                    let before = received / 8192
                    received += frame.count - 6
                    if received / 8192 > before {
                        sender.handle(.init(id: sender.id, status: .progress, next: UInt32(received))); statuses.append(.progress)
                    }
                }
            case 0x22:
                if received == sender.totalBytes {
                    sender.handle(.init(id: sender.id, status: .done, next: UInt32(received))); statuses.append(.done)
                } else {
                    sender.handle(.init(id: sender.id, status: .resend, next: UInt32(received))); statuses.append(.resend)
                }
            default: break
            }
        }
        return statuses
    }

    @Test("BEGIN carries the size, checksum and name")
    func begin() throws {
        let data = payload(1000)
        var sender = FileSender(kind: .book, name: "A.epub", data: data, id: 3, maxWrite: 185)
        let first = sender.nextFrame()
        let frame = try #require(first)
        #expect(Array(frame[0..<3]) == [0x20, 3, 0])
        #expect(Array(frame[3..<7]) == [0xE8, 0x03, 0, 0])
        #expect(Array(frame[7..<11]) == { var w = ByteWriter(); w.u32(CRC32.checksum(data)); return w.bytes }())
        #expect(frame[11] == 6)
        #expect(String(decoding: frame[12...], as: UTF8.self) == "A.epub")
        #expect(sender.nextFrame() == nil)
    }

    @Test("Nothing is sent until the reader says ready")
    func waitsForReady() {
        var sender = FileSender(kind: .map, name: "A.align", data: payload(500), id: 1, maxWrite: 185)
        _ = sender.nextFrame()
        #expect(sender.nextFrame() == nil)
        sender.handle(.init(id: 1, status: .ready, next: 0))
        #expect(sender.nextFrame()?[0] == 0x21)
    }

    @Test("A whole file goes across and is acknowledged done")
    func wholeFile() {
        var sender = FileSender(kind: .book, name: "A.epub", data: payload(50_000), id: 1, maxWrite: 185)
        let statuses = run(&sender)
        #expect(sender.phase == .done)
        #expect(sender.progress == 1)
        #expect(statuses.last == .done)
        #expect(statuses.filter { $0 == .progress }.count == 50_000 / 8192)
    }

    @Test("The window stops the sender running ahead of the acknowledgements")
    func window() {
        var sender = FileSender(kind: .book, name: "A.epub", data: payload(200_000), id: 1, maxWrite: 185)
        _ = sender.nextFrame()
        sender.handle(.init(id: 1, status: .ready, next: 0))
        var written = 0
        while let frame = sender.nextFrame() { written += frame.count - 6 }
        #expect(written >= FileSender.window)
        #expect(written < FileSender.window + 185)
        sender.handle(.init(id: 1, status: .progress, next: 8192))
        #expect(sender.nextFrame() != nil)
    }

    @Test("Lost frames are resent from where the reader got to")
    func resend() {
        var sender = FileSender(kind: .book, name: "A.epub", data: payload(30_000), id: 1, maxWrite: 185)
        let statuses = run(&sender, dropping: [5, 6])
        #expect(sender.phase == .done)
        #expect(statuses.contains(.resend))
    }

    @Test("A refusal ends the transfer")
    func refused() {
        var sender = FileSender(kind: .book, name: "A.epub", data: payload(100), id: 1, maxWrite: 185)
        _ = sender.nextFrame()
        sender.handle(.init(id: 1, status: .refused, next: 0))
        #expect(sender.phase == .failed(.refused))
        #expect(sender.nextFrame() == nil)
    }

    @Test("Acknowledgements for another transfer are ignored")
    func otherTransfer() {
        var sender = FileSender(kind: .book, name: "A.epub", data: payload(100), id: 1, maxWrite: 185)
        _ = sender.nextFrame()
        sender.handle(.init(id: 9, status: .ready, next: 0))
        #expect(sender.phase == .beginning)
    }

    @Test("Silence is answered by saying it again")
    func retransmit() throws {
        var sender = FileSender(kind: .book, name: "A.epub", data: payload(100), id: 1, maxWrite: 185)
        _ = sender.nextFrame()
        sender.retransmit()
        #expect(sender.nextFrame()?[0] == 0x20)
        sender.handle(.init(id: 1, status: .ready, next: 0))
        while sender.nextFrame() != nil {}
        #expect(sender.phase == .finishing)
        sender.retransmit()
        #expect(sender.phase == .sending)
        #expect(sender.nextFrame()?[0] == 0x21)
    }

    @Test("A frame never exceeds what the link can write")
    func frameSize() {
        var sender = FileSender(kind: .book, name: "A.epub", data: payload(5_000), id: 1, maxWrite: 100)
        _ = sender.nextFrame()
        sender.handle(.init(id: 1, status: .ready, next: 0))
        while let frame = sender.nextFrame() { #expect(frame.count <= 100) }
    }

    @Test("File acknowledgements decode")
    func ackWire() {
        let ack = FileAck(id: 5, status: .progress, next: 0x01020304)
        #expect(DeviceMessage.decode(DeviceMessage.fileAck(ack).encoded(seq: 0)) == .fileAck(ack))
        #expect(DeviceMessage.decode(Data([0x90, 1, 99, 0, 0, 0, 0])) == nil)
        #expect(Array(DeviceMessage.fileAck(ack).encoded(seq: 0)) == [0x90, 5, 1, 4, 3, 2, 1])
    }
}

// MARK: - Resync and jump

@Suite("Resync and jump to position")
struct ReadAlongUserRequestTests {
    private func ready(playing: Bool = true) throws -> ReadAlongSession {
        var session = ReadAlongSession(map: try makeMap(), epubBytes: 55)
        _ = session.handle(.link(.ready), now: 0)
        _ = session.handle(.player(.init(isPlaying: playing, bookTimeMs: 20_000, rate: 1), playing ? .started : .paused), now: 1)
        return session
    }

    @Test("Moving the reader sends where the audio is, then the instruction to go there")
    func moveReader() throws {
        var session = try ready(playing: false)
        let actions = session.handle(.user(.moveReaderHere), now: 10)
        #expect(actions == [
            .send(.pause(.init(audioMs: 20_000, position: .init(spine: 0, offset: 2_000), rate: 1))),
            .send(.goTo),
        ])
        var playing = try ready()
        #expect(playing.handle(.user(.moveReaderHere), now: 10).last == .send(.goTo))
    }

    @Test("Jumping to the reader asks first, and acts on the answer even when paused")
    func jumpToReader() throws {
        var session = try ready(playing: false)
        #expect(session.handle(.user(.jumpToReader), now: 10) == [.send(.where)])
        let answer = session.handle(.device(.position(.init(spine: 1, offset: 250), reason: .report)), now: 11)
        #expect(answer == [.seekAudio(toMs: 40_000), .notice(.jumpedToReader)])
    }

    @Test("An unasked report is ignored, and an answer is used once")
    func reportOnce() throws {
        var session = try ready()
        let report = DeviceMessage.position(.init(spine: 1, offset: 250), reason: .report)
        #expect(session.handle(.device(report), now: 1).isEmpty)
        _ = session.handle(.user(.jumpToReader), now: 2)
        #expect(session.handle(.device(report), now: 3).count == 2)
        #expect(session.handle(.device(report), now: 4).isEmpty)
    }

    @Test("Without a link, a map or a player, a request says it cannot be done")
    func cannot() throws {
        var offline = ReadAlongSession(map: try makeMap(), epubBytes: 1)
        #expect(offline.handle(.user(.jumpToReader), now: 0) == [.notice(.cannotAct)])
        var noMap = ReadAlongSession(map: nil, epubBytes: 1)
        _ = noMap.handle(.link(.ready), now: 0)
        #expect(noMap.handle(.user(.jumpToReader), now: 1) == [.notice(.cannotAct)])
        var noPlayer = ReadAlongSession(map: try makeMap(), epubBytes: 1)
        _ = noPlayer.handle(.link(.ready), now: 0)
        #expect(noPlayer.handle(.user(.moveReaderHere), now: 1) == [.notice(.cannotAct)])
    }

    @Test("A dropped link forgets a question that was never answered")
    func linkDropForgets() throws {
        var session = try ready()
        _ = session.handle(.user(.jumpToReader), now: 1)
        _ = session.handle(.link(.disconnected), now: 2)
        _ = session.handle(.link(.ready), now: 3)
        let report = DeviceMessage.position(.init(spine: 1, offset: 250), reason: .report)
        #expect(session.handle(.device(report), now: 4).isEmpty)
    }

    @Test("The new messages are two bytes")
    func wire() {
        #expect([UInt8](PhoneMessage.where.encoded(seq: 7)) == [0x14, 7])
        #expect([UInt8](PhoneMessage.goTo.encoded(seq: 8)) == [0x15, 8])
        #expect(PhoneMessage.decode(PhoneMessage.goTo.encoded(seq: 8))?.message == .goTo)
        let report = DeviceMessage.position(.init(spine: 3, offset: 9), reason: .report)
        #expect(DeviceMessage.decode(report.encoded(seq: 0)) == report)
    }
}

// MARK: - Offering to connect

@Suite("Offering to connect")
struct ConnectionOfferTests {
    private func ask(
        enabled: Bool = true, paired: Bool = true, reading: Bool = false, asking: Bool = false,
        item: String? = "a", asked: Set<String> = [], refused: Set<String> = []
    ) -> Bool {
        ConnectionOffer.shouldAsk(
            offersEnabled: enabled, hasPairedReader: paired, isReadingAlong: reading, isAlreadyAsking: asking,
            itemID: item, askedThisLaunch: asked, refusedForGood: refused
        )
    }

    @Test("Asks when everything is right")
    func asks() { #expect(ask()) }

    @Test("Stays quiet unless it has every reason to speak")
    func quiet() {
        #expect(!ask(enabled: false))
        #expect(!ask(paired: false))
        #expect(!ask(reading: true))
        #expect(!ask(asking: true))
        #expect(!ask(item: nil))
    }

    @Test("Asks once per book per launch, and never after a firm no")
    func onceEach() {
        #expect(!ask(asked: ["a"]))
        #expect(ask(asked: ["b"]))
        #expect(!ask(refused: ["a"]))
        #expect(ask(refused: ["b"]))
    }
}


// MARK: - Is the reader where the audio is?

@Suite("Watching the reader")
struct ReaderWatchTests {
    private func ready() throws -> ReadAlongSession {
        var session = ReadAlongSession(map: try makeMap(), epubBytes: 55)
        _ = session.handle(.link(.ready), now: 0)
        return session
    }

    private func playing(_ ms: UInt32) -> ReadAlongSession.Player { .init(isPlaying: true, bookTimeMs: ms, rate: 1) }

    private func page(_ spine: UInt16, _ offset: UInt32) -> DeviceMessage {
        .pageText(.init(position: .init(spine: spine, offset: offset), first: 1, second: 2))
    }

    @Test func helloCarriesTheFingerprintOfTheMapInUse() throws {
        var session = ReadAlongSession(map: try makeMap(), epubBytes: 55)
        let actions = session.handle(.link(.ready), now: 0)
        guard case .send(.hello(let bytes, let checksum)) = actions.first else { Issue.record("no hello"); return }
        #expect(bytes == 55)
        #expect(checksum == (try makeMap().checksum))
        #expect(checksum != 0)
        #expect(checksum != (try makeMap(duration: 90_000)).checksum)
    }

    @Test func helloRoundTripsAndAnOldOneStillDecodes() throws {
        let data = PhoneMessage.hello(epubBytes: 4_321_000, mapChecksum: 0xDEADBEEF).encoded(seq: 7)
        #expect(data.count == 11)
        let decoded = try #require(PhoneMessage.decode(data))
        #expect(decoded.message == .hello(epubBytes: 4_321_000, mapChecksum: 0xDEADBEEF))
        let old = Data([0x01, 7, 0x01, 0x28, 0xB1, 0x41, 0x00])
        #expect(PhoneMessage.decode(old)?.message == .hello(epubBytes: 0x41B128, mapChecksum: 0))
    }

    @Test func aReaderOnTheRightPageIsLeftAlone() throws {
        var session = try ready()
        // Audio at 20 s is offset 2,000 of spine 0; the reader shows the page that starts at 1,500 (15 s).
        _ = session.handle(.player(playing(20_000), .started), now: 0)
        _ = session.handle(.device(page(0, 1_500)), now: 100)
        #expect(session.handle(.tick, now: 8_000).allSatisfy { if case .send(.goTo) = $0 { false } else { true } })
    }

    @Test func aReaderMinutesBehindIsMovedAndToldSo() throws {
        var session = try ready()
        _ = session.handle(.player(playing(5_000), .started), now: 0)
        _ = session.handle(.device(page(0, 100)), now: 50)            // pages of about 2 s each
        _ = session.handle(.device(page(0, 300)), now: 100)           // shows 3 s into the book
        _ = session.handle(.player(playing(90_000), .seeked), now: 200) // the audio is now far ahead (spine 1)
        let early = session.handle(.tick, now: 3_000)                   // too soon: the page may still be drawing
        #expect(!early.contains(.send(.goTo)))
        let actions = session.handle(.tick, now: 8_000)
        #expect(actions.contains(.send(.goTo)))
        #expect(actions.contains(.notice(.resynced)))
    }

    @Test func aReaderAheadOfTheAudioIsMovedBack() throws {
        var session = try ready()
        _ = session.handle(.player(playing(5_000), .started), now: 0)
        _ = session.handle(.device(page(1, 400)), now: 100)            // 48 s into the audio
        #expect(session.handle(.tick, now: 8_000).contains(.send(.goTo)))
    }

    @Test func pausedAudioLeavesTheReaderToTheListener() throws {
        var session = try ready()
        _ = session.handle(.player(.init(isPlaying: false, bookTimeMs: 90_000, rate: 1), .paused), now: 0)
        _ = session.handle(.device(page(0, 100)), now: 100)
        #expect(!session.handle(.tick, now: 30_000).contains(.send(.goTo)))
    }

    @Test func corrections_areSpacedOutAndGiveUpRatherThanFight() throws {
        var session = try ready()
        _ = session.handle(.player(playing(5_000), .started), now: 0)
        _ = session.handle(.device(page(0, 100)), now: 50)
        _ = session.handle(.device(page(0, 300)), now: 100)
        _ = session.handle(.player(playing(90_000), .seeked), now: 200)
        var moved = 0
        var gaveUp = false
        // The reader never moves: every correction is ignored.
        for step in 1...12 {
            let actions = session.handle(.tick, now: UInt64(8_000 + step * 21_000))
            if actions.contains(.send(.goTo)) { moved += 1 }
            if actions.contains(.notice(.cannotKeepUp)) { gaveUp = true }
        }
        #expect(moved == 3)
        #expect(gaveUp)
        // Within one spacing, only one correction.
        var fresh = try ready()
        _ = fresh.handle(.player(playing(5_000), .started), now: 0)
        _ = fresh.handle(.device(page(0, 100)), now: 50)
        _ = fresh.handle(.device(page(0, 300)), now: 100)
        _ = fresh.handle(.player(playing(90_000), .seeked), now: 200)
        let first = fresh.handle(.tick, now: 8_000)
        let second = fresh.handle(.tick, now: 9_000)
        #expect(first.contains(.send(.goTo)))
        #expect(!second.contains(.send(.goTo)))
    }

    @Test func aStaleMapOnTheReaderIsReported() throws {
        var session = try ready()
        let status = DeviceStatus(flags: [.mapLoaded, .bookMatches, .mapStale], batteryPercent: 80)
        #expect(session.handle(.device(.status(status)), now: 1).contains(.notice(.mapStale)))
        let fine = DeviceStatus(flags: [.mapLoaded, .bookMatches], batteryPercent: 80)
        #expect(!session.handle(.device(.status(fine)), now: 2).contains(.notice(.mapStale)))
    }
}
