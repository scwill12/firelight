import ABSKit
import DemoKit
import DesignSystem
import DownloadKit
import LocalKit
import Persistence
import PlaybackKit
import SwiftUI

/// Settings.
///
/// Ordered by how often a thing is touched, not by which part of the code it
/// belongs to. The account comes first because it is what everything else is
/// for; then what changes while listening, then downloads, then the library
/// and the things that read from it; the rarely-opened — the app icon, the
/// support page, the diagnostics — go last. Anything someone does week in,
/// week out is a control on this screen rather than a screen behind it: the
/// skip lengths, smart rewind, Wi-Fi only.
public struct SettingsView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    @AppStorage(LibraryController.combineEditionsKey) private var combineEditions = true
    @State private var isShowingNewUser = false
    @State private var isShowingInvite = false

    public init() {}

    private var player: PlaybackController { environment.player }
    private var downloads: DownloadsController { environment.downloads }

    public var body: some View {
        NavigationStack {
            List {
                TipJarSection()
                accountSection
                listeningSection
                downloadsSection
                librarySection
                progressSection
                appearanceSection
                if environment.session.activeUser?.isAdmin == true { administrationSection }
                aboutSection
            }
            .firelightPage()
            .navigationTitle(Text(L("Settings")))
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L("Done")) { dismiss() }
                }
            }
            .sheet(isPresented: $isShowingNewUser) { NewUserView() }
            .sheet(isPresented: $isShowingInvite) { InviteSomeoneView() }
        }
        .tint(Palette.accent)
    }

    // MARK: - Account

    private var accountSection: some View {
        Section {
            NavigationLink {
                AccountsView()
            } label: {
                HStack(spacing: Spacing.m) {
                    avatar
                    VStack(alignment: .leading, spacing: Spacing.hair) {
                        Text(verbatim: environment.session.activeUser?.username ?? L("Not signed in"))
                            .font(Typography.emphasisedBody)
                            .foregroundStyle(Palette.primaryText)
                        Text(verbatim: serverLine)
                            .font(Typography.caption)
                            .foregroundStyle(Palette.secondaryText)
                    }
                }
                .padding(.vertical, Spacing.xs)
            }
        }
    }

    private var avatar: some View {
        let name = environment.session.activeUser?.username ?? "?"
        return Text(verbatim: String(name.prefix(1)).uppercased())
            .font(Typography.sectionTitle)
            .foregroundStyle(.white)
            .frame(width: 44, height: 44)
            .background(Palette.accent, in: Circle())
            .accessibilityHidden(true)
    }

    /// "Home server · connected", or "On this device".
    private var serverLine: String {
        guard let server = environment.session.activeServer else { return L("Add a server to begin") }
        if DeviceLibrary.isDeviceLibrary(url: server.remoteURL) { return L("Files on this device") }
        if DemoMode.isDemo(url: server.remoteURL) { return L("Sample library") }
        let state: String
        switch environment.session.activeAddress {
        case .local: state = L("on your network")
        case .remote: state = L("connected")
        case nil: state = L("Not connected").lowercased()
        }
        return "\(server.displayName) · \(state)"
    }

    // MARK: - Listening

    private var listeningSection: some View {
        Section {
            NavigationLink {
                EqualizerView()
            } label: {
                Label(L("Equalizer and voice"), systemImage: "slider.vertical.3")
            }

            Picker(selection: Binding(
                get: { player.skipInterval.backward },
                set: { player.setSkipInterval(SkipInterval(backward: $0, forward: player.skipInterval.forward)) }
            )) {
                ForEach(SkipInterval.options, id: \.self) { Text(verbatim: seconds($0)).tag($0) }
            } label: {
                Label(L("Skip Back"), systemImage: "gobackward")
            }

            Picker(selection: Binding(
                get: { player.skipInterval.forward },
                set: { player.setSkipInterval(SkipInterval(backward: player.skipInterval.backward, forward: $0)) }
            )) {
                ForEach(SkipInterval.options, id: \.self) { Text(verbatim: seconds($0)).tag($0) }
            } label: {
                Label(L("Skip Forward"), systemImage: "goforward")
            }

            Toggle(isOn: Binding(
                get: { player.smartRewind.isEnabled },
                set: { player.setSmartRewind(enabled: $0) }
            )) {
                Label(L("Smart rewind"), systemImage: "arrow.counterclockwise")
            }

            Picker(selection: Binding(
                get: { player.timeDisplay },
                set: { player.setTimeDisplay($0) }
            )) {
                Text(L("Whole book")).tag(TimeDisplay.book)
                Text(L("This chapter")).tag(TimeDisplay.chapter)
            } label: {
                Label(L("Show time for"), systemImage: "clock")
            }

            Toggle(isOn: Binding(
                get: { player.liveActivityPreference.isOn },
                set: { player.setLiveActivityPreference($0 ? .on : .off) }
            )) {
                Label(L("Lock screen control"), systemImage: "lock.rectangle")
            }
        } header: {
            Text(L("Listening"))
        } footer: {
            Text(L("Smart rewind steps back a little after a pause, more the longer it was. The lock screen control adds Firelight's own on top of the one iOS already shows."))
        }
    }

    private func seconds(_ value: TimeInterval) -> String {
        L("\(Int(value)) seconds")
    }

    // MARK: - Downloads

    private var downloadsSection: some View {
        Section {
            NavigationLink {
                StorageView()
            } label: {
                LabeledContent {
                    Text(verbatim: StorageFormatter.string(fromBytes: downloads.totalBytes))
                        .foregroundStyle(Palette.secondaryText)
                } label: {
                    Label(L("Downloads and storage"), systemImage: "internaldrive")
                }
            }
            Toggle(isOn: Binding(
                get: { downloads.rules.wifiOnly },
                set: { downloads.rules.wifiOnly = $0 }
            )) {
                Label(L("Download on Wi-Fi only"), systemImage: "wifi")
            }
            Toggle(isOn: Binding(
                get: { downloads.rules.isAutoDownloadEnabled },
                set: { downloads.rules.isAutoDownloadEnabled = $0 }
            )) {
                Label(L("Fetch the next book in a series"), systemImage: "square.stack.3d.down.right")
            }
            Toggle(isOn: Binding(
                get: { downloads.rules.isAutoRemoveEnabled },
                set: { downloads.rules.isAutoRemoveEnabled = $0 }
            )) {
                Label(L("Remove books once finished"), systemImage: "checkmark.circle")
            }
        } header: {
            Text(L("Downloads"))
        }
    }

    // MARK: - Library

    /// Which devices are ready, or that none are, so the row answers
    /// "is my reader set up?" without opening it.
    private var devicesSummary: String {
        let names = CompanionDevice.setUp(in: environment).map(\.name)
        return names.isEmpty ? L("None set up") : names.joined(separator: ", ")
    }

    private var librarySection: some View {
        Section {
            Toggle(isOn: $combineEditions) {
                Label(L("Combine audiobooks and ebooks"), systemImage: "books.vertical")
            }
            NavigationLink {
                FollowAlongSettingsView()
            } label: {
                LabeledContent {
                    Text(environment.followAlong.isEnabled ? L("On") : L("Off"))
                        .foregroundStyle(Palette.secondaryText)
                } label: {
                    Label(L("Follow along in print"), systemImage: "book.pages")
                }
            }
            NavigationLink {
                ReadingDevicesView()
            } label: {
                LabeledContent {
                    Text(devicesSummary)
                        .foregroundStyle(Palette.secondaryText)
                } label: {
                    Label(L("Reading devices"), systemImage: "e.square")
                }
            }
            NavigationLink {
                HardcoverSettingsView()
            } label: {
                Label(L("Hardcover"), systemImage: "books.vertical.circle")
            }
        } header: {
            Text(L("Library"))
        } footer: {
            Text(L("Combining shows an audiobook and its ebook as one title, with both on its page. Your server is not changed."))
        }
    }

    // MARK: - Progress

    private var progressSection: some View {
        Section {
            NavigationLink {
                GoalsView()
            } label: {
                Label(L("Goals"), systemImage: "target")
            }
            NavigationLink {
                StatsView()
            } label: {
                Label(L("Stats and Year in Books"), systemImage: "chart.bar")
            }
        } header: {
            Text(L("Your listening"))
        }
    }

    // MARK: - Appearance

    private var appearanceSection: some View {
        Section {
            NavigationLink {
                AppIconPicker()
            } label: {
                Label(L("App icon"), systemImage: "app.badge")
            }
            Button {
                environment.setKidsMode(true)
            } label: {
                Label(L("Turn on kids mode"), systemImage: "figure.child")
            }
        } header: {
            Text(L("Appearance and modes"))
        }
    }

    // MARK: - Administration

    private var administrationSection: some View {
        Section {
            NavigationLink {
                AdminView()
            } label: {
                Label(L("Server admin"), systemImage: "wrench.and.screwdriver")
            }
            Button {
                isShowingNewUser = true
            } label: {
                Label(L("Create a user"), systemImage: "person.fill.badge.plus")
            }
            Button {
                isShowingInvite = true
            } label: {
                Label(L("Invite someone"), systemImage: "envelope.badge")
            }
        } header: {
            Text(L("Server"))
        } footer: {
            Text(L("Create a user when you are with them. Invite someone to send a code they redeem themselves."))
        }
    }

    // MARK: - About

    private var aboutSection: some View {
        Section {
            NavigationLink {
                TroubleshootingView()
            } label: {
                Label(L("Troubleshooting"), systemImage: "stethoscope")
            }
            LabeledContent {
                Text(verbatim: Self.versionString).foregroundStyle(Palette.secondaryText)
            } label: {
                Text(L("Version"))
            }
        } header: {
            Text(L("About"))
        }
    }

    static var versionString: String {
        let bundle = Bundle.main
        let short = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        return "\(short) (\(build))"
    }
}

#Preview("Settings") {
    SettingsView().environment(AppEnvironment.preview())
}
