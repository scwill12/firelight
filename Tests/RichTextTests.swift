import Foundation
import Testing
@testable import DesignSystem

@Suite("HTML descriptions")
struct HTMLTextTests {
    @Test("Tags are removed and the words stay")
    func stripsTags() {
        #expect(HTMLText.plain("<b><b>From the <i>New York Times</i> bestselling author</b></b>")
                == "From the New York Times bestselling author")
    }

    @Test("Bold and italic are kept as styling")
    func keepsEmphasis() {
        let text = HTMLText.attributed("plain <b>bold</b> and <i>italic</i> and <b><i>both</i></b>")
        func intent(of word: String) -> InlinePresentationIntent? {
            text.runs.first { String(text[$0.range].characters) == word }?.inlinePresentationIntent
        }
        #expect(intent(of: "bold") == .stronglyEmphasized)
        #expect(intent(of: "italic") == .emphasized)
        #expect(intent(of: "both")?.contains(.stronglyEmphasized) == true)
        #expect(intent(of: "both")?.contains(.emphasized) == true)
        #expect(String(text.characters) == "plain bold and italic and both")
    }

    @Test("Unbalanced tags do not leak styling or crash")
    func unbalanced() {
        let text = HTMLText.attributed("</b>one<b>two")
        #expect(String(text.characters) == "onetwo")
    }

    @Test("Paragraphs are separated by a blank line, line breaks by a newline")
    func paragraphs() {
        #expect(HTMLText.plain("<p>One</p><p>Two</p>") == "One\n\nTwo")
        #expect(HTMLText.plain("One<br>Two<br/>Three") == "One\nTwo\nThree")
    }

    @Test("List items get a bullet each")
    func lists() {
        #expect(HTMLText.plain("<ul><li>Apples</li><li>Pears</li></ul>") == "• Apples\n• Pears")
    }

    @Test("Entities are decoded, named and numeric")
    func entities() {
        #expect(HTMLText.plain("Tom &amp; Jerry &mdash; &quot;fun&quot; &#8217;s &#x2014; caf&eacute;")
                == "Tom & Jerry — \"fun\" ’s — café")
        #expect(HTMLText.plain("a &nbsp; b") == "a   b")
    }

    @Test("An ampersand that is not an entity is left alone")
    func bareAmpersand() {
        #expect(HTMLText.plain("Rock & Roll &notanentity; AT&T") == "Rock & Roll &notanentity; AT&T")
    }

    @Test("A less-than sign in prose is not a tag")
    func lessThan() {
        #expect(HTMLText.plain("if a < b and b > c") == "if a < b and b > c")
    }

    @Test("Scripts and styles contribute nothing")
    func scripts() {
        #expect(HTMLText.plain("Hello<script>alert('x')</script> there<style>p{}</style>!") == "Hello there!")
    }

    @Test("Whitespace runs collapse as HTML says they should")
    func whitespace() {
        #expect(HTMLText.plain("  one \n\n  two\t three  ") == "one two three")
    }

    @Test("Comments are not text")
    func comments() {
        #expect(HTMLText.plain("a<!-- hidden -->b") == "ab")
    }

    @Test("Headings are emphasised and break the paragraph")
    func headings() {
        let text = HTMLText.attributed("<h2>Title</h2>Body")
        #expect(String(text.characters) == "Title\n\nBody")
        #expect(text.runs.first?.inlinePresentationIntent == .stronglyEmphasized)
    }

    @Test("Empty and tag-only input is empty, not a crash")
    func empty() {
        #expect(HTMLText.plain("").isEmpty)
        #expect(HTMLText.plain("<p></p><br>").isEmpty)
    }

    @Test("The description from a real book reads cleanly")
    func realWorld() {
        let html = "<b><b>From the <i>New York Times</i> bestselling author of <i>The Seven Husbands of Evelyn Hugo</i> comes an all-new audio original.</b></b><br><br>Read by Julia Whelan."
        let text = HTMLText.plain(html)
        #expect(!text.contains("<"))
        #expect(text.hasPrefix("From the New York Times bestselling author"))
        #expect(text.hasSuffix("Read by Julia Whelan."))
    }
}
