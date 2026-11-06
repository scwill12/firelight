import Foundation

/// When a book came out, as Audiobookshelf stores it.
///
/// `publishedDate` is free text. Metadata providers fill it with anything from
/// `2024-03-05` to a bare year to `c. 1937`, and ABS sends `""` rather than
/// `null` when it is absent — so parsing it is defensive by necessity.
///
/// The parse keeps the **precision** alongside the date, because they are not
/// separable at display time: a book the server knows only to the year must
/// not be shown as "1 January 1937". Guessing the missing part and then
/// printing the guess is worse than printing less.
public enum PublicationDate {
    /// How much of the date the server actually knew.
    public enum Precision: String, Sendable, Hashable, Codable, CaseIterable {
        case day, month, year
    }

    public struct Release: Sendable, Hashable {
        public let date: Date
        public let precision: Precision

        public init(date: Date, precision: Precision) {
            self.date = date
            self.precision = precision
        }
    }

    /// A publication date is a calendar date, not a moment. Parsing it in the
    /// device's own zone would store a different instant on every device for
    /// the same book — and then two phones would disagree about which of two
    /// books came first. Fixed to UTC so the stored value is the same
    /// everywhere.
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return calendar
    }()

    /// Years outside this span are metadata noise — part of an ISBN that
    /// landed in the wrong field, a number scraped off a scan — rather than
    /// publication dates.
    static let plausibleYears = 1000...2200

    /// `publishedDate` first, falling back to `publishedYear`.
    ///
    /// Both are passed because ABS populates them independently: a library
    /// built by hand often has the year and nothing else.
    public static func parse(publishedDate: String?, publishedYear: String? = nil) -> Release? {
        if let release = parseDate(publishedDate) { return release }
        guard let year = year(in: publishedYear) else { return nil }
        return Release(date: startOfYear(year), precision: .year)
    }

    // MARK: - Parsing

    private static func parseDate(_ raw: String?) -> Release? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty
        else { return nil }

        let parts = trimmed.split(whereSeparator: { $0 == "-" || $0 == "/" || $0 == "." })
        let numbers = parts.compactMap { Int($0) }

        // A leading four-digit year means ISO order, which is the only order
        // that can be read without guessing. `05/03/2024` is either the fifth
        // of March or the third of May depending on who typed it, so its day
        // and month are dropped and only the year is kept.
        guard numbers.count == parts.count,
              let year = numbers.first,
              parts[0].count == 4,
              plausibleYears.contains(year)
        else {
            return year(in: trimmed).map { Release(date: startOfYear($0), precision: .year) }
        }

        // Degrade a component at a time rather than rejecting the whole
        // string: a bad day still leaves a usable month.
        if numbers.count >= 3, let date = date(year: year, month: numbers[1], day: numbers[2]) {
            return Release(date: date, precision: .day)
        }
        if numbers.count >= 2, let date = date(year: year, month: numbers[1], day: 1) {
            return Release(date: date, precision: .month)
        }
        return Release(date: startOfYear(year), precision: .year)
    }

    /// The first run of exactly four digits that could be a year.
    static func year(in raw: String?) -> Int? {
        guard let raw else { return nil }
        for run in raw.split(whereSeparator: { !$0.isNumber }) where run.count == 4 {
            if let value = Int(run), plausibleYears.contains(value) { return value }
        }
        return nil
    }

    static func startOfYear(_ year: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: 1, day: 1)) ?? .distantPast
    }

    /// `nil` for a date that does not exist. `DateComponents.date(from:)` is
    /// lenient and would roll the thirtieth of February into March, which is
    /// how a typo becomes a wrong release date rather than a missing one.
    static func date(year: Int, month: Int, day: Int) -> Date? {
        let components = DateComponents(year: year, month: month, day: day)
        guard components.isValidDate(in: calendar) else { return nil }
        return calendar.date(from: components)
    }
}
