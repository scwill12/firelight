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
                if edition.audio != nil, edition.ebook != nil { syncSection }
                if edition.ebook != nil { sendSection }
                if edition.audio != nil, edition.ebook != nil { readAlongSection }
            }
            .navigationTitle(Text(L("X4 Pro")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button(L("Done")) { dismiss() } }
            }
            .onAppear { loadReport() }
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

    // MARK: - Checking the sync

    private var syncSection: some View {
        Section {
            switch x4.syncCheck {
            case .running(let done, let total, let matched, _):
                VStack(alignment: .leading, spacing: Spacing.s) {
                    ProgressView(value: total > 0 ? Double(done) / Double(total) : nil) {
                        Text(L("Listening to the audiobook…"))
                    }
                    if done > 0 {
                        Text(L("\(matched) of \(done) clips found in the book"))
                            .font(.footnote)
                            .foregroundStyle(Palette.secondaryText)
                    }
                    Text(L("You can lock the phone or leave Firelight. If the system stops the check, it carries on from where it was."))
                        .font(.footnote)
                        .foregroundStyle(Palette.secondaryText)
                }
                Button(L("Stop"), role: .cancel) { x4.cancelSyncCheck() }
            case .waitingForServer(let progress):
                ProgressView(value: progress) { Text(L("Your server is transcribing…")) }
                Button(L("Stop"), role: .cancel) { x4.cancelSyncCheck() }
            case .needsDownload:
                Text(L("This audiobook's audio can't be reached from here right now. Download it and the check will start when it arrives, even if you leave the app."))
                    .font(.footnote)
                    .foregroundStyle(Palette.secondaryText)
                Button {
                    if let audio = edition.audio { Task { await x4.downloadThenCheck(audio: audio) } }
                } label: {
                    Label(L("Download, then check"), systemImage: "arrow.down.circle")
                }
            case .idle, .failed, .finished:
                if let report = x4.syncReport { reportRows(report) }
                if let audio = edition.audio, x4.queuedChecks.contains(audio.id) {
                    Label(L("Waiting in line to be checked"), systemImage: "clock")
                        .foregroundStyle(Palette.secondaryText)
                }
                if let done = x4.interruptedClips {
                    Text(L("A check was interrupted after \(done) clips. It carries on from there."))
                        .font(.footnote)
                        .foregroundStyle(Palette.secondaryText)
                    Button {
                        Task { await check() }
                    } label: {
                        Label(L("Resume the check"), systemImage: "play.circle")
                    }
                    Button(L("Start over"), role: .destructive) {
                        Task { await check(startOver: true) }
                    }
                } else {
                    Button {
                        Task { await check() }
                    } label: {
                        Label(
                            x4.syncReport == nil ? L("Check the sync") : L("Check again"),
                            systemImage: "waveform.badge.magnifyingglass"
                        )
                    }
                }
                if case .failed(let message) = x4.syncCheck {
                    Text(message).font(.footnote).foregroundStyle(Palette.destructive)
                }
            }
        } header: {
            Text(L("Sync"))
        } footer: {
            Text(environment.transcriber.isConfigured
                 ? L("Your transcription server listens to the audiobook and sends back its words; Firelight sends it only the book's ID. If it cannot, this phone listens to short clips itself, and nothing is recorded or sent anywhere. Either way the page map is built here from where the words fall in the ebook.")
                 : L("Firelight listens to short clips of the audiobook on this phone, finds the words in the ebook, and builds the page map from where they are. Nothing is recorded or sent anywhere. A book takes a few minutes."))
        }
    }

    @ViewBuilder
    private func reportRows(_ report: AlignmentReport) -> some View {
        let wordByWord = report.wordsTotal != nil
        switch report.verdict {
        case .verified:
            Label(wordByWord ? L("Checked word by word") : L("Checked against the narration"), systemImage: "checkmark.seal.fill")
                .foregroundStyle(Palette.accent)
        case .approximate:
            Label(
                wordByWord ? L("Built word by word, with gaps") : L("Built from the narration, with some checks missed"),
                systemImage: "exclamationmark.triangle"
            )
        case .notTheSameBook:
            Label(L("Doesn't match this ebook"), systemImage: "xmark.octagon")
                .foregroundStyle(Palette.destructive)
        }
        if let matched = report.wordsMatched, let total = report.wordsTotal, report.verdict != .notTheSameBook {
            Text(L("\(matched) of \(total) words matched to the narration"))
                .font(.footnote)
                .foregroundStyle(Palette.secondaryText)
        }
        if wordByWord, let median = report.medianErrorMs, let worst = report.worstErrorMs, report.verdict != .notTheSameBook {
            let typical = String(format: "%.1f", Double(median) / 1000)
            let far = String(format: "%.1f", Double(worst) / 1000)
            Text(L("Stretches hidden from the map were placed within \(far) s, typically \(typical) s."))
                .font(.footnote)
                .foregroundStyle(Palette.secondaryText)
        } else if let median = report.medianErrorMs, let worst = report.worstErrorMs, report.verdict != .notTheSameBook {
            let typical = Int((median + 500) / 1000)
            let far = Int((worst + 500) / 1000)
            Text(report.verdict == .verified
                 ? L("Clips held back from the map landed within \(far) s of where it says, typically \(typical) s.")
                 : L("The worst clip held back from the map was \(far) s out, typically \(typical) s."))
                .font(.footnote)
                .foregroundStyle(Palette.secondaryText)
        }
        if report.verdict == .notTheSameBook {
            Text(L("Too little of the audio was found in the text. It may be a different edition, an abridged recording, or a book with little spoken text. Pages will follow an estimate."))
                .font(.footnote)
                .foregroundStyle(Palette.secondaryText)
        } else {
            Text(L("Send the book to the reader again to use the checked map."))
                .font(.footnote)
                .foregroundStyle(Palette.secondaryText)
        }
    }

    private func check(startOver: Bool = false) async {
        guard let ebook = edition.ebook, let audio = edition.audio else { return }
        guard let file = try? await environment.ebookFile(for: ebook) else {
            return
        }
        if startOver {
            x4.restartSyncCheck(audio: audio, ebookFile: file, window: window)
        } else {
            x4.checkSync(audio: audio, ebookFile: file, window: window)
        }
    }

    private func loadReport() {
        // Read only: opening the sheet must not start a download.
        guard let ebook = edition.ebook, let audio = edition.audio,
              let file = environment.cachedEbookFile(for: ebook)
        else { return }
        x4.loadSyncReport(audio: audio, ebookFile: file, window: window)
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
                if x4.radio.status?.flags.contains(.mapStale) == true {
                    Label(L("The reader has an older map. Send the book to it again for exact page turns."), systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Palette.destructive)
                }
                pageAgreementRow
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
        await x4.startReadAlong(audio: audio, ebookFile: file, window: window)
    }
}
