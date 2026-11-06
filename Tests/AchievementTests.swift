import Foundation
import Testing
@testable import SyncEngine

@Suite("Achievements")
struct AchievementTests {
    private func stats(hours: Double = 0, streak: Int = 0, finished: Int = 0) -> ListeningStats {
        ListeningStats(
            days: [],
            totalSeconds: hours * 3600,
            currentStreak: streak,
            longestStreak: streak,
            itemsFinished: finished
        )
    }

    private func session(
        startHour: Int,
        endHour: Int,
        seconds: TimeInterval = 600
    ) -> ListeningSession {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let day = DateComponents(year: 2026, month: 6, day: 15)
        let base = calendar.date(from: day)!
        return ListeningSession(
            id: UUID().uuidString,
            startedAt: calendar.date(byAdding: .hour, value: startHour, to: base)!,
            endedAt: calendar.date(byAdding: .hour, value: endHour, to: base)!,
            startPosition: 0,
            endPosition: seconds,
            secondsListened: seconds,
            deviceLabels: [],
            finishedHere: false
        )
    }

    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    @Test("An hour earns the first spark, and nothing above it")
    func firstHour() {
        let earned = Achievement.earned(stats: stats(hours: 1), sessions: [], calendar: utc)
        #expect(earned.contains(.spark))
        #expect(!earned.contains(.kindling))
    }

    @Test("Thresholds are cumulative, not exclusive")
    func cumulative() {
        let earned = Achievement.earned(stats: stats(hours: 60), sessions: [], calendar: utc)
        #expect(earned.contains(.spark))
        #expect(earned.contains(.kindling))
        #expect(earned.contains(.hearth))
        #expect(!earned.contains(.bonfire))
    }

    @Test("Streaks and finished books are counted separately from hours")
    func separateFamilies() {
        let earned = Achievement.earned(
            stats: stats(hours: 0, streak: 7, finished: 1),
            sessions: [],
            calendar: utc
        )
        #expect(earned.contains(.sevenNights))
        #expect(earned.contains(.firstLight))
        #expect(!earned.contains(.spark))
    }

    @Test("A sitting past one in the morning is the midnight oil")
    func midnightOil() {
        let earned = Achievement.earned(stats: stats(), sessions: [session(startHour: 23, endHour: 25)], calendar: utc)
        #expect(earned.contains(.midnightOil))
    }

    @Test("An evening that ends before eleven is not")
    func notMidnightOil() {
        let earned = Achievement.earned(stats: stats(), sessions: [session(startHour: 19, endHour: 21)], calendar: utc)
        #expect(!earned.contains(.midnightOil))
    }

    @Test("A start before six is the dawn chorus")
    func dawnChorus() {
        let earned = Achievement.earned(stats: stats(), sessions: [session(startHour: 5, endHour: 6)], calendar: utc)
        #expect(earned.contains(.dawnChorus))
        #expect(!earned.contains(.midnightOil))
    }

    @Test("Three hours in one sitting is one long evening")
    func longEvening() {
        let short = Achievement.earned(
            stats: stats(),
            sessions: [session(startHour: 19, endHour: 21, seconds: 3600)],
            calendar: utc
        )
        #expect(!short.contains(.longEvening))

        let long = Achievement.earned(
            stats: stats(),
            sessions: [session(startHour: 19, endHour: 22, seconds: 3 * 3600)],
            calendar: utc
        )
        #expect(long.contains(.longEvening))
    }

    @Test("Progress runs from nothing to full and stops there")
    func progressClamps() throws {
        #expect(Achievement.progress(toward: .kindling, stats: stats(hours: 0)) == 0)
        let half = try #require(Achievement.progress(toward: .kindling, stats: stats(hours: 5)))
        #expect(abs(half - 0.5) < 0.0001)
        #expect(Achievement.progress(toward: .kindling, stats: stats(hours: 99)) == 1)
    }

    @Test("A habit achievement has no progress bar to offer")
    func habitsHaveNoProgress() {
        #expect(Achievement.progress(toward: .midnightOil, stats: stats(hours: 500)) == nil)
        #expect(Achievement.Kind.midnightOil.threshold == nil)
    }

    @Test("The next target is the nearest unearned one in each family")
    func nextTargets() {
        let earned = Achievement.earned(stats: stats(hours: 12, streak: 4, finished: 2), sessions: [], calendar: utc)
        let next = Achievement.next(after: earned)
        #expect(next.contains(.hearth))
        #expect(next.contains(.sevenNights))
        #expect(next.contains(.shelfByTheFire))
        // Habit achievements are not a ladder, so they are never "next".
        #expect(!next.contains(.midnightOil))
    }

    @Test("Everything earned at the top, nothing left to aim for")
    func allEarned() {
        let earned = Achievement.earned(
            stats: stats(hours: 5_000, streak: 500, finished: 500),
            sessions: [],
            calendar: utc
        )
        #expect(Achievement.next(after: earned).isEmpty)
    }
}
