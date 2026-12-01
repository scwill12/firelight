import DesignSystem
import Persistence
import ReadAlongKit
import SwiftUI

/// Sending a book to an X4 Pro and reading along on it, from the book's page.
struct X4Sheet: View {
    let edition: EditionSet

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    private var x4: X4ReadAlongController { environment.x4 }

    /// The calibration the listener already gave the print follow-along, if any,
    /// so a foreword read aloud is not counted as text.
    private var window: (start: Double, end: Double) {
        environment.followAlong.edition?.audioWindow ?? (0, 1)
    }

    var body: some View {
        NavigationStack {
            List {
                readerSection
                if edition.ebook != nil { sendSection }
                if edition.audio != nil, edition.ebook != nil { readAlongSection }
            }
            .navigationTitle(Text(L("X4 Pro")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button(L("Done")) { dismiss() } }
            }
        }
    }

    // MARK: - Reader

    private var readerSection: some View {
        Section {
            NavigationLink {
                X4SettingsView()
            } label: {
                LabeledContent {
                    Text(x4.radio.saved?.name ?? L("Not set up"))
                        .foregroundStyle(Palette.secondaryText)
                } label: {
                    Label(L("Reader"), systemImage: "e.square")
                }
            }
        }
    }

    // MARK: - Sending

    private var sendSection: some View {
        Section {
            switch x4.transfer {
            case .idle, .failed, .done:
                Button {
                    Task { await send(overBluetooth: false) }
                } label: {
                    Label(L("Send over Wi-Fi"), systemImage: "wifi")
                }
                Button {
                    Task { await send(overBluetooth: true) }
                } label: {
                    Label(L("Send over Bluetooth"), systemImage: "dot.radiowaves.left.and.right")
                }
                .disabled(x4.radio.saved == nil)
            case .preparing:
                ProgressView(L("Preparing the book…"))
            case .uploading(let fraction):
                ProgressView(value: fraction) { Text(L("Sending…")) }
            }
            switch x4.transfer {
            case .done(let mapIncluded, let estimated):
                if mapIncluded, let matches = x4.chapterMatches {
                    Text(L("Matched \(matches.matched) of \(matches.total) chapters to the table of contents."))
                        .font(.footnote)
                        .foregroundStyle(Palette.secondaryText)
                }
                Text(mapIncluded
                     ? (estimated
                        ? L("Sent. The reader will turn pages by an estimate from the length of the text.")
                        : L("Sent."))
                     : L("Sent. There is no audiobook to follow, so no map was made."))
                    .font(.footnote)
                    .foregroundStyle(Palette.secondaryText)
            case .failed(let message):
                Text(message).font(.footnote).foregroundStyle(Palette.destructive)
            default:
                EmptyView()
            }
        } header: {
            Text(L("Book"))
        } footer: {
            Text(L("Wi-Fi: on the reader, open File Transfer and join the same network as this phone, then scan its code in Settings. Bluetooth: on the reader, open File Transfer, then Receive via Bluetooth. Wi-Fi is much faster."))
        }
    }

    private func send(overBluetooth: Bool) async {
        guard let ebook = edition.ebook else { return }
        do {
            let file = try await environment.ebookFile(for: ebook)
            if overBluetooth {
                await x4.sendOverBluetooth(ebookFile: file, title: ebook.title, audio: edition.audio, window: window)
            } else {
                await x4.send(ebookFile: file, title: ebook.title, audio: edition.audio, window: window)
            }
        } catch {
            x4.resetTransfer()
        }
    }

    // MARK: - Reading along

    private var readAlongSection: some View {
        Section {
            if x4.isReadingAlong {
                LabeledContent(L("Reader"), value: stateText)
                if let battery = x4.radio.status?.batteryPercent {
                    LabeledContent(L("Battery"), value: "\(battery)%")
                }
                Button(L("Stop reading along"), role: .destructive) { x4.stopReadAlong() }
            } else {
                Button {
                    Task { await start() }
                } label: {
                    Label(L("Read along on the reader"), systemImage: "dot.radiowaves.left.and.right")
                }
                .disabled(x4.radio.saved == nil)
            }
            if let notice = x4.notice {
                Text(notice).font(.footnote).foregroundStyle(Palette.destructive)
            }
        } header: {
            Text(L("Read along"))
        } footer: {
            Text(L("Play the audiobook as usual. The reader turns its pages to match, and turning a page on the reader moves the audio."))
        }
    }

    private var stateText: String {
        switch x4.radio.state {
        case .connected: L("Reader connected")
        case .connecting, .scanning: L("Looking for the reader…")
        case .unavailable: L("Bluetooth is unavailable")
        case .idle: L("Not connected")
        }
    }

    private func start() async {
        guard let ebook = edition.ebook, let audio = edition.audio else { return }
        guard let file = try? await environment.ebookFile(for: ebook) else { return }
        await x4.startReadAlong(audio: audio, ebookFile: file, window: window)
    }
}
