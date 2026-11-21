import Foundation

/// Where the listener's streak stands today.
public struct StreakStatus: Sendable, Equatable {
    /// Days in a row, as `ListeningStreak.currentStreak` counts them.
    public let days: Int
    /// Whether anything has been listened to or read since midnight.
    public let listenedToday: Bool

    public init(days: Int, listenedToday: Bool) {
        self.days = days
        self.listenedToday = listenedToday
    }
}

/// When, if ever, to nudge someone to keep their fire lit.
///
/// A local notification cannot decide at delivery time whether it is still
/// wanted, so the decision is made when it is scheduled and made again each
/// time the answer could change: on opening the app, and after listening. Pure,
/// because "is 8pm still ahead of us, in this time zone, across a clock change"
/// is a question about calendars and not worth finding out on a device.
public enum FireReminderPlan {
    /// The next moment to remind, or nil when no reminder is wanted.
    ///
    /// - A streak of nothing gets none: nagging someone whose fire is already
    ///   out would be asking them to feel bad.
    /// - Someone who has already listened today is next reminded tomorrow.
    /// - Someone who has not, and whose time has passed, gets none: the
    ///   reminder would arrive after the streak had already ended.
    public static func nextFire(
        now: Date,
        minutesAfterMidnight: Int,
        status: StreakStatus,
        calendar: Calendar = .current
    ) -> Date? {
        guard status.days > 0 else { return nil }
        let clamped = min(max(minutesAfterMidnight, 0), 24 * 60 - 1)
        let hour = clamped / 60
        let minute = clamped % 60

        func at(_ day: Date) -> Date? {
            calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)
        }

        let today = calendar.startOfDay(for: now)
        if !status.listenedToday {
            guard let tonight = at(today), tonight > now else { return nil }
            return tonight
        }
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) else { return nil }
        return at(tomorrow)
    }
}
