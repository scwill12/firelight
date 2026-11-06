import ABSKit
import Foundation
import PlaybackKit
import Testing
@testable import Features

@Suite("The clock the scrubber is not showing")
struct PlayerCounterpointTests {
    private let timeline = ChapterTimeline(chapters: [
        ABSChapter(id: 0, start: 0, end: 600, title: "One"),
        ABSChapter(id: 1, start: 600, end: 1500, title: "Two"),
        ABSChapter(id: 2, start: 1500, end: 2100, title: "Three"),
    ])

    @Test("Showing book time, the chapter clock is the counterpoint")
    func bookShowsChapter() throws {
        let line = try #require(PlayerView.counterpoint(
            display: .book,
            position: 900,
            chapters: timeline,
            bookDuration: 2100
        ))
        // 300 seconds into chapter two, 600 left of it.
        #expect(line.contains("5:00"))
        #expect(line.contains("10:00"))
    }

    @Test("Showing chapter time, the book clock is the counterpoint")
    func chapterShowsBook() throws {
        let line = try #require(PlayerView.counterpoint(
            display: .chapter,
            position: 900,
            chapters: timeline,
            bookDuration: 2100
        ))
        #expect(line.contains("15:00"))
        #expect(line.contains("20:00"))
    }

    @Test("A book with no chapters has no chapter clock to offer")
    func noChapters() {
        #expect(PlayerView.counterpoint(
            display: .book,
            position: 10,
            chapters: ChapterTimeline(chapters: []),
            bookDuration: 2100
        ) == nil)
    }

    @Test("A book of unknown length has no book clock to offer")
    func noDuration() {
        #expect(PlayerView.counterpoint(
            display: .chapter,
            position: 10,
            chapters: timeline,
            bookDuration: 0
        ) == nil)
    }

    @Test("Neither clock ever runs negative past the end")
    func clampsAtTheEnd() throws {
        // Past the last chapter's end, which a position report can be after a
        // seek lands slightly beyond the final mark.
        let line = try #require(PlayerView.counterpoint(
            display: .chapter,
            position: 2200,
            chapters: timeline,
            bookDuration: 2100
        ))
        #expect(!line.contains("−-"))
        #expect(line.contains("0:00"))
    }
}
