import Foundation
import Persistence

/// What the listener has set out to do.
///
/// Two independent goals, either of which can be off: minutes a day, and
/// books finished in the calendar year. Both are optional on purpose — a
/// goal nobody asked for turns a pastime into a chore.
public struct ListeningGoal: Sendable, Hashable, Codable {
    public var isDailyEnabled: Bool
    public var dailyMinutes: Int
    public var isYearlyEnabled: Bool
    public var yearlyBooks: Int

    public static let dailyMinuteChoices = [10, 15, 20, 30, 45, 60, 90, 120]
    public static let dailyMinuteRange = 5...600
    public static let yearlyBookRange = 1...365

    public static let `default` = ListeningGoal(
        isDailyEnabled: false, dailyMinutes: 30, isYearlyEnabled: false, yearlyBooks: 12
    )

    public init(isDailyEnabled: Bool, dailyMinutes: Int, isYearlyEnabled: Bool, yearlyBooks: Int) {
        self.isDailyEnabled = isDailyEnabled
        self.dailyMinutes = min(max(dailyMinutes, Self.dailyMinuteRange.lowerBound), Self.dailyMinuteRange.upperBound)
        self.isYearlyEnabled = isYearlyEnabled
        self.yearlyBooks = min(max(yearlyBooks, Self.yearlyBookRange.lowerBound), Self.yearlyBookRange.upperBound)
    }

    /// Tolerant: a setting saved by another build, or half-written, keeps what
    /// it has and defaults the rest instead of resetting the lot.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let base = Self.default
        self.init(
            isDailyEnabled: try container.decodeIfPresent(Bool.self, forKey: .isDailyEnabled) ?? base.isDailyEnabled,
            dailyMinutes: try container.decodeIfPresent(Int.self, forKey: .dailyMinutes) ?? base.dailyMinutes,
            isYearlyEnabled: try container.decodeIfPresent(Bool.self, forKey: .isYearlyEnabled) ?? base.isYearlyEnabled,
            yearlyBooks: try container.decodeIfPresent(Int.self, forKey: .yearlyBooks) ?? base.yearlyBooks
        )
    }

    public var isAnyEnabled: Bool { isDailyEnabled || isYearlyEnabled }
    public var dailyTargetSeconds: TimeInterval { TimeInterval(dailyMinutes) * 60 }
}

/// Where the listener stands against their goals right now.
public struct GoalProgress: Sendable, Hashable {
    public let todaySeconds: TimeInterval
    /// `nil` when the daily goal is off.
    public let dailyTargetSeconds: TimeInterval?
    /// Consecutive days the daily goal was met, counting today once it is.
    public let dailyGoalStreak: Int

    public let booksFinishedThisYear: Int
    /// `nil` when the yearly goal is off.
    public let yearlyTarget: Int?
    /// Books ahead (positive) or behind (negative) an even pace through the
    /// year, rounded to a whole book. `nil` when the yearly goal is off.
    public let booksAheadOfPace: Int?

    public var dailyFraction: Double {
        guard let target = dailyTargetSeconds, target > 0 else { return 0 }
        return min(max(todaySeconds / target, 0), 1)
    }

    public var isDailyGoalMet: Bool {
        guard let target = dailyTargetSeconds, target > 0 else { return false }
        return todaySeconds >= target
    }

    public var secondsLeftToday: TimeInterval {
        guard let target = dailyTargetSeconds else { return 0 }
        return max(0, target - todaySeconds)
    }

    public var yearlyFraction: Double {
        guard let target = yearlyTarget, target > 0 else { return 0 }
        return min(max(Double(booksFinishedThisYear) / Double(target), 0), 1)
    }

    public var isYearlyGoalMet: Bool {
        guard let target = yearlyTarget else { return false }
        return booksFinishedThisYear >= target
    }
}

/// The arithmetic behind the goals. Pure: "does 29 minutes yesterday break the
/// streak?" and "am I ahead on a leap year?" are questions about calendars,
/// and belong in tests rather than in a week of waiting.
public enum GoalCalculator {
    public static func progress(
        goal: ListeningGoal,
        days: [ListeningStats.Day],
        finishedThisYear: Int,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> GoalProgress {
        let today = calendar.startOfDay(for: now)
        let secondsByDay = Dictionary(
            days.map { (calendar.startOfDay(for: $0.date), $0.seconds) },
            uniquingKeysWith: +
        )
        let todaySeconds = secondsByDay[today] ?? 0

        return GoalProgress(
            todaySeconds: todaySeconds,
            dailyTargetSeconds: goal.isDailyEnabled ? goal.dailyTargetSeconds : nil,
            dailyGoalStreak: goal.isDailyEnabled
                ? goalStreak(target: goal.dailyTargetSeconds, secondsByDay: secondsByDay, today: today, calendar: calendar)
                : 0,
            booksFinishedThisYear: finishedThisYear,
            yearlyTarget: goal.isYearlyEnabled ? goal.yearlyBooks : nil,
            booksAheadOfPace: goal.isYearlyEnabled
                ? paceDelta(finished: finishedThisYear, target: goal.yearlyBooks, now: now, calendar: calendar)
                : nil
        )
    }

    /// Days in a row on which the target was met.
    ///
    /// Today does not break the streak by being unfinished — it is still
    /// today — so counting starts from yesterday until today has met the
    /// target. Otherwise everyone would lose their streak every morning.
    static func goalStreak(
        target: TimeInterval,
        secondsByDay: [Date: TimeInterval],
        today: Date,
        calendar: Calendar
    ) -> Int {
        guard target > 0 else { return 0 }
        var cursor = today
        if (secondsByDay[today] ?? 0) < target {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: today) else { return 0 }
            cursor = yesterday
        }
        var streak = 0
        while (secondsByDay[cursor] ?? 0) >= target {
            streak += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = previous
        }
        return streak
    }

    /// Finished minus where an even pace would have you by now.
    static func paceDelta(finished: Int, target: Int, now: Date, calendar: Calendar) -> Int {
        guard let yearInterval = calendar.dateInterval(of: .year, for: now),
              let daysInYear = calendar.range(of: .day, in: .year, for: now)?.count,
              daysInYear > 0
        else { return finished - target }
        let startOfToday = calendar.startOfDay(for: now)
        let elapsedDays = calendar.dateComponents([.day], from: yearInterval.start, to: startOfToday).day ?? 0
        // Counting today as underway, so on 1 January the expectation is a
        // 365th of the target rather than zero.
        let fraction = Double(elapsedDays + 1) / Double(daysInYear)
        return Int((Double(finished) - Double(target) * fraction).rounded())
    }

    /// What the widget needs, with no database behind it.
    public static func snapshot(
        from progress: GoalProgress,
        year: Int,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> GoalSnapshot {
        GoalSnapshot(
            day: calendar.startOfDay(for: now),
            todaySeconds: progress.todaySeconds,
            dailyTargetSeconds: progress.dailyTargetSeconds ?? 0,
            dailyGoalStreak: progress.dailyGoalStreak,
            booksFinished: progress.booksFinishedThisYear,
            yearlyTarget: progress.yearlyTarget ?? 0,
            year: year
        )
    }
}
