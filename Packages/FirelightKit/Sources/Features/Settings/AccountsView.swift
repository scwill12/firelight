import ABSKit
import DemoKit
import DesignSystem
import LocalKit
import SwiftUI

/// Who is signed in, and to what.
///
/// The two lists that used to be separate sections of Settings — accounts and
/// servers — belong together: an account is only meaningful on a server, and
/// every action here (switch, sign out, add) is about the pair.
struct AccountsView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var isShowingAddServer = false

    var body: some View {
        List {
            Section {
                ForEach(environment.session.users) { user in
                    Button {
                        Task { await environment.session.switchTo(user: user) }
                    } label: {
                        LabeledContent {
                            if user.isActive {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(Palette.accent)
                                    .accessibilityLabel(Text(L("Signed in")))
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: Spacing.hair) {
                                Text(verbatim: user.username).foregroundStyle(Palette.primaryText)
                                Text(verbatim: serverName(for: user.serverID))
                                    .font(Typography.caption)
                                    .foregroundStyle(Palette.secondaryText)
                            }
                        }
                    }
                    .swipeActions {
                        Button(role: .destructive) {
                            Task { await environment.session.signOut(user: user) }
                        } label: {
                            Label(L("Sign out"), systemImage: "rectangle.portrait.and.arrow.right")
                        }
                    }
                }
                if environment.session.users.isEmpty {
                    Text(L("Not signed in")).foregroundStyle(Palette.secondaryText)
                }
            } header: {
                Text(L("Accounts"))
            } footer: {
                if environment.session.users.count > 1 {
                    Text(L("Tap an account to switch to it. Swipe to sign out."))
                }
            }

            Section {
                ForEach(environment.session.servers) { server in
                    NavigationLink {
                        ServerDetailView(server: server)
                    } label: {
                        VStack(alignment: .leading, spacing: Spacing.hair) {
                            Text(verbatim: server.displayName)
                            if server.id == environment.session.activeServer?.id, let line = statusLine(server) {
                                Label { Text(verbatim: line.text) } icon: { Image(systemName: line.symbol) }
                                    .font(Typography.caption)
                                    .foregroundStyle(line.isWarning ? Palette.notice : Palette.secondaryText)
                            }
                        }
                    }
                }
                Button {
                    isShowingAddServer = true
                } label: {
                    Label(L("Add a server"), systemImage: "plus")
                }
                if !hasDeviceLibrary {
                    Button {
                        Task { _ = try? await environment.session.startDeviceLibrary() }
                    } label: {
                        Label(L("Use files on this device"), systemImage: "iphone")
                    }
                }
            } header: {
                Text(L("Servers"))
            }
        }
        .firelightPage()
        .navigationTitle(Text(L("Accounts and servers")))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $isShowingAddServer) { OnboardingView(isFirstServer: false) }
    }

    private var hasDeviceLibrary: Bool {
        environment.session.servers.contains { DeviceLibrary.isDeviceLibrary(url: $0.remoteURL) }
    }

    private func serverName(for serverID: UUID) -> String {
        environment.session.servers.first { $0.id == serverID }?.displayName ?? ""
    }

    /// Nothing for the sample and on-device libraries: they have no address,
    /// and "Using the remote address" over a library on the phone is wrong.
    private func statusLine(_ server: ServerDescriptor) -> (text: String, symbol: String, isWarning: Bool)? {
        if DeviceLibrary.isDeviceLibrary(url: server.remoteURL) || DemoMode.isDemo(url: server.remoteURL) {
            return nil
        }
        switch environment.session.activeAddress {
        case .local: return (L("Using the local address"), "house", false)
        case .remote: return (L("Using the remote address"), "globe", false)
        case nil: return (L("Not connected"), "wifi.slash", true)
        }
    }
}
