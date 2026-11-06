import DesignSystem
import SwiftUI
import SyncEngine

/// What the listener has earned, and the next thing to aim at.
///
/// The wording lives here rather than in `SyncEngine` so it reaches the String
/// Catalog. The arithmetic lives there, so it can be tested without any of
/// this.
struct AchievementsView: View {
    let earned: Set<Achievement.Kind>
    let stats: ListeningStats

    private var next: [Achievement.Kind] {
        Achievement.next(after: earned)
    }

    var body: some View {
        Group {
            if earned.isEmpty && next.isEmpty {
                EmptyView()
            } else {
                Section {
                    if earned.isEmpty {
                        Text(L("The fire isn't lit yet. Start a book and it will be."))
                            .font(Typography.caption)
                            .foregroundStyle(Palette.secondaryText)
                    } else {
                        ForEach(Achievement.Kind.allCases.filter(earned.contains)) { kind in
                            row(kind, isEarned: true)
                        }
                    }
                } header: {
                    Text(L("Earned"))
                }

                if !next.isEmpty {
                    Section {
                        ForEach(next) { kind in
                            row(kind, isEarned: false)
                        }
                    } header: {
                        Text(L("Next"))
                    }
                }
            }
        }
    }

    private func row(_ kind: Achievement.Kind, isEarned: Bool) -> some View {
        HStack(spacing: Spacing.m) {
            Image(systemName: Self.symbol(for: kind))
                .font(.title3)
                .foregroundStyle(isEarned ? Palette.accent : Palette.secondaryText)
                .frame(width: 32)

            VStack(alignment: .leading, spacing: Spacing.hair) {
                Text(verbatim: Self.title(for: kind))
                    .font(Typography.itemSubtitle)
                    .foregroundStyle(Palette.primaryText)
                Text(verbatim: Self.blurb(for: kind))
                    .font(Typography.caption)
                    .foregroundStyle(Palette.secondaryText)

                if !isEarned, let progress = Achievement.progress(toward: kind, stats: stats) {
                    ProgressView(value: progress)
                        .tint(Palette.accent)
                        .padding(.top, Spacing.hair)
                }
            }
        }
        .padding(.vertical, Spacing.xs)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            isEarned
                ? L("Earned: \(Self.title(for: kind)). \(Self.blurb(for: kind))")
                : L("Not yet earned: \(Self.title(for: kind)). \(Self.blurb(for: kind))")
        )
    }

    // MARK: - Wording

    static func title(for kind: Achievement.Kind) -> String {
        switch kind {
        case .spark: L("Spark")
        case .kindling: L("Kindling")
        case .hearth: L("Hearth")
        case .bonfire: L("Bonfire")
        case .beacon: L("Beacon")
        case .keepingItLit: L("Keeping it lit")
        case .sevenNights: L("Seven nights")
        case .monthOfEvenings: L("A month of evenings")
        case .neverLetItOut: L("Never let it out")
        case .firstLight: L("First light")
        case .shelfByTheFire: L("A shelf by the fire")
        case .wellRead: L("Well read")
        case .midnightOil: L("Midnight oil")
        case .dawnChorus: L("Dawn chorus")
        case .longEvening: L("One long evening")
        }
    }

    static func blurb(for kind: Achievement.Kind) -> String {
        switch kind {
        case .spark: L("Your first hour of listening.")
        case .kindling: L("Ten hours in.")
        case .hearth: L("Fifty hours — this is a habit now.")
        case .bonfire: L("Two hundred and fifty hours.")
        case .beacon: L("A thousand hours. That is a lot of books.")
        case .keepingItLit: L("Three days running.")
        case .sevenNights: L("A week without missing a day.")
        case .monthOfEvenings: L("Thirty days running.")
        case .neverLetItOut: L("A hundred days running.")
        case .firstLight: L("You finished a book.")
        case .shelfByTheFire: L("Ten books finished.")
        case .wellRead: L("Fifty books finished.")
        case .midnightOil: L("Still listening in the small hours.")
        case .dawnChorus: L("Started a book before six in the morning.")
        case .longEvening: L("Three hours in one sitting.")
        }
    }

    static func symbol(for kind: Achievement.Kind) -> String {
        switch kind {
        case .spark: "sparkle"
        case .kindling: "flame"
        case .hearth: "flame.fill"
        case .bonfire: "flame.circle"
        case .beacon: "flame.circle.fill"
        case .keepingItLit, .sevenNights, .monthOfEvenings, .neverLetItOut: "calendar"
        case .firstLight: "book.closed"
        case .shelfByTheFire: "books.vertical"
        case .wellRead: "books.vertical.fill"
        case .midnightOil: "moon.stars"
        case .dawnChorus: "sunrise"
        case .longEvening: "hourglass"
        }
    }
}
