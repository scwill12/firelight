import Foundation
import Testing
@testable import DownloadKit

private let gigabyte: Int64 = 1_000_000_000

private func download(
    _ id: String,
    gigabytes: Int64,
    finished: Bool,
    daysAgo: Double? = nil,
    downloaded: Bool = true
) -> SmartDownloadRules.Candidate {
    SmartDownloadRules.Candidate(
        itemID: id,
        seriesBaseName: nil,
        seriesSequence: nil,
        progressFraction: finished ? 1 : 0.3,
        isFinished: finished,
        isDownloaded: downloaded,
        // A fixed reference, so two "5 days ago" are the same instant and a
        // tie really is a tie.
        finishedAt: daysAgo.map { Date(timeIntervalSince1970: 1_700_000_000 - $0 * 86_400) },
        bytes: gigabytes * gigabyte
    )
}

@Suite("Storage cap")
struct StorageCapTests {
    private func capped(at gigabytes: Int64) -> SmartDownloadRules {
        var rules = SmartDownloadRules.default
        rules.isStorageCapEnabled = true
        rules.storageCapBytes = gigabytes * gigabyte
        return rules
    }

    @Test("Off by default, so nothing is removed unasked")
    func offByDefault() {
        let candidates = [download("a", gigabytes: 99, finished: true, daysAgo: 30)]
        #expect(SmartDownloadRules.default.itemsToEvict(from: candidates).isEmpty)
    }

    @Test("Under the cap, nothing goes")
    func underTheCap() {
        let candidates = [download("a", gigabytes: 2, finished: true, daysAgo: 30)]
        #expect(capped(at: 5).itemsToEvict(from: candidates).isEmpty)
    }

    @Test("Over the cap, the book finished longest ago goes first, and only as many as needed")
    func oldestFinishedFirst() {
        let candidates = [
            download("recent", gigabytes: 3, finished: true, daysAgo: 1),
            download("oldest", gigabytes: 3, finished: true, daysAgo: 40),
            download("middle", gigabytes: 3, finished: true, daysAgo: 10),
        ]
        // 9 GB against a 5 GB cap: clearing the oldest leaves 6, so the next
        // oldest has to go too, and the most recent is spared.
        #expect(capped(at: 5).itemsToEvict(from: candidates) == ["oldest", "middle"])
    }

    @Test("A book still being listened to is never offered, however far over")
    func unfinishedIsProtected() {
        let candidates = [
            download("reading", gigabytes: 8, finished: false),
            download("done", gigabytes: 1, finished: true, daysAgo: 5),
        ]
        let rules = capped(at: 2)
        #expect(rules.itemsToEvict(from: candidates) == ["done"])
        // Clearing the finished one still leaves 8 GB against 2: the screen
        // must say so rather than pretend the cap held.
        #expect(rules.isOverCapWithNothingToClear(from: candidates))
    }

    @Test("A finished book with no date goes after any that has one")
    func undatedGoesLast() {
        let candidates = [
            download("undated", gigabytes: 4, finished: true),
            download("dated", gigabytes: 4, finished: true, daysAgo: 2),
        ]
        #expect(capped(at: 5).itemsToEvict(from: candidates) == ["dated"])
    }

    @Test("Books that are not downloaded do not count toward the total")
    func notDownloadedIsIgnored() {
        let candidates = [
            download("here", gigabytes: 2, finished: true, daysAgo: 3),
            download("elsewhere", gigabytes: 50, finished: true, daysAgo: 3, downloaded: false),
        ]
        #expect(capped(at: 5).itemsToEvict(from: candidates).isEmpty)
    }

    @Test("Ties break by id so the same library always evicts the same books")
    func deterministic() {
        let candidates = [
            download("b", gigabytes: 3, finished: true, daysAgo: 5),
            download("a", gigabytes: 3, finished: true, daysAgo: 5),
        ]
        #expect(capped(at: 4).itemsToEvict(from: candidates) == ["a"])
    }

    @Test("Held under the cap after clearing means no warning")
    func noWarningWhenItFits() {
        let candidates = [
            download("a", gigabytes: 4, finished: true, daysAgo: 9),
            download("b", gigabytes: 2, finished: false),
        ]
        #expect(!capped(at: 3).isOverCapWithNothingToClear(from: candidates))
    }

    @Test("A zero cap is treated as no cap, not as 'delete everything'")
    func zeroCapIsNoCap() {
        var rules = capped(at: 0)
        rules.storageCapBytes = 0
        let candidates = [download("a", gigabytes: 5, finished: true, daysAgo: 9)]
        #expect(rules.itemsToEvict(from: candidates).isEmpty)
    }

    @Test("Settings saved before the cap existed still decode, keeping what was chosen")
    func olderSettingsDecode() throws {
        let data = Data("""
        {"nextInSeriesThreshold":0.9,"removeFinishedAfterDays":14,
         "isAutoDownloadEnabled":true,"isAutoRemoveEnabled":true,"wifiOnly":false}
        """.utf8)
        let decoded = try JSONDecoder().decode(SmartDownloadRules.self, from: data)
        #expect(decoded.isAutoDownloadEnabled)
        #expect(decoded.removeFinishedAfterDays == 14)
        #expect(!decoded.wifiOnly)
        #expect(!decoded.isStorageCapEnabled)
    }

    @Test("The cap survives a round trip")
    func roundTrips() throws {
        let rules = capped(at: 20)
        let decoded = try JSONDecoder().decode(
            SmartDownloadRules.self, from: JSONEncoder().encode(rules)
        )
        #expect(decoded == rules)
    }
}
