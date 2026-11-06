import Foundation
import Observation
import Persistence
import SyncEngine
import WidgetKit

/// The listener's goals, and how they are going.
///
/// The progress is worked out from the journal by `ProgressSyncService` and
/// written to the App Group for the widgets, which cannot open the database.
/// Refreshing is throttled because the journal is written every few seconds
/// while playing and nothing here needs to be that fresh.
@MainActor
@Observable
public final class GoalsController {
    public var goal: ListeningGoal {
        didSet {
            guard goal != oldValue else { return }
            Self.save(goal)
            Task { await refresh(force: true) }
        }
    }

    public private(set) var progress: GoalProgress?
    /// Set when today's goal is reached by a refresh, so the screen showing it
    /// can mark the moment. Cleared by `acknowledgeDailyGoalReached()`.
    public private(set) var hasJustReachedDailyGoal = false

    @ObservationIgnored private let sync: ProgressSyncService
    @ObservationIgnored private var lastRefresh: Date?
    private static let minimumInterval: TimeInterval = 60
    private static let defaultsKey = "firelight.listeningGoal"

    public init(sync: ProgressSyncService) {
        self.sync = sync
        self.goal = Self.load()
    }

    public func refresh(force: Bool = false, now: Date = .now) async {
        if !force, let lastRefresh, now.timeIntervalSince(lastRefresh) < Self.minimumInterval { return }
        lastRefresh = now

        guard goal.isAnyEnabled else {
            progress = nil
            SharedState.goalSnapshot = nil
            WidgetCenter.shared.reloadTimelines(ofKind: "ListeningGoal")
            return
        }
        guard let fresh = await sync.goalProgress(goal: goal, now: now) else { return }

        if fresh.isDailyGoalMet, let old = progress, !old.isDailyGoalMet {
            hasJustReachedDailyGoal = true
        }
        progress = fresh
        SharedState.goalSnapshot = GoalCalculator.snapshot(
            from: fresh, year: Calendar.current.component(.year, from: now), now: now
        )
        WidgetCenter.shared.reloadTimelines(ofKind: "ListeningGoal")
    }

    public func acknowledgeDailyGoalReached() { hasJustReachedDailyGoal = false }

    private static func load() -> ListeningGoal {
        guard let data = AppGroup.defaults?.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode(ListeningGoal.self, from: data)
        else { return .default }
        return decoded
    }

    private static func save(_ goal: ListeningGoal) {
        guard let data = try? JSONEncoder().encode(goal) else { return }
        AppGroup.defaults?.set(data, forKey: defaultsKey)
    }
}
