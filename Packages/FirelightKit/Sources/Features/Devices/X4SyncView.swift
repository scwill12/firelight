import DesignSystem
import Persistence
import ReadAlongKit
import SwiftUI

/// Whether the page map for a book is exact, and the button that makes it so.
/// One screen away from the device sheet, because most books never need it:
/// the map is built when the book is sent, and this is where it is tested.
struct X4SyncView: View {
    let edition: EditionSet

    @Environment(AppEnvironment.self) private var environment

    private var x4: X4ReadAlongController { environment.x4 }
    private var window: (start: Double, end: Double) { environment.audioWindow }

    var body: some View {
        List { syncSection }
            .navigationTitle(Text(L("Page sync")))
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { loadReport() }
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
}
