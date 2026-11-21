import DesignSystem
import SwiftUI

/// The listener's streak as a fire: it starts as a spark, grows with every
/// day in a row, and goes to coals when a day is missed.
///
/// The stage names are the streak achievements' own, so the badge below and
/// the fire above always say the same thing.
struct StreakFireSection: View {
    let days: Int
    /// Whether anything has been listened to or read today.
    var listenedToday = true

    /// A streak survives a day of grace, so before today's listening the fire
    /// is still alight but not yet fed. Showing it as dead would say the
    /// streak was lost at breakfast; showing it as thriving would say it was
    /// safe. This says what is true.
    var isBanked: Bool { Self.isBanked(streak: days, listenedToday: listenedToday) }

    nonisolated static func isBanked(streak: Int, listenedToday: Bool) -> Bool {
        streak > 0 && !listenedToday
    }

    private var stage: FireStage { FireStage(streakDays: days) }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The stage just reached, while it is being marked.
    @State private var celebrating: FireStage?

    var body: some View {
        Section {
            HStack(spacing: Spacing.l) {
                FireView(stage: stage, size: Spacing.xxxl, isBanked: isBanked)
                    .overlay(alignment: .bottom) {
                        if celebrating != nil, !reduceMotion { EmberBurst() }
                    }
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    Text(verbatim: Self.title(for: stage))
                        .font(Typography.detailTitle)
                    Text(L("\(days) days in a row"))
                        .font(Typography.itemSubtitle)
                        .foregroundStyle(Palette.secondaryText)
                    if let detail = detail {
                        Text(verbatim: detail)
                            .font(Typography.caption)
                            .foregroundStyle(Palette.secondaryText)
                    }
                }
                Spacer(minLength: 0)
                // A streak of nothing is not worth sending to anyone.
                if days > 0, let card = StreakShareCard.image(days: days) {
                    ShareLink(
                        item: card,
                        preview: SharePreview(L("My fire on Firelight"), image: card)
                    ) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(L("Share my fire"))
                }
            }
            .padding(.vertical, Spacing.s)
            .accessibilityElement(children: .combine)
            .task(id: days) { await markMilestone() }
        }
    }

    /// Marks a fire that has grown to a new stage, once, and remembers it.
    @MainActor
    private func markMilestone() async {
        let defaults = UserDefaults.standard
        let last = FireStage(rawValue: defaults.integer(forKey: Self.lastSeenKey)) ?? .coals
        let result = FireMilestone.check(streakDays: days, lastSeen: last)
        defaults.set(result.remember.rawValue, forKey: Self.lastSeenKey)
        guard result.celebrate != nil else { return }

        celebrating = result.celebrate
        Haptics.success()
        try? await Task.sleep(for: .seconds(2.2))
        celebrating = nil
    }

    private static let lastSeenKey = "firelight.fire.lastSeenStage"

    private var detail: String? {
        if celebrating != nil { return L("The fire just grew.") }
        if isBanked { return L("Still burning. Listen or read today to keep it lit.") }
        switch stage {
        case .coals:
            return L("Listen or read today to light it again.")
        case .spark:
            return L("Come back tomorrow and it catches.")
        case .lit, .steady, .blazing:
            guard let next = stage.next, let togo = stage.daysToNext(from: days) else { return nil }
            return "\(L("Next: \(Self.title(for: next))")) · \(L("\(togo) days to go"))"
        case .beacon:
            return L("A hundred days running.")
        }
    }

    static func title(for stage: FireStage) -> String {
        switch stage {
        case .coals: L("The fire has gone to embers")
        case .spark: L("A spark")
        case .lit: L("Keeping it lit")
        case .steady: L("Seven nights")
        case .blazing: L("A month of evenings")
        case .beacon: L("Never let it out")
        }
    }
}
