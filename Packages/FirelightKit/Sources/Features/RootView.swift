import DesignSystem
import StoreKit
import SwiftUI

/// The app's root.
///
/// With no server configured the whole app is onboarding; there is nothing
/// else it could usefully show. Once there is one, the library takes over.
public struct RootView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.requestReview) private var requestReview
    @State private var handoffItemID: String?

    public init() {}

    public var body: some View {
        Group {
            if environment.session.servers.isEmpty {
                OnboardingView(isFirstServer: true)
            } else if environment.isKidsMode {
                KidsModeView()
            } else {
                AdaptiveRootView()
            }
        }
        .environment(\.coverImageProvider, environment.coverProvider)
        .firelightPage()
        .tint(Palette.accent)
        // Third open, once the library has had a moment to draw. The decision
        // and the counting live in `ReviewPromptStore`; all this does is pick
        // the moment, because a prompt over a half-drawn screen reads as a
        // fault rather than a question.
        .task(id: environment.shouldAskForReview) {
            guard environment.shouldAskForReview else { return }
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            requestReview()
            environment.shouldAskForReview = false
        }
        // A book with an ebook starts playing and an X4 is paired: offer to connect, once,
        // instead of sending the listener to Settings.
        .onChange(of: environment.player.state) {
            guard environment.player.state == .playing else { return }
            Task { await environment.x4.considerOffering() }
        }
        .alert(
            L("Read along on your X4?"),
            isPresented: Binding(
                get: { environment.x4.offer != nil },
                set: { if !$0 { environment.x4.declineOffer(never: false) } }
            ),
            presenting: environment.x4.offer
        ) { _ in
            Button(L("Connect")) { environment.x4.acceptOffer() }
            Button(L("Not now"), role: .cancel) { environment.x4.declineOffer(never: false) }
            Button(L("Don't ask for this book")) { environment.x4.declineOffer(never: true) }
        } message: { book in
            Text(L("\(book.audio.title) can turn the pages on your X4 while it plays. Open the book on the X4 first."))
        }
        // A file opened in Firelight — over AirDrop, from Messages or Files.
        .onOpenURL { url in
            Task { await environment.receive([url]) }
        }
        .alert(
            L("Add to this device?"),
            isPresented: Binding(
                get: { !environment.pendingImport.isEmpty },
                set: { if !$0 { environment.cancelPendingImport() } }
            )
        ) {
            Button(L("Add and open")) { Task { await environment.confirmPendingImport() } }
            Button(L("Cancel"), role: .cancel) { environment.cancelPendingImport() }
        } message: {
            Text(L("Firelight will keep a copy in a library of files on this device. Your server is not changed, and you can switch back to it at any time."))
        }
        .alert(
            L("Files"),
            isPresented: Binding(
                get: { environment.importMessage != nil },
                set: { if !$0 { environment.importMessage = nil } }
            )
        ) {
            Button(L("OK"), role: .cancel) {}
        } message: {
            Text(verbatim: environment.importMessage ?? "")
        }
        .onContinueUserActivity(HandoffActivity.itemType) { activity in
            guard let payload = HandoffActivity.payload(from: activity.userInfo) else { return }
            // Only act on a handoff for the server we are actually signed into;
            // the same book id on another server is a different book.
            guard payload.serverID == environment.session.activeServer?.id else { return }
            handoffItemID = payload.itemID
        }
        .sheet(item: Binding(
            get: { handoffItemID.map { HandoffTarget(itemID: $0) } },
            set: { if $0 == nil { handoffItemID = nil } }
        )) { target in
            NavigationStack {
                ItemDetailView(itemID: target.itemID)
                    .navigationDestination(for: FacetSelection.self) { FacetItemsView(selection: $0) }
                    .navigationDestination(for: String.self) { ItemDetailView(itemID: $0) }
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button(L("Done")) { handoffItemID = nil }
                        }
                    }
            }
        }
        // A conflict outranks whatever else is on screen: nothing should move
        // the user's place while this is unanswered.
        .sheet(item: Binding(
            get: { environment.sync.pendingConflict },
            set: { _ in }
        )) { conflict in
            ConflictPromptView(conflict: conflict) { takeRemote in
                Task { await environment.sync.resolveConflict(takingRemote: takeRemote) }
            }
        }
    }
}

/// Identifies the handed-off item for a sheet.
private struct HandoffTarget: Identifiable {
    let itemID: String
    var id: String { itemID }
}

#Preview("Root — no server") {
    RootView()
        .environment(AppEnvironment.preview())
}
