import DesignSystem
import Persistence
import ReadAlongKit
import SwiftUI

extension AppEnvironment {
    /// The calibration the listener already gave the print follow-along, if any,
    /// so a foreword read aloud is not counted as text.
    var audioWindow: (start: Double, end: Double) {
        followAlong.edition?.audioWindow ?? (0, 1)
    }
}

/// A reading device's sheet from a book's page. It does one thing, named by
/// `purpose`: send the ebook, or read along. Everything else about the device
/// (pairing, the Wi-Fi address, the transcription server) lives in Settings,
/// one row away at the bottom.
struct CompanionSheet: View {
    let request: CompanionRequest
    let edition: EditionSet

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                DeviceView(device: request.device, edition: edition, purpose: request.purpose)
            }
            .navigationTitle(Text(verbatim: request.device.name))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button(L("Done")) { dismiss() } }
            }
        }
    }
}

/// One device: send the book (or, for a Kindle, its page map), or turn its
/// pages as the audiobook plays. The two devices share this screen because
/// they share the protocol; what differs is only how the book gets there.
private struct DeviceView: View {
    let device: CompanionDevice
    let edition: EditionSet
    let purpose: CompanionPurpose

    @Environment(AppEnvironment.self) private var environment

    /// How the book travels. Remembered, because the person who prefers
    /// Bluetooth should not have to say so on every book.
    @AppStorage("firelight.x4.sendRoute") private var routeRaw = Route.wifi.rawValue

    private enum Route: String, CaseIterable, Identifiable {
        case wifi
        case bluetooth

        var id: String { rawValue }
        var label: String { self == .wifi ? L("Wi-Fi") : L("Bluetooth") }
    }

    private var x4: X4ReadAlongController { environment.x4 }
    private var window: (start: Double, end: Double) { environment.audioWindow }
    private var isPaired: Bool { x4.radio.saved(for: device.radioKind) != nil }
    private var isKindle: Bool { device == .kindle }
    /// This device is the one being read along with; the other kind may be too.
    private var isReadingAlongHere: Bool { x4.isReadingAlong && x4.radio.active == device.radioKind }
    private var hasBoth: Bool { edition.audio != nil && edition.ebook != nil }

    /// Bluetooth needs a paired reader; without one the choice is not offered.
    private var route: Route {
        if isKindle { return .bluetooth }
        return isPaired ? (Route(rawValue: routeRaw) ?? .wifi) : .wifi
    }

    var body: some View {
        List {
            switch purpose {
            case .send: sendSection
            case .readAlong: readAlongSection
            }
            if hasBoth { pageSyncSection }
            settingsSection
        }
        .onAppear { loadReport() }
    }

    // MARK: - Sending

    private var sendSection: some View {
        Section {
            switch x4.transfer {
            case .idle, .failed, .done:
                if isPaired, !isKindle {
                    Picker(L("Send over"), selection: $routeRaw) {
                        ForEach(Route.allCases) { Text(verbatim: $0.label).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
                Button {
                    Task { await send() }
                } label: {
                    Label(isKindle ? L("Send the page map to Kindle") : L("Send to X4 Pro"), systemImage: "paperplane.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            case .preparing:
                ProgressView(L("Preparing the book…"))
            case .uploading(let fraction):
                ProgressView(value: fraction) { Text(L("Sending…")) }
            }
            sendOutcome
        } footer: {
            Text(sendFooter)
        }
    }

    private var sendFooter: String {
        if isKindle {
            return isPaired
                ? L("Open this book in Shelfbound on the Kindle and turn on Read along. The Kindle already has the book from your server; only the page map is sent.")
                : L("Pair the Kindle in its settings below first.")
        }
        return route == .wifi
            ? L("On the reader, open File Transfer and join the same network as this phone. If it hasn't been set up, scan its code in the reader's settings below.")
            : L("On the reader, open File Transfer, then Receive via Bluetooth. Wi-Fi is much faster.")
    }

    @ViewBuilder
    private var sendOutcome: some View {
        switch x4.transfer {
        case .done(let mapIncluded, let estimated):
            Label(L("Sent to the reader"), systemImage: "checkmark.circle.fill")
                .foregroundStyle(Palette.accent)
            if mapIncluded, let matches = x4.chapterMatches {
                Text(L("Matched \(matches.matched) of \(matches.total) chapters to the table of contents."))
                    .font(.footnote)
                    .foregroundStyle(Palette.secondaryText)
            }
            if !mapIncluded {
                Text(L("There is no audiobook to follow, so no map was made."))
                    .font(.footnote)
                    .foregroundStyle(Palette.secondaryText)
            } else if estimated {
                Text(L("The reader will turn pages by an estimate from the length of the text."))
                    .font(.footnote)
                    .foregroundStyle(Palette.secondaryText)
            }
        case .failed(let message):
            Text(message).font(.footnote).foregroundStyle(Palette.destructive)
        default:
            EmptyView()
        }
    }

    private func send() async {
        guard let ebook = edition.ebook else { return }
        do {
            let file = try await environment.ebookFile(for: ebook)
            if isKindle, let audio = edition.audio {
                await x4.sendMapToKindle(ebookFile: file, ebookItemID: ebook.id, audio: audio, window: window)
                return
            }
            switch route {
            case .wifi:
                await x4.send(ebookFile: file, title: ebook.title, audio: edition.audio, window: window)
            case .bluetooth:
                await x4.sendOverBluetooth(ebookFile: file, title: ebook.title, audio: edition.audio, window: window)
            }
        } catch {
            x4.resetTransfer()
        }
    }

    // MARK: - Reading along

    @ViewBuilder
    private var readAlongSection: some View {
        if !isPaired {
            Section {
                NavigationLink {
                    DeviceSettings(device: device)
                } label: {
                    Label(isKindle ? L("Pair your Kindle") : L("Pair your X4"), systemImage: "dot.radiowaves.left.and.right")
                }
            } footer: {
                Text(isKindle
                     ? L("Reading along uses Bluetooth. On the Kindle, open a book in Shelfbound and turn on Read along from its menu, then pair it here.")
                     : L("Reading along uses Bluetooth. On the reader, turn on Read Along in Settings and open a book, then pair it here."))
            }
        } else if isReadingAlongHere {
            Section {
                LabeledContent(L("Reader"), value: stateText)
                if let battery = x4.radio.status?.batteryPercent {
                    LabeledContent(L("Battery"), value: "\(battery)%")
                }
                if x4.radio.status?.flags.contains(.mapStale) == true {
                    Label(L("The reader has an older map. Send the book to it again for exact page turns."), systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Palette.destructive)
                }
                pageAgreementRow
                Button(L("Stop reading along"), role: .destructive) { x4.stopReadAlong() }
                notice
            }
        } else {
            Section {
                Button {
                    Task { await start() }
                } label: {
                    Label(L("Start reading along"), systemImage: "dot.radiowaves.left.and.right")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                notice
            } footer: {
                Text(isKindle
                     ? L("Open this book in Shelfbound on the Kindle and turn on Read along. Then play the audiobook as usual: the Kindle turns its pages to match, and turning a page on it moves the audio.")
                     : L("Open this book on the reader first. Then play the audiobook as usual: the reader turns its pages to match, and turning a page on the reader moves the audio."))
            }
        }
    }

    @ViewBuilder
    private var notice: some View {
        if let notice = x4.notice {
            Text(notice).font(.footnote).foregroundStyle(Palette.destructive)
        }
    }

    @ViewBuilder
    private var pageAgreementRow: some View {
        let tally = x4.pageAgreement
        switch tally.verdict {
        case .unknown:
            EmptyView()
        case .agrees:
            LabeledContent(L("Page check"), value: L("\(tally.agreed) of \(tally.checked) pages agree"))
        case .disagrees:
            Label(L("The reader's pages don't line up with the book text. Sync may be off."), systemImage: "exclamationmark.triangle")
                .foregroundStyle(Palette.destructive)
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
        await x4.startReadAlong(
            audio: audio, ebookFile: file, window: window, on: device.radioKind, ebookItemID: ebook.id)
    }

    // MARK: - Page sync, one screen away

    private var pageSyncSection: some View {
        Section {
            NavigationLink {
                X4SyncView(edition: edition)
            } label: {
                LabeledContent(L("Page sync"), value: syncSummary)
            }
        }
    }

    /// One word for where the map stands, so the row says it without a tap.
    private var syncSummary: String {
        switch x4.syncCheck {
        case .running, .waitingForServer: return L("Checking…")
        case .needsDownload: return L("Needs download")
        default: break
        }
        guard let report = x4.syncReport else { return L("Estimated") }
        switch report.verdict {
        case .verified: return L("Checked")
        case .approximate: return L("Approximate")
        case .notTheSameBook: return L("Doesn't match")
        }
    }

    private func loadReport() {
        // Read only: opening the sheet must not start a download.
        guard let ebook = edition.ebook, let audio = edition.audio,
              let file = environment.cachedEbookFile(for: ebook)
        else { return }
        x4.loadSyncReport(audio: audio, ebookFile: file, window: window)
    }

    // MARK: - Settings

    private var settingsSection: some View {
        Section {
            NavigationLink {
                DeviceSettings(device: device)
            } label: {
                LabeledContent {
                    Text(device.status(in: environment))
                        .foregroundStyle(Palette.secondaryText)
                } label: {
                    Label(L("Reader settings"), systemImage: "gearshape")
                }
            }
        }
    }
}
