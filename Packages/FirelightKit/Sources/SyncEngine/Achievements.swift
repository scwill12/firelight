import Foundation

/// Something the listener has done, worth marking.
///
/// The names are the app's: a fire that starts as a spark and ends as a
/// beacon. That is the one piece of Firelight nobody else's Audiobookshelf
/// client has, and it costs nothing to carry it through here.
///
/// This type deals in identifiers and numbers only. The wording lives in the
/// app's String Catalog, where it can be translated — a package returning
/// English sentences is how the rest of the app ends up with untranslatable
/// strings in it.
public enum Achievement {
    public enum Kind: String, Sendable, Hashable, CaseIterable, Codable, Identifiable {
        // Hours listened.
        case spark, kindling, hearth, bonfire, beacon
        // Days in a row.
        case keepingItLit, sevenNights, monthOfEvenings, neverLetItOut
        // Books finished.
        case firstLight, shelfByTheFire, wellRead
        // The shape of a sitting.
        case midnightOil, dawnChorus, longEvening

        public var id: String { rawValue }

        /// Which measure earns it, for grouping and for progress.
        public var family: Family {
            switch self {
            case .spark, .kindling, .hearth, .bonfire, .beacon: .hours
            case .keepingItLit, .sevenNights, .monthOfEvenings, .neverLetItOut: .streak
            case .firstLight, .shelfByTheFire, .wellRead: .books
            case .midnightOil, .dawnChorus, .longEvening: .habit
            }
        }

        /// What it takes: hours, days in a row, or books finished. `nil` for
        /// the habit ones, which are not a number you climb towards.
        public var threshold: Double? {
            switch self {
            case .spark: 1
            case .kindling: 10
            case .hearth: 50
            case .bonfire: 250
            case .beacon: 1_000
            case .keepingItLit: 3
            case .sevenNights: 7
            case .monthOfEvenings: 30
            case .neverLetItOut: 100
            case .firstLight: 1
            case .shelfByTheFire: 10
            case .wellRead: 50
            case .midnightOil, .dawnChorus, .longEvening: nil
            }
        }
    }

    public enum Family: String, Sendable, Hashable, CaseIterable {
        case hours, streak, books, habit
    }

    /// A sitting of three hours is one long evening.
    public static let longEveningSeconds: TimeInterval = 3 * 3600

    /// Everything earned so far.
    ///
    /// Pure: the whole feature is this arithmetic, and it is tested without a
    /// database, a server or a clock.
    public static func earned(
        stats: ListeningStats,
        sessions: [ListeningSession],
        calendar: Calendar = .current
    ) -> Set<Kind> {
        var earned: Set<Kind> = []

        for kind in Kind.allCases {
            guard let threshold = kind.threshold else { continue }
            let measure: Double = switch kind.family {
            case .hours: stats.totalHours
            case .streak: Double(stats.longestStreak)
            case .books: Double(stats.itemsFinished)
            case .habit: 0
            }
            if measure >= threshold { earned.insert(kind) }
        }

        for session in sessions {
            if session.secondsListened >= longEveningSeconds { earned.insert(.longEvening) }
            if isMidnightOil(session, calendar: calendar) { earned.insert(.midnightOil) }
            if isDawnChorus(session, calendar: calendar) { earned.insert(.dawnChorus) }
        }

        return earned
    }

    /// Still listening in the small hours — either still going after one, or
    /// having started after eleven.
    static func isMidnightOil(_ session: ListeningSession, calendar: Calendar) -> Bool {
        let ended = calendar.component(.hour, from: session.endedAt)
        let started = calendar.component(.hour, from: session.startedAt)
        return (0...3).contains(ended) || started >= 23
    }

    /// Up with the light: begun between four and seven.
    static func isDawnChorus(_ session: ListeningSession, calendar: Calendar) -> Bool {
        (4..<7).contains(calendar.component(.hour, from: session.startedAt))
    }

    /// How far along towards one that has not been earned, from 0 to 1.
    ///
    /// Habit achievements have no threshold, so they report nothing rather
    /// than a misleading zero.
    public static func progress(toward kind: Kind, stats: ListeningStats) -> Double? {
        guard let threshold = kind.threshold, threshold > 0 else { return nil }
        // A habit achievement has no threshold, so it never reaches here —
        // but the switch still has to account for the case, and a `return`
        // cannot escape a switch *expression*.
        guard kind.family != .habit else { return nil }
        let measure: Double = switch kind.family {
        case .hours: stats.totalHours
        case .streak: Double(stats.longestStreak)
        case .books: Double(stats.itemsFinished)
        case .habit: 0
        }
        return min(max(measure / threshold, 0), 1)
    }

    /// The next one to aim for in each family, which is the only part of a
    /// locked list worth showing.
    public static func next(after earned: Set<Kind>) -> [Kind] {
        Family.allCases.compactMap { family in
            Kind.allCases
                .filter { $0.family == family && $0.threshold != nil && !earned.contains($0) }
                .min { ($0.threshold ?? 0) < ($1.threshold ?? 0) }
        }
    }
}
