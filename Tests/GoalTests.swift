import Foundation
import Testing
@testable import Persistence
@testable import SyncEngine

private var calendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}

private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12) -> Date {
    calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
}

private func day(_ y: Int, _ m: Int, _ d: Int, minutes: Double) -> ListeningStats.Day {
    .init(date: calendar.startOfDay(for: date(y, m, d)), seconds: minutes * 60)
}

private let thirty = ListeningGoal(isDailyEnabled: true, dailyMinutes: 30, isYearlyEnabled: false, yearlyBooks: 12)

@Suite("Listening goal settings")
struct ListeningGoalSettingsTests {
    @Test("Out-of-range values are clamped, not trusted")
    func clamps() {
        let goal = ListeningGoal(isDailyEnabled: true, dailyMinutes: 0, isYearlyEnabled: true, yearlyBooks: 9999)
        #expect(goal.dailyMinutes == ListeningGoal.dailyMinuteRange.lowerBound)
        #expect(goal.yearlyBooks == ListeningGoal.yearlyBookRange.upperBound)
    }

    @Test("Off by default")
    func offByDefault() {
        #expect(!ListeningGoal.default.isAnyEnabled)
    }

    @Test("A half-written preference keeps what it has and defaults the rest")
    func tolerantDecoding() throws {
        let decoded = try JSONDecoder().decode(
            ListeningGoal.self, from: Data(#"{"isDailyEnabled":true,"dailyMinutes":45}"#.utf8)
        )
        #expect(decoded.isDailyEnabled)
        #expect(decoded.dailyMinutes == 45)
        #expect(decoded.yearlyBooks == ListeningGoal.default.yearlyBooks)
    }

    @Test("It round-trips")
    func roundTrips() throws {
        let goal = ListeningGoal(isDailyEnabled: true, dailyMinutes: 60, isYearlyEnabled: true, yearlyBooks: 24)
        let decoded = try JSONDecoder().decode(ListeningGoal.self, from: JSONEncoder().encode(goal))
        #expect(decoded == goal)
    }
}

@Suite("Daily goal")
struct DailyGoalTests {
    private func progress(_ days: [ListeningStats.Day], now: Date = date(2026, 10, 30)) -> GoalProgress {
        GoalCalculator.progress(goal: thirty, days: days, finishedThisYear: 0, now: now, calendar: calendar)
    }

    @Test("Part way through the day")
    func partWay() {
        let p = progress([day(2026, 10, 30, minutes: 12)])
        #expect(p.todaySeconds == 12 * 60)
        #expect(p.dailyFraction == 0.4)
        #expect(!p.isDailyGoalMet)
        #expect(p.secondsLeftToday == 18 * 60)
    }

    @Test("Meeting the goal exactly counts")
    func exact() {
        #expect(progress([day(2026, 10, 30, minutes: 30)]).isDailyGoalMet)
    }

    @Test("Going over fills the ring and no further")
    func overshoot() {
        let p = progress([day(2026, 10, 30, minutes: 200)])
        #expect(p.dailyFraction == 1)
        #expect(p.secondsLeftToday == 0)
    }

    @Test("No listening today is zero, not a crash")
    func nothingToday() {
        let p = progress([])
        #expect(p.todaySeconds == 0)
        #expect(p.dailyFraction == 0)
        #expect(p.dailyGoalStreak == 0)
    }

    @Test("Consecutive days that met the goal make a streak, today included once met")
    func streakIncludesToday() {
        let p = progress([
            day(2026, 10, 28, minutes: 40), day(2026, 10, 29, minutes: 31), day(2026, 10, 30, minutes: 30),
        ])
        #expect(p.dailyGoalStreak == 3)
    }

    @Test("Today not being finished yet does not break yesterday's streak")
    func todayGracePeriod() {
        let p = progress([
            day(2026, 10, 28, minutes: 40), day(2026, 10, 29, minutes: 31), day(2026, 10, 30, minutes: 5),
        ])
        #expect(p.dailyGoalStreak == 2)
    }

    @Test("A day just short of the goal ends the streak")
    func nearMissBreaks() {
        let p = progress([
            day(2026, 10, 27, minutes: 60), day(2026, 10, 28, minutes: 29.9), day(2026, 10, 29, minutes: 45),
            day(2026, 10, 30, minutes: 45),
        ])
        #expect(p.dailyGoalStreak == 2)
    }

    @Test("A skipped day ends it")
    func gap() {
        let p = progress([day(2026, 10, 27, minutes: 60), day(2026, 10, 29, minutes: 60)])
        #expect(p.dailyGoalStreak == 1)
    }

    @Test("A streak runs across a month and year boundary")
    func acrossYearBoundary() {
        let p = GoalCalculator.progress(
            goal: thirty,
            days: [day(2025, 12, 30, minutes: 40), day(2025, 12, 31, minutes: 40), day(2026, 1, 1, minutes: 40)],
            finishedThisYear: 0, now: date(2026, 1, 1), calendar: calendar
        )
        #expect(p.dailyGoalStreak == 3)
    }

    @Test("Several entries on one day add up")
    func sameDayTotals() {
        let day1 = ListeningStats.Day(date: date(2026, 10, 30, 8), seconds: 10 * 60)
        let day2 = ListeningStats.Day(date: date(2026, 10, 30, 20), seconds: 25 * 60)
        #expect(progress([day1, day2]).isDailyGoalMet)
    }

    @Test("With the daily goal off, there is no target and no streak")
    func dailyOff() {
        var goal = thirty
        goal.isDailyEnabled = false
        let p = GoalCalculator.progress(
            goal: goal, days: [day(2026, 10, 30, minutes: 99)], finishedThisYear: 0,
            now: date(2026, 10, 30), calendar: calendar
        )
        #expect(p.dailyTargetSeconds == nil)
        #expect(p.dailyGoalStreak == 0)
        #expect(!p.isDailyGoalMet)
    }
}

@Suite("Yearly goal")
struct YearlyGoalTests {
    private let twelve = ListeningGoal(isDailyEnabled: false, dailyMinutes: 30, isYearlyEnabled: true, yearlyBooks: 12)

    private func pace(finished: Int, on now: Date) -> Int? {
        GoalCalculator.progress(
            goal: twelve, days: [], finishedThisYear: finished, now: now, calendar: calendar
        ).booksAheadOfPace
    }

    @Test("Halfway through the year, six books is on pace")
    func midYear() {
        // 2026 has 365 days; 2 July is day 183, so 12 * 183/365 ≈ 6.02.
        #expect(pace(finished: 6, on: date(2026, 7, 2)) == 0)
    }

    @Test("Ahead and behind are signed")
    func signed() {
        #expect(pace(finished: 9, on: date(2026, 7, 2)) == 3)
        #expect(pace(finished: 2, on: date(2026, 7, 2)) == -4)
    }

    @Test("On New Year's Day nobody is behind a goal they have barely begun")
    func newYear() {
        #expect(pace(finished: 0, on: date(2026, 1, 1)) == 0)
    }

    @Test("A leap year has 366 days to spread the goal over")
    func leapYear() {
        // 2028: 31 Dec is day 366 of 366, so the full target is due.
        #expect(pace(finished: 12, on: date(2028, 12, 31)) == 0)
    }

    @Test("Meeting the goal is recognised, and the fraction caps at one")
    func met() {
        let p = GoalCalculator.progress(
            goal: twelve, days: [], finishedThisYear: 15, now: date(2026, 3, 1), calendar: calendar
        )
        #expect(p.isYearlyGoalMet)
        #expect(p.yearlyFraction == 1)
    }

    @Test("Off means no target and no pace")
    func off() {
        let p = GoalCalculator.progress(
            goal: .default, days: [], finishedThisYear: 5, now: date(2026, 3, 1), calendar: calendar
        )
        #expect(p.yearlyTarget == nil && p.booksAheadOfPace == nil)
        #expect(!p.isYearlyGoalMet)
    }
}

@Suite("Goal snapshot for widgets")
struct GoalSnapshotTests {
    private func snapshot(day d: Date, today: Double = 20, streak: Int = 5) -> GoalSnapshot {
        GoalSnapshot(
            day: calendar.startOfDay(for: d), todaySeconds: today * 60, dailyTargetSeconds: 30 * 60,
            dailyGoalStreak: streak, booksFinished: 4, yearlyTarget: 12, year: 2026
        )
    }

    @Test("The same day is shown as it was written")
    func sameDay() {
        let projected = snapshot(day: date(2026, 10, 30)).projected(to: date(2026, 10, 30, 20), calendar: calendar)
        #expect(projected.todaySeconds == 20 * 60)
        #expect(projected.dailyFraction == 20.0 / 30.0)
    }

    @Test("A widget drawn the next morning starts the ring at zero")
    func nextDay() {
        let projected = snapshot(day: date(2026, 10, 30)).projected(to: date(2026, 10, 31, 7), calendar: calendar)
        #expect(projected.todaySeconds == 0)
        // Yesterday's streak survives until today has had its chance.
        #expect(projected.dailyGoalStreak == 5)
    }

    @Test("Two missed days end the streak")
    func twoDaysLater() {
        let projected = snapshot(day: date(2026, 10, 30)).projected(to: date(2026, 11, 1, 7), calendar: calendar)
        #expect(projected.dailyGoalStreak == 0)
    }

    @Test("A new year restarts the book count")
    func newYear() {
        let projected = snapshot(day: date(2026, 12, 31)).projected(to: date(2027, 1, 1), calendar: calendar)
        #expect(projected.booksFinished == 0)
        #expect(projected.year == 2027)
    }

    @Test("A goal that is off reads as off")
    func goalsOff() {
        let p = GoalCalculator.progress(
            goal: .default, days: [], finishedThisYear: 0, now: date(2026, 5, 5), calendar: calendar
        )
        let snap = GoalCalculator.snapshot(from: p, year: 2026, now: date(2026, 5, 5), calendar: calendar)
        #expect(!snap.hasDailyGoal && !snap.hasYearlyGoal)
        #expect(snap.dailyFraction == 0)
    }

    @Test("It survives a JSON round trip, which is how the widget receives it")
    func roundTrip() throws {
        let original = snapshot(day: date(2026, 10, 30))
        let decoded = try JSONDecoder().decode(GoalSnapshot.self, from: JSONEncoder().encode(original))
        #expect(decoded == original)
    }
}
