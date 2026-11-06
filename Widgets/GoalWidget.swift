import DesignSystem
import Persistence
import SwiftUI
import WidgetKit

/// Today's listening goal as a ring.
struct GoalWidget: Widget {
    let kind = "ListeningGoal"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: GoalProvider()) { entry in
            GoalView(snapshot: entry.snapshot)
                .containerBackground(Palette.background, for: .widget)
        }
        .configurationDisplayName("Listening goal")
        .description("How close you are to today's listening goal.")
        .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryInline])
    }
}

struct GoalEntry: TimelineEntry {
    let date: Date
    /// `nil` when no goal is set, which the view says in words.
    let snapshot: GoalSnapshot?
}

struct GoalProvider: TimelineProvider {
    func placeholder(in context: Context) -> GoalEntry {
        GoalEntry(date: .now, snapshot: GoalSnapshot(
            day: .now, todaySeconds: 18 * 60, dailyTargetSeconds: 30 * 60,
            dailyGoalStreak: 4, booksFinished: 3, yearlyTarget: 12,
            year: Calendar.current.component(.year, from: .now)
        ))
    }

    func getSnapshot(in context: Context, completion: @escaping (GoalEntry) -> Void) {
        completion(current())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<GoalEntry>) -> Void) {
        // The ring only moves when the app writes new numbers and reloads this
        // widget; midnight is when yesterday's numbers must stop being shown.
        let midnight = Calendar.current.nextDate(
            after: .now, matching: DateComponents(hour: 0, minute: 1), matchingPolicy: .nextTime
        ) ?? Date.now.addingTimeInterval(3600)
        completion(Timeline(entries: [current()], policy: .after(midnight)))
    }

    private func current() -> GoalEntry {
        GoalEntry(date: .now, snapshot: SharedState.goalSnapshot?.projected(to: .now))
    }
}

struct GoalView: View {
    let snapshot: GoalSnapshot?
    @Environment(\.widgetFamily) private var family

    private var minutes: Int { Int((snapshot?.todaySeconds ?? 0) / 60) }
    private var targetMinutes: Int { Int((snapshot?.dailyTargetSeconds ?? 0) / 60) }
    private var isMet: Bool { (snapshot?.dailyFraction ?? 0) >= 1 }

    var body: some View {
        if let snapshot, snapshot.hasDailyGoal {
            switch family {
            case .accessoryInline:
                Text("\(minutes) of \(targetMinutes) min")
            case .accessoryCircular:
                Gauge(value: snapshot.dailyFraction) {
                    Image(systemName: "headphones")
                } currentValueLabel: {
                    Text(verbatim: "\(minutes)")
                }
                .gaugeStyle(.accessoryCircularCapacity)
            default:
                VStack(spacing: Spacing.xs) {
                    ZStack {
                        Circle().stroke(Palette.separator, lineWidth: 8)
                        Circle()
                            .trim(from: 0, to: snapshot.dailyFraction)
                            .stroke(Palette.accent, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        if isMet {
                            Image(systemName: "checkmark")
                                .font(.title2.weight(.semibold))
                                .foregroundStyle(Palette.accent)
                        } else {
                            Text(verbatim: "\(minutes)")
                                .font(.system(size: 28, weight: .semibold, design: .rounded))
                                .foregroundStyle(Palette.primaryText)
                        }
                    }
                    .padding(Spacing.xs)
                    Text("\(minutes) of \(targetMinutes) min")
                        .font(Typography.caption)
                        .foregroundStyle(Palette.secondaryText)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityElement(children: .combine)
            }
        } else {
            VStack(spacing: Spacing.xs) {
                Image(systemName: "target")
                    .font(.title)
                    .foregroundStyle(Palette.accent)
                Text("Set a goal in Firelight")
                    .font(Typography.caption)
                    .foregroundStyle(Palette.secondaryText)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
