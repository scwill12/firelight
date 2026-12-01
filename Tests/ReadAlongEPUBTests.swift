import Foundation
import Testing
@testable import ReadAlongKit

@Suite("Reading an EPUB's spine for a read-along map")
struct ReadAlongEPUBTests {
    @Test("The package file is found through container.xml")
    func container() {
        let xml = """
            <?xml version="1.0"?>
            <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
              <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
            </container>
            """
        #expect(EPUBPackage.packagePath(inContainerXML: Data(xml.utf8)) == "OEBPS/content.opf")
        #expect(EPUBPackage.packagePath(inContainerXML: Data("<nothing/>".utf8)) == nil)
    }

    @Test("Every itemref counts, in order, linear or not, because the device indexes them all")
    func spine() throws {
        let opf = """
            <?xml version="1.0"?>
            <package xmlns="http://www.idpf.org/2007/opf" version="3.0">
              <manifest>
                <item id="cover" href="cover.xhtml" media-type="application/xhtml+xml"/>
                <item id="c1" href="text/chapter%201.xhtml" media-type="application/xhtml+xml"/>
                <item id="c2" href="../shared/chapter2.xhtml#top" media-type="application/xhtml+xml"/>
                <item id="img" href="cover.jpg" media-type="image/jpeg"/>
              </manifest>
              <spine>
                <itemref idref="cover" linear="no"/>
                <itemref idref="c1"/>
                <itemref idref="missing"/>
                <itemref idref="c2"/>
              </spine>
            </package>
            """
        let package = try #require(EPUBPackage.parsePackage(opf: Data(opf.utf8), packagePath: "OEBPS/content.opf"))
        #expect(package.spinePaths == ["OEBPS/cover.xhtml", "OEBPS/text/chapter 1.xhtml", "shared/chapter2.xhtml"])
    }

    @Test("A package at the root needs no directory prefix")
    func rootPackage() throws {
        let opf = #"<package><manifest><item id="a" href="a.xhtml"/></manifest><spine><itemref idref="a"/></spine></package>"#
        let package = try #require(EPUBPackage.parsePackage(opf: Data(opf.utf8), packagePath: "content.opf"))
        #expect(package.spinePaths == ["a.xhtml"])
    }

    @Test("A package with no spine is not usable")
    func noSpine() {
        #expect(EPUBPackage.parsePackage(opf: Data("<package/>".utf8), packagePath: "a.opf") == nil)
        #expect(EPUBPackage.parsePackage(opf: Data("not xml".utf8), packagePath: "a.opf") == nil)
    }

    @Test("Paths are resolved without escaping the archive")
    func normalise() {
        #expect(EPUBPackage.normalise("a/./b/../c.xhtml") == "a/c.xhtml")
        #expect(EPUBPackage.normalise("../../x.xhtml") == "x.xhtml")
    }

    @Test("The package names its navigation document and NCX")
    func navigationPaths() throws {
        let opf = """
            <package><manifest>
              <item id="n" href="nav.xhtml" properties="nav scripted"/>
              <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
              <item id="a" href="a.xhtml"/>
            </manifest><spine toc="ncx"><itemref idref="a"/></spine></package>
            """
        let package = try #require(EPUBPackage.parsePackage(opf: Data(opf.utf8), packagePath: "OEBPS/content.opf"))
        #expect(package.navigationPath == "OEBPS/nav.xhtml")
        #expect(package.ncxPath == "OEBPS/toc.ncx")
    }

    @Test("An EPUB 3 navigation document gives titles and targets")
    func navDocument() {
        let html = """
            <html xmlns:epub="http://www.idpf.org/2007/ops"><body>
            <nav epub:type="landmarks"><ol><li><a href="cover.xhtml">Cover</a></li></ol></nav>
            <nav epub:type="toc" id="toc"><ol>
              <li><a href="ch1.xhtml">Chapter 1: <span>The Boy</span></a></li>
              <li><a href="text/ch2.xhtml#start">Chapter&nbsp;2 &amp; more</a></li>
              <li><a href="../x/ch3.xhtml">Three</a></li>
            </ol></nav></body></html>
            """
        let entries = EPUBPackage.parseNavigation(Data(html.utf8), path: "OEBPS/nav.xhtml")
        #expect(entries.map(\.title) == ["Chapter 1: The Boy", "Chapter 2 & more", "Three"])
        #expect(entries.map(\.path) == ["OEBPS/ch1.xhtml", "OEBPS/text/ch2.xhtml", "x/ch3.xhtml"])
        #expect(entries[1].fragment == "start")
    }

    @Test("An NCX gives its entries in order, nested ones after their parent")
    func ncx() {
        let xml = """
            <ncx><navMap>
              <navPoint id="a"><navLabel><text>Part One</text></navLabel><content src="p1.xhtml"/>
                <navPoint id="b"><navLabel><text>Chapter  1</text></navLabel><content src="c1.xhtml#x"/></navPoint>
              </navPoint>
              <navPoint id="c"><navLabel><text>Chapter 2</text></navLabel><content src="c2.xhtml"/></navPoint>
            </navMap></ncx>
            """
        let entries = EPUBPackage.parseNCX(Data(xml.utf8), path: "toc.ncx")
        #expect(entries.map(\.title) == ["Part One", "Chapter 1", "Chapter 2"])
        #expect(entries.map(\.path) == ["p1.xhtml", "c1.xhtml", "c2.xhtml"])
        #expect(entries[1].fragment == "x")
    }

    @Test("Entries are placed in the spine, with a fragment's offset when the document has one")
    func placing() {
        let text = VisibleTextScanner().scan("<body><p id=\"a\">One</p><p id=\"b\">Two</p></body>")
        let documents = [
            AlignmentBuilder.Document(spine: 0, text: text),
            AlignmentBuilder.Document(spine: 1, text: text),
        ]
        let raw = [
            EPUBPackage.RawEntry(title: "A", path: "a.xhtml", fragment: nil),
            EPUBPackage.RawEntry(title: "B", path: "b.xhtml", fragment: "b"),
            EPUBPackage.RawEntry(title: "Missing", path: "z.xhtml", fragment: nil),
        ]
        let placed = EPUBPackage.place(raw, spinePaths: ["a.xhtml", "b.xhtml"], documents: documents)
        #expect(placed.map(\.title) == ["A", "B"])
        #expect(placed[1].position == TextPosition(spine: 1, offset: 3))
    }
}

@Suite("Matching audiobook chapters to the table of contents")
struct ChapterAnchorTests {
    private func audio(_ titles: [String]) -> [ChapterAnchors.AudioChapter] {
        titles.enumerated().map { .init(title: $1, startMs: UInt32($0 * 600_000)) }
    }

    private func contents(_ titles: [String]) -> [ChapterAnchors.ContentsEntry] {
        titles.enumerated().map { .init(title: $1, position: TextPosition(spine: UInt16($0 + 2), offset: 0)) }
    }

    @Test("Equal titles match, whatever the punctuation")
    func equal() {
        let anchors = ChapterAnchors.anchors(
            audio: audio(["Chapter 1", "The  Crossing!", "Epilogue"]),
            contents: contents(["Table of Contents", "Chapter 1", "The Crossing", "Epilogue"])
        )
        #expect(anchors.map(\.position.spine) == [3, 4, 5])
        #expect(anchors.map(\.timeMs) == [0, 600_000, 1_200_000])
    }

    @Test("A chapter number matches a longer title that carries it")
    func numbers() {
        #expect(ChapterAnchors.titlesMatch("Chapter 5", "5. The Crossing"))
        #expect(ChapterAnchors.titlesMatch("Chapter 12", "Chapter 12: The Return"))
        #expect(!ChapterAnchors.titlesMatch("Chapter 5", "Chapter 6"))
        #expect(!ChapterAnchors.titlesMatch("Chapter 5 The Fall", "5 The Rise"))
        #expect(!ChapterAnchors.titlesMatch("", "Chapter 1"))
    }

    @Test("Matching keeps to book order")
    func order() {
        let anchors = ChapterAnchors.anchors(
            audio: audio(["Two", "One", "Three"]),
            contents: contents(["One", "Two", "Three"])
        )
        // "Two" matches second; "One" is behind it and cannot; "Three" follows.
        #expect(anchors.map(\.position.spine) == [3, 4])
    }

    @Test("Titles that never agree are paired by position when the counts are equal")
    func byPosition() {
        let anchors = ChapterAnchors.anchors(
            audio: audio(["Track 1", "Track 2", "Track 3"]),
            contents: contents(["Alpha", "Beta", "Gamma"])
        )
        #expect(anchors.map(\.position.spine) == [2, 3, 4])
    }

    @Test("Nothing matching, and unequal counts, gives no anchors")
    func none() {
        #expect(ChapterAnchors.anchors(audio: audio(["x1", "y2"]), contents: contents(["Alpha", "Beta", "Gamma"])).isEmpty)
        #expect(ChapterAnchors.anchors(audio: [], contents: contents(["A"])).isEmpty)
    }
}
