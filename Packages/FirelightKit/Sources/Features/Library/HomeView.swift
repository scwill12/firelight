import DesignSystem
import Persistence
import SwiftUI
import SyncEngine

/// The home screen: what you are in the middle of, then the shelves.
struct HomeView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var pickedItemID: String?
    @State private var isShowingSettings = false
    @State private var isImporting = false
    /// The last year whose recap was brought up and waved away. December
    /// nudges once; dismissing it does not have to be done twice.
    @AppStorage("firelight.yearInBooks.dismissedYear") private var dismissedRecapYear = 0

    private var library: LibraryController { environment.library }

    var body: some View {
        NavigationStack {
            Group {
                if library.isLoadingFromScratch {
                    LoadingStateView(title: Text(L("Fetching your library…")))
                } else if library.itemCount == 0 {
                    emptyState
                } else {
                    shelfScroll
                }
            }
            .firelightPage()
            .navigationTitle(Text(L("Listening")))
            .navigationDestination(for: String.self) { itemID in
                ItemDetailView(itemID: itemID)
            }
            .navigationDestination(for: FacetSelection.self) { FacetItemsView(selection: $0) }
            .navigationDestination(for: WhatsNewRoute.self) { _ in
                WhatsNewView()
            }
            .refreshable { await library.refresh() }
            .toolbar { toolbarContent }
            .sheet(isPresented: $isShowingSettings) { SettingsView() }
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button {
                isShowingSettings = true
            } label: {
                Label(L("Settings"), systemImage: "gearshape")
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            NavigationLink {
                UpNextView()
            } label: {
                Label(L("Up Next"), systemImage: "text.append")
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                Task {
                    if let picked = await library.pickForMe() {
                        pickedItemID = picked.id
                    }
                }
            } label: {
                Label(L("Pick something for me"), systemImage: "dice")
            }
            .disabled(library.itemCount == 0)
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if environment.session.isShowingDeviceLibrary {
            EmptyStateView(
                systemImage: "square.and.arrow.down",
                title: Text(L("No books on this device yet")),
                message: Text(L("Add audiobooks and ebooks from Files, or open one sent to you in Firelight.")),
                actionLabel: Text(L("Add books")),
                action: { isImporting = true }
            )
            .deviceFileImporter(isPresented: $isImporting)
        } else {
            serverEmptyState
        }
    }

    private var serverEmptyState: some View {
        EmptyStateView(
            systemImage: "books.vertical",
            title: Text(L("Nothing on your shelf yet")),
            message: Text(L("Pull down to fetch your library from the server.")),
            actionLabel: Text(L("Refresh")),
            action: { Task { await library.refresh() } }
        )
    }

    /// December, and this year's recap has not been waved away yet.
    private var showsRecapNudge: Bool {
        YearInBooks.isPrompted() && dismissedRecapYear != YearInBooks.year()
    }

    private var shelfScroll: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Spacing.xl) {
                if environment.session.isShowingDemo {
                    DemoBanner { isShowingSettings = true }
                        .padding(.horizontal, Spacing.l)
                }

                if showsRecapNudge {
                    YearInBooksBanner(year: YearInBooks.year()) {
                        dismissedRecapYear = YearInBooks.year()
                    }
                    .padding(.horizontal, Spacing.l)
                }

                if let error = library.refreshError {
                    RefreshBanner(message: error) { Task { await library.refresh() } }
                        .padding(.horizontal, Spacing.l)
                }

                if let current = library.currentItem {
                    ContinueHero(item: current)
                        .padding(.horizontal, Spacing.l)
                }

                ForEach(library.shelves) { shelf in
                    // Both of these ask a "what's new?" question and both are
                    // capped, so both lead to the screen that answers them
                    // side by side. A library of older books has no new
                    // releases shelf at all, and without Recently added
                    // leading there too the screen would be unreachable.
                    ShelfRow(
                        title: shelf.kind.title,
                        items: shelf.items,
                        seeAll: shelf.kind.opensWhatsNew ? WhatsNewRoute() : nil
                    )
                }
            }
            .padding(.vertical, Spacing.l)
        }
        .navigationDestination(item: $pickedItemID) { itemID in
            ItemDetailView(itemID: itemID)
        }
    }
}

/// December's nudge towards the year's recap.
///
/// The recap itself is reachable all year from Stats. This is the part that
/// was really meant by "December only": the one month where the app brings it
/// up rather than waiting to be asked. Dismissible, and it stays dismissed
/// for the year — a recap that nags is one you resent.
struct YearInBooksBanner: View {
    let year: Int
    let onDismiss: () -> Void

    var body: some View {
        NavigationLink {
            YearInBooksView(year: year)
        } label: {
            HStack(spacing: Spacing.m) {
                Image(systemName: "sparkles")
                    .font(.title2)
                    .foregroundStyle(Palette.accent)

                VStack(alignment: .leading, spacing: Spacing.hair) {
                    Text(verbatim: L("\(String(year)) in Books"))
                        .font(Typography.itemTitle)
                        .foregroundStyle(Palette.primaryText)
                    Text(L("Your year of listening, ready to look back on."))
                        .font(Typography.caption)
                        .foregroundStyle(Palette.secondaryText)
                        .multilineTextAlignment(.leading)
                }

                Spacer(minLength: 0)

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.caption)
                        .foregroundStyle(Palette.secondaryText)
                        .padding(Spacing.s)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("Dismiss"))
            }
            .padding(Spacing.l)
            .firelightCard()
        }
        .buttonStyle(.plain)
    }
}

/// The one item you are in the middle of, given the room it deserves.
struct ContinueHero: View {
    let item: LibraryItemSummary

    /// Big enough to be the thing you look at first, small enough that a long
    /// title still gets three readable lines beside it.
    static let coverWidth: CGFloat = 132

    var body: some View {
        NavigationLink(value: item.id) {
            HStack(alignment: .top, spacing: Spacing.l) {
                CoverImage(itemID: item.id, title: item.title)
                    .frame(width: ContinueHero.coverWidth,
                           height: CoverArt.height(forWidth: ContinueHero.coverWidth))
                    .overlay(alignment: .topLeading) {
                        ProgressBadge(item: item).padding(Spacing.xs)
                    }
                    .shadow(
                        color: .black.opacity(Elevation.cardShadowOpacity),
                        radius: Elevation.cardShadowRadius,
                        y: Elevation.cardShadowY
                    )

                VStack(alignment: .leading, spacing: Spacing.xs) {
                    Text(L("Continue"))
                        .font(Typography.caption.weight(.semibold))
                        .foregroundStyle(Palette.accent)
                        .textCase(.uppercase)
                        .kerning(0.6)

                    Text(verbatim: item.displayTitle)
                        .font(Typography.itemTitle)
                        .foregroundStyle(Palette.primaryText)
                        .lineLimit(2)

                    if let author = item.author {
                        Text(verbatim: author)
                            .font(Typography.itemSubtitle)
                            .foregroundStyle(Palette.secondaryText)
                            .lineLimit(1)
                    }

                    Spacer(minLength: Spacing.s)

                    ProgressView(value: item.progressFraction)
                        .tint(Palette.accent)
                        .scaleEffect(x: 1, y: 0.8, anchor: .center)

                    Text(verbatim: L("\(Format.duration(item.remainingTime)) left"))
                        .font(Typography.duration)
                        .foregroundStyle(Palette.secondaryText)
                }
                // Matches the cover's height so the progress bar lands on the
                // bottom edge of the artwork rather than floating above it.
                .frame(
                    maxWidth: .infinity,
                    minHeight: CoverArt.height(forWidth: Self.coverWidth),
                    alignment: .leading
                )
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("Continue: \(item.title)"))
        .accessibilityValue(L("\(Format.spokenDuration(item.remainingTime)) left"))
        .accessibilityAddTraits(.isButton)
    }
}

/// Says, quietly and permanently, that this is not your library.
///
/// A sample library that looked like the real thing would be worse than no
/// sample at all: someone would add books to a server they never connected
/// and wonder where they went.
struct DemoBanner: View {
    let onConnect: () -> Void

    var body: some View {
        HStack(spacing: Spacing.m) {
            Image(systemName: "binoculars.fill")
                .foregroundStyle(Palette.accent)

            VStack(alignment: .leading, spacing: Spacing.hair) {
                Text(L("Sample library"))
                    .font(Typography.emphasisedBody)
                    .foregroundStyle(Palette.primaryText)
                Text(L("A few public-domain excerpts, so you can try Firelight out."))
                    .font(Typography.caption)
                    .foregroundStyle(Palette.secondaryText)
            }

            Spacer(minLength: 0)

            Button(L("Connect"), action: onConnect)
                .font(Typography.caption.weight(.semibold))
                .buttonStyle(.bordered)
                .tint(Palette.accent)
        }
        .padding(Spacing.m)
        .firelightGlass(in: RoundedRectangle(cornerRadius: Radius.medium, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityHint(L("Opens settings, where you can add your own server."))
    }
}

/// A refresh that failed, said once, without taking over the screen.
struct RefreshBanner: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        HStack(spacing: Spacing.s) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Palette.notice)
            Text(verbatim: message)
                .font(Typography.caption)
                .foregroundStyle(Palette.secondaryText)
            Spacer(minLength: 0)
            Button(L("Retry"), action: retry)
                .font(Typography.caption)
        }
        .padding(Spacing.m)
        .firelightGlass(in: RoundedRectangle(cornerRadius: Radius.medium, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}
