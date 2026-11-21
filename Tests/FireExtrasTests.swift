import Foundation
import ReadiumShared
import Testing
@testable import Features
@testable import Persistence
@testable import ReaderKit

private var utc: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}

private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
    utc.date(from: DateComponents(year: 2026, month: 3, day: day, hour: hour, minute: minute))!
}

@Suite("Evening reminder: when to send")
struct FireReminderPlanTests {
    private let eight = 20 * 60

    @Test("Not listened yet and the time is still ahead: tonight")
    func tonight() {
        let next = FireReminderPlan.nextFire(
            now: date(10, 15), minutesAfterMidnight: eight,
            status: .init(days: 5, listenedToday: false), calendar: utc
        )
        #expect(next == date(10, 20))
    }

    @Test("Already listened today: tomorrow, never tonight")
    func tomorrow() {
        let next = FireReminderPlan.nextFire(
            now: date(10, 15), minutesAfterMidnight: eight,
            status: .init(days: 5, listenedToday: true), calendar: utc
        )
        #expect(next == date(11, 20))
    }

    @Test("Not listened and the time has passed: nothing, the streak is ending anyway")
    func tooLate() {
        let next = FireReminderPlan.nextFire(
            now: date(10, 21), minutesAfterMidnight: eight,
            status: .init(days: 5, listenedToday: false), calendar: utc
        )
        #expect(next == nil)
    }

    @Test("No streak, no reminder")
    func noStreak() {
        for listened in [true, false] {
            #expect(FireReminderPlan.nextFire(
                now: date(10, 9), minutesAfterMidnight: eight,
                status: .init(days: 0, listenedToday: listened), calendar: utc
            ) == nil)
        }
    }

    @Test("The reminder time is clamped to the day")
    func clamped() {
        let next = FireReminderPlan.nextFire(
            now: date(10, 1), minutesAfterMidnight: 99_999,
            status: .init(days: 2, listenedToday: false), calendar: utc
        )
        #expect(next == date(10, 23, 59))
    }

    @Test("Listened today is read from the journal's days")
    func listenedToday() {
        let streak = ListeningStreak(calendar: utc)
        #expect(streak.listenedToday(from: [date(10, 8)], now: date(10, 22)))
        #expect(!streak.listenedToday(from: [date(9, 23, 59)], now: date(10, 0, 1)))
        #expect(!streak.listenedToday(from: [], now: date(10, 12)))
    }
}

private actor SpyScheduler: ReminderScheduling {
    var grants = true
    private(set) var scheduled: [(id: String, at: Date, body: String)] = []
    private(set) var cancelled = 0

    func setGrants(_ value: Bool) { grants = value }
    func requestPermission() async -> Bool { grants }
    func schedule(id: String, at date: Date, title: String, body: String) async {
        scheduled.append((id, date, body))
    }
    func cancel(id: String) async { cancelled += 1 }
}

@MainActor
@Suite("Evening reminder: keeping it current")
struct FireReminderControllerTests {
    private func make(
        now: Date = date(10, 15),
        spy: SpyScheduler = SpyScheduler()
    ) -> (FireReminderController, SpyScheduler) {
        let defaults = UserDefaults(suiteName: "FireReminderTests-\(UUID().uuidString)")!
        let controller = FireReminderController(
            scheduler: spy, defaults: defaults, calendar: utc, clock: { now }
        )
        return (controller, spy)
    }

    @Test("It starts off and sends nothing")
    func startsOff() async {
        let (controller, spy) = make()
        await controller.update(.init(days: 4, listenedToday: false))
        #expect(!controller.isEnabled)
        #expect(await spy.scheduled.isEmpty)
    }

    @Test("Turning it on schedules tonight's nudge once there is a streak status")
    func schedules() async {
        let (controller, spy) = make()
        await controller.update(.init(days: 4, listenedToday: false))
        await controller.setEnabled(true)
        let scheduled = await spy.scheduled
        #expect(controller.isEnabled)
        #expect(scheduled.last?.at == date(10, 20))
        #expect(scheduled.last?.id == FireReminderController.notificationID)
    }

    @Test("A refused permission leaves it off and says so")
    func denied() async {
        let (controller, spy) = make()
        await spy.setGrants(false)
        await controller.update(.init(days: 4, listenedToday: false))
        await controller.setEnabled(true)
        #expect(!controller.isEnabled)
        #expect(controller.isDenied)
        #expect(await spy.scheduled.isEmpty)
    }

    @Test("Listening today moves the nudge to tomorrow")
    func listening() async {
        let (controller, spy) = make()
        await controller.update(.init(days: 4, listenedToday: false))
        await controller.setEnabled(true)
        await controller.noteListened()
        #expect(await spy.scheduled.last?.at == date(11, 20))
    }

    @Test("Noting a listen again does no more work")
    func listeningTwice() async {
        let (controller, spy) = make()
        await controller.update(.init(days: 4, listenedToday: false))
        await controller.setEnabled(true)
        await controller.noteListened()
        let count = await spy.scheduled.count
        await controller.noteListened()
        #expect(await spy.scheduled.count == count)
    }

    @Test("The first listen ever gives a streak of one, so tomorrow's nudge exists")
    func firstListen() async {
        let (controller, spy) = make()
        await controller.update(.init(days: 0, listenedToday: false))
        await controller.setEnabled(true)
        #expect(await spy.scheduled.isEmpty)
        await controller.noteListened()
        #expect(await spy.scheduled.last?.at == date(11, 20))
    }

    @Test("Changing the time reschedules, and switching off cancels")
    func timeAndOff() async {
        let (controller, spy) = make()
        await controller.update(.init(days: 4, listenedToday: false))
        await controller.setEnabled(true)
        await controller.setTime(minutes: 18 * 60 + 30)
        #expect(await spy.scheduled.last?.at == date(10, 18, 30))
        let before = await spy.cancelled
        await controller.setEnabled(false)
        #expect(await spy.cancelled == before + 1)
    }
}

@Suite("Winding down")
struct WindDownRulesTests {
    @Test("Dimming never brightens")
    func dimming() {
        #expect(WindDownRules.dimmed(from: 0.9) == WindDownRules.dimmedBrightness)
        #expect(WindDownRules.dimmed(from: 0.05) == 0.05)
    }

    @Test("The saved brightness comes back only if the dimmed level is still there")
    func restoring() {
        let applied = WindDownRules.dimmedBrightness
        #expect(WindDownRules.restoredBrightness(saved: 0.8, applied: applied, current: applied) == 0.8)
        #expect(WindDownRules.restoredBrightness(saved: 0.8, applied: applied, current: applied + 0.03) == 0.8)
        // The listener moved the slider, or the system already put it back.
        #expect(WindDownRules.restoredBrightness(saved: 0.8, applied: applied, current: 0.6) == nil)
        #expect(WindDownRules.restoredBrightness(saved: 0.8, applied: applied, current: 0.8) == nil)
    }
}

@Suite("Sharing the fire and highlighting in EPUBs")
struct FireSharingTests {
    @MainActor
    @Test("The streak card renders to an image")
    func cardRenders() {
        #expect(StreakShareCard.image(days: 12) != nil)
    }

    @Test("A Live Activity saved before the sleep fire existed still decodes")
    func oldActivityDecodes() throws {
        let old = """
        {"position":10,"duration":100,"isPlaying":true,"updatedAt":0}
        """
        let state = try JSONDecoder().decode(
            PlaybackActivityAttributes.ContentState.self, from: Data(old.utf8)
        )
        #expect(state.sleepFractionLeft == nil)
        let new = PlaybackActivityAttributes.ContentState(
            position: 1, duration: 2, isPlaying: false, sleepFractionLeft: 0.5
        )
        let round = try JSONDecoder().decode(
            PlaybackActivityAttributes.ContentState.self, from: JSONEncoder().encode(new)
        )
        #expect(round.sleepFractionLeft == 0.5)
    }

    @Test("A selection yields its words, trimmed, or nothing when blank")
    func passage() throws {
        let href = try #require(AnyURL(string: "chapter1.xhtml"))
        func locator(_ highlight: String?) -> Locator {
            Locator(href: href, mediaType: .xhtml, text: .init(highlight: highlight))
        }
        #expect(EPUBHostViewController.passage(from: locator("  the fire  \n")) == "the fire")
        #expect(EPUBHostViewController.passage(from: locator("   ")) == nil)
        #expect(EPUBHostViewController.passage(from: locator(nil)) == nil)
    }
}
