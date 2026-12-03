import DesignSystem
import ReadAlongKit
import SwiftUI

/// How page maps get checked: automatically after a download, and by what
/// listens to the audiobook. Separate from pairing because most people set
/// the reader up once and never come here.
struct X4PageSyncSettingsView: View {
    @Environment(AppEnvironment.self) private var environment

    private var x4: X4ReadAlongController { environment.x4 }

    var body: some View {
        Form {
            checkingSection
            serverSection
        }
        .navigationTitle(Text(L("Page sync")))
        .navigationBarTitleDisplayMode(.inline)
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
}
