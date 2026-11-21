import Foundation
import Observation
import Persistence
import UserNotifications

/// What the reminder needs from the system, so a test can stand in for it.
protocol ReminderScheduling: Sendable {
    /// Asks for permission to show notifications; whether it was granted.
    func requestPermission() async -> Bool
    func schedule(id: String, at date: Date, title: String, body: String) async
    func cancel(id: String) async
}

struct SystemReminderScheduler: ReminderScheduling {
    func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])) ?? false
    }

    func schedule(id: String, at date: Date, title: String, body: String) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        // One date, not a repeat: the answer to "should this still go out"
        // changes every day, so it is asked again every day.
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let request = UNNotificationRequest(
            identifier: id,
            content: content,
            trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
        )
        // Adding a request with an id that exists replaces it.
        try? await UNUserNotificationCenter.current().add(request)
    }

    func cancel(id: String) async {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id])
    }
}

/// An evening nudge to keep the fire lit, off until the listener turns it on.
///
/// It sends at most one notification a day, and none at all if they have
/// already listened, have no streak to lose, or have switched it off. The
/// decision is `FireReminderPlan`'s; this keeps it current.
@MainActor
@Observable
public final class FireReminderController {
    public private(set) var isEnabled: Bool
    /// The listener asked for reminders but the system will not show them.
    public private(set) var isDenied = false
    /// Minutes after midnight.
    public private(set) var minutes: Int

    @ObservationIgnored private let scheduler: any ReminderScheduling
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let clock: @Sendable () -> Date
    @ObservationIgnored private var status: StreakStatus?
    @ObservationIgnored private var statusDay: Date?

    nonisolated static let notificationID = "firelight.fire.reminder"
    nonisolated static let enabledKey = "firelight.fire.reminder.enabled"
    nonisolated static let minutesKey = "firelight.fire.reminder.minutes"
    nonisolated static let defaultMinutes = 20 * 60

    public convenience init() {
        self.init(scheduler: SystemReminderScheduler(), defaults: .standard, calendar: .current, clock: { .now })
    }

    init(
        scheduler: any ReminderScheduling,
        defaults: UserDefaults,
        calendar: Calendar,
        clock: @escaping @Sendable () -> Date
    ) {
        self.scheduler = scheduler
        self.defaults = defaults
        self.calendar = calendar
        self.clock = clock
        self.isEnabled = defaults.bool(forKey: Self.enabledKey)
        self.minutes = defaults.object(forKey: Self.minutesKey) as? Int ?? Self.defaultMinutes
    }

    /// Turning it on is when the system is asked for permission, so the
    /// question comes with the reason for it in front of the listener.
    public func setEnabled(_ on: Bool) async {
        if on {
            let granted = await scheduler.requestPermission()
            isDenied = !granted
            isEnabled = granted
        } else {
            isDenied = false
            isEnabled = false
        }
        defaults.set(isEnabled, forKey: Self.enabledKey)
        await reschedule()
    }

    public func setTime(minutes newValue: Int) async {
        minutes = min(max(newValue, 0), 24 * 60 - 1)
        defaults.set(minutes, forKey: Self.minutesKey)
        await reschedule()
    }

    /// The streak as the journal last read it. Called on opening the app.
    public func update(_ newStatus: StreakStatus) async {
        status = newStatus
        statusDay = calendar.startOfDay(for: clock())
        await reschedule()
    }

    /// Something was just listened to or read. Cheap to call on every write:
    /// it only does work the first time on any given day.
    public func noteListened() async {
        guard isEnabled, let known = status else { return }
        let today = calendar.startOfDay(for: clock())
        // A status from yesterday says nothing about today.
        let current = statusDay == today ? known : StreakStatus(days: known.days, listenedToday: false)
        guard !current.listenedToday else { return }
        // Listening today makes the streak at least one, even for someone
        // whose first day this is.
        await update(StreakStatus(days: max(current.days, 1), listenedToday: true))
    }

    private func reschedule() async {
        guard isEnabled, let status,
              let date = FireReminderPlan.nextFire(
                now: clock(), minutesAfterMidnight: minutes, status: status, calendar: calendar
              )
        else {
            await scheduler.cancel(id: Self.notificationID)
            return
        }
        await scheduler.schedule(
            id: Self.notificationID,
            at: date,
            title: L("Your fire needs feeding"),
            body: L("Listen or read tonight to keep your \(status.days)-day fire lit.")
        )
    }
}
