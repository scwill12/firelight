import DesignSystem
import Persistence
import SwiftUI

/// The route to `WhatsNewView`, as a value the navigation stack can carry.
struct WhatsNewRoute: Hashable {}

/// What's new, in both senses — and the difference between them is the point.
///
/// Ripping a shelf of paperbacks puts fifty books on a server in an afternoon
/// and not one of them is new. A book that came out last week may have been
/// sitting in the folder since the pre-order landed. "Recently added" answers
/// the first question; this screen leads with the second and keeps the first
/// underneath it, labelled, so the two can never be mistaken for each other.
struct WhatsNewView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var released: [LibraryItemSummary] = []
    @State private var added: [LibraryItemSummary] = []
    @State private var hasLoaded = false

    /// Enough to scroll through, few enough that "recently" still means
    /// something on a library that gained a thousand books last week.
    private static let addedLimit = 40

    private var library: LibraryController { environment.library }

    var body: some View {
        Group {
            if !hasLoaded {
                LoadingStateView(title: Text(L("Looking for new releases…")))
            } else if released.isEmpty && added.isEmpty {
                // This screen reads the local cache only, so there is no
                // failure to report — an empty cache and a failed refresh look
                // the same from here, and the library screen says which it is.
                EmptyStateView(
                    systemImage: "sparkles",
                    title: Text(L("Nothing new yet")),
                    message: Text(L("Once your library has books in it, the newest ones show up here."))
                )
            } else {
                list
            }
        }
        .firelightPage()
        .navigationTitle(Text(L("What's New")))
        .navigationBarTitleDisplayMode(.inline)
        // No `navigationDestination(for: String.self)` here. The stack this is
        // pushed onto already has one, and a second declaration for the same
        // type leaves every row in this list dead — SwiftUI keeps only the one
        // nearest the root and logs the collision as a fault, not an error.
        .task {
            released = await library.newReleases()
            added = Array(await library.items(sort: .addedAt).prefix(Self.addedLimit))
            hasLoaded = true
        }
    }

    private var list: some View {
        List {
            Section {
                if released.isEmpty {
                    Text(L("Nothing in your library was published in the last year."))
                        .font(Typography.caption)
                        .foregroundStyle(Palette.secondaryText)
                } else {
                    ForEach(released) { item in
                        NavigationLink(value: item.id) {
                            ItemRow(item: item, trailingText: Self.releaseText(item))
                        }
                    }
                }
            } header: {
                Text(L("Just published"))
            } footer: {
                Text(L("By each book's own publication date, so an older book added yesterday isn't here."))
            }

            if !added.isEmpty {
                Section {
                    ForEach(added) { item in
                        NavigationLink(value: item.id) {
                            ItemRow(item: item, trailingText: Self.addedText(item))
                        }
                    }
                } header: {
                    Text(L("Added to your server"))
                } footer: {
                    Text(L("By when the file arrived, whatever year the book is from."))
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private static func releaseText(_ item: LibraryItemSummary) -> String? {
        guard let released = item.releasedAt, let precision = item.releasePrecision else { return nil }
        return Format.releaseDate(released, precision: precision)
    }

    /// "yesterday", "last week" — when a file arrived is only ever interesting
    /// relative to now, unlike a publication date.
    private static func addedText(_ item: LibraryItemSummary) -> String {
        item.addedAt.formatted(.relative(presentation: .named))
    }
}
