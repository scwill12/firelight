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
            ReaderPairingSection(kind: .x4)
            wifiSection
            Section {
                NavigationLink {
                    X4PageSyncSettingsView()
                } label: {
                    Label(L("Page sync"), systemImage: "waveform.badge.magnifyingglass")
                }
            }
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
