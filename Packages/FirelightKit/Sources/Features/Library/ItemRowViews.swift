import DesignSystem
import Persistence
import SwiftUI

/// Formatting shared by every library screen.
enum Format {
    /// "12h 40m", "48m", "45s", "—". Hours and minutes for anything of real
    /// length, because nobody chooses a book by its seconds — but a short
    /// chapter is a real thing, and rounding an eight-second credits chapter
    /// to "0m" tells the reader nothing.
    static func duration(_ seconds: TimeInterval) -> String {
        guard seconds > 0 else { return "—" }
        let total = Int(seconds.rounded())
        guard total >= 60 else { return "\(total)s" }
        let totalMinutes = total / 60
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours == 0 { return "\(minutes)m" }
        return minutes == 0 ? "\(hours)h" : "\(hours)h \(minutes)m"
    }

    /// ABS calls the field a year but will happily put a whole ISO timestamp
    /// in it, which reached the screen as "2024-07-26T00:00:00". Take the year
    /// and leave the rest.
    static func publicationYear(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let leadingDigits = trimmed.prefix { $0.isNumber }
        return leadingDigits.count >= 4 ? String(leadingDigits.prefix(4)) : trimmed
    }

    /// A publication date printed to the precision the server actually knew.
    ///
    /// Parsed in UTC by `PublicationDate`, so it has to be *formatted* in UTC
    /// too: a date stored as midnight UTC renders as the day before anywhere
    /// west of Greenwich, which would put a book out a day early in London
    /// and a day early again in New York.
    static func releaseDate(_ date: Date, precision: PublicationDate.Precision) -> String {
        let style = Date.FormatStyle(timeZone: .gmt)
        return switch precision {
        case .day: date.formatted(style.day().month(.abbreviated).year())
        case .month: date.formatted(style.month(.wide).year())
        case .year: date.formatted(style.year())
        }
    }

    /// Spoken form, so VoiceOver says "twelve hours forty minutes".
    static func spokenDuration(_ seconds: TimeInterval) -> String {
        guard seconds > 0 else { return "" }
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute]
        formatter.unitsStyle = .full
        return formatter.string(from: seconds) ?? ""
    }
}

/// A cover with its title underneath, as it appears on a shelf.
struct CoverCard: View {
    let item: LibraryItemSummary
    /// A fixed width is what a horizontal shelf wants. `nil` fills whatever
    /// column it is handed, which is what a grid wants — a fixed width inside
    /// an adaptive column leaves the card narrower than its slot and the
    /// gutters uneven, which is what made the grid look loose.
    var width: CGFloat? = 132
    /// Shelves have a heading that already says the series. A grid does not,
    /// so the card carries it.
    var showsSeries = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            cover
                .overlay(alignment: .bottom) {
                    if item.progressFraction > 0.001 && !item.isFinished {
                        ProgressView(value: item.progressFraction)
                            .tint(Palette.accent)
                            .scaleEffect(x: 1, y: 0.6, anchor: .bottom)
                            .padding(.horizontal, Spacing.xs)
                            .padding(.bottom, Spacing.xs)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if item.isFinished {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.white, Palette.accent)
                            .padding(Spacing.xs)
                    }
                }
                .overlay(alignment: .topLeading) {
                    ProgressBadge(item: item)
                        .padding(Spacing.xs)
                }

            Text(verbatim: item.displayTitle)
                .font(Typography.cardTitle)
                .foregroundStyle(Palette.primaryText)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            if showsSeries, let series = seriesText {
                Text(verbatim: series)
                    .font(Typography.caption)
                    .foregroundStyle(Palette.secondaryText)
                    .lineLimit(1)
            }

            if let author = item.author {
                Text(verbatim: author)
                    .font(Typography.caption)
                    .foregroundStyle(Palette.secondaryText)
                    .lineLimit(1)
            }
        }
        .frame(width: width, alignment: .leading)
        .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder
    private var cover: some View {
        let art = CoverImage(itemID: item.id, title: item.title)
        if let width {
            art.frame(width: width, height: CoverArt.height(forWidth: width))
        } else {
            // Fills the column, keeping the one ratio every cover is cropped
            // to. `CoverImage` lays out inside a `Color.clear`, so it takes
            // the size it is proposed rather than the one the artwork wants.
            art.aspectRatio(1 / CoverArt.aspectRatio, contentMode: .fit)
        }
    }

    /// "Mageborn, Book 3". The sequence is worth more than the series name on
    /// its own: knowing a book is third is what tells you whether to start it.
    private var seriesText: String? {
        guard let base = item.seriesBaseName ?? item.seriesName else { return nil }
        guard let sequence = item.seriesSequence else { return base }
        return L("\(base), Book \(FacetItemsView.sequenceText(sequence))")
    }

    private var accessibilityLabel: String {
        var parts = [item.title]
        if let author = item.author { parts.append(L("by \(author)")) }
        if item.isFinished {
            parts.append(L("Finished"))
        } else if item.progressFraction > 0.001 {
            parts.append(L("\(Int(item.progressFraction * 100)) percent through"))
        }
        return parts.joined(separator: ", ")
    }
}

/// "49%" on the cover of a book that is under way, so how far through you are
/// is visible without opening it.
///
/// Whole percent, rounded down: a book at 99.6% is not finished, and a badge
/// that says 100% over a Finish-less cover would be a small lie. Hidden when
/// the book is finished (the tick says so) or not started.
struct ProgressBadge: View {
    let item: LibraryItemSummary

    /// The text, or `nil` when there is nothing to say.
    static func percent(fraction: Double, isFinished: Bool) -> Int? {
        guard !isFinished, fraction > 0.001 else { return nil }
        return min(99, max(1, Int(fraction * 100)))
    }

    var body: some View {
        if let percent = Self.percent(fraction: item.progressFraction, isFinished: item.isFinished) {
            Text(verbatim: "\(percent)%")
                .font(Typography.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.white)
                .padding(.horizontal, Spacing.s)
                .padding(.vertical, Spacing.hair + 1)
                .background(.black.opacity(0.6), in: Capsule())
                .accessibilityHidden(true)  // the card's own label already says it
        }
    }
}

/// A row in a list view.
struct ItemRow: View {
    let item: LibraryItemSummary
    /// A short note for the trailing edge — a release date, say. Progress and
    /// the finished tick are more important and win the space when present.
    var trailingText: String?

    /// The artwork grows with the text. A fixed cover beside Dynamic Type
    /// text is what made these rows look broken at the larger sizes: a
    /// thumbnail the size of a stamp under a title three lines tall.
    @ScaledMetric(relativeTo: .body) private var coverWidth: CGFloat = 56

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.m) {
            CoverImage(itemID: item.id, title: item.title, cornerRadius: Radius.small)
                .frame(width: coverWidth, height: CoverArt.height(forWidth: coverWidth))

            VStack(alignment: .leading, spacing: Spacing.hair) {
                Text(verbatim: item.displayTitle)
                    .font(Typography.itemTitle)
                    .foregroundStyle(Palette.primaryText)
                    .lineLimit(3)
                if let author = item.author {
                    Text(verbatim: author)
                        .font(Typography.itemSubtitle)
                        .foregroundStyle(Palette.secondaryText)
                        .lineLimit(1)
                }
                HStack(spacing: Spacing.s) {
                    if item.duration > 0 {
                        Text(verbatim: Format.duration(item.duration))
                    }
                    if item.hasEbook, let format = item.ebookFormat {
                        Text(verbatim: format.uppercased())
                    }
                }
                .font(Typography.duration)
                .foregroundStyle(Palette.secondaryText)
            }

            Spacer(minLength: 0)

            if item.isFinished {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Palette.accent)
            } else if item.progressFraction > 0.001 {
                Text(verbatim: "\(Int(item.progressFraction * 100))%")
                    .font(Typography.caption)
                    .foregroundStyle(Palette.accent)
            } else if let trailingText {
                Text(verbatim: trailingText)
                    .font(Typography.caption)
                    .foregroundStyle(Palette.secondaryText)
            }
        }
        .padding(.vertical, Spacing.xs)
        .accessibilityElement(children: .combine)
    }
}

/// One horizontal shelf.
struct ShelfRow: View {
    let title: String
    let items: [LibraryItemSummary]
    /// A shelf is capped, so anything with more behind it than it can show
    /// offers a way through to the rest. Shelves that are already the whole
    /// story leave this `nil` and keep a plain heading.
    ///
    /// A *value*, not a destination view. A screen pushed by
    /// `NavigationLink(destination:)` does not resolve the stack's
    /// `navigationDestination`, so every row on the screen behind this link
    /// went dead — they highlighted on touch and stayed put, with nothing in
    /// the console to say why.
    var seeAll: WhatsNewRoute?

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            heading
                .padding(.horizontal, Spacing.l)

            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: Spacing.m) {
                    ForEach(items) { item in
                        NavigationLink(value: item.id) {
                            CoverCard(item: item)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, Spacing.l)
            }
            .scrollIndicators(.hidden)
            .steadyHorizontalScroll()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    @ViewBuilder
    private var heading: some View {
        if let seeAll {
            NavigationLink(value: seeAll) {
                HStack(spacing: Spacing.xs) {
                    Text(verbatim: title)
                        .font(Typography.sectionTitle)
                        .foregroundStyle(Palette.primaryText)
                    Image(systemName: "chevron.right")
                        .font(Typography.caption.weight(.semibold))
                        .foregroundStyle(Palette.secondaryText)
                    Spacer(minLength: 0)
                }
            }
            .buttonStyle(.plain)
        } else {
            Text(verbatim: title)
                .font(Typography.sectionTitle)
                .foregroundStyle(Palette.primaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

extension SmartShelfKind {
    /// Whether tapping the heading goes through to the What's New screen.
    var opensWhatsNew: Bool {
        self == .newReleases || self == .recentlyAdded
    }

    var title: String {
        switch self {
        case .recentlyPlayed: L("Recently played")
        case .nextInSeries: L("Next in series")
        case .unfinishedSeries: L("Unfinished series")
        case .newReleases: L("New releases")
        case .recentlyAdded: L("Recently added")
        case .abandoned: L("Picked up, then put down")
        case .shortListens: L("Short listens")
        }
    }
}
