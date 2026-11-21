import DesignSystem
import ConversionKit
import Persistence
import ReaderKit
import ReadiumShared
import SwiftUI

/// The reading surface, whichever viewer the file needs.
struct ReaderView: View {
    let item: LibraryItemSummary
    /// The audiobook of the same title, when there is one. Present, it is what
    /// makes "read along" and "listen from here" possible.
    var audio: LibraryItemSummary?
    var start: ReaderController.Start = .resume
    /// Open already following the audiobook, and start it playing.
    var readsAlong = false

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    @State private var isShowingSettings = false
    @State private var isShowingHighlights = false
    @State private var isShowingCatchMeUp = false
    @State private var isShowingChrome = true
    @State private var chromeTimer: Task<Void, Never>?
    /// The passage being saved as a highlight. Held as one value with its own
    /// identity: an identity made fresh on every read made the sheet think it
    /// was a different passage each time the screen redrew, so it came back
    /// after being saved.
    @State private var selection: SelectedPassage?

    private var reader: ReaderController { environment.reader }

    var body: some View {
        ZStack {
            background.ignoresSafeArea()
            content
            if isShowingChrome { chrome }
        }
        .statusBarHidden(!isShowingChrome)
        .task {
            await reader.open(item: item, start: start)
            if readsAlong, audio != nil {
                reader.startFollowing()
                await startAudioIfNeeded()
            }
            // The bars introduce themselves, then leave. Reading is the point
            // of this screen; a tap anywhere brings them back.
            scheduleChromeHide()
        }
        // Keeps the page in step with the audio for as long as that is on.
        .task(id: reader.followsAudio) { await followLoop() }
        .onChange(of: reader.pageCount) { reader.pdfPageCountKnown() }
        .onDisappear {
            chromeTimer?.cancel()
            Task { await reader.close() }
        }
        .sheet(isPresented: $isShowingSettings) { ReaderSettingsSheet() }
        .sheet(isPresented: $isShowingHighlights) { HighlightsSheet() }
        .sheet(isPresented: $isShowingCatchMeUp) { CatchMeUpSheet() }
        .sheet(item: $selection) { passage in
            AddHighlightSheet(text: passage.text) { color, note in
                Task {
                    await reader.addHighlight(text: passage.text, color: color, note: note, at: passage.locator)
                }
            }
        }
    }

    private var background: Color {
        guard let colors = reader.settings.theme.colors else { return Palette.background }
        return Color(.sRGB, red: colors.background.r, green: colors.background.g, blue: colors.background.b)
    }

    @ViewBuilder
    private var content: some View {
        switch reader.content {
        case .none:
            if reader.isOpening {
                LoadingStateView(title: Text(L("Opening…")))
            } else if let failure = reader.failure {
                ErrorStateView(message: Text(verbatim: failure)) {
                    Task { await reader.open(item: item) }
                }
            } else {
                EmptyStateView(
                    systemImage: "book",
                    title: Text(L("Nothing to read")),
                    message: Text(L("This item has no ebook file."))
                )
            }

        case .epub(let publication):
            EPUBReaderView(
                publication: publication,
                initialLocator: reader.initialLocator,
                settings: reader.settings,
                navigationRequest: reader.navigationRequest,
                onLocatorChange: { reader.locationChanged(locator: $0) },
                onSelection: { text, locator in
                    selection = SelectedPassage(text: text, locator: locator)
                },
                onTap: { toggleChrome() },
                highlightTitle: L("Highlight")
            )
            .ignoresSafeArea(edges: .bottom)

        case .pdf(let url):
            PDFReaderView(
                url: url,
                settings: reader.settings,
                currentPage: Binding(
                    get: { reader.currentPage },
                    set: { reader.pageChanged(to: $0) }
                ),
                pageCount: Binding(
                    get: { reader.pageCount },
                    set: { reader.pageCount = $0 }
                ),
                onSelection: { selection = SelectedPassage(text: $0, locator: nil) }
            )
            .ignoresSafeArea(edges: .bottom)
            .onTapGesture { toggleChrome() }

        case .converting(let progress):
            VStack(spacing: Spacing.m) {
                ProgressView(value: Self.fraction(of: progress))
                    .tint(Palette.accent)
                    .frame(maxWidth: 220)
                Text(verbatim: Self.label(for: progress))
                    .font(Typography.body)
                    .foregroundStyle(Palette.secondaryText)
                Text(L("Kindle books are converted once, then open instantly."))
                    .font(Typography.caption)
                    .foregroundStyle(Palette.secondaryText)
                    .multilineTextAlignment(.center)
            }
            .padding(Spacing.xl)
            .accessibilityElement(children: .combine)

        case .comic(let url):
            ComicPagerView(item: item, fileURL: url)

        case .unsupported(let format):
            EmptyStateView(
                systemImage: "doc.questionmark",
                title: Text(L("Can't open \(format) yet")),
                message: Text(L("CBR needs a RAR decoder that isn't bundled yet. Kindle formats arrive in a later version."))
            )
        }
    }

    // MARK: - Chrome

    @MainActor
    private func toggleChrome() {
        if isShowingChrome {
            chromeTimer?.cancel()
            withAnimation(Motion.quick) { isShowingChrome = false }
        } else {
            withAnimation(Motion.quick) { isShowingChrome = true }
            scheduleChromeHide()
        }
    }

    /// Hides the bars again after a moment, unless something the user opened
    /// from them is still on screen.
    @MainActor
    private func scheduleChromeHide() {
        chromeTimer?.cancel()
        chromeTimer = Task {
            try? await Task.sleep(for: Motion.chromeLinger)
            guard !Task.isCancelled else { return }
            guard !isShowingSettings, !isShowingHighlights, !isShowingCatchMeUp, selection == nil else { return }
            withAnimation(Motion.quick) { isShowingChrome = false }
        }
    }

    private var chrome: some View {
        VStack {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.down")
                }
                .accessibilityLabel(L("Close"))

                Spacer()

                Text(verbatim: reader.chapterTitle ?? reader.title)
                    .font(Typography.caption)
                    .lineLimit(1)

                Spacer()

                if audio != nil { audioMenu }

                if reader.canCatchMeUp {
                    Button { isShowingCatchMeUp = true } label: {
                        Image(systemName: "flame")
                    }
                    .accessibilityLabel(L("Catch me up"))
                }

                Button { isShowingHighlights = true } label: {
                    Image(systemName: "bookmark")
                }
                .accessibilityLabel(L("Highlights"))

                Button { isShowingSettings = true } label: {
                    Image(systemName: "textformat.size")
                }
                .accessibilityLabel(L("Reading settings"))
            }
            .padding(.horizontal, Spacing.l)
            .padding(.vertical, Spacing.s)
            .firelightGlass(in: Capsule())
            .padding(.horizontal, Spacing.m)

            Spacer()

            footer
        }
        .transition(.opacity)
    }

    private var footer: some View {
        VStack(spacing: Spacing.xs) {
            if reader.followsAudio {
                Label(L("Reading along with the audiobook"), systemImage: "headphones")
                    .font(Typography.caption.weight(.semibold))
                    .foregroundStyle(Palette.accent)
            } else if reader.followPausedByReader {
                Button {
                    reader.startFollowing()
                } label: {
                    Label(L("Following paused. Tap to follow the audiobook again."), systemImage: "headphones")
                        .font(Typography.caption.weight(.semibold))
                        .foregroundStyle(Palette.accent)
                }
            }
            ProgressView(value: reader.progression)
                .tint(Palette.accent)

            HStack {
                Text(verbatim: "\(Int(reader.progression * 100))%")
                Spacer()
                if let remaining = reader.timeRemaining {
                    Text(verbatim: L("\(Format.duration(remaining)) left"))
                } else {
                    // Honest: a figure needs evidence, and there isn't any yet.
                    Text(L("Time left appears as you read"))
                }
            }
            .font(Typography.caption)
            .foregroundStyle(Palette.secondaryText)
        }
        .padding(Spacing.m)
        .firelightGlass(in: RoundedRectangle(cornerRadius: Radius.medium, style: .continuous))
        .padding(.horizontal, Spacing.m)
        .padding(.bottom, Spacing.s)
    }
}

extension ReaderView {
    // MARK: - The audiobook

    /// The calibrated stretch of audio the text covers, when the listener has
    /// set one up for the print follow-along; the whole audiobook otherwise.
    private var audioWindow: AudioTextSync.Window {
        guard let edition = environment.followAlong.edition, edition.isUsable, edition.isCalibrated
        else { return AudioTextSync.whole }
        return edition.audioWindow
    }

    private var audioMenu: some View {
        Menu {
            Toggle(isOn: Binding(
                get: { reader.followsAudio },
                set: { isOn in
                    if isOn {
                        reader.startFollowing()
                        Task { await startAudioIfNeeded() }
                    } else {
                        reader.stopFollowing()
                    }
                }
            )) {
                Label(L("Read along with the audiobook"), systemImage: "text.book.closed")
            }
            Button {
                Task { await jumpToAudio() }
            } label: {
                Label(L("Go to where the audiobook is"), systemImage: "arrow.down.to.line")
            }
            Button {
                Task { await listenFromHere() }
            } label: {
                Label(L("Listen from here"), systemImage: "headphones")
            }
        } label: {
            Image(systemName: "headphones")
        }
        .accessibilityLabel(L("Audiobook"))
    }

    /// Plays the audiobook if it is not already playing.
    @MainActor
    private func startAudioIfNeeded() async {
        guard let audio else { return }
        if environment.player.itemID != audio.id {
            await environment.play(item: audio)
        } else if !environment.player.isPlaying {
            environment.player.play()
        }
    }

    /// Moves the audiobook to where the reader has got to, and plays.
    @MainActor
    private func listenFromHere() async {
        guard let audio else { return }
        let seconds = AudioTextSync.audioPosition(
            textProgression: reader.progression, duration: audio.duration, window: audioWindow
        )
        await environment.resume(itemID: audio.id, at: seconds)
        environment.player.play()
    }

    /// Moves the page to where the audiobook has got to.
    @MainActor
    private func jumpToAudio() async {
        guard let audio else { return }
        let loaded = environment.player.itemID == audio.id
        let position = loaded ? environment.player.position : audio.progressCurrentTime
        let duration = loaded ? environment.player.duration : audio.duration
        await reader.go(toProgression: AudioTextSync.textProgression(
            audioPosition: position, duration: duration, window: audioWindow
        ))
    }

    /// Two-second ticks while following and the audiobook is the thing
    /// playing. Paused audio does not move the page, which is what lets
    /// someone stop to read ahead.
    @MainActor
    private func followLoop() async {
        guard reader.followsAudio, let audio else { return }
        while !Task.isCancelled, reader.followsAudio {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            let player = environment.player
            guard player.itemID == audio.id, player.isPlaying, player.duration > 0 else { continue }
            await reader.followTick(audioProgress: player.position / player.duration, window: audioWindow)
        }
    }

    static func fraction(of progress: ConversionProgress) -> Double {
        switch progress {
        case .parsing: 0.1
        case .writing(let fraction): 0.1 + fraction * 0.8
        case .validating: 0.95
        case .finished: 1
        }
    }

    static func label(for progress: ConversionProgress) -> String {
        switch progress {
        case .parsing: L("Reading the book…")
        case .writing: L("Converting to EPUB…")
        case .validating: L("Checking the result…")
        case .finished: L("Done")
        }
    }
}

struct SelectedPassage: Identifiable {
    let id = UUID()
    let text: String
    /// Where it is, for an EPUB. A PDF has only the page.
    let locator: Locator?
}
