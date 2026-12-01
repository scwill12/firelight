import ABSKit
import DemoKit
import DownloadKit
import DesignSystem
import LocalKit
import Nuke
import Observation
import Persistence
import PlaybackKit
import ReaderKit
import MediaPlayer
import SwiftUI
import UIKit
import SyncEngine

/// Everything the UI is allowed to reach for, in one injected object.
///
/// No singletons: `live()` builds the real graph, `preview()` builds an
/// in-memory one, and a test builds whatever it needs. Later phases add the
/// session store, the sync engine and the download manager here.
@MainActor
@Observable
public final class AppEnvironment {
    /// `nil` when the store could not be opened, which the Settings screen
    /// reports rather than hiding behind a crash.
    public let persistence: PersistenceController?
    public let persistenceFailureDetail: String?
    public let keychain: KeychainStore
    public let device: DeviceIdentity
    /// Which server and account the app is acting as.
    public let session: SessionController
    /// The library cache and the screens that read it.
    public let library: LibraryController
    /// Covers, and the credentials they need.
    public let coverProvider: CoverImageProvider
    /// The audio player.
    public let player: PlaybackController
    /// Every position change in the app goes through here.
    public let sync: ProgressSyncService
    /// Downloads and storage.
    public let downloads: DownloadsController
    /// Reading.
    public let reader: ReaderController
    /// Where the listener would be in the printed book.
    public let transcriber: TranscriberSettings
    /// Fetches ebooks so that a locked phone does not stall them.
    public let ebookDownloader = BackgroundEbookDownloader()
    /// Keeps sync checks going when the phone locks. Only the live environment has one.
    public private(set) var backgroundSync: BackgroundSync?
    public let followAlong: FollowAlongController

    /// Sending books to an X4 Pro and reading along on it.
    public let x4: X4ReadAlongController
    /// The tip jar. Unlocks nothing.
    public let tipJar = TipJar()
    /// Podcast shows, episodes and the Up Next queue.
    public let podcasts: PodcastController
    /// Playlists and collections.
    public let lists: ListsController
    /// Daily and yearly listening goals.
    public let goals: GoalsController
    /// The optional evening nudge to keep the streak going.
    public let fireReminder = FireReminderController()
    /// Sleep timer, dimmer screen and Fireside reader, as one switch.
    let windDown = WindDownController()
    /// Books and audiobooks the listener put on this device by hand.
    public let deviceLibrary: LocalLibrary
    /// Set when a file was opened in Firelight and the listener has not yet
    /// said where it should go. `RootView` asks.
    public var pendingImport: [URL] = []
    /// The result of the last import, for a one-time message.
    public var importMessage: String?
    /// Colours taken from the current cover, already contrast-checked.
    public private(set) var coverPalette: CoverPalette = .fallback
    /// Kids mode: a simplified library, locked behind the device passcode.
    public private(set) var isKidsMode: Bool = SharedState.isKidsModeEnabled
    /// Set once per launch, when this is the open to ask for a rating on.
    /// `RootView` does the asking: the prompt needs a scene, which this has
    /// not got, and it should land on a drawn library rather than a launch
    /// screen.
    public var shouldAskForReview = false
    private let reviewPrompts = ReviewPromptStore()

    public var servers: [ServerDescriptor] { session.servers }

    public init(
        persistence: PersistenceController?,
        persistenceFailureDetail: String? = nil,
        keychain: KeychainStore,
        device: DeviceIdentity
    ) {
        // Before the cover provider is built: its loader reads this when it
        // is constructed, so setting it afterwards is too late and a demo
        // shelf draws placeholders.
        CoverImageProvider.extraProtocolClasses = [DemoURLProtocol.self, DeviceLibraryURLProtocol.self]

        self.persistence = persistence
        self.persistenceFailureDetail = persistenceFailureDetail
        self.keychain = keychain
        self.device = device
        let session = SessionController(keychain: keychain, persistence: persistence)
        self.session = session
        self.library = LibraryController(session: session, persistence: persistence)
        self.coverProvider = CoverImageProvider(
            accessToken: {
                guard let server = session.activeServer else { return nil }
                return await session.factory.authStore(for: server.id).accessToken()
            },
            refreshAccessToken: {
                guard let server = session.activeServer else { return nil }
                return try? await session.factory.authStore(for: server.id).refreshAccessToken()
            }
        )
        self.player = PlaybackController(
            client: { session.client() },
            baseURL: { session.activeServer.flatMap { session.baseURL(for: $0.id) } },
            accessToken: {
                guard let server = session.activeServer else { return nil }
                return await session.factory.authStore(for: server.id).accessToken()
            }
        )
        self.sync = ProgressSyncService(
            persistence: persistence,
            client: { session.client() },
            serverID: { session.activeServer?.id }
        )
        self.goals = GoalsController(sync: self.sync)
        // In Application Support and *not* excluded from backup: unlike a
        // download, which the server can supply again, these files may be the
        // only copy the listener has.
        let supportDirectory = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.deviceLibrary = LocalLibrary(
            directory: supportDirectory.appendingPathComponent("Firelight/Device Library", isDirectory: true)
        )
        DeviceLibraryRegistry.register(self.deviceLibrary)
        self.downloads = DownloadsController(session: session, persistence: persistence)
        self.followAlong = FollowAlongController()
        self.transcriber = TranscriberSettings(keychain: keychain)
        self.x4 = X4ReadAlongController(
            player: self.player,
            chapters: { id in
                guard let client = session.client() else { return [] }
                return (try? await client.item(id: id, expanded: true).media?.chapters) ?? []
            }
        )
        self.lists = ListsController(client: { session.client() })
        self.podcasts = PodcastController(session: session, persistence: persistence)

        let sync = self.sync
        self.reader = ReaderController(
            session: session,
            persistence: persistence,
            sync: ReaderController.ProgressSyncServiceBridge(
                record: { itemID, location, progress in
                    await sync.record(
                        itemID: itemID,
                        currentTime: nil,
                        duration: nil,
                        ebookLocation: location,
                        ebookProgress: progress
                    )
                },
                latest: { itemID in
                    guard let position = await sync.latestPosition(itemID: itemID) else { return nil }
                    return (position.ebookLocation, position.ebookProgress)
                }
            )
        )

        wirePlaybackToJournal()
        wirePlaybackToDownloads()
        wireCoverCredentials()
        wireX4()
        downloads.onDownloaded = { [weak self] itemID in
            Task { @MainActor in await self?.x4.noteDownloaded(audioItemID: itemID) }
        }
    }

    /// Gives the X4 controller what it needs from the rest of the app. Done here,
    /// after everything exists, because the closures need `self`.
    private func wireX4() {
        x4.configure(
            edition: { [weak self] audioID in
                guard let self, let item = await library.item(id: audioID) else { return nil }
                let edition = await library.edition(of: item)
                guard let audio = edition.audio, let ebook = edition.ebook, audio.id == audioID,
                      ebook.ebookFormat.flatMap(EbookFormatDetector.format(forFileExtension:)) == .epub
                else { return nil }
                return X4ReadAlongController.Book(audio: audio, ebook: ebook)
            },
            ebookFile: { [weak self] item in
                guard let self else { throw CancellationError() }
                return try await ebookFile(for: item)
            },
            window: { [weak self] in self?.followAlong.edition?.audioWindow ?? (0, 1) },
            audioTracks: { [weak self] itemID in await self?.audioForSyncCheck(itemID: itemID) ?? [] },
            remoteTranscript: { [weak self] itemID, progress in
                guard let self, let client = transcriber.client() else { return nil }
                let sampled = !transcriber.wholeBook
                return try await client.waitForTranscript(itemID: itemID, sampled: sampled) { fraction in
                    Task { @MainActor in progress(fraction) }
                }
            },
            windowForItem: { itemID in
                // A calibrated book is checked against the part of the audio its text covers.
                guard let stored = ReadingEditionStore().edition(forItemID: itemID),
                      stored.startProgress >= 0, stored.endProgress <= 1, stored.startProgress < stored.endProgress
                else { return (0, 1) }
                return (stored.startProgress, stored.endProgress)
            },
            downloadAudio: { [weak self] audio in await self?.downloads.download(item: audio) }
        )
    }

    /// The audio files of a book for listening to, in play order: files on the
    /// phone if it has them, otherwise the server's own, with the token the
    /// player uses. A server that needs custom headers is only reachable once
    /// the book is downloaded, as `AVPlayer` cannot send them either.
    private func audioForSyncCheck(itemID: String) async -> [SpeechClipTranscriber.Track] {
        let onDevice = deviceLibrary.audioTracks(forItemID: itemID)
        if !onDevice.isEmpty {
            return onDevice.map { .init(url: $0.url, offset: $0.offset, duration: $0.duration) }
        }
        let demo = DemoMode.localTracks(forItemID: itemID)
        if !demo.isEmpty { return demo.map { .init(url: $0.url, offset: $0.offset, duration: $0.duration) } }
        let downloaded = await downloads.localTracks(forItemID: itemID, episodeID: nil)
        if !downloaded.isEmpty { return downloaded.map { .init(url: $0.url, offset: $0.offset, duration: $0.duration) } }

        guard let server = session.activeServer, let baseURL = session.baseURL(for: server.id),
              let client = session.client(),
              let tracks = try? await client.item(id: itemID, expanded: true).media?.tracks
        else { return [] }
        let token = await session.factory.authStore(for: server.id).accessToken()
        return tracks.compactMap { track in
            guard let path = track.contentUrl, let duration = track.duration,
                  let url = ABSEndpoint.mediaURL(baseURL: baseURL, contentPath: path, accessToken: token)
            else { return nil }
            return .init(url: url, offset: track.startOffset ?? 0, duration: duration)
        }
    }

    /// Covers live outside the API client, so they have to be told when the
    /// active connection changes rather than finding out by making a request.
    private func wireCoverCredentials() {
        session.onActiveConnectionChange = { [weak self] in
            await self?.refreshCoverCredentials()
        }
        // A new account has a different library behind it, and nothing else
        // asks for it: `start()` only runs at launch, so without this a first
        // sign-in showed an empty shelf until the user pulled to refresh.
        session.onActiveAccountChange = { [weak self] in
            guard let self else { return }
            await library.refresh()
            await downloads.reload()
            await lists.reload()
        }
    }

    /// Positions go to the journal before they go anywhere else, and a
    /// position that arrives from elsewhere moves the player only through the
    /// resolver.
    private func wirePlaybackToJournal() {
        let sync = self.sync
        let player = self.player

        let goals = self.goals
        let fireReminder = self.fireReminder
        player.onRecordPosition = { itemID, episodeID, currentTime, duration, listened in
            Task {
                await sync.record(
                    itemID: itemID,
                    episodeID: episodeID,
                    currentTime: currentTime,
                    duration: duration,
                    listenedSinceLast: listened
                )
                // Throttled inside, so this is cheap to call on every write.
                await goals.refresh()
                await fireReminder.noteListened()
            }
        }
        player.onSleepTimerEnded = { [weak self] in
            guard let self else { return }
            windDown.reconcile(timerActive: false, reader: reader)
        }
        player.onSessionBegan = { sync.beginSession() }
        player.onSessionEnded = { sync.endSession() }
        sync.onAdoptPosition = { position in
            player.applyRemotePosition(position)
        }
    }

    /// A downloaded book plays from disk, and knows where it was without
    /// asking the server.
    private func wirePlaybackToDownloads() {
        let downloads = self.downloads
        let deviceLibrary = self.deviceLibrary
        let sync = self.sync
        player.localTracksProvider = { itemID, episodeID in
            // A demo book is presented as already downloaded: AVPlayer does
            // not load through URLProtocol, so the bundle is how its audio
            // reaches the player. Real items fall straight through.
            let onDevice = deviceLibrary.audioTracks(forItemID: itemID)
            if !onDevice.isEmpty {
                return onDevice.map {
                    AudioEngine.ResolvedTrack(url: $0.url, offset: $0.offset, duration: $0.duration)
                }
            }
            let demo = DemoMode.localTracks(forItemID: itemID)
            if !demo.isEmpty {
                return demo.map {
                    AudioEngine.ResolvedTrack(url: $0.url, offset: $0.offset, duration: $0.duration)
                }
            }
            return await downloads.localTracks(forItemID: itemID, episodeID: episodeID)
        }
        player.offlinePositionProvider = { itemID in
            await sync.latestPosition(itemID: itemID)?.currentTime
        }
    }

    // MARK: - Files on this device

    /// Puts files in the on-device library, from a picker or from "Open in".
    ///
    /// The files may live somewhere the app only has temporary, scoped access
    /// to, so each is opened for the length of the copy and no longer.
    @discardableResult
    public func importFiles(_ urls: [URL]) async -> LocalImporter.Outcome {
        let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
        defer { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }

        let importer = LocalImporter(library: deviceLibrary) { url in
            guard let read = await EbookMetadataReader.read(fileURL: url) else { return nil }
            return LocalImporter.EbookMetadata(
                title: read.title, author: read.author, summary: read.summary, cover: read.cover
            )
        }
        let outcome = await importer.importFiles(urls)
        importMessage = Self.describe(outcome)
        if session.isShowingDeviceLibrary { await library.refresh() }
        return outcome
    }

    /// What to tell the listener about an import, in a sentence or two.
    static func describe(_ outcome: LocalImporter.Outcome) -> String {
        var parts: [String] = []
        if outcome.added.count == 1, let title = outcome.added.first?.title {
            parts.append(L("Added \(title) to this device."))
        } else if !outcome.added.isEmpty {
            parts.append(L("Added \(outcome.added.count) books to this device."))
        }
        if !outcome.skipped.isEmpty {
            parts.append(L("\(outcome.skipped.count) already here."))
        }
        if !outcome.failed.isEmpty {
            parts.append(L("\(outcome.failed.count) couldn't be added."))
        }
        return parts.isEmpty ? L("Nothing was added.") : parts.joined(separator: " ")
    }

    /// Takes files that were opened in Firelight. If the device library is
    /// what is showing they are added at once; otherwise the listener is asked
    /// first, because switching away from their server is not a thing to do
    /// to someone unannounced.
    public func receive(_ urls: [URL]) async {
        let supported = urls.filter { LocalImporter.kind(of: $0) != nil }
        guard !supported.isEmpty else {
            importMessage = L("Firelight can't open that kind of file.")
            return
        }
        if session.isShowingDeviceLibrary {
            await importFiles(supported)
        } else {
            pendingImport = supported
        }
    }

    /// Adds the held files and switches to the device library.
    public func confirmPendingImport() async {
        let urls = pendingImport
        pendingImport = []
        guard !urls.isEmpty else { return }
        _ = try? await session.startDeviceLibrary()
        await importFiles(urls)
        await library.refresh()
    }

    public func cancelPendingImport() { pendingImport = [] }

    /// The audio of a book as files on disk, wherever they came from: the
    /// device library, the sample library, or a download. Empty when the book
    /// has not been downloaded.
    public func localAudioFiles(forItemID itemID: String) async -> [URL] {
        let onDevice = deviceLibrary.audioTracks(forItemID: itemID)
        if !onDevice.isEmpty { return onDevice.map(\.url) }
        let demo = DemoMode.localTracks(forItemID: itemID)
        if !demo.isEmpty { return demo.map(\.url) }
        return await downloads.localTracks(forItemID: itemID, episodeID: nil).map(\.url)
    }

    public enum SendError: Error { case noEbook, notConnected }

    /// The ebook as a file, fetched if it is not already here. The same file
    /// the export screen and the reader use, so a book sent after being read
    /// is not downloaded twice.
    public func ebookFile(for item: LibraryItemSummary) async throws -> URL {
        if let local = deviceLibrary.ebookURL(itemID: item.id) { return local }
        guard let format = item.ebookFormat.flatMap(EbookFormatDetector.format(forFileExtension:)) else {
            throw SendError.noEbook
        }
        guard let client = session.client() else { throw SendError.notConnected }
        let destination = try ReaderController.cacheURL(itemID: item.id, format: format)
        if FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)) {
            return destination
        }
        // A background session first, so locking the phone does not stall it. If that cannot be used (the
        // token has gone stale, or the server wants something a background session cannot send), the
        // ordinary request below, which refreshes the token and sends everything the server needs.
        if let server = session.activeServer, let baseURL = session.baseURL(for: server.id) {
            let token = await session.factory.authStore(for: server.id).accessToken()
            if let url = ABSEndpoint.mediaURL(baseURL: baseURL, contentPath: "/api/items/\(item.id)/ebook", accessToken: token) {
                var request = URLRequest(url: url)
                for (name, value) in session.customHeaders(for: server.id) { request.setValue(value, forHTTPHeaderField: name) }
                do {
                    return try await ebookDownloader.fetch(request, to: destination)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // Fall through to the foreground download.
                }
            }
        }
        return try await client.downloadEbook(itemID: item.id, to: destination)
    }

    /// The ebook if it is already on this phone, without fetching it.
    public func cachedEbookFile(for item: LibraryItemSummary) -> URL? {
        if let local = deviceLibrary.ebookURL(itemID: item.id) { return local }
        guard let format = item.ebookFormat.flatMap(EbookFormatDetector.format(forFileExtension:)),
              let destination = try? ReaderController.cacheURL(itemID: item.id, format: format),
              FileManager.default.fileExists(atPath: destination.path(percentEncoded: false))
        else { return nil }
        return destination
    }

    /// Removes a book and its files from this device.
    public func removeFromDevice(itemID: String) async {
        try? deviceLibrary.remove(id: itemID)
        await library.refresh()
    }

    /// Builds the diagnostics report from what the app currently knows.
    ///
    /// Assembled here because this is the only place that can see all of it —
    /// and deliberately passed as plain counts, so nothing identifying can
    /// reach the report by accident.
    public func diagnosticsReport() async -> String {
        let checks = checker.run()
        return DiagnosticsReport.text(from: DiagnosticsReport.Input(
            appVersion: Bundle.main.shortVersion,
            build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0",
            systemVersion: UIDevice.current.systemVersion,
            deviceModel: device.label,
            serverCount: session.servers.count,
            serverVersions: session.activeServerVersion.map { [$0.description] } ?? [],
            activeAddressKind: session.activeAddress?.rawValue,
            isOffline: session.isOffline,
            libraryItemCount: library.itemCount,
            queuedProgressCount: sync.queuedCount,
            downloadCount: downloads.downloads.count,
            downloadBytes: downloads.totalBytes,
            appGroupAvailable: checks.first { $0.id == "appGroup" }?.outcome.didPass ?? false,
            keychainAvailable: checks.first { $0.id == "keychain" }?.outcome.didPass ?? false,
            databaseAvailable: checks.first { $0.id == "store" }?.outcome.didPass ?? false
        ))
    }

    /// Drains the queue and reconciles with the server. Called on launch, on
    /// reconnect and when the app comes back to the foreground.
    public func syncProgress() async {
        await sync.drain()
        windDown.reconcile(timerActive: player.sleepRemaining != nil, reader: reader)
        if let status = await sync.refreshStreak() {
            await fireReminder.update(status)
        }
        await goals.refresh(force: true)
        guard let client = session.client() else { return }
        if let progress = try? await client.myProgress() {
            await sync.reconcile(withServerProgress: progress)
        }
    }

    /// Opens the live connection, so another device's progress arrives at once.
    public func startLiveSync() async {
        guard let server = session.activeServer,
              let baseURL = session.baseURL(for: server.id),
              let token = await session.factory.authStore(for: server.id).accessToken()
        else { return }

        socketTask?.cancel()
        let headers = session.customHeaders(for: server.id)
        let sync = self.sync
        let library = self.library

        socketTask = Task { [weak self] in
            let client = ABSSocketClient(baseURL: baseURL, token: token, customHeaders: headers)
            self?.socketClient = client
            for await event in client.events() {
                switch event {
                case .progressUpdated(let progress):
                    guard let itemID = progress.libraryItemId else { continue }
                    await sync.receiveRemote(ProgressPosition(
                        itemID: itemID,
                        episodeID: progress.episodeId,
                        currentTime: progress.currentTime,
                        duration: progress.duration,
                        ebookLocation: progress.ebookLocation,
                        ebookProgress: progress.ebookProgress,
                        isFinished: progress.isFinished ?? false,
                        updatedAt: progress.lastUpdate ?? .now,
                        deviceID: "remote",
                        deviceLabel: "Another device"
                    ))
                case .libraryChanged:
                    await library.refresh()
                case .connected, .authenticated, .authenticationFailed, .disconnected:
                    break
                }
            }
        }
    }

    public func stopLiveSync() {
        socketTask?.cancel()
        socketTask = nil
        socketClient?.disconnect()
        socketClient = nil
    }

    @ObservationIgnored private var socketTask: Task<Void, Never>?
    @ObservationIgnored private var socketClient: ABSSocketClient?

    public func setKidsMode(_ enabled: Bool) {
        isKidsMode = enabled
        SharedState.isKidsModeEnabled = enabled
    }

    /// Opens an item in the player and tints the player from its cover.
    public func play(item: LibraryItemSummary) async {
        await updateCoverPalette(forItemID: item.id)
        followAlong.load(itemID: item.id)
        await player.open(itemID: item.id, title: item.title, author: item.author)
    }

    /// Takes the listener to a particular second of a book, opening it first
    /// when it is not the one already playing.
    ///
    /// Both `PlaybackController.seek` and `applyRemotePosition` do nothing
    /// unless that item is loaded, which is right for them — seeking a book
    /// you are not playing is meaningless. The history screens want the other
    /// behaviour: "take me there", which may mean opening the book first.
    /// Without this they looked tappable and silently did nothing.
    public func resume(itemID: String, at seconds: TimeInterval) async {
        if player.itemID != itemID {
            guard let item = await library.item(id: itemID) else { return }
            await play(item: item)
        }
        player.seek(to: seconds)
        Haptics.success()
    }

    /// Opens one podcast episode. The cover is the show's.
    public func play(episode: EpisodeSummary, showTitle: String) async {
        await updateCoverPalette(forItemID: episode.itemID)
        await player.open(
            itemID: episode.itemID,
            episodeID: episode.episodeID,
            title: episode.title,
            author: showTitle
        )
    }

    /// Loads the cover and derives a readable palette from it.
    ///
    /// Falls back silently: a cover that will not load is a reason to use the
    /// brand colours, not a reason to show an error.
    public func updateCoverPalette(forItemID itemID: String) async {
        guard let request = coverProvider.request(itemID: itemID) else {
            coverPalette = .fallback
            return
        }
        guard let response = try? await coverProvider.pipeline.image(for: request) else {
            coverPalette = .fallback
            return
        }
        let image = response
        coverPalette = await Task.detached(priority: .userInitiated) {
            CoverPaletteExtractor.palette(from: image)
        }.value
        player.artwork = Self.artwork(for: image)
    }

    /// Wraps a cover for the lock screen.
    ///
    /// `nonisolated` on purpose, and the reason is the whole point of this
    /// function. `MPMediaItemArtwork` calls its request handler on
    /// MediaPlayer's own queue, but a closure written inside a `@MainActor`
    /// method *inherits* that isolation — so Swift emits a runtime check that
    /// fails the moment MediaPlayer asks for the image, and the app is killed
    /// on the spot. That is what happened on every single play. Building the
    /// closure outside the actor leaves it with nothing to assert.
    ///
    /// The same trap caught the `AVPlayer` KVO handlers in `AudioEngine`: any
    /// closure handed to a framework that calls back on its own queue must be
    /// created somewhere non-isolated.
    nonisolated static func artwork(for image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    /// Loads what is on disk, finds a reachable address, then refreshes in the
    /// background. Cache first: the screen is drawn before the network is asked
    /// anything.
    public func start() async {
        await session.load()
        SharedState.serverCount = session.servers.count
        // Counted once per cold launch, and only for someone who has got as
        // far as a server — asking anyone else to rate Firelight would be
        // asking them to rate a sign-in screen.
        if !session.servers.isEmpty {
            shouldAskForReview = reviewPrompts.recordOpen()
        }
        await library.load()

        await session.connect()
        await refreshCoverCredentials()
        await syncProgress()
        await downloads.reload()
        await lists.reload()
        await library.refresh()
        await downloads.applySmartRules(candidates: await library.items())
        await startLiveSync()
    }

    /// Covers are fetched with the active server's token and proxy headers, so
    /// the pipeline has to be told whenever either changes.
    public func refreshCoverCredentials() async {
        coverProvider.update(await library.coverConfiguration())
    }

    public static func live() -> AppEnvironment {
        var controller: PersistenceController?
        var failure: String?
        do {
            controller = try PersistenceController.shared()
        } catch PersistenceError.appGroupUnavailable {
            failure = "The App Group isn't available to this build."
        } catch {
            failure = "The database couldn't be opened."
        }
        let environment = AppEnvironment(
            persistence: controller,
            persistenceFailureDetail: failure,
            keychain: KeychainStore(),
            device: DeviceIdentity.current()
        )
        // The system's launch handlers have to be registered before the app finishes launching, once, so
        // here and not in a screen. Previews and tests do not register them.
        let sync = BackgroundSync(controller: environment.x4)
        sync.register()
        environment.backgroundSync = sync
        return environment
    }

    public static func preview() -> AppEnvironment {
        AppEnvironment(
            persistence: try? PersistenceController.inMemory(),
            keychain: KeychainStore(accessGroup: nil),
            device: DeviceIdentity(id: "preview", label: "iPhone")
        )
    }

    public var checker: FoundationChecker {
        FoundationChecker(
            keychain: keychain,
            storeOpened: persistence != nil,
            storeFailureDetail: persistenceFailureDetail
        )
    }
}
