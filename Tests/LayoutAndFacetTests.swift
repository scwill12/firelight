import Foundation
import SwiftUI
import Testing
@testable import DesignSystem
@testable import Persistence

@Suite("Flow layout")
struct FlowLayoutTests {
    private func rows(_ widths: [CGFloat], available: CGFloat) -> [FlowLayout.Row] {
        FlowLayout.rows(
            sizes: widths.map { CGSize(width: $0, height: 20) },
            availableWidth: available, spacing: 8, lineSpacing: 6
        )
    }

    @Test("Items that fit share a line")
    func oneLine() {
        let result = rows([50, 50, 50], available: 200)
        #expect(result.count == 1)
        #expect(result[0].items.map(\.x) == [0, 58, 116])
    }

    @Test("A line wraps when the next item will not fit")
    func wraps() {
        let result = rows([100, 100, 100], available: 220)
        #expect(result.map { $0.items.count } == [2, 1])
        #expect(result[1].y == 26)  // 20 high + 6 between lines
    }

    @Test("An item wider than the line is clamped to it")
    func tooWide() {
        let result = rows([500], available: 200)
        #expect(result.count == 1)
        #expect(result[0].items[0].size.width == 200)
    }

    @Test("No items, no rows")
    func empty() {
        #expect(rows([], available: 200).isEmpty)
    }

    @Test("Items keep their order across lines")
    func order() {
        let result = rows([90, 90, 90, 90], available: 200)
        #expect(result.flatMap(\.items).map(\.index) == [0, 1, 2, 3])
    }
}

@Suite("Splitting people out of a field")
struct FacetSplittingTests {
    @Test("Co-authors become separate people")
    func splits() {
        #expect(FacetSplitting.values(of: "Terry Pratchett, Neil Gaiman") == ["Terry Pratchett", "Neil Gaiman"])
    }

    @Test("A single name is one value")
    func single() {
        #expect(FacetSplitting.values(of: "Pierce Brown") == ["Pierce Brown"])
    }

    @Test("A name written Last, First without a space after... is not cut in two")
    func lastFirstWithoutSpace() {
        #expect(FacetSplitting.values(of: "Brown,Pierce") == ["Brown,Pierce"])
    }

    @Test("Blanks and repeats are dropped")
    func tidies() {
        #expect(FacetSplitting.values(of: "A, , B, A,  ") == ["A", "B"])
        #expect(FacetSplitting.values(of: nil).isEmpty)
        #expect(FacetSplitting.values(of: "").isEmpty)
    }

    @Test("Membership is by whole name, not by substring")
    func membership() {
        #expect(FacetSplitting.contains("Neil Gaiman", in: "Terry Pratchett, Neil Gaiman"))
        #expect(!FacetSplitting.contains("Neil", in: "Terry Pratchett, Neil Gaiman"))
        #expect(!FacetSplitting.contains("Anyone", in: nil))
    }
}
