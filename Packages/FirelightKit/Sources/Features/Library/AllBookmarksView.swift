import ABSKit
import DesignSystem
import PlaybackKit
import SwiftUI

/// Every bookmark on the account, grouped by book.
///
/// The player's sheet only shows the book that is playing. This is the other
/// half: the spots saved across the whole library, in one place, with the
/// note — which is the point of having made them.
struct BookmarksRoute: Hashable {}

struct AllBookmarksView: View {
    @Environment(AppEnvironment.self) private var environment

    private struct Entry: Identifiable {
        let bookmark: ABSBookmark
        var id: String { bookmark.id }
    }

    private struct BookGroup: Identifiable {
        let itemID: String
        let title: String
        let author: String?
        let entries: [Entry]
        var id: String { itemID }
    }

    @State private var groups: [BookGroup] = []
    @State private var phase: Phase = .loading
    @State private var shared: SharedItems?

    private enum Phase { case loading, loaded, failed }

    var body: some View {
        Group {
            switch phase {
            case .loading where groups.isEmpty:
                ProgressView()
            case .failed where groups.isEmpty:
                EmptyStateView(
                    systemImage: "wifi.slash",
                    title: Text(L("Couldn't load your bookmarks")),
                    message: Text(L("Bookmarks live on your server. Try again when you're connected."))
                )
            default:
                if groups.isEmpty {
                    EmptyStateView(
                        systemImage: "bookmark",
                        title: Text(L("No bookmarks yet")),
                        message: Text(L("Save a spot while you listen and it will appear here."))
                    )
                } else {
                    list
                }
            }
        }
        .firelightPage()
        .navigationTitle(Text(L("Bookmarks")))
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
        .sheet(item: $shared) { ShareSheet(items: $0.items) }
    }

    private var list: some View {
        List {
            ForEach(groups) { group in
                Section {
                    ForEach(group.entries) { entry in
                        Button {
                            Task { await play(group, from: entry.bookmark) }
                        } label: {
                            LabeledContent {
                                Text(verbatim: PlaybackController.timecode(entry.bookmark.time))
                                    .font(Typography.timecode)
                                    .foregroundStyle(Palette.secondaryText)
                            } label: {
                                Text(verbatim: entry.bookmark.title ?? L("Bookmark"))
                                    .foregroundStyle(Palette.primaryText)
                            }
                        }
                        .contextMenu {
                            Button {
                                shared = SharedItems(items: [BookmarkSharing.text(
                                    bookTitle: group.title, author: group.author, bookmark: entry.bookmark
                                )])
                            } label: {
                                Label(L("Share note"), systemImage: "square.and.arrow.up")
                            }
                        }
                    }
                } header: {
                    NavigationLink(value: group.itemID) {
                        Text(verbatim: group.title)
                    }
                }
            }
        }
    }

    private func load() async {
        guard let client = environment.session.client() else {
            phase = .failed
            return
        }
        do {
            let all = try await client.allBookmarks()
            let byBook = Dictionary(grouping: all, by: { $0.libraryItemId ?? "" })
            var built: [BookGroup] = []
            for (itemID, bookmarks) in byBook where !itemID.isEmpty {
                // Titles come from the local cache, so this works for a book
                // the server has since stopped listing too — it just reads
                // as a bare timecode with no heading.
                let item = await environment.library.item(id: itemID)
                built.append(BookGroup(
                    itemID: itemID,
                    title: item?.title ?? L("Unknown book"),
                    author: item?.author,
                    entries: bookmarks.sorted { $0.time < $1.time }.map(Entry.init)
                ))
            }
            groups = built.sorted {
                $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
            phase = .loaded
        } catch {
            phase = .failed
        }
    }

    private func play(_ group: BookGroup, from bookmark: ABSBookmark) async {
        await environment.player.open(
            itemID: group.itemID, title: group.title, author: group.author
        )
        environment.player.seek(to: bookmark.time)
    }
}
