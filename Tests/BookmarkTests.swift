import Foundation
import Testing
@testable import ABSKit
@testable import PlaybackKit

@Suite("Bookmark list decoding")
struct BookmarkListDecodingTests {
    private func decode(_ json: String) throws -> [ABSBookmark] {
        try ABSJSON.decoder.decode(ABSBookmarkList.self, from: Data(json.utf8)).bookmarks
    }

    @Test("The object Audiobookshelf's source sends decodes")
    func objectShape() throws {
        let bookmarks = try decode("""
        {"bookmarks":[{"libraryItemId":"li-1","title":"Chapter 3","time":1234,"createdAt":1700000000000}]}
        """)
        #expect(bookmarks.count == 1)
        #expect(bookmarks[0].time == 1234)
        #expect(bookmarks[0].title == "Chapter 3")
        #expect(bookmarks[0].createdAt == Date(timeIntervalSince1970: 1_700_000_000))
    }

    @Test("A bare array, which older servers and the old mock sent, still decodes")
    func arrayShape() throws {
        let bookmarks = try decode(#"[{"libraryItemId":"li-1","title":"x","time":5}]"#)
        #expect(bookmarks.map(\.time) == [5])
    }

    @Test("An empty list is empty in either shape, not a failure")
    func emptyShapes() throws {
        #expect(try decode(#"{"bookmarks":[]}"#).isEmpty)
        #expect(try decode("[]").isEmpty)
    }

    @Test("Something that is neither shape is a failure the caller can see")
    func garbageThrows() {
        #expect(throws: (any Error).self) { try decode(#"{"error":"nope"}"#) }
    }

    @Test("The all-bookmarks request goes to the account endpoint")
    func allBookmarksPath() {
        #expect(ABSEndpoint.allBookmarks().path == "/api/me/bookmarks")
    }
}

@Suite("Sharing a bookmark")
struct BookmarkSharingTests {
    private func bookmark(_ title: String?, time: Double = 11_528) -> ABSBookmark {
        ABSBookmark(libraryItemId: "li-1", title: title, time: time, createdAt: nil)
    }

    @Test("A note leads, then the book, author and timecode")
    func withANote() {
        let text = BookmarkSharing.text(
            bookTitle: "The Long Way", author: "Becky Chambers", bookmark: bookmark("He was right")
        )
        #expect(text == "“He was right”\nThe Long Way · Becky Chambers · 3:12:08")
    }

    @Test("Without a note, only the source is shared")
    func withoutANote() {
        let text = BookmarkSharing.text(bookTitle: "The Long Way", author: nil, bookmark: bookmark(nil))
        #expect(text == "The Long Way · 3:12:08")
        #expect(BookmarkSharing.text(bookTitle: "The Long Way", author: nil, bookmark: bookmark("   ")) == text)
    }

    @Test("A blank author leaves no stray separator")
    func blankAuthor() {
        let text = BookmarkSharing.text(bookTitle: "T", author: "  ", bookmark: bookmark(nil, time: 65))
        #expect(text == "T · 1:05")
    }

    @Test("A clip's file name is safe on every file system")
    func fileName() {
        let name = BookmarkSharing.clipFileName(bookTitle: "AC/DC: Back In Black?", time: 3725)
        #expect(name == "AC DC Back In Black 1-02-05.m4a")
        #expect(!name.contains("/") && !name.contains(":"))
    }

    @Test("A title that is all punctuation still gets a usable name")
    func emptyTitleFileName() {
        #expect(BookmarkSharing.clipFileName(bookTitle: "///", time: 10) == "Clip.m4a")
    }

    @Test("A very long title is shortened")
    func longTitleFileName() {
        let name = BookmarkSharing.clipFileName(bookTitle: String(repeating: "a", count: 200), time: 0)
        #expect(name.count < 60)
    }
}

@Suite("Planning a clip")
struct AudioClipPlanningTests {
    private func track(_ name: String, offset: Double, duration: Double) -> AudioEngine.ResolvedTrack {
        AudioEngine.ResolvedTrack(
            url: URL(fileURLWithPath: "/tmp/\(name).m4a"), offset: offset, duration: duration
        )
    }

    private var book: [AudioEngine.ResolvedTrack] {
        [track("one", offset: 0, duration: 600), track("two", offset: 600, duration: 600)]
    }

    @Test("A clip inside one file is one segment, in that file's own time")
    func insideOneFile() {
        let segments = AudioClip.segments(in: book, from: 700, length: 30)
        #expect(segments.count == 1)
        #expect(segments[0].url.lastPathComponent == "two.m4a")
        // Book time 700 is 100 s into the second file.
        #expect(segments[0].sourceStart == 100)
        #expect(segments[0].duration == 30)
    }

    @Test("A clip across a file boundary is two segments that add up")
    func acrossABoundary() {
        let segments = AudioClip.segments(in: book, from: 585, length: 30)
        #expect(segments.map(\.url.lastPathComponent) == ["one.m4a", "two.m4a"])
        #expect(segments[0].sourceStart == 585)
        #expect(segments[0].duration == 15)
        #expect(segments[1].sourceStart == 0)
        #expect(segments[1].duration == 15)
        #expect(segments.reduce(0) { $0 + $1.duration } == 30)
    }

    @Test("A clip that runs off the end of the book is cut short, not empty")
    func runsOffTheEnd() {
        let segments = AudioClip.segments(in: book, from: 1190, length: 30)
        #expect(segments.reduce(0) { $0 + $1.duration } == 10)
    }

    @Test("Past the end there is nothing to cut")
    func pastTheEnd() {
        #expect(AudioClip.segments(in: book, from: 5000).isEmpty)
    }

    @Test("A length over the cap is held to it")
    func lengthIsCapped() {
        let segments = AudioClip.segments(in: book, from: 0, length: 500)
        #expect(segments.reduce(0) { $0 + $1.duration } == AudioClip.maxLength)
    }

    @Test("Nonsense input yields nothing rather than a crash")
    func nonsense() {
        #expect(AudioClip.segments(in: book, from: .nan).isEmpty)
        #expect(AudioClip.segments(in: book, from: 0, length: 0).isEmpty)
        #expect(AudioClip.segments(in: book, from: 0, length: -5).isEmpty)
        #expect(AudioClip.segments(in: book, from: 0, length: .infinity).isEmpty)
        #expect(AudioClip.segments(in: [], from: 0).isEmpty)
    }

    @Test("A negative start is treated as the start of the book")
    func negativeStart() {
        let segments = AudioClip.segments(in: book, from: -10, length: 30)
        #expect(segments.first?.sourceStart == 0)
    }

    @Test("Tracks given out of order still come back in book order")
    func unorderedTracks() {
        let segments = AudioClip.segments(in: book.reversed(), from: 590, length: 20)
        #expect(segments.map(\.url.lastPathComponent) == ["one.m4a", "two.m4a"])
    }

    @Test("Exporting nothing is an error, not an empty file")
    func exportNothing() async {
        await #expect(throws: AudioClip.ClipError.nothingToExport) {
            try await AudioClip.export(segments: [], fileName: "x.m4a")
        }
    }
}
