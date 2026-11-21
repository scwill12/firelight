import DesignSystem
import SwiftUI
import SyncEngine

/// Setting goals, and seeing how they are going.
struct GoalsView: View {
    @Environment(AppEnvironment.self) private var environment

    private var goals: GoalsController { environment.goals }

    var body: some View {
        @Bindable var goals = environment.goals

        List {
            Section {
                Toggle(L("Daily listening goal"), isOn: $goals.goal.isDailyEnabled)
                if goals.goal.isDailyEnabled {
                    Picker(L("Minutes a day"), selection: Binding(
                        get: { nearestMinuteChoice(goals.goal.dailyMinutes) },
                        set: { goals.goal.dailyMinutes = $0 }
                    )) {
                        ForEach(ListeningGoal.dailyMinuteChoices, id: \.self) { minutes in
                            Text(L("\(minutes) minutes")).tag(minutes)
                        }
                    }
                    if let progress = goals.progress {
                        dailyProgress(progress)
                    }
                }
            } header: {
                Text(L("Every day"))
            } footer: {
                Text(L("Counts the book you actually listened to, not time spent paused. Missing a day ends the streak, so set one you can keep."))
            }

            Section {
                Toggle(L("Yearly reading goal"), isOn: $goals.goal.isYearlyEnabled)
                if goals.goal.isYearlyEnabled {
                    Stepper(
                        value: $goals.goal.yearlyBooks,
                        in: ListeningGoal.yearlyBookRange
                    ) {
                        Text(L("\(goals.goal.yearlyBooks) books this year"))
                    }
                    if let progress = goals.progress {
                        yearlyProgress(progress)
                    }
                }
            } header: {
                Text(L("This year"))
            } footer: {
                Text(L("A book counts when you finish it. Firelight keeps the count from your own listening history."))
            }

            reminderSection
        }
        .firelightPage()
        .navigationTitle(Text(L("Goals")))
        .navigationBarTitleDisplayMode(.inline)
        .task { await goals.refresh(force: true) }
    }

    private var reminderSection: some View {
        let reminder = environment.fireReminder
        return Section {
            Toggle(L("Evening reminder"), isOn: Binding(
                get: { reminder.isEnabled },
                set: { on in Task { await reminder.setEnabled(on) } }
            ))
            if reminder.isEnabled {
                DatePicker(
                    L("Remind me at"),
                    selection: Binding(
                        get: { Self.date(fromMinutes: reminder.minutes) },
                        set: { date in Task { await reminder.setTime(minutes: Self.minutes(from: date)) } }
                    ),
                    displayedComponents: .hourAndMinute
                )
            }
        } header: {
            Text(L("Keep the fire lit"))
        } footer: {
            Text(reminder.isDenied
                 ? L("Notifications are off for Firelight. Turn them on in the Settings app to get a reminder.")
                 : L("One nudge in the evening, and only if you haven't listened or read yet and have a streak to keep. Nothing else is ever sent."))
        }
    }

    nonisolated static func date(fromMinutes minutes: Int, calendar: Calendar = .current) -> Date {
        calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: .now) ?? .now
    }

    nonisolated static func minutes(from date: Date, calendar: Calendar = .current) -> Int {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    private func nearestMinuteChoice(_ minutes: Int) -> Int {
        ListeningGoal.dailyMinuteChoices.min { abs($0 - minutes) < abs($1 - minutes) } ?? 30
    }

    @ViewBuilder
    private func dailyProgress(_ progress: GoalProgress) -> some View {
        HStack(spacing: Spacing.l) {
            FireView(stage: FireStage(fractionFed: progress.dailyFraction), size: Spacing.xxl)
            Text(progress.isDailyGoalMet ? L("Today's fire is fed.") : L("Feed today's fire."))
                .font(Typography.sectionTitle)
        }
        .accessibilityElement(children: .combine)
        ProgressView(value: progress.dailyFraction)
            .tint(Palette.accent)
            .accessibilityLabel(Text(L("Today's progress")))
        LabeledContent {
            Text(verbatim: progress.isDailyGoalMet
                 ? L("Done for today")
                 : L("\(Format.duration(progress.secondsLeftToday)) to go"))
                .foregroundStyle(progress.isDailyGoalMet ? Palette.accent : Palette.secondaryText)
        } label: {
            Text(L("Today"))
        }
        if progress.dailyGoalStreak > 0 {
            LabeledContent {
                Text(L("\(progress.dailyGoalStreak) days"))
                    .foregroundStyle(Palette.secondaryText)
            } label: {
                Text(L("Goal streak"))
            }
        }
    }

    @ViewBuilder
    private func yearlyProgress(_ progress: GoalProgress) -> some View {
        ProgressView(value: progress.yearlyFraction)
            .tint(Palette.accent)
            .accessibilityLabel(Text(L("This year's progress")))
        LabeledContent {
            Text(L("\(progress.booksFinishedThisYear) finished"))
                .foregroundStyle(Palette.secondaryText)
        } label: {
            Text(L("So far"))
        }
        if let delta = progress.booksAheadOfPace {
            LabeledContent {
                Text(verbatim: paceText(delta, met: progress.isYearlyGoalMet))
                    .foregroundStyle(delta >= 0 ? Palette.accent : Palette.secondaryText)
            } label: {
                Text(L("Pace"))
            }
        }
    }

    private func paceText(_ delta: Int, met: Bool) -> String {
        if met { return L("Goal reached") }
        if delta == 0 { return L("On pace") }
        return delta > 0 ? L("\(delta) ahead") : L("\(-delta) behind")
    }
}
