import Testing
@testable import Features

@Suite("Percentage on a cover")
struct ProgressBadgeTests {
    @Test("A book under way shows how far, in whole percent")
    func underWay() {
        #expect(ProgressBadge.percent(fraction: 0.49, isFinished: false) == 49)
        #expect(ProgressBadge.percent(fraction: 0.5, isFinished: false) == 50)
    }

    @Test("It rounds down, so almost-finished is never shown as finished")
    func roundsDown() {
        #expect(ProgressBadge.percent(fraction: 0.996, isFinished: false) == 99)
        #expect(ProgressBadge.percent(fraction: 1.0, isFinished: false) == 99)
    }

    @Test("The first sliver of a book reads 1%, not 0%")
    func floor() {
        #expect(ProgressBadge.percent(fraction: 0.004, isFinished: false) == 1)
    }

    @Test("Not started, or finished, shows nothing")
    func nothingToSay() {
        #expect(ProgressBadge.percent(fraction: 0, isFinished: false) == nil)
        #expect(ProgressBadge.percent(fraction: 0.0005, isFinished: false) == nil)
        #expect(ProgressBadge.percent(fraction: 1, isFinished: true) == nil)
        #expect(ProgressBadge.percent(fraction: 0.5, isFinished: true) == nil)
    }
}
