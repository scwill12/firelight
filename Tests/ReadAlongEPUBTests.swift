import Foundation
import Testing
@testable import ReaderKit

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
        #expect(EPUBSpineText.packagePath(inContainerXML: Data(xml.utf8)) == "OEBPS/content.opf")
        #expect(EPUBSpineText.packagePath(inContainerXML: Data("<nothing/>".utf8)) == nil)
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
        let package = try #require(EPUBSpineText.parsePackage(opf: Data(opf.utf8), packagePath: "OEBPS/content.opf"))
        #expect(package.spinePaths == ["OEBPS/cover.xhtml", "OEBPS/text/chapter 1.xhtml", "shared/chapter2.xhtml"])
    }

    @Test("A package at the root needs no directory prefix")
    func rootPackage() throws {
        let opf = #"<package><manifest><item id="a" href="a.xhtml"/></manifest><spine><itemref idref="a"/></spine></package>"#
        let package = try #require(EPUBSpineText.parsePackage(opf: Data(opf.utf8), packagePath: "content.opf"))
        #expect(package.spinePaths == ["a.xhtml"])
    }

    @Test("A package with no spine is not usable")
    func noSpine() {
        #expect(EPUBSpineText.parsePackage(opf: Data("<package/>".utf8), packagePath: "a.opf") == nil)
        #expect(EPUBSpineText.parsePackage(opf: Data("not xml".utf8), packagePath: "a.opf") == nil)
    }

    @Test("Paths are resolved without escaping the archive")
    func normalise() {
        #expect(EPUBSpineText.normalise("a/./b/../c.xhtml") == "a/c.xhtml")
        #expect(EPUBSpineText.normalise("../../x.xhtml") == "x.xhtml")
    }
}
