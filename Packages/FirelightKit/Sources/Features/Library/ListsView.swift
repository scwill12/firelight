import ABSKit
import DesignSystem
import Persistence
import SwiftUI

/// The route into the lists screen, pushed by value so the stack's own
/// `navigationDestination`s stay reachable from the screens it opens.
struct ListsRoute: Hashable {}

/// One list's detail page.
struct ListRoute: Hashable {
    let kind: ListsController.Kind
    let id: String
}

/// Playlists and collections, side by side.
struct ListsView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var kind: ListsController.Kind = .playlist

    private var lists: ListsController { environment.lists }

    var body: some View {
        VStack(spacing: 0) {
            Picker(L("Kind"), selection: $kind) {
                Text(L("Playlists")).tag(ListsController.Kind.playlist)
                Text(L("Collections")).tag(ListsController.Kind.collection)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, Spacing.l)
            .padding(.vertical, Spacing.s)

            content
        }
        .firelightPage()
        .navigationTitle(Text(L("Lists")))
        .navigationBarTitleDisplayMode(.inline)
        .task { await lists.reload() }
        .refreshable { await lists.reload() }
        .alert(
            L("Lists"),
            isPresented: Binding(
                get: { lists.message != nil },
                set: { if !$0 { lists.message = nil } }
            )
        ) {
            Button(L("OK"), role: .cancel) {}
        } message: {
            Text(verbatim: lists.message ?? "")
        }
    }

    @ViewBuilder
    private var content: some View {
        let entries = lists.entries(of: kind)
        if entries.isEmpty {
            if lists.isLoading {
                LoadingStateView()
            } else if lists.loadFailed {
                EmptyStateView(
                    systemImage: "wifi.slash",
                    title: Text(L("Couldn't load your lists")),
                    message: Text(L("Lists live on your server. Try again when you're connected."))
                )
            } else {
                EmptyStateView(
                    systemImage: kind == .playlist ? "text.badge.plus" : "rectangle.stack",
                    title: Text(kind == .playlist ? L("No playlists yet") : L("No collections yet")),
                    message: Text(kind == .playlist
                        ? L("Open a book and choose Add to list. A playlist called Want to read is a good place to start.")
                        : L("Collections are shared with everyone on your server. Open a book and choose Add to list to start one."))
                )
            }
        } else {
            List {
                ForEach(entries) { entry in
                    NavigationLink(value: ListRoute(kind: entry.kind, id: entry.id)) {
                        LabeledContent {
                            Text(verbatim: String(entry.itemIDs.count))
                                .foregroundStyle(Palette.secondaryText)
                        } label: {
                            Text(verbatim: entry.name)
                        }
                    }
                    .swipeActions {
                        Button(role: .destructive) {
                            Task { await lists.delete(entry) }
                        } label: {
                            Label(L("Delete"), systemImage: "trash")
                        }
                    }
                }
            }
        }
    }
}

/// What is in one list.
struct ListDetailView: View {
    let route: ListRoute

    @Environment(AppEnvironment.self) private var environment
    @State private var items: [LibraryItemSummary] = []
    @State private var renaming = false
    @State private var newName = ""

    private var lists: ListsController { environment.lists }

    /// Read from the controller each time, so a removal reflects at once.
    private var entry: ListsController.Entry? {
        lists.entries(of: route.kind).first { $0.id == route.id }
    }

    var body: some View {
        Group {
            if let entry {
                if entry.itemIDs.isEmpty {
                    EmptyStateView(
                        systemImage: "text.badge.plus",
                        title: Text(L("Nothing here yet")),
                        message: Text(L("Open a book and choose Add to list."))
                    )
                } else {
                    List {
                        ForEach(items) { item in
                            NavigationLink(value: item.id) {
                                ItemRow(item: item)
                            }
                            .swipeActions {
                                Button(role: .destructive) {
                                    Task { await lists.remove(itemID: item.id, from: entry) }
                                } label: {
                                    Label(L("Remove"), systemImage: "minus.circle")
                                }
                            }
                        }
                        let missing = entry.itemIDs.count - items.count
                        if missing > 0 {
                            Text(L("\(missing) not in your cached library"))
                                .font(Typography.caption)
                                .foregroundStyle(Palette.secondaryText)
                        }
                    }
                }
            } else {
                EmptyStateView(
                    systemImage: "questionmark.folder",
                    title: Text(L("This list is gone")),
                    message: Text(L("It may have been deleted on another device."))
                )
            }
        }
        .firelightPage()
        .navigationTitle(Text(verbatim: entry?.name ?? ""))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if entry != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        newName = entry?.name ?? ""
                        renaming = true
                    } label: {
                        Label(L("Rename"), systemImage: "pencil")
                    }
                }
            }
        }
        .alert(L("Rename list"), isPresented: $renaming) {
            TextField(L("Name"), text: $newName)
            Button(L("Save")) {
                guard let entry else { return }
                Task { await lists.rename(entry, to: newName) }
            }
            Button(L("Cancel"), role: .cancel) {}
        }
        .task(id: entry?.itemIDs) { await load() }
    }

    /// Resolves ids through the local cache, in the list's own order. A book
    /// that is not cached (another library, or removed since) is counted
    /// rather than silently dropped.
    private func load() async {
        guard let entry else { items = []; return }
        var found: [LibraryItemSummary] = []
        for id in entry.itemIDs {
            if let item = await environment.library.item(id: id) { found.append(item) }
        }
        items = found
    }
}

/// "Add to list", from a book's page.
struct AddToListSheet: View {
    let itemID: String
    let libraryID: String

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss
    @State private var isNaming = false
    @State private var newKind: ListsController.Kind = .playlist
    @State private var newName = ""

    private var lists: ListsController { environment.lists }

    var body: some View {
        NavigationStack {
            List {
                section(.playlist, header: L("Playlists"))
                section(.collection, header: L("Collections"))
            }
            .navigationTitle(Text(L("Add to list")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button(L("Done")) { dismiss() } }
            }
            .task { await lists.reload() }
            .alert(L("New list"), isPresented: $isNaming) {
                TextField(L("Name"), text: $newName)
                Button(L("Create")) {
                    Task {
                        await lists.create(
                            kind: newKind, name: newName,
                            firstItemID: itemID, libraryID: libraryID
                        )
                    }
                }
                Button(L("Cancel"), role: .cancel) {}
            }
            .alert(
                L("Lists"),
                isPresented: Binding(
                    get: { lists.message != nil },
                    set: { if !$0 { lists.message = nil } }
                )
            ) {
                Button(L("OK"), role: .cancel) {}
            } message: {
                Text(verbatim: lists.message ?? "")
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func section(_ kind: ListsController.Kind, header: String) -> some View {
        Section {
            ForEach(lists.entries(of: kind)) { entry in
                Button {
                    Task { await lists.toggle(itemID: itemID, in: entry) }
                } label: {
                    HStack {
                        Text(verbatim: entry.name).foregroundStyle(Palette.primaryText)
                        Spacer()
                        if lists.contains(itemID: itemID, in: entry) {
                            Image(systemName: "checkmark")
                                .foregroundStyle(Palette.accent)
                                .accessibilityLabel(Text(L("In this list")))
                        }
                    }
                }
            }
            Button {
                newKind = kind
                newName = kind == .playlist && lists.playlists.isEmpty
                    ? ListsController.suggestedName : ""
                isNaming = true
            } label: {
                Label(
                    kind == .playlist ? L("New playlist") : L("New collection"),
                    systemImage: "plus"
                )
            }
        } header: {
            Text(verbatim: header)
        } footer: {
            if kind == .collection {
                Text(L("Collections are shared with everyone on your server."))
            } else {
                Text(L("Playlists are private to you."))
            }
        }
    }
}
