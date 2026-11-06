import DesignSystem
import Persistence
import SwiftUI

/// Browsing the whole library: grid or list, sorted, or grouped by author,
/// narrator, series or genre.
struct BrowseView: View {
    @Environment(AppEnvironment.self) private var environment

    @State private var items: [LibraryItemSummary] = []
    @State private var sort: LibrarySort = .title
    @State private var descending = false
    @State private var formats: FormatFilter = .all
    @AppStorage("firelight.browse.usesGrid") private var usesGrid = true
    @State private var isImporting = false

    private var library: LibraryController { environment.library }

    /// Three across on a phone, more on an iPad. Adaptive columns share the
    /// width evenly and each card now fills the column it is given, so the
    /// gutters are equal instead of whatever was left over.
    private let columns = [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: Spacing.l, alignment: .top)]

    var body: some View {
        NavigationStack {
            Group {
                if items.isEmpty, environment.session.isShowingDeviceLibrary {
                    EmptyStateView(
                        systemImage: "square.and.arrow.down",
                        title: Text(L("No books on this device yet")),
                        message: Text(L("Add audiobooks and ebooks from Files, or open one sent to you in Firelight.")),
                        actionLabel: Text(L("Add books")),
                        action: { isImporting = true }
                    )
                } else if items.isEmpty {
                    EmptyStateView(
                        systemImage: "square.grid.2x2",
                        title: Text(L("Nothing to browse yet")),
                        message: Text(L("Your library will appear here once it has been fetched."))
                    )
                } else if usesGrid {
                    grid
                } else {
                    list
                }
            }
            .firelightPage()
            .navigationTitle(Text(L("Library")))
            .navigationBarTitleDisplayMode(.inline)
            // Pinned rather than scrolled past. Browsing is a long scroll and
            // the way out of it — by author, narrator, series or genre —
            // should not be somewhere above the fold.
            .safeAreaInset(edge: .top, spacing: 0) { groupingLinks }
            .navigationDestination(for: String.self) { ItemDetailView(itemID: $0) }
            .navigationDestination(for: LibraryFacet.self) { FacetListView(facet: $0) }
            // Declared once, here at the stack's root, and not in the screens
            // that link to it: a book's page and the author list both push a
            // `FacetSelection`, and declaring it twice on one stack leaves the
            // links dead.
            .navigationDestination(for: FacetSelection.self) { FacetItemsView(selection: $0) }
            .navigationDestination(for: BookmarksRoute.self) { _ in AllBookmarksView() }
            .navigationDestination(for: ListsRoute.self) { _ in ListsView() }
            .navigationDestination(for: ListRoute.self) { ListDetailView(route: $0) }
            .toolbar { toolbarContent }
            .deviceFileImporter(isPresented: $isImporting)
            .refreshable { await library.refresh() }
            .task(id: refreshKey) { await reload() }
        }
    }

    /// Re-reads whenever anything that changes the result changes.
    private var refreshKey: String {
        "\(library.selectedLibraryID ?? "")|\(sort.rawValue)|\(descending)|\(formats.rawValue)|\(library.itemCount)"
    }

    private var grid: some View {
        ScrollView {
            Text(L("\(items.count) books"))
                .font(Typography.screenTitle)
                .foregroundStyle(Palette.primaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Spacing.l)
                .padding(.top, Spacing.m)
            LazyVGrid(columns: columns, spacing: Spacing.xl) {
                ForEach(items) { item in
                    NavigationLink(value: item.id) {
                        CoverCard(item: item, width: nil, showsSeries: true)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, Spacing.l)
            .padding(.top, Spacing.m)
            .padding(.bottom, Spacing.l)
        }
    }

    private var list: some View {
        List {
            ForEach(items) { item in
                NavigationLink(value: item.id) { ItemRow(item: item) }
            }
        }
        .listStyle(.plain)
    }

    /// Authors, narrators, series, genres. Four labels fit across a phone, so
    /// they are a fixed row and do not scroll at all — a row that scrolls
    /// sideways, pinned above a page that scrolls up and down, is the one that
    /// felt loose. Only at the largest text sizes, where they cannot fit, does
    /// it fall back to scrolling.
    private var groupingLinks: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Spacing.s) {
                ForEach(LibraryFacet.allCases, id: \.self) { facet in
                    facetCapsule(facet)
                }
            }
            .padding(.horizontal, Spacing.l)

            ScrollView(.horizontal) {
                HStack(spacing: Spacing.s) {
                    ForEach(LibraryFacet.allCases, id: \.self) { facet in
                        facetCapsule(facet)
                    }
                }
                .padding(.horizontal, Spacing.l)
            }
            .scrollIndicators(.hidden)
            .steadyHorizontalScroll()
        }
        .padding(.vertical, Spacing.s)
        .frame(minHeight: facetRowHeight)
        .background(Palette.background)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Palette.separator).frame(height: 0.5)
        }
    }

    private func facetCapsule(_ facet: LibraryFacet) -> some View {
        NavigationLink(value: facet) {
            Text(verbatim: facet.title)
                .font(Typography.caption.weight(.medium))
                .foregroundStyle(Palette.primaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity)
                .padding(.vertical, Spacing.s)
                .padding(.horizontal, Spacing.xs)
                .background(Palette.elevatedBackground, in: Capsule())
                .overlay(Capsule().strokeBorder(Palette.separator))
        }
        .buttonStyle(.plain)
    }

    /// Scales with the text, so the capsules are not clipped at the larger
    /// Dynamic Type sizes.
    @ScaledMetric(relativeTo: .caption) private var facetRowHeight: CGFloat = 52

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            if library.libraries.count > 1 {
                Menu {
                    Picker(L("Library"), selection: Binding(
                        get: { library.selectedLibraryID ?? "" },
                        set: { library.selectedLibraryID = $0 }
                    )) {
                        ForEach(library.libraries) { entry in
                            Text(verbatim: entry.name).tag(entry.id)
                        }
                    }
                } label: {
                    Label(L("Library"), systemImage: "books.vertical")
                }
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            if environment.session.isShowingDeviceLibrary {
                Button {
                    isImporting = true
                } label: {
                    Label(L("Add books"), systemImage: "plus")
                }
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            NavigationLink(value: BookmarksRoute()) {
                Label(L("Bookmarks"), systemImage: "bookmark")
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            // Playlists and collections are a server feature. The sample and
            // on-device libraries have no server to keep them.
            if !environment.session.isShowingDeviceLibrary, !environment.session.isShowingDemo {
                NavigationLink(value: ListsRoute()) {
                    Label(L("Lists"), systemImage: "text.badge.plus")
                }
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Picker(L("Sort by"), selection: $sort) {
                    ForEach(LibrarySort.allCases, id: \.self) { option in
                        Text(verbatim: option.title).tag(option)
                    }
                }
                Toggle(L("Reversed"), isOn: $descending)
                Divider()
                Picker(L("Show"), selection: $formats) {
                    ForEach(FormatFilter.allCases, id: \.self) { option in
                        Text(verbatim: option.title).tag(option)
                    }
                }
                Divider()
                Picker(L("View"), selection: $usesGrid) {
                    Text(L("Grid")).tag(true)
                    Text(L("List")).tag(false)
                }
            } label: {
                Label(L("View options"), systemImage: "line.3.horizontal.decrease.circle")
            }
        }
    }

    private func reload() async {
        let listed = await library.items(sort: sort, descending: descending)
        guard formats.isActive else {
            items = library.displayed(listed)
            return
        }
        items = formats.apply(to: listed, everything: await library.allItems())
    }
}

extension LibrarySort {
    var title: String {
        switch self {
        case .title: L("Title")
        case .author: L("Author")
        case .addedAt: L("Recently added")
        case .releaseDate: L("Release date")
        case .duration: L("Length")
        case .progress: L("Progress")
        }
    }
}

extension FormatFilter {
    var title: String {
        switch self {
        case .all: L("All")
        case .audiobooks: L("Audiobooks")
        case .ebooks: L("Ebooks")
        case .audiobooksWithEbook: L("Audiobooks with an ebook")
        case .ebooksWithAudiobook: L("Ebooks with an audiobook")
        }
    }
}

extension LibraryFacet {
    var title: String {
        switch self {
        case .author: L("Authors")
        case .narrator: L("Narrators")
        case .series: L("Series")
        case .genre: L("Genres")
        }
    }

    var symbol: String {
        switch self {
        case .author: "person"
        case .narrator: "waveform"
        case .series: "square.stack"
        case .genre: "tag"
        }
    }
}

/// The list of authors, narrators, series or genres.
struct FacetListView: View {
    let facet: LibraryFacet

    @Environment(AppEnvironment.self) private var environment
    @State private var values: [String] = []
    @State private var searchText = ""

    private static let avatarSize: CGFloat = 44

    private var filtered: [String] {
        guard !searchText.isEmpty else { return values }
        return values.filter { $0.localizedStandardContains(searchText) }
    }

    var body: some View {
        List {
            ForEach(filtered, id: \.self) { value in
                NavigationLink(value: FacetSelection(facet: facet, value: value)) {
                    HStack(spacing: Spacing.m) {
                        if facet == .author {
                            AuthorAvatar(
                                name: value,
                                authorID: environment.library.authorImageID(forName: value),
                                size: Self.avatarSize
                            )
                        }
                        Text(verbatim: value)
                    }
                }
            }
        }
        .listStyle(.plain)
        .searchable(text: $searchText, prompt: Text(facet.title))
        .overlay {
            if values.isEmpty {
                EmptyStateView(
                    systemImage: facet.symbol,
                    title: Text(L("Nothing here yet")),
                    message: Text(L("This appears once your library has been fetched."))
                )
            }
        }
        .navigationTitle(Text(verbatim: facet.title))
        .task { values = await environment.library.facetValues(facet) }
    }
}

struct FacetSelection: Hashable {
    let facet: LibraryFacet
    let value: String
}

/// Everything by one author, or in one series.
///
/// A series reads in series order with each book's progress beside it, which is
/// the one view that makes a long series navigable.
struct FacetItemsView: View {
    let selection: FacetSelection

    @Environment(AppEnvironment.self) private var environment
    @State private var items: [LibraryItemSummary] = []

    var body: some View {
        List {
            if selection.facet == .author {
                authorHeader
            }
            ForEach(items) { item in
                NavigationLink(value: item.id) {
                    HStack(spacing: Spacing.m) {
                        if selection.facet == .series, let sequence = item.seriesSequence {
                            Text(verbatim: Self.sequenceText(sequence))
                                .font(Typography.timecode)
                                .foregroundStyle(Palette.secondaryText)
                                .frame(minWidth: 28, alignment: .trailing)
                                .accessibilityLabel(L("Book \(Self.sequenceText(sequence))"))
                        }
                        ItemRow(item: item)
                    }
                }
            }
        }
        .listStyle(.plain)
        .firelightPage()
        .navigationTitle(Text(verbatim: selection.value))
        // The stack root declares the String destination; declaring it again
        // here stopped these rows opening at all.
        .task {
            let found = await environment.library.items(facet: selection.facet, value: selection.value)
            items = environment.library.displayed(found)
        }
    }

    private static let headerAvatarSize: CGFloat = 112

    /// Who this is, above what they wrote: their picture if the server has
    /// one, otherwise their initials, and how many books are listed.
    private var authorHeader: some View {
        VStack(spacing: Spacing.s) {
            AuthorAvatar(
                name: selection.value,
                authorID: environment.library.authorImageID(forName: selection.value),
                size: Self.headerAvatarSize
            )
            Text(verbatim: selection.value)
                .font(Typography.heroTitle)
                .foregroundStyle(Palette.primaryText)
                .multilineTextAlignment(.center)
            if !items.isEmpty {
                Text(L("\(items.count) books"))
                    .font(Typography.caption)
                    .foregroundStyle(Palette.secondaryText)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Spacing.m)
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .accessibilityElement(children: .combine)
    }

    /// "5", not "5.0" — but "2.5" stays "2.5" for a novella.
    static func sequenceText(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(value)
    }
}
