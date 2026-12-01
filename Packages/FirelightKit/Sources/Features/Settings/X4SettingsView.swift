import DesignSystem
import ReadAlongKit
import SwiftUI

/// Choosing an X4 Pro and saying how to reach it over Wi-Fi.
struct X4SettingsView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var host = ""
    @State private var isScanning = false
    @State private var scanFailed = false

    private var x4: X4ReadAlongController { environment.x4 }

    var body: some View {
        Form {
            readerSection
            connectingSection
            checkingSection
            wifiSection
            serverSection
        }
        .navigationTitle(Text(L("X4 Pro")))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $isScanning) {
            NavigationStack {
                ReaderCodeScanner { text in
                    isScanning = false
                    guard let found = X4ReaderCode.host(fromScanned: text) else {
                        scanFailed = true
                        return
                    }
                    host = found
                    x4.host = found
                    scanFailed = false
                    Task { await x4.checkReader() }
                }
                .ignoresSafeArea()
                .navigationTitle(Text(L("Scan the reader")))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) { Button(L("Cancel")) { isScanning = false } }
                }
            }
        }
        .onAppear { host = x4.host }
        .onDisappear { x4.radio.stopScan() }
    }

    private var readerSection: some View {
        Section {
            if let saved = x4.radio.saved {
                LabeledContent(L("Paired"), value: saved.name)
                Button(L("Forget this reader"), role: .destructive) { x4.radio.forget() }
            } else {
                Button {
                    x4.radio.scan()
                } label: {
                    Label(L("Look for a reader"), systemImage: "dot.radiowaves.left.and.right")
                }
                if x4.radio.state == .scanning, x4.radio.discovered.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text(L("Looking for the reader…"))
                            .foregroundStyle(Palette.secondaryText)
                    }
                }
                ForEach(x4.radio.discovered) { reader in
                    Button(reader.name) { x4.radio.pair(reader) }
                }
                if case .unavailable(let reason) = x4.radio.state {
                    Text(reason == .notAllowed
                         ? L("Allow Bluetooth for Firelight in Settings to find the reader.")
                         : L("Turn Bluetooth on to find the reader."))
                        .font(.footnote)
                        .foregroundStyle(Palette.secondaryText)
                }
            }
        } header: {
            Text(L("Bluetooth"))
        } footer: {
            Text(L("On the reader, turn on Read Along in Settings and open a book. It shows up here while the book is open."))
        }
    }

    private var connectingSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { x4.offersConnections },
                set: { x4.offersConnections = $0 }
            )) {
                Text(L("Offer to connect when I play"))
            }
        } footer: {
            Text(L("When a paired X4 is around and the book playing has an ebook, Firelight asks whether to connect. You can also connect and disconnect from the player at any time."))
        }
    }

    private var checkingSection: some View {
        Section {
            Toggle(L("Check the sync after a download"), isOn: Binding(
                get: { x4.checksAfterDownload },
                set: { x4.checksAfterDownload = $0 }
            ))
        } header: {
            Text(L("Sync"))
        } footer: {
            Text(L("When a book with an ebook finishes downloading, check its sync automatically. It runs while Firelight is open, or when iOS gives it time in the background, usually while the phone charges. Off by default."))
        }
    }

    private var serverSection: some View {
        @Bindable var settings = environment.transcriber
        return Section {
            TextField(L("Address"), text: $settings.address, prompt: Text(verbatim: "http://192.168.1.10:8787"))
                .textContentType(.URL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField(L("Token"), text: $settings.token)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button(L("Test connection")) { Task { await settings.test() } }
                .disabled(!settings.isConfigured || settings.testResult == .testing)
            switch settings.testResult {
            case .idle: EmptyView()
            case .testing: ProgressView()
            case .ok(let message): Text(message).font(.footnote).foregroundStyle(Palette.secondaryText)
            case .failed(let message): Text(message).font(.footnote).foregroundStyle(Palette.destructive)
            }
            Toggle(L("Exact page turns (transcribe the whole book)"), isOn: $settings.wholeBook)
        } header: {
            Text(L("Transcription server"))
        } footer: {
            Text(L("Optional. A server you run, such as the one in Firelight's tools folder, listens to the audiobook for you so the phone does not have to. If it is off or unreachable, the phone listens itself. The token is sent with every request, so use an http address only on your own network. Exact page turns need every word transcribed, which takes the server much longer than a quick check."))
        }
    }

    private var wifiSection: some View {
        Section {
            if ReaderCodeScanner.isAvailable {
                Button {
                    isScanning = true
                } label: {
                    Label(L("Scan the code on the reader"), systemImage: "qrcode.viewfinder")
                }
                if scanFailed {
                    Text(L("That code isn't a reader's address. Scan the one on the File Transfer screen."))
                        .font(.footnote)
                        .foregroundStyle(Palette.destructive)
                }
            }
            TextField(L("Address"), text: $host)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .onSubmit { x4.host = host }
            Button(L("Check connection")) {
                x4.host = host
                Task { await x4.checkReader() }
            }
            if let version = x4.checkedVersion {
                Label(version.isEmpty ? L("Reader reachable") : L("Reader reachable, firmware \(version)"), systemImage: "checkmark.circle")
                    .foregroundStyle(Palette.secondaryText)
            } else if x4.hostCheckFailed {
                Text(L("Can't reach the reader. Open File Transfer on it and join the same Wi-Fi network as this phone."))
                    .font(.footnote)
                    .foregroundStyle(Palette.destructive)
            }
        } header: {
            Text(L("Wi-Fi"))
        } footer: {
            Text(L("On the reader, open File Transfer and join your Wi-Fi. Then scan the code it shows. Books are sent over Wi-Fi while that screen is open."))
        }
    }
}
