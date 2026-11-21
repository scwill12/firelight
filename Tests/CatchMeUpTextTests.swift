import Foundation
import Testing
@testable import ReaderKit

@Suite("Catch Me Up: text from the book")
struct CatchMeUpTextTests {
    @Test("Markup is removed and paragraphs stay apart")
    func stripsMarkup() {
        let html = """
        <html><head><title>Ignore me</title><style>p { color: red }</style></head>
        <body><h1>Chapter One</h1>
        <p>It was a <em>dark</em> night.</p>
        <p>Nobody came.<br/>Nobody left.</p></body></html>
        """
        let text = EPUBChapterText.plainText(fromHTML: html)
        #expect(!text.contains("<"))
        #expect(!text.contains("Ignore me"))
        #expect(!text.contains("color"))
        #expect(text.contains("It was a dark night."))
        #expect(text.contains("Chapter One\n\nIt was a dark night."))
        #expect(text.contains("Nobody came.\nNobody left."))
    }

    @Test("Scripts and comments never reach the model")
    func dropsScriptsAndComments() {
        let html = "<p>Kept.</p><script>var secret = 1;</script><!-- hidden --><p>Also kept.</p>"
        let text = EPUBChapterText.plainText(fromHTML: html)
        #expect(text == "Kept.\n\nAlso kept.")
    }

    @Test("Entities are decoded, named and numeric")
    func decodesEntities() {
        let text = EPUBChapterText.plainText(
            fromHTML: "<p>Tom &amp; Jerry &mdash; it&#8217;s &#x41;&nbsp;fine &unknown; &</p>"
        )
        #expect(text == "Tom & Jerry — it’s A fine &unknown; &")
    }

    @Test("A bare ampersand does not swallow the text after it")
    func bareAmpersand() {
        #expect(EPUBChapterText.decodeEntities("fish & chips; salt") == "fish & chips; salt")
    }

    @Test("Sections become chapters that end where the next begins")
    func sectionsBecomeChapters() {
        let chapters = EPUBChapterText.chapters(from: [
            .init(start: 0, text: "One."),
            .init(start: 0.4, text: "Two."),
            .init(start: 0.7, text: "Three."),
        ])
        #expect(chapters.map(\.startProgression) == [0, 0.4, 0.7])
        #expect(chapters.map(\.endProgression) == [0.4, 0.7, 1])
    }

    @Test("A section with no text is dropped but still closes the one before")
    func emptySections() {
        let chapters = EPUBChapterText.chapters(from: [
            .init(start: 0, text: "Text."),
            .init(start: 0.3, text: "  \n "),
            .init(start: 0.5, text: "More."),
        ])
        #expect(chapters.count == 2)
        #expect(chapters[0].endProgression == 0.3)
    }

    @Test("Nothing past the reader's place survives the whole path")
    func neverSpoilsFromSections() {
        let chapters = EPUBChapterText.chapters(from: [
            .init(start: 0, text: "Opening. The story begins."),
            .init(start: 0.5, text: "Middle. Things happen. THE BUTLER DID IT."),
            .init(start: 0.9, text: "Ending. SPOILER."),
        ])
        let text = CatchMeUp(chapterCount: 3).text(from: chapters, upTo: 0.55)
        #expect(text.contains("Opening"))
        #expect(!text.contains("SPOILER"))
        #expect(!text.contains("BUTLER"))
    }

    @Test("Document starts come from the first position and never go backwards")
    func startsAreMonotonic() {
        let starts = EPUBChapterText.starts(positions: [[], [], []], count: 3)
        #expect(starts == [0, 0, 0])
    }

    @Test("The tail keeps the newest text and starts on a paragraph")
    func tailKeepsNewest() {
        let text = "Old paragraph one.\n\nOld paragraph two.\n\nNew paragraph three."
        let tail = CatchMeUp.tail(of: text, maxCharacters: 30)
        #expect(tail == "New paragraph three.")
        #expect(CatchMeUp.tail(of: "Short.", maxCharacters: 30) == "Short.")
        #expect(CatchMeUp.tail(of: "Anything", maxCharacters: 0).isEmpty)
    }

    @Test("With no paragraph break the tail is a hard cut, not nothing")
    func tailWithoutBreak() {
        let tail = CatchMeUp.tail(of: String(repeating: "a", count: 100), maxCharacters: 10)
        #expect(tail.count == 10)
    }
}
