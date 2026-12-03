import DesignSystem
import DownloadKit
import Persistence
import ReaderKit
import SwiftUI

/// One item: its cover, what it is, and where you are in it.
///
/// Playback arrives in Phase 3 and reading in Phase 6, so this screen does not
/// pretend to offer either yet.
struct ItemDetailView: View {
    let itemID: String

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss
    @State private var item: LibraryItemSummary?
    /// The same book in every format the library has of it. An audiobook and
    /// its ebook are usually two items on the server, so this is what lets
    /// one page offer Play, Read and Send to Kindle together.
    @State private var edition: EditionSet?
    @State private var isLoading = true
    @State private var downloadError: String?
    @State private var isShowingReader = false
    @State private var isShowingExport = false
    @State private var isChoosingSend = false
    /// The second step of sending an ebook: to a share sheet, or to a device.
    @State private var isChoosingDestination = false
    @State private var isChoosingRead = false
    @State private var readStart: ReaderController.Start = .resume
    @State private var readsAlong = false
    @State private var isPreparingSend = false
    @State private var sendNotice: SendNotice?
    @State private var isShowingFollowAlong = false
    @State private var deviceRequest: CompanionRequest?
    @State private var isShowingAddToList = false
    @State private var isConfirmingRemoval = false
    @State private var shareFiles: StagedShare?
    @State private var isPreparingShare = false
    @State private var isDescriptionExpanded = false
    @State private var scrollOffset: CGFloat = 0

    /// Large enough to be the point of the page. The play button follows
    /// directly under it, so starting the book is still one tap from here.
    private static let coverWidth: CGFloat = 232
    private static let backdropHeight: CGFloat = 520
    /// A lone action should not stretch across the whole screen.
    private static let tileMaxWidth: CGFloat = 150

    var body: some View {
        Group {
            if let item, item.mediaType == "podcast" {
                PodcastShowView(item: item)
            } else if let item {
                content(item)
            } else if isLoading {
                LoadingStateView()
            } else {
                EmptyStateView(
                    systemImage: "questionmark.folder",
                    title: Text(L("Not in your library")),
                    message: Text(L("This item isn't in the cached library any more."))
                )
            }
        }
        .firelightPage()
        .navigationBarTitleDisplayMode(.inline)
        // Handoff: picking this up on another device lands on the same book.
        .userActivity(HandoffActivity.itemType, isActive: item != nil) { activity in
            guard let item, let serverID = environment.session.activeServer?.id else { return }
            activity.title = item.title
            activity.isEligibleForHandoff = true
            activity.addUserInfoEntries(from: HandoffActivity.userInfo(
                for: HandoffActivity.Payload(
                    serverID: serverID,
                    itemID: item.id,
                    position: environment.player.itemID == item.id ? environment.player.position : nil,
                    title: item.title
                )
            ))
        }
        .fullScreenCover(isPresented: $isShowingReader) {
            if let ebook = edition?.ebook ?? item {
                ReaderView(item: ebook, audio: edition?.audio, start: readStart, readsAlong: readsAlong)
            }
        }
        .sheet(isPresented: $isShowingExport) {
            if let ebook = edition?.ebook ?? item {
                ExportSheet(item: ebook)
            }
        }
        .sheet(item: $shareFiles) { staged in
            ShareSheet(items: staged.urls)
        }
        .toolbar {
            if let item, item.mediaType != "podcast" {
                ToolbarItem(placement: .topBarTrailing) {
                    if environment.session.isShowingDeviceLibrary {
                        // Lists are a server feature; here, the useful thing
                        // to do from a book's page is to put it away.
                        Button(role: .destructive) {
                            isConfirmingRemoval = true
                        } label: {
                            Label(L("Remove from this device"), systemImage: "trash")
                        }
                    } else if !environment.session.isShowingDemo {
                        Button {
                            isShowingAddToList = true
                        } label: {
                            Label(L("Add to list"), systemImage: "text.badge.plus")
                        }
                    }
                }
            }
        }
        .confirmationDialog(
            L("Delete this book from the device?"),
            isPresented: $isConfirmingRemoval,
            titleVisibility: .visible
        ) {
            Button(L("Remove"), role: .destructive) {
                guard let item else { return }
                Task {
                    // The audiobook and its ebook are separate files when
                    // they were added separately; "this book" means both.
                    for part in [edition?.audio, edition?.ebook].compactMap({ $0 }) + [item] {
                        await environment.removeFromDevice(itemID: part.id)
                    }
                    dismiss()
                }
            }
            Button(L("Cancel"), role: .cancel) {}
        } message: {
            Text(L("The files and your place in the book are deleted from this device. This can't be undone."))
        }
        .confirmationDialog(L("Read"), isPresented: $isChoosingRead, titleVisibility: .visible) {
            if let audio = edition?.audio {
                let place = textPlace(for: audio)
                if audio.isStarted {
                    Button {
                        openReader(.progression(place), along: false)
                    } label: {
                        Text(verbatim: "\(L("Start where the audiobook is")) · \(Int(place * 100))%")
                    }
                }
                Button(L("Read along with the audiobook")) {
                    openReader(.progression(audio.isStarted ? place : 0), along: true)
                }
            }
            Button(L("Continue where I left off")) { openReader(.resume, along: false) }
            Button(L("From the beginning")) { openReader(.beginning, along: false) }
            // Only devices the person has set up, so the list never offers
            // one that cannot be reached.
            ForEach(readingDevices) { device in
                Button(L("Read along on \(device.name)")) {
                    deviceRequest = CompanionRequest(device: device, purpose: .readAlong)
                }
            }
            Button(L("Cancel"), role: .cancel) {}
        } message: {
            Text(L("Read along turns the page as the audiobook plays. Start where the audiobook is opens the ebook at the same place, and you can switch either way from the reader."))
        }
        .confirmationDialog(L("Send"), isPresented: $isChoosingSend, titleVisibility: .visible) {
            Button(L("The ebook")) { chooseEbookDestination() }
            Button(L("The audiobook")) { Task { await send(audio: true, ebook: false) } }
            Button(L("Both")) { Task { await send(audio: true, ebook: true) } }
            Button(L("Cancel"), role: .cancel) {}
        } message: {
            Text(L("The ebook can go to a Kindle or anywhere else. The audiobook and both are shared as files."))
        }
        .confirmationDialog(L("Send the ebook to"), isPresented: $isChoosingDestination, titleVisibility: .visible) {
            Button(L("Kindle, Files or another app")) { isShowingExport = true }
            ForEach(readingDevices) { device in
                Button(device.name) {
                    deviceRequest = CompanionRequest(device: device, purpose: .send)
                }
            }
            Button(L("Cancel"), role: .cancel) {}
        }
        .alert(item: $sendNotice) { notice in
            switch notice {
            case .needsDownload:
                Alert(
                    title: Text(L("Download the audiobook first")),
                    message: Text(L("An audiobook can only be sent once it is on this device.")),
                    primaryButton: .default(Text(L("Download"))) {
                        if let audio = edition?.audio {
                            Task { downloadError = await environment.downloads.download(item: audio) }
                        }
                    },
                    secondaryButton: .cancel()
                )
            case .failed:
                Alert(
                    title: Text(L("Couldn't prepare the files")),
                    message: Text(L("Check your connection and try again.")),
                    dismissButton: .default(Text(L("OK")))
                )
            }
        }
        .sheet(isPresented: $isShowingAddToList) {
            if let item {
                // The audiobook's id when there is one, so a list holds the
                // item that plays.
                let target = edition?.primary ?? item
                AddToListSheet(itemID: target.id, libraryID: target.libraryID)
            }
        }
        .sheet(item: $deviceRequest) { request in
            if let edition { CompanionSheet(request: request, edition: edition) }
        }
        .sheet(isPresented: $isShowingFollowAlong) {
            if let item {
                FollowAlongSheet(itemID: edition?.audio?.id ?? item.id, title: item.title)
            }
        }
        .task {
            item = await environment.library.item(id: itemID)
            if let item { edition = await environment.library.edition(of: item) }
            isLoading = false
            // Following along belongs to the audiobook, wherever the page
            // was entered from.
            environment.followAlong.load(itemID: edition?.audio?.id ?? itemID)
        }
    }

    private func content(_ tapped: LibraryItemSummary) -> some View {
        let set = edition ?? EditionSet(item: tapped, companions: [])
        // The audiobook heads the page when there is one: Play, the progress
        // bar and the download all read from the item they belong to.
        let item = set.primary
        return ZStack(alignment: .top) {
            // Behind the scroll view, not inside it: inside, it started below
            // the navigation bar and drew a hard edge across the top. It is
            // moved by hand so it still scrolls away with the page.
            backdrop(item)
                .offset(y: -max(scrollOffset, 0))

            ScrollView {
                VStack(spacing: Spacing.l) {
                    hero(item, formats: set)
                    primaryButton(item, edition: set)
                    actionRow(item, edition: set)
                    feedback(item)
                    followAlongRow(item)
                    aboutSection(item)
                    chipSections(item)
                    details(item, ebook: set.ebook)
                    historyLink(item)
                }
                .padding(.bottom, Spacing.xxl)
                // Exactly the screen's width, never wider. A vertical scroll
                // view will pan sideways if any one child asks for more than
                // it was given, and on this page several can — a row of
                // chips, a long title in one unbreakable line. The page is the
                // width of the screen and anything that does not fit wraps.
                .containerRelativeFrame(.horizontal)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top
            } action: { _, newValue in
                scrollOffset = newValue
            }
        }
    }

    // MARK: - Hero

    /// The cover, blurred and faded into the page behind it. The page takes
    /// its colour from the book, which is most of what makes a book's own
    /// screen feel like it belongs to that book.
    private func backdrop(_ item: LibraryItemSummary) -> some View {
        CoverImage(itemID: item.id, title: item.title, cornerRadius: 0)
            .frame(height: Self.backdropHeight)
            .frame(maxWidth: .infinity)
            .blur(radius: 50, opaque: true)
            .saturation(1.15)
            .opacity(0.5)
            .overlay {
                LinearGradient(
                    colors: [.clear, Palette.background.opacity(0.6), Palette.background],
                    startPoint: .top, endPoint: .bottom
                )
            }
            .clipped()
            .ignoresSafeArea(edges: .top)
            .accessibilityHidden(true)
    }

    private func hero(_ item: LibraryItemSummary, formats: EditionSet) -> some View {
        VStack(spacing: Spacing.m) {
            CoverImage(itemID: item.id, title: item.title)
                .frame(width: Self.coverWidth, height: CoverArt.height(forWidth: Self.coverWidth))
                .shadow(
                    color: .black.opacity(Elevation.cardShadowOpacity * 1.6),
                    radius: Elevation.cardShadowRadius * 1.5,
                    y: Elevation.cardShadowY * 2
                )
                .overlay(alignment: .topLeading) {
                    ProgressBadge(item: item).padding(Spacing.s)
                }
                .padding(.top, Spacing.s)

            VStack(spacing: Spacing.xs) {
                Text(verbatim: item.displayTitle)
                    .font(Typography.heroTitle)
                    .foregroundStyle(Palette.primaryText)
                    .multilineTextAlignment(.center)
                    .lineLimit(4)

                if let note = item.editionNote {
                    Text(verbatim: note)
                        .font(Typography.caption.weight(.semibold))
                        .foregroundStyle(Palette.secondaryText)
                        .textCase(.uppercase)
                        .kerning(0.6)
                }

                if let line = seriesLine(item) ?? item.subtitle {
                    Text(verbatim: line)
                        .font(Typography.itemSubtitle)
                        .foregroundStyle(Palette.secondaryText)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                }
            }

            if let author = item.author {
                Text(verbatim: author)
                    .font(Typography.emphasisedBody)
                    .foregroundStyle(Palette.accent)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }

            formatBadges(formats, duration: item.duration)
        }
        .padding(.horizontal, Spacing.l)
        .frame(maxWidth: .infinity)
    }

    /// "Red Rising, Book 4".
    private func seriesLine(_ item: LibraryItemSummary) -> String? {
        guard let base = item.seriesBaseName ?? item.seriesName else { return nil }
        guard let sequence = item.seriesSequence else { return base }
        return L("\(base), Book \(FacetItemsView.sequenceText(sequence))")
    }

    /// "Audiobook · 9h 21m   Ebook · EPUB", so it is clear at a glance what
    /// this page holds.
    private func formatBadges(_ formats: EditionSet, duration: TimeInterval) -> some View {
        HStack(spacing: Spacing.m) {
            if formats.audio != nil {
                Label {
                    Text(verbatim: duration > 0 ? "\(L("Audiobook")) · \(Format.duration(duration))" : L("Audiobook"))
                } icon: {
                    Image(systemName: "headphones")
                }
            }
            if let ebook = formats.ebook {
                Label {
                    let format = ebook.ebookFormat?.uppercased() ?? ""
                    Text(verbatim: format.isEmpty ? L("Ebook") : "\(L("Ebook")) · \(format)")
                } icon: {
                    Image(systemName: "book.closed")
                }
            }
        }
        .font(Typography.caption)
        .foregroundStyle(Palette.secondaryText)
        .labelStyle(.titleAndIcon)
    }

    // MARK: - Actions

    /// One big button, and it knows how far through you are: the darker part
    /// is what you have already heard.
    @ViewBuilder
    private func primaryButton(_ item: LibraryItemSummary, edition: EditionSet) -> some View {
        if item.hasAudio {
            Button {
                Task { await environment.play(item: item) }
            } label: {
                HStack(spacing: Spacing.m) {
                    Image(systemName: "play.fill").font(.title3)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(item.isStarted ? L("Resume") : L("Play"))
                            .font(Typography.emphasisedBody)
                        if item.isStarted {
                            Text(L("\(Format.duration(item.remainingTime)) left"))
                                .font(Typography.caption)
                                .opacity(0.85)
                        } else if item.isFinished {
                            Text(L("Finished")).font(Typography.caption).opacity(0.85)
                        }
                    }
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 56)
                .background {
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Palette.accent
                            if item.isStarted {
                                Color.black.opacity(0.2)
                                    .frame(width: proxy.size.width * item.progressFraction)
                            }
                        }
                    }
                    .clipShape(Capsule())
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, Spacing.l)
            .accessibilityValue(item.isStarted ? Text(L("\(Int(item.progressFraction * 100)) percent through")) : Text(verbatim: ""))
        } else if edition.ebook != nil {
            Button {
                openReader(.resume, along: false)
            } label: {
                Label(L("Read"), systemImage: "book")
                    .font(Typography.emphasisedBody)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .background(Palette.accent, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, Spacing.l)
        }
    }

    /// Read, download and send, side by side where a thumb can reach them.
    @ViewBuilder
    private func actionRow(_ item: LibraryItemSummary, edition: EditionSet) -> some View {
        let showsRead = edition.ebook != nil && item.hasAudio
        let showsDownload = item.hasAudio && !environment.session.isShowingDeviceLibrary
        // Anything that can be sent: the ebook, or an audiobook to hand over.
        let showsSend = edition.ebook != nil || item.hasAudio

        if showsRead || showsDownload || showsSend {
            HStack(spacing: Spacing.s) {
                if showsRead {
                    actionTile(symbol: "book", title: L("Read")) { isChoosingRead = true }
                }
                if showsDownload { downloadTile(item) }
                if showsSend {
                    actionTile(symbol: "paperplane", title: isPreparingSend ? L("Preparing…") : L("Send")) {
                        sendTapped(item, edition: edition)
                    }
                    .disabled(isPreparingSend)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, Spacing.l)
        }
    }

    private func tileLabel(symbol: String, title: String, tint: Color = Palette.accent) -> some View {
        VStack(spacing: Spacing.xs) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(tint)
                .frame(height: 26)
            Text(verbatim: title)
                .font(Typography.caption)
                .foregroundStyle(Palette.primaryText)
                .lineLimit(1)
        }
        .frame(maxWidth: Self.tileMaxWidth, minHeight: 66)
        .background(
            Palette.elevatedBackground,
            in: RoundedRectangle(cornerRadius: Radius.medium, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Radius.medium, style: .continuous)
                .strokeBorder(Palette.separator)
        )
        .contentShape(RoundedRectangle(cornerRadius: Radius.medium, style: .continuous))
    }

    private func actionTile(symbol: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { tileLabel(symbol: symbol, title: title) }
            .buttonStyle(.plain)
    }

    @ViewBuilder
    private func downloadTile(_ item: LibraryItemSummary) -> some View {
        switch environment.downloads.state(forItemID: item.id) {
        case .notDownloaded, .failed:
            actionTile(symbol: "arrow.down.circle", title: L("Download")) {
                Task { downloadError = await environment.downloads.download(item: item) }
            }
        case .queued:
            tileLabel(symbol: "clock", title: L("Waiting…"), tint: Palette.secondaryText)
        case .downloading(let fraction), .paused(let fraction):
            Button {
                Task { await environment.downloads.remove(itemID: item.id) }
            } label: {
                VStack(spacing: Spacing.xs) {
                    ProgressView(value: fraction)
                        .progressViewStyle(.circular)
                        .tint(Palette.accent)
                        .frame(height: 26)
                    Text(L("Stop")).font(Typography.caption).foregroundStyle(Palette.primaryText)
                }
                .frame(maxWidth: Self.tileMaxWidth, minHeight: 66)
                .background(
                    Palette.elevatedBackground,
                    in: RoundedRectangle(cornerRadius: Radius.medium, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Radius.medium, style: .continuous)
                        .strokeBorder(Palette.separator)
                )
            }
            .buttonStyle(.plain)
        case .downloaded:
            // No delete here on purpose. A single tap beside Share, throwing
            // away hundreds of megabytes, is too easy to hit by mistake;
            // Storage is where downloads are managed, and a swipe there is
            // already a deliberate two-step gesture.
            Menu {
                Button {
                    Task { await prepareShare(item) }
                } label: {
                    Label(L("Share the downloaded files"), systemImage: "square.and.arrow.up")
                }
            } label: {
                tileLabel(symbol: "checkmark.circle.fill", title: L("Downloaded"))
            }
            .disabled(isPreparingShare)
        }
    }

    @ViewBuilder
    private func feedback(_ item: LibraryItemSummary) -> some View {
        if case .failed(let reason) = environment.downloads.state(forItemID: item.id) {
            Text(verbatim: reason)
                .font(Typography.caption)
                .foregroundStyle(Palette.destructive)
                .padding(.horizontal, Spacing.l)
        }
        if let downloadError {
            Text(verbatim: downloadError)
                .font(Typography.caption)
                .foregroundStyle(Palette.notice)
                .padding(.horizontal, Spacing.l)
        }
    }

    /// Copies the downloaded files somewhere a recipient can make sense of
    /// them, then hands them to the share sheet — AirDrop, Files, Messages,
    /// whatever the person has.
    private func openReader(_ start: ReaderController.Start, along: Bool) {
        readStart = start
        readsAlong = along
        isShowingReader = true
    }

    /// Where in the text the audiobook has got to: its place as a fraction,
    /// lined up through any calibration the listener has made.
    private func textPlace(for audio: LibraryItemSummary) -> Double {
        let window: AudioTextSync.Window = {
            guard let edition = environment.followAlong.edition, edition.isUsable, edition.isCalibrated
            else { return AudioTextSync.whole }
            return edition.audioWindow
        }()
        return AudioTextSync.textProgression(audioProgress: audio.progressFraction, window: window)
    }

    /// Devices that can take this book: set up, and only when there is an ebook.
    private var readingDevices: [CompanionDevice] {
        guard edition?.ebook != nil else { return [] }
        return CompanionDevice.setUp(in: environment)
    }

    /// The second tap of sending an ebook. With no device set up there is
    /// nothing to choose between, so it goes straight to the share sheet.
    private func chooseEbookDestination() {
        if readingDevices.isEmpty {
            isShowingExport = true
        } else {
            isChoosingDestination = true
        }
    }

    /// What Send does depends on what the title has.
    private func sendTapped(_ item: LibraryItemSummary, edition: EditionSet) {
        let hasEbook = edition.ebook != nil
        let hasAudio = item.hasAudio
        if hasEbook, hasAudio {
            isChoosingSend = true
        } else if hasEbook {
            chooseEbookDestination()
        } else {
            Task { await send(audio: true, ebook: false) }
        }
    }

    /// Gathers the files asked for and hands them to the share sheet.
    private func send(audio: Bool, ebook: Bool) async {
        guard let set = edition else { return }
        isPreparingSend = true
        defer { isPreparingSend = false }

        var sources: [URL] = []
        if audio, let audioItem = set.audio {
            let tracks = await environment.localAudioFiles(forItemID: audioItem.id)
            guard !tracks.isEmpty else {
                sendNotice = .needsDownload
                return
            }
            SharedDownload.clearStaged()
            guard let staged = try? SharedDownload.stage(title: audioItem.title, sources: tracks) else {
                sendNotice = .failed
                return
            }
            sources += staged
        } else {
            SharedDownload.clearStaged()
        }
        if ebook, let ebookItem = set.ebook {
            guard let file = try? await environment.ebookFile(for: ebookItem),
                  let staged = try? SharedDownload.stage(title: ebookItem.title, sources: [file])
            else {
                sendNotice = .failed
                return
            }
            sources += staged
        }
        guard !sources.isEmpty else { return }
        shareFiles = StagedShare(urls: sources)
    }

    private func prepareShare(_ item: LibraryItemSummary) async {
        isPreparingShare = true
        defer { isPreparingShare = false }

        let tracks = await environment.downloads.localTracks(forItemID: item.id, episodeID: nil)
        guard !tracks.isEmpty else { return }

        // Anything staged for an earlier share is a second copy of an
        // audiobook sitting in tmp; clear it before making another.
        SharedDownload.clearStaged()
        guard let urls = try? SharedDownload.stage(
            title: item.title,
            sources: tracks.map(\.url)
        ), !urls.isEmpty else { return }

        shareFiles = StagedShare(urls: urls)
    }

    /// Where to set up following along, for someone who has not pressed play
    /// yet. The same sheet is a tap away inside the player.
    @ViewBuilder
    private func followAlongRow(_ item: LibraryItemSummary) -> some View {
        if environment.followAlong.isEnabled, item.hasAudio {
            Button {
                isShowingFollowAlong = true
            } label: {
                LabeledContent {
                    Text(verbatim: followAlongValue(item))
                        .foregroundStyle(Palette.secondaryText)
                } label: {
                    Label(L("Following along"), systemImage: "book.pages")
                }
                .padding(.vertical, Spacing.s)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, Spacing.l)
        }
    }

    private func followAlongValue(_ item: LibraryItemSummary) -> String {
        guard environment.followAlong.edition?.isUsable == true,
              let edition = environment.followAlong.edition
        else { return L("Not set") }
        return edition.unit == .location
            ? L("\(edition.lastPosition) locations")
            : L("\(edition.lastPosition) pages")
    }

    // MARK: - About and details

    @ViewBuilder
    private func aboutSection(_ item: LibraryItemSummary) -> some View {
        if let summary = item.summary, !summary.isEmpty {
            let text = HTMLText.attributed(summary)
            let isLong = text.characters.count > 280
            VStack(alignment: .leading, spacing: Spacing.s) {
                Text(L("About"))
                    .font(Typography.sectionTitle)
                    .foregroundStyle(Palette.primaryText)
                Text(text)
                    .font(Typography.body)
                    .foregroundStyle(Palette.secondaryText)
                    .lineLimit(isDescriptionExpanded || !isLong ? nil : 6)
                    .animation(Motion.quick, value: isDescriptionExpanded)
                if isLong {
                    Button(isDescriptionExpanded ? L("Less") : L("More")) {
                        isDescriptionExpanded.toggle()
                    }
                    .font(Typography.emphasisedBody)
                    .foregroundStyle(Palette.accent)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Spacing.l)
        }
    }

    /// Authors, narrators, series and genres as things you can tap: each opens
    /// everything else the library has by them.
    @ViewBuilder
    private func chipSections(_ item: LibraryItemSummary) -> some View {
        let authors = FacetSplitting.values(of: item.author)
        let narrators = FacetSplitting.values(of: item.narrator)
        let series = item.seriesBaseName ?? item.seriesName
        VStack(alignment: .leading, spacing: Spacing.l) {
            chipGroup(L("Authors"), facet: .author, values: authors, symbol: "person.fill", tint: Palette.accent)
            chipGroup(L("Narrators"), facet: .narrator, values: narrators, symbol: "person.wave.2.fill", tint: Palette.accent)
            if let series, !series.isEmpty {
                let label = item.seriesSequence.map { "\(series) #\(FacetItemsView.sequenceText($0))" } ?? series
                chipGroup(L("Series"), facet: .series, values: [series], labels: [label], symbol: "square.stack.3d.up.fill", tint: Palette.ember)
            }
            chipGroup(L("Genres"), facet: .genre, values: item.genres, symbol: "theatermasks.fill", tint: Palette.secondaryText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Spacing.l)
    }

    @ViewBuilder
    private func chipGroup(
        _ title: String, facet: LibraryFacet, values: [String], labels: [String]? = nil,
        symbol: String, tint: Color
    ) -> some View {
        if !values.isEmpty {
            VStack(alignment: .leading, spacing: Spacing.s) {
                Text(verbatim: title)
                    .font(Typography.sectionTitle)
                    .foregroundStyle(Palette.primaryText)
                FlowLayout {
                    ForEach(Array(values.enumerated()), id: \.offset) { index, value in
                        NavigationLink(value: FacetSelection(facet: facet, value: value)) {
                            Label(labels?[index] ?? value, systemImage: symbol)
                                .font(Typography.itemSubtitle.weight(.medium))
                                .foregroundStyle(tint)
                                .padding(.horizontal, Spacing.m)
                                .padding(.vertical, Spacing.s)
                                .background(tint.opacity(0.12), in: Capsule())
                                .overlay(Capsule().strokeBorder(tint.opacity(0.25)))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func details(_ item: LibraryItemSummary, ebook: LibraryItemSummary?) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text(L("Details"))
                .font(Typography.sectionTitle)
                .foregroundStyle(Palette.primaryText)
                .padding(.bottom, Spacing.xs)
            VStack(spacing: 0) {
                // The full date when the server knew one, the year when that
                // is all it had. `publishedYear` is the last resort: a library
                // with no metadata at all still often has that.
                if let released = item.releasedAt, let precision = item.releasePrecision {
                    detailRow("calendar", L("Published"), Format.releaseDate(released, precision: precision))
                } else if let year = item.publishedYear.map(Format.publicationYear), !year.isEmpty {
                    detailRow("calendar", L("Published"), year)
                }
                if item.duration > 0 {
                    detailRow("clock", L("Length"), Format.duration(item.duration))
                }
                if item.numChapters > 0 {
                    detailRow("list.number", L("Chapters"), String(item.numChapters))
                }
                if let format = (ebook ?? item).ebookFormat, !format.isEmpty {
                    detailRow("book.closed", L("Ebook"), format.uppercased())
                }
                if item.sizeBytes > 0 {
                    detailRow("internaldrive", L("Size"), StorageFormatter.string(fromBytes: item.sizeBytes))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Spacing.l)
    }

    private func detailRow(_ symbol: String, _ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.m) {
            Image(systemName: symbol)
                .foregroundStyle(Palette.accent)
                .frame(width: 22)
                .accessibilityHidden(true)
            Text(verbatim: label)
                .font(Typography.body)
                .foregroundStyle(Palette.secondaryText)
            Spacer(minLength: Spacing.l)
            Text(verbatim: value)
                .font(Typography.body)
                .foregroundStyle(Palette.primaryText)
                .multilineTextAlignment(.trailing)
        }
        .padding(.vertical, Spacing.m)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Palette.separator).frame(height: 1)
        }
        .accessibilityElement(children: .combine)
    }

    private func historyLink(_ item: LibraryItemSummary) -> some View {
        NavigationLink {
            PositionHistoryView(itemID: item.id)
        } label: {
            Label(L("Listening history"), systemImage: "clock.arrow.circlepath")
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, Spacing.s)
        }
        .padding(.horizontal, Spacing.l)
    }
}

/// Why Send could not go ahead.
private enum SendNotice: Identifiable {
    case needsDownload, failed
    var id: String { self == .needsDownload ? "needsDownload" : "failed" }
}

/// The staged files, identified so a sheet can be driven from them.
struct StagedShare: Identifiable {
    let urls: [URL]
    var id: String { urls.map(\.lastPathComponent).joined() }
}
