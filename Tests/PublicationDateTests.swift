import Foundation
import Testing
@testable import Persistence

@Suite("Publication dates")
struct PublicationDateTests {
    private var utc: Calendar { PublicationDate.calendar }

    private func components(_ release: PublicationDate.Release) -> (Int, Int, Int) {
        let parts = utc.dateComponents([.year, .month, .day], from: release.date)
        return (parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    @Test("A full ISO date keeps its day")
    func fullDate() throws {
        let release = try #require(PublicationDate.parse(publishedDate: "2024-03-05"))
        #expect(release.precision == .day)
        #expect(components(release) == (2024, 3, 5))
    }

    @Test("Year and month only is known to the month")
    func yearAndMonth() throws {
        let release = try #require(PublicationDate.parse(publishedDate: "2024-03"))
        #expect(release.precision == .month)
        #expect(components(release) == (2024, 3, 1))
    }

    @Test("A bare year is known to the year")
    func bareYear() throws {
        let release = try #require(PublicationDate.parse(publishedDate: "1937"))
        #expect(release.precision == .year)
        #expect(components(release) == (1937, 1, 1))
    }

    @Test("ABS sends an empty string, not null, and that is not a date")
    func emptyString() {
        #expect(PublicationDate.parse(publishedDate: "") == nil)
        #expect(PublicationDate.parse(publishedDate: "   ") == nil)
        #expect(PublicationDate.parse(publishedDate: nil) == nil)
    }

    @Test("publishedYear is the fallback when there is no full date")
    func fallsBackToYear() throws {
        let release = try #require(PublicationDate.parse(publishedDate: "", publishedYear: "1951"))
        #expect(release.precision == .year)
        #expect(components(release) == (1951, 1, 1))
    }

    @Test("A full date wins over the year field")
    func datePreferredOverYear() throws {
        let release = try #require(
            PublicationDate.parse(publishedDate: "2024-03-05", publishedYear: "1999")
        )
        #expect(components(release) == (2024, 3, 5))
    }

    @Test("A day-first date gives up its day and month rather than guessing")
    func ambiguousOrderKeepsOnlyTheYear() throws {
        // 05/03/2024 is the fifth of March or the third of May depending on
        // who typed it. Printing either would be a coin toss presented as a
        // fact.
        let release = try #require(PublicationDate.parse(publishedDate: "05/03/2024"))
        #expect(release.precision == .year)
        #expect(components(release) == (2024, 1, 1))
    }

    @Test("A year buried in prose is still a year")
    func yearInProse() throws {
        let release = try #require(PublicationDate.parse(publishedDate: "c. 1890, reprinted"))
        #expect(release.precision == .year)
        #expect(components(release) == (1890, 1, 1))
    }

    @Test("A date that does not exist degrades to the month")
    func impossibleDay() throws {
        let release = try #require(PublicationDate.parse(publishedDate: "2023-02-30"))
        #expect(release.precision == .month)
        #expect(components(release) == (2023, 2, 1))
    }

    @Test("A month that does not exist degrades to the year")
    func impossibleMonth() throws {
        let release = try #require(PublicationDate.parse(publishedDate: "2023-13-02"))
        #expect(release.precision == .year)
        #expect(components(release) == (2023, 1, 1))
    }

    @Test("Numbers that are not years are not dates")
    func implausibleYears() {
        #expect(PublicationDate.parse(publishedDate: "0042") == nil)
        #expect(PublicationDate.parse(publishedDate: "9999-01-01") == nil)
        #expect(PublicationDate.parse(publishedDate: "not a date") == nil)
        #expect(PublicationDate.parse(publishedDate: "978-0-7475-3269-9") == nil)
    }

    @Test("Slashes and dots parse like dashes when the year leads")
    func otherSeparators() throws {
        for raw in ["2024/03/05", "2024.03.05"] {
            let release = try #require(PublicationDate.parse(publishedDate: raw))
            #expect(release.precision == .day)
            #expect(components(release) == (2024, 3, 5))
        }
    }

    @Test("Parsed in UTC, so two devices agree on which book came first")
    func parsedInUTC() throws {
        let release = try #require(PublicationDate.parse(publishedDate: "2024-03-05"))
        var gmt = Calendar(identifier: .gregorian)
        gmt.timeZone = TimeZone(secondsFromGMT: 0)!
        #expect(gmt.component(.hour, from: release.date) == 0)
    }
}
