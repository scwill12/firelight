import Foundation
import ABSKit
import Observation
import Persistence
import PlaybackKit
import ReadAlongKit
import ReaderKit
#if canImport(UIKit)
import UIKit
#endif

/// Sending books to an X4 Pro and reading along on it.
///
/// Two separate jobs that share one reader. **Sending** goes over Wi-Fi to the
/// reader's File Transfer server: the EPUB, and beside it the alignment map for
/// the audiobook it goes with. **Reading along** is Bluetooth, and lasts as
/// long as the audiobook is playing and the reader has the book open.
///
/// Nothing leaves the phone except to the reader, and nothing is logged beyond
/// what the person sees here.
@MainActor
@Observable
public final class X4ReadAlongController {
    public enum Transfer: Equatable, Sendable {
        case idle
        case preparing
        case uploading(Double)
        case done(mapIncluded: Bool, estimated: Bool)
        case failed(String)
    }

    public private(set) var transfer: Transfer = .idle
    public private(set) var isReadingAlong = false
    /// Something the person should know about the live session, or nil.
    public private(set) var notice: String?
    /// Firmware version of the reader that last answered, from the connection check.
    public private(set) var checkedVersion: String?
    public private(set) var hostCheckFailed = false
    public private(set) var searchTimedOut = false
    /// How many audiobook chapters were matched to the ebook's table of contents in the last map, and how many there were.
    public private(set) var chapterMatches: (matched: Int, total: Int)?

    /// Where the words that checked the sync came from.
    public enum SyncSource: String, Sendable, Equatable {
        case onDevice
        case server
    }

    /// Listening to the audiobook to make the map exact, and testing it.
    public enum SyncCheck: Equatable, Sendable {
        case idle
        case running(done: Int, total: Int, matched: Int, source: SyncSource)
        /// A server is still transcribing; `progress` is its own, 0 to 1.
        case waitingForServer(progress: Double)
        case finished(AlignmentReport, SyncSource)
        case failed(String)
        /// Nothing can reach this book's audio right now; downloading it would let it be checked.
        case needsDownload
    }

    /// What the app's background support needs to hear about a check, so a check can carry on
    /// after the phone locks. Kept as closures: the controller knows nothing about the system's API.
    public struct BackgroundHooks {
        public var begin: @MainActor (_ title: String) -> Void
        public var report: @MainActor (_ done: Int, _ total: Int, _ subtitle: String) -> Void
        public var end: @MainActor (_ success: Bool) -> Void
        /// Ask the system for time later, to carry on queued checks that were cut off.
        public var scheduleLater: @MainActor () -> Void

        public init(
            begin: @escaping @MainActor (String) -> Void,
            report: @escaping @MainActor (Int, Int, String) -> Void,
            end: @escaping @MainActor (Bool) -> Void,
            scheduleLater: @escaping @MainActor () -> Void
        ) {
            self.begin = begin
            self.report = report
            self.end = end
            self.scheduleLater = scheduleLater
        }
    }

    /// How the pages the reader has drawn compare with the phone's own text.
    public private(set) var pageAgreement = PageAgreement()

    public private(set) var syncCheck: SyncCheck = .idle
    /// Books waiting to be checked, in order. Saved, so the list survives the app being closed.
    public private(set) var queuedChecks: [String] = []
    /// How many clips an interrupted check had already listened to, when there is one to resume.
    public private(set) var interruptedClips: Int?
    @ObservationIgnored public var backgroundHooks: BackgroundHooks?
    /// The saved result for the book on the sheet, or nil if it has never been checked.
    public private(set) var syncReport: AlignmentReport?

    /// An audiobook and the ebook of the same title: what read-along needs.
    public struct Book: Sendable, Equatable {
        public let audio: LibraryItemSummary
        public let ebook: LibraryItemSummary
    }

    public enum Connection: Equatable, Sendable {
        /// Not reading along.
        case off
        case searching
        case connected
        /// Looked for a while and the reader did not answer.
        case notFound
    }

    /// The book playing now, if it has an ebook to read along with.
    public private(set) var eligibleBook: Book?
    /// A question for the listener: connect to the X4 for this book?
    public private(set) var offer: Book?
    /// Something that just happened and is worth a line, such as "Moved the X4".
    public private(set) var note: String?
    /// Counts notes, so the interface can answer each with a tap of haptics.
    public private(set) var noteCount = 0

    public let radio: X4Radio

    /// What the Kindle needs to be sent if it says it has no map. Set when a
    /// session starts; the map goes once per session, so a transfer that
    /// fails does not loop.
    private var kindleMapSource: (file: URL, itemID: String, audio: LibraryItemSummary, window: (start: Double, end: Double))?
    private var kindleMapAutoSent = false

    public var connection: Connection {
        guard isReadingAlong else { return .off }
        if radio.state == .connected { return .connected }
        return searchTimedOut ? .notFound : .searching
    }

    /// Whether to ask, when a book with an ebook starts playing and a reader is paired.
    public var offersConnections: Bool {
        get { defaults.object(forKey: Self.offerKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Self.offerKey) }
    }

    /// Start a sync check when a book finishes downloading. Off unless the listener turns it on.
    public var checksAfterDownload: Bool {
        get { defaults.bool(forKey: Self.autoCheckKey) }
        set { defaults.set(newValue, forKey: Self.autoCheckKey) }
    }

    @ObservationIgnored private let player: PlaybackController
    @ObservationIgnored private let chapters: @MainActor (String) async -> [ABSChapter]
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let mapDirectory: URL
    @ObservationIgnored private var session: ReadAlongSession?
    @ObservationIgnored private var observer = PlayerObserver()
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var audioID: String?
    @ObservationIgnored private var edition: @MainActor (String) async -> Book? = { _ in nil }
    @ObservationIgnored private var ebookFile: @MainActor (LibraryItemSummary) async throws -> URL = { _ in
        throw CancellationError()
    }
    @ObservationIgnored private var window: @MainActor () -> (start: Double, end: Double) = { (0, 1) }
    @ObservationIgnored private var asked: Set<String> = []
    @ObservationIgnored private var searchTimeout: Task<Void, Never>?
    @ObservationIgnored private var noteClear: Task<Void, Never>?
    @ObservationIgnored private var activeSender: FileSender?
    @ObservationIgnored private var lastFileActivity: TimeInterval = 0
    @ObservationIgnored private var jumpWatch: Task<Void, Never>?
    @ObservationIgnored private var checkTask: Task<Void, Never>?
    @ObservationIgnored private var windowForItem: @MainActor (String) -> (start: Double, end: Double) = { _ in (0, 1) }
    @ObservationIgnored private var downloadAudio: @MainActor (LibraryItemSummary) async -> String? = { _ in nil }
    @ObservationIgnored private var queueRunner: Task<Void, Never>?
    /// The listener pressed Stop, as opposed to the system taking the time back.
    @ObservationIgnored private var stoppedByListener = false
    @ObservationIgnored private var pageCheck: PageTextCheck?
    @ObservationIgnored private var pageCheckBuild: Task<Void, Never>?
    @ObservationIgnored private var warnedAboutPages = false
    @ObservationIgnored private let verifiedDirectory: URL
    @ObservationIgnored private var audioTracks: @MainActor (String) async -> [SpeechClipTranscriber.Track] = { _ in [] }
    /// Asks a transcription server for the words of a book. Nil when none is set up or it has nothing yet.
    @ObservationIgnored private var remoteTranscript: @MainActor (
        _ itemID: String, _ progress: @escaping @MainActor (Double) -> Void
    ) async throws -> RemoteTranscript? = { _, _ in nil }

    private static let queueKey = "firelight.x4.syncQueue"
    private static let autoCheckKey = "firelight.x4.checkAfterDownload"
    private static let hostKey = "firelight.x4.host"
    private static let offerKey = "firelight.x4.offerConnection"
    private static let neverKey = "firelight.x4.neverOffer"

    public init(
        player: PlaybackController,
        chapters: @escaping @MainActor (String) async -> [ABSChapter] = { _ in [] },
        radio: X4Radio = X4Radio(),
        defaults: UserDefaults = .standard,
        mapDirectory: URL? = nil,
        verifiedDirectory: URL? = nil
    ) {
        self.player = player
        self.chapters = chapters
        self.radio = radio
        self.defaults = defaults
        self.mapDirectory = mapDirectory
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
                .appendingPathComponent("ReadAlong", isDirectory: true)
        queuedChecks = defaults.stringArray(forKey: Self.queueKey) ?? []
        // A checked map took minutes of listening to make, so it lives where the
        // system will not clear it to free space, unlike the quick estimates.
        self.verifiedDirectory = verifiedDirectory
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
                .appendingPathComponent("Firelight/ReadAlong", isDirectory: true)
        radio.onLink = { [weak self] link in
            guard let self else { return }
            if link == .ready {
                searchTimeout?.cancel()
                searchTimedOut = false
            }
            feed(.link(link))
        }
        radio.onMessage = { [weak self] message in
            guard let self else { return }
            if case .fileAck(let ack) = message {
                activeSender?.handle(ack)
                lastFileActivity = ProcessInfo.processInfo.systemUptime
            } else if case .pageText(let page) = message {
                handlePageText(page)
                feed(.device(message))
            } else {
                feed(.device(message))
            }
        }
    }

    /// Where the controller finds a book's other edition, its ebook file, and the
    /// listener's calibration. Set once, after the environment is built.
    public func configure(
        edition: @escaping @MainActor (String) async -> Book?,
        ebookFile: @escaping @MainActor (LibraryItemSummary) async throws -> URL,
        window: @escaping @MainActor () -> (start: Double, end: Double),
        audioTracks: @escaping @MainActor (String) async -> [SpeechClipTranscriber.Track] = { _ in [] },
        remoteTranscript: @escaping @MainActor (
            _ itemID: String, _ progress: @escaping @MainActor (Double) -> Void
        ) async throws -> RemoteTranscript? = { _, _ in nil },
        windowForItem: @escaping @MainActor (String) -> (start: Double, end: Double) = { _ in (0, 1) },
        downloadAudio: @escaping @MainActor (LibraryItemSummary) async -> String? = { _ in nil }
    ) {
        self.windowForItem = windowForItem
        self.downloadAudio = downloadAudio
        self.edition = edition
        self.ebookFile = ebookFile
        self.window = window
        self.audioTracks = audioTracks
        self.remoteTranscript = remoteTranscript
    }

    // MARK: - From the player

    /// Works out whether the playing book can be read along with, and keeps the answer.
    public func prepare(forAudioItemID id: String) async {
        guard !radio.pairedKinds.isEmpty else {
            eligibleBook = nil
            return
        }
        if eligibleBook?.audio.id == id { return }
        // A different book: the session belongs to the one before, so it ends.
        if isReadingAlong, audioID != id { stopReadAlong() }
        eligibleBook = await edition(id)
    }

    /// Connects to a saved reader for the book that is playing: the one asked
    /// for, else the one last used, else any that is paired.
    public func connect(on kind: X4Radio.Kind? = nil) async {
        guard let book = eligibleBook, let kind = kind ?? radio.pairedKinds.first else { return }
        guard let file = try? await ebookFile(book.ebook) else {
            show(L("Couldn't get the ebook. Check your connection."))
            return
        }
        await startReadAlong(
            audio: book.audio, ebookFile: file, window: window(), on: kind, ebookItemID: book.ebook.id)
    }

    public func disconnect() { stopReadAlong() }

    /// What the connected reader is called, for lines the person reads.
    public var readerName: String { radio.active.defaultName }

    /// "Move the X4 to this point."
    public func moveReaderHere() {
        guard connection == .connected else { return }
        feed(.user(.moveReaderHere))
        show(L("Moved the \(deviceName) to this point."))
    }

    /// "Jump to the X4's page."
    public func jumpToReader() {
        guard connection == .connected else { return }
        feed(.user(.jumpToReader))
        jumpWatch?.cancel()
        jumpWatch = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            if let self { show(L("The \(deviceName) didn't answer. Try again.")) }
        }
    }

    /// Called when playback starts. Asks once per book per launch, and never for a book
    /// the listener said no to for good.
    public func considerOffering() async {
        guard ConnectionOffer.shouldAsk(
            offersEnabled: offersConnections, hasPairedReader: !radio.pairedKinds.isEmpty, isReadingAlong: isReadingAlong,
            isAlreadyAsking: offer != nil, itemID: player.itemID, askedThisLaunch: asked, refusedForGood: neverOffered
        ), let id = player.itemID else { return }
        await prepare(forAudioItemID: id)
        guard let book = eligibleBook, book.audio.id == id, player.itemID == id, !isReadingAlong else { return }
        asked.insert(id)
        offer = book
    }

    public func acceptOffer() {
        guard offer != nil else { return }
        offer = nil
        Task { await connect() }
    }

    public func declineOffer(never: Bool) {
        if never, let id = offer?.audio.id { neverOffered.insert(id) }
        offer = nil
    }

    /// Starts looking again after a timeout.
    public func retry() {
        guard isReadingAlong else { return }
        searchTimedOut = false
        radio.connect()
        armSearchTimeout()
    }

    private var neverOffered: Set<String> {
        get { Set(defaults.stringArray(forKey: Self.neverKey) ?? []) }
        set { defaults.set(Array(newValue), forKey: Self.neverKey) }
    }

    private func show(_ text: String) {
        note = text
        noteCount += 1
        noteClear?.cancel()
        noteClear = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3.5))
            guard !Task.isCancelled else { return }
            self?.note = nil
        }
    }

    private func armSearchTimeout() {
        searchTimeout?.cancel()
        searchTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled, let self, radio.state != .connected else { return }
            searchTimedOut = true
        }
    }

    // MARK: - Address of the reader

    public var host: String {
        get { defaults.string(forKey: Self.hostKey) ?? X4Uploader.defaultHost }
        set { defaults.set(newValue, forKey: Self.hostKey) }
    }

    /// Asks the reader at `host` who it is. Used by Settings to say whether File Transfer is reachable.
    public func checkReader() async {
        hostCheckFailed = false
        checkedVersion = nil
        do {
            let status = try await X4Uploader(host: host).status()
            checkedVersion = status.version ?? ""
        } catch {
            hostCheckFailed = true
        }
    }

    // MARK: - Sending

    /// Uploads the EPUB, and the alignment map when there is an audiobook to align it with.
    public func send(ebookFile: URL, title: String, audio: LibraryItemSummary?, window: (start: Double, end: Double)) async {
        transfer = .preparing
        do {
            let uploader = try X4Uploader(host: host)
            _ = try await uploader.status()

            let bookName = X4Uploader.fileName(for: title, extension: "epub")
            var map: AlignmentMap?
            if let audio {
                map = try await alignmentMap(epubFile: ebookFile, audio: audio, window: window)
            }

            // The book goes first. A book with no map still works, following the phone's
            // coarse position; a map with no book is no use to anyone.
            let stem = (bookName as NSString).deletingPathExtension
            transfer = .uploading(0)
            // Room at the end of the bar for the map.
            let share = map == nil ? 1.0 : 0.9
            try await uploader.upload(ebookFile, as: bookName) { [weak self] fraction in
                Task { @MainActor in self?.transfer = .uploading(fraction * share) }
            }
            if let map {
                let mapFile = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).align")
                try map.encoded().write(to: mapFile)
                defer { try? FileManager.default.removeItem(at: mapFile) }
                try await uploader.upload(mapFile, as: "\(stem).\(X4Uploader.mapExtension)")
            }
            transfer = .done(mapIncluded: map != nil, estimated: map?.flags.contains(.estimated) ?? false)
        } catch let failure as X4Uploader.Failure {
            transfer = .failed(Self.describe(failure))
        } catch is CancellationError {
            transfer = .idle
        } catch {
            transfer = .failed(L("Couldn't prepare the book for the reader."))
        }
    }

    public func resetTransfer() { transfer = .idle }

    // MARK: - Sending over Bluetooth

    /// The same book and map as `send`, over the Bluetooth link instead of Wi-Fi.
    /// The reader must be on File Transfer, Receive via Bluetooth.
    public func sendOverBluetooth(
        ebookFile: URL, title: String, audio: LibraryItemSummary?, window: (start: Double, end: Double)
    ) async {
        transfer = .preparing
        do {
            radio.use(.x4)
            guard radio.saved != nil else { throw BluetoothFailure.notPaired }
            let bookName = X4Uploader.fileName(for: title, extension: "epub")
            var items: [(FileSender.Kind, String, Data)] = [(.book, bookName, try Data(contentsOf: ebookFile))]
            var estimated = false
            if let audio {
                let map = try await alignmentMap(epubFile: ebookFile, audio: audio, window: window)
                estimated = map.flags.contains(.estimated)
                let stem = (bookName as NSString).deletingPathExtension
                items.append((.map, "\(stem).\(X4Uploader.mapExtension)", map.encoded()))
            }

            try await connectForFiles()
            let total = Double(items.reduce(0) { $0 + $1.2.count })
            var done = 0.0
            for (index, item) in items.enumerated() {
                let id = UInt8(truncatingIfNeeded: index + 1)
                try await transmit(
                    FileSender(kind: item.0, name: item.1, data: item.2, id: id, maxWrite: radio.maximumWriteLength)
                ) { [weak self] fraction in
                    self?.transfer = .uploading((done + fraction * Double(item.2.count)) / total)
                }
                done += Double(item.2.count)
            }
            transfer = .done(mapIncluded: items.count > 1, estimated: estimated)
        } catch let failure as BluetoothFailure {
            transfer = .failed(failure.message)
        } catch is CancellationError {
            transfer = .idle
        } catch {
            transfer = .failed(L("Couldn't prepare the book for the reader."))
        }
        activeSender = nil
        if !isReadingAlong { radio.disconnect() }
    }

    /// The Kindle already has the book from the server, so only the page map
    /// travels, named for the item the Kindle downloaded it under. The Kindle
    /// compares the map's byte count with its own file and says if they differ.
    public func sendMapToKindle(
        ebookFile: URL, ebookItemID: String, audio: LibraryItemSummary, window: (start: Double, end: Double)
    ) async {
        transfer = .preparing
        do {
            radio.use(.kindle)
            guard radio.saved != nil else { throw BluetoothFailure.notPaired }
            let map = try await alignmentMap(epubFile: ebookFile, audio: audio, window: window)
            let item = (FileSender.Kind.map, "\(ebookItemID).\(X4Uploader.mapExtension)", map.encoded())
            try await connectForFiles()
            try await transmit(
                FileSender(kind: item.0, name: item.1, data: item.2, id: 1, maxWrite: radio.maximumWriteLength)
            ) { [weak self] fraction in
                self?.transfer = .uploading(fraction)
            }
            transfer = .done(mapIncluded: true, estimated: map.flags.contains(.estimated))
        } catch let failure as BluetoothFailure {
            transfer = .failed(failure.message)
        } catch is CancellationError {
            transfer = .idle
        } catch {
            transfer = .failed(L("Couldn't prepare the book for the reader."))
        }
        activeSender = nil
        if !isReadingAlong { radio.disconnect() }
    }

    private enum BluetoothFailure: Error {
        case notPaired, notFound, refused, interrupted, stalled

        var message: String {
            switch self {
            case .notPaired: L("Pair the reader first, in Settings.")
            case .notFound: L("Can't find the reader. On it, open File Transfer, then Receive via Bluetooth.")
            case .refused: L("The reader didn't accept the file.")
            case .interrupted: L("The Bluetooth link dropped. Try again.")
            case .stalled: L("The reader stopped answering. Try again.")
            }
        }
    }

    private func connectForFiles() async throws {
        radio.connect()
        let deadline = ProcessInfo.processInfo.systemUptime + 25
        while radio.state != .connected || !radio.canSendFiles {
            if ProcessInfo.processInfo.systemUptime > deadline { throw BluetoothFailure.notFound }
            try await Task.sleep(for: .milliseconds(200))
        }
    }

    /// Writes frames as the link allows and waits out the reader's answers.
    private func transmit(_ start: FileSender, progress: (Double) -> Void) async throws {
        activeSender = start
        lastFileActivity = ProcessInfo.processInfo.systemUptime
        var retries = 0
        while true {
            try Task.checkCancellation()
            guard radio.state == .connected else { throw BluetoothFailure.interrupted }
            guard let sender = activeSender else { throw BluetoothFailure.interrupted }

            switch sender.phase {
            case .done:
                progress(1)
                return
            case .failed:
                throw BluetoothFailure.refused
            default:
                break
            }

            // Nothing suspends in this loop, so an acknowledgement cannot arrive halfway through.
            while radio.canWriteFile, let frame = activeSender?.nextFrame() {
                if !radio.writeFile(frame) { activeSender?.retransmit(); break }
            }

            progress(activeSender?.progress ?? 0)
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastFileActivity > 4 {
                retries += 1
                if retries > 5 { throw BluetoothFailure.stalled }
                activeSender?.retransmit()
                lastFileActivity = now
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }


    private static func describe(_ failure: X4Uploader.Failure) -> String {
        switch failure {
        case .invalidHost: L("That isn't a valid reader address.")
        case .unreachable: L("Can't reach the reader. Open File Transfer on it and join the same Wi-Fi network as this phone.")
        case .notACrossPoint: L("Something answered, but it isn't an X4 Pro running the read-along firmware.")
        case .rejected(_, let message): message.isEmpty ? L("The reader refused the file.") : message
        case .unreadableFile: L("Couldn't read the book file.")
        }
    }

    // MARK: - The map

    /// The map for an audiobook and the ebook beside it: the one checked against
    /// the narration if there is one, otherwise a quick estimate. Either is made
    /// once and kept.
    func alignmentMap(
        epubFile: URL, audio: LibraryItemSummary, window: (start: Double, end: Double)
    ) async throws -> AlignmentMap {
        let bytes = Self.byteCount(epubFile)
        if let checked = checkedMap(audio: audio, bytes: bytes, window: window) { return checked }
        return try await estimatedMap(epubFile: epubFile, audio: audio, bytes: bytes, window: window).map
    }

    private static func byteCount(_ file: URL) -> UInt32 {
        (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(UInt32.init(clamping:)) ?? 0
    }

    private func checkedKey(audio: LibraryItemSummary, bytes: UInt32, window: (start: Double, end: Double)) -> String {
        "v3-checked-\(audio.id)-\(bytes)-\(Int(window.start * 1000))-\(Int(window.end * 1000))"
    }

    private func checkedMap(audio: LibraryItemSummary, bytes: UInt32, window: (start: Double, end: Double)) -> AlignmentMap? {
        let file = verifiedDirectory.appendingPathComponent(checkedKey(audio: audio, bytes: bytes, window: window) + ".align")
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? AlignmentMap(decoding: data)
    }

    private func reportFile(audio: LibraryItemSummary, bytes: UInt32, window: (start: Double, end: Double)) -> URL {
        verifiedDirectory.appendingPathComponent(checkedKey(audio: audio, bytes: bytes, window: window) + ".report.json")
    }

    private struct Estimate {
        var map: AlignmentMap
        var book: EPUBSpineText.Book
        var anchors: [AlignmentBuilder.Anchor]
        var chapterStartsMs: [UInt32]
    }

    private func estimatedMap(
        epubFile: URL, audio: LibraryItemSummary, bytes: UInt32, window: (start: Double, end: Double)
    ) async throws -> Estimate {
        // "v2": maps made before chapter anchors existed are not reused.
        let key = "v2-\(audio.id)-\(bytes)-\(Int(window.start * 1000))-\(Int(window.end * 1000))"
        let cached = mapDirectory.appendingPathComponent("\(key).align")

        let book = try await EPUBSpineText.book(fileURL: epubFile)
        let audioChapters = await chapters(audio.id).sorted { $0.start < $1.start }.map {
            ChapterAnchors.AudioChapter(title: $0.title ?? "", startMs: UInt32(clamping: Int($0.start * 1000)))
        }
        let anchors = ChapterAnchors.anchors(audio: audioChapters, contents: book.contents)
        chapterMatches = (anchors.count, audioChapters.count)
        let starts = audioChapters.map(\.startMs)
        if let data = try? Data(contentsOf: cached), let map = try? AlignmentMap(decoding: data) {
            return Estimate(map: map, book: book, anchors: anchors, chapterStartsMs: starts)
        }
        let map = try AlignmentBuilder.estimated(
            documents: book.documents,
            durationMs: UInt32(clamping: Int(audio.duration * 1000)),
            epubBytes: bytes,
            window: window,
            anchors: anchors
        )
        try? FileManager.default.createDirectory(at: mapDirectory, withIntermediateDirectories: true)
        try? map.encoded().write(to: cached, options: .atomic)
        return Estimate(map: map, book: book, anchors: anchors, chapterStartsMs: starts)
    }

    // MARK: - Checking the sync

    /// Reads the saved result for a book, and whether a check of it was cut short.
    public func loadSyncReport(audio: LibraryItemSummary, ebookFile: URL, window: (start: Double, end: Double)) {
        let bytes = Self.byteCount(ebookFile)
        let file = reportFile(audio: audio, bytes: bytes, window: window)
        syncReport = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(AlignmentReport.self, from: $0) }
        interruptedClips = loadCheckpoint(audio: audio, bytes: bytes, window: window)?.attempted.count
    }

    /// Listens to the audiobook, finds what it says in the ebook, and makes the map from that. Takes
    /// minutes. Progress is saved as it goes, so a check that is interrupted resumes from where it stopped.
    public func checkSync(audio: LibraryItemSummary, ebookFile: URL, window: (start: Double, end: Double)) {
        guard checkTask == nil else { return }
        // On the list while it runs, so the system can carry it on later if it is cut short.
        addToQueue(audio.id)
        _ = launchCheck(audio: audio, ebookFile: ebookFile, window: window)
    }

    /// Throws away an interrupted check's progress and begins again.
    public func restartSyncCheck(audio: LibraryItemSummary, ebookFile: URL, window: (start: Double, end: Double)) {
        guard checkTask == nil else { return }
        let bytes = Self.byteCount(ebookFile)
        try? FileManager.default.removeItem(at: checkpointFile(audio: audio, bytes: bytes, window: window))
        interruptedClips = nil
        checkSync(audio: audio, ebookFile: ebookFile, window: window)
    }

    private func launchCheck(
        audio: LibraryItemSummary, ebookFile: URL, window: (start: Double, end: Double)
    ) -> Task<Void, Never> {
        stoppedByListener = false
        syncCheck = .running(done: 0, total: 0, matched: 0, source: .onDevice)
        // Locking the phone suspends the app unless the system has been asked to let the check go on,
        // so keep the screen on as well while it runs.
        setKeepsScreenOn(true)
        backgroundHooks?.begin(audio.title)
        let task = Task { [weak self] in
            await self?.runSyncCheck(audio: audio, ebookFile: ebookFile, window: window)
            self?.finishCheck(audioID: audio.id)
        }
        checkTask = task
        return task
    }

    private func finishCheck(audioID: String) {
        setKeepsScreenOn(false)
        var succeeded = false
        switch syncCheck {
        case .finished:
            succeeded = true
            removeFromQueue(audioID)
        case .failed:
            // A failure that retrying will not fix must not keep the queue waiting forever.
            removeFromQueue(audioID)
        case .idle:
            if stoppedByListener {
                // They asked it to stop: its progress is kept to resume by hand, but it is not run again unasked.
                removeFromQueue(audioID)
            } else {
                // Cut off by the system: stays on the list, with its progress, to be carried on.
                backgroundHooks?.scheduleLater()
            }
        case .needsDownload, .running, .waitingForServer:
            break
        }
        backgroundHooks?.end(succeeded)
        checkTask = nil
    }

    private func setKeepsScreenOn(_ on: Bool) {
        #if canImport(UIKit)
        UIApplication.shared.isIdleTimerDisabled = on
        #endif
    }

    /// Stops the check. `byListener` is false when the system is taking the time back (the background
    /// task expired), in which case the check is kept on the list to carry on later.
    public func cancelSyncCheck(byListener: Bool = true) {
        stoppedByListener = byListener
        checkTask?.cancel()
        queueRunner?.cancel()
    }

    public func resetSyncCheck() {
        if checkTask == nil { syncCheck = .idle }
    }

    // MARK: Saved progress

    private func checkpointFile(audio: LibraryItemSummary, bytes: UInt32, window: (start: Double, end: Double)) -> URL {
        verifiedDirectory.appendingPathComponent(checkedKey(audio: audio, bytes: bytes, window: window) + ".progress.json")
    }

    private func loadCheckpoint(
        audio: LibraryItemSummary, bytes: UInt32, window: (start: Double, end: Double)
    ) -> AlignmentVerifier.Checkpoint? {
        (try? Data(contentsOf: checkpointFile(audio: audio, bytes: bytes, window: window)))
            .flatMap { try? JSONDecoder().decode(AlignmentVerifier.Checkpoint.self, from: $0) }
    }

    /// The report is always kept. A map is kept only when it was built from matches: for a book the
    /// narrator did not read the estimate stays, and a checked map from an earlier run is removed so it
    /// cannot outlive the finding that the books differ.
    private func saveCheckedMap(
        _ map: AlignmentMap, report: AlignmentReport, audio: LibraryItemSummary, bytes: UInt32,
        window: (start: Double, end: Double)
    ) throws {
        try FileManager.default.createDirectory(at: verifiedDirectory, withIntermediateDirectories: true)
        let key = checkedKey(audio: audio, bytes: bytes, window: window)
        let mapFile = verifiedDirectory.appendingPathComponent(key + ".align")
        if report.verdict == .notTheSameBook {
            try? FileManager.default.removeItem(at: mapFile)
        } else {
            try map.encoded().write(to: mapFile, options: .atomic)
        }
        try JSONEncoder().encode(report).write(
            to: verifiedDirectory.appendingPathComponent(key + ".report.json"), options: .atomic
        )
        // Finished: there is nothing left to resume.
        try? FileManager.default.removeItem(at: checkpointFile(audio: audio, bytes: bytes, window: window))
        interruptedClips = nil
    }

    private func runSyncCheck(audio: LibraryItemSummary, ebookFile: URL, window: (start: Double, end: Double)) async {
        do {
            let bytes = Self.byteCount(ebookFile)
            let estimate = try await estimatedMap(epubFile: ebookFile, audio: audio, bytes: bytes, window: window)
            let durationMs = UInt32(clamping: Int(audio.duration * 1000))

            // A server that has already listened is both quicker and better; the phone is the fallback.
            var source = SyncSource.onDevice
            var transcriber: (any ClipTranscriber)?
            var clips = AlignmentVerifier.plan(durationMs: durationMs, chapterStartsMs: estimate.chapterStartsMs)
            var heardFromServer: RemoteTranscript?
            do {
                heardFromServer = try await remoteTranscript(audio.id, { [weak self] fraction in
                    // A late report must not overwrite a check that was stopped or has moved on.
                    guard let self else { return }
                    switch self.syncCheck {
                    case .running(_, _, _, .onDevice), .waitingForServer:
                        self.syncCheck = .waitingForServer(progress: fraction)
                        self.backgroundHooks?.report(Int(fraction * 100), 100, L("Waiting for your server"))
                    default: break
                    }
                })
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // An unreachable or failing server is not the end of the check: the phone can listen itself.
                heardFromServer = nil
            }
            if let remote = heardFromServer, remote.windows == nil {
                // The whole book was transcribed: line every word up with the ebook, which is what
                // makes a page turn land on the last word rather than near it.
                syncCheck = .running(done: 0, total: 0, matched: 0, source: .server)
                let documents = estimate.book.documents
                let words = remote.words
                let output = try await Task.detached(priority: .userInitiated) {
                    try FullAligner.align(transcript: words, documents: documents, durationMs: durationMs, epubBytes: bytes)
                }.value
                try saveCheckedMap(output.map, report: output.report, audio: audio, bytes: bytes, window: window)
                syncReport = output.report
                syncCheck = .finished(output.report, .server)
                return
            }
            if let remote = heardFromServer {
                source = .server
                transcriber = TranscriptSlicer(remote)
                clips = remote.windows
                    ?? TranscriptSlicer.plan(durationMs: durationMs, chapterStartsMs: estimate.chapterStartsMs)
            }
            if transcriber == nil {
                guard await SpeechClipTranscriber.requestAuthorisation() else {
                    syncCheck = .failed(L("Allow speech recognition in Settings to check the sync on this phone."))
                    return
                }
                guard SpeechClipTranscriber.canRecogniseOnDevice() else {
                    syncCheck = .failed(L("This phone cannot recognise speech in your language without a network."))
                    return
                }
                let tracks = await audioTracks(audio.id)
                guard !tracks.isEmpty else {
                    syncCheck = .needsDownload
                    return
                }
                transcriber = SpeechClipTranscriber(tracks: tracks)
            }
            guard let transcriber, !clips.isEmpty else {
                syncCheck = .failed(L("This audiobook is too short to check."))
                return
            }

            let captured = source
            // Carry on from an earlier, interrupted run of this check when there is one.
            let checkpointURL = checkpointFile(audio: audio, bytes: bytes, window: window)
            let resume = source == .onDevice ? loadCheckpoint(audio: audio, bytes: bytes, window: window) : nil
            syncCheck = .running(
                done: resume?.attempted.count ?? 0, total: resume?.plan.count ?? clips.count,
                matched: resume?.matchedClips ?? 0, source: source
            )
            try? FileManager.default.createDirectory(at: verifiedDirectory, withIntermediateDirectories: true)
            let output = try await AlignmentVerifier.run(
                documents: estimate.book.documents,
                estimate: estimate.map,
                chapterAnchors: estimate.anchors,
                chapterStartsMs: estimate.chapterStartsMs,
                clips: clips,
                transcriber: transcriber,
                durationMs: durationMs,
                epubBytes: bytes,
                window: window,
                resumingFrom: resume,
                onCheckpoint: { checkpoint in
                    // After every clip, so being cut off at any moment loses at most the clip in hand.
                    if let data = try? JSONEncoder().encode(checkpoint) { try? data.write(to: checkpointURL, options: .atomic) }
                },
                progress: { progress in
                    Task { @MainActor [weak self] in
                        guard let self, case .running = self.syncCheck else { return }
                        self.syncCheck = .running(
                            done: progress.clipsDone, total: progress.clipsTotal,
                            matched: progress.clipsMatched, source: captured
                        )
                        self.backgroundHooks?.report(
                            progress.clipsDone, progress.clipsTotal, L("\(progress.clipsMatched) clips matched")
                        )
                    }
                }
            )

            try saveCheckedMap(output.map, report: output.report, audio: audio, bytes: bytes, window: window)
            syncReport = output.report
            syncCheck = .finished(output.report, source)
        } catch is CancellationError {
            syncCheck = .idle
            interruptedClips = loadCheckpoint(audio: audio, bytes: Self.byteCount(ebookFile), window: window)?.attempted.count
        } catch {
            syncCheck = .failed(L("The sync check could not finish."))
        }
    }

    // MARK: Download, then check

    /// Starts downloading the audiobook and puts it on the list to be checked when it arrives.
    /// The download itself runs in the background, so this can be left and come back to.
    public func downloadThenCheck(audio: LibraryItemSummary) async {
        if let problem = await downloadAudio(audio) {
            syncCheck = .failed(problem)
            return
        }
        addToQueue(audio.id)
        syncCheck = .idle
        show(L("Downloading. The check will start when it finishes."))
    }

    // MARK: The queue

    private func addToQueue(_ id: String) {
        guard !queuedChecks.contains(id) else { return }
        queuedChecks.append(id)
        defaults.set(queuedChecks, forKey: Self.queueKey)
    }

    private func removeFromQueue(_ id: String) {
        guard queuedChecks.contains(id) else { return }
        queuedChecks.removeAll { $0 == id }
        defaults.set(queuedChecks, forKey: Self.queueKey)
    }

    /// A book has finished downloading. With the setting on, and an ebook beside it, it is checked.
    public func noteDownloaded(audioItemID id: String) async {
        let waiting = queuedChecks.contains(id)
        guard waiting || checksAfterDownload else { return }
        guard await edition(id) != nil else { return }
        addToQueue(id)
        backgroundHooks?.scheduleLater()
        runQueue()
    }

    /// Works through the list, one book at a time, until it is empty, something stops it, or the system
    /// takes the time back. Safe to call whenever; does nothing while a check is already running.
    public func runQueue() {
        guard queueRunner == nil, checkTask == nil, !queuedChecks.isEmpty else { return }
        queueRunner = Task { [weak self] in
            await self?.drainQueue()
            self?.queueRunner = nil
        }
    }

    /// Runs the queue and returns when it is finished or stopped, for the system's background task to wait on.
    public func runQueueToCompletion() async {
        runQueue()
        await queueRunner?.value
    }

    private func drainQueue() async {
        var skipped: Set<String> = []
        while !Task.isCancelled, let id = queuedChecks.first(where: { !skipped.contains($0) }) {
            guard let book = await edition(id) else { removeFromQueue(id); continue }
            // The ebook may have to be fetched, which needs the server; if it cannot be reached the book waits.
            guard let file = try? await ebookFile(book.ebook) else { skipped.insert(id); continue }
            let task = launchCheck(audio: book.audio, ebookFile: file, window: windowForItem(id))
            await task.value
            // Stopped, cut off, or waiting for a download: the rest of the list waits too.
            switch syncCheck {
            case .finished, .failed: continue
            default: return
            }
        }
    }

    // MARK: - Reading along

    /// Starts following `audio` as it plays, and connects to the saved reader.
    public func startReadAlong(
        audio: LibraryItemSummary, ebookFile: URL, window: (start: Double, end: Double),
        on kind: X4Radio.Kind = .x4, ebookItemID: String? = nil
    ) async {
        notice = nil
        radio.use(kind)
        kindleMapAutoSent = false
        if kind == .kindle, let ebookItemID {
            kindleMapSource = (ebookFile, ebookItemID, audio, window)
        } else {
            kindleMapSource = nil
        }
        do {
            let map = try await alignmentMap(epubFile: ebookFile, audio: audio, window: window)
            session = ReadAlongSession(map: map, epubBytes: map.epubBytes)
            beginPageCheck(ebookFile: ebookFile)
            audioID = audio.id
            observer.reset()
            isReadingAlong = true
            searchTimedOut = false
            radio.connect()
            armSearchTimeout()
            startLoop()
        } catch {
            notice = L("Couldn't prepare the book for the reader.")
        }
    }

    public func stopReadAlong() {
        loop?.cancel()
        loop = nil
        searchTimeout?.cancel()
        jumpWatch?.cancel()
        searchTimedOut = false
        radio.send(.bye)
        radio.disconnect()
        session = nil
        pageCheckBuild?.cancel()
        pageCheckBuild = nil
        pageCheck = nil
        isReadingAlong = false
        notice = nil
    }

    // MARK: - Do the reader and the phone count the text alike?

    /// Reads the book's text so each page the reader reports can be compared with it.
    /// Done in the background; pages that arrive before it is ready are not counted.
    private func beginPageCheck(ebookFile: URL) {
        pageCheckBuild?.cancel()
        pageAgreement = PageAgreement()
        warnedAboutPages = false
        pageCheck = nil
        pageCheckBuild = Task { [weak self] in
            guard let book = try? await EPUBSpineText.book(fileURL: ebookFile), !Task.isCancelled else { return }
            let documents = book.documents
            let check = await Task.detached(priority: .utility) { PageTextCheck(documents: documents) }.value
            self?.pageCheck = check
        }
    }

    private func handlePageText(_ page: DeviceMessage.PageText) {
        guard let pageCheck else { return }
        pageAgreement.record(pageCheck.check(page))
        if pageAgreement.verdict == .disagrees, !warnedAboutPages {
            warnedAboutPages = true
            show(L("The reader and this phone disagree about where pages begin in this book, so pages may be off."))
        }
    }

    private func startLoop() {
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                self?.sample()
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    private func sample() {
        guard player.itemID == audioID else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let (state, change) = observer.observe(PlayerObserver.Sample(
            isPlaying: player.isPlaying, position: player.position, rate: player.rate.value, at: now
        ))
        feed(.player(state, change))
        feed(.tick)
    }

    private func feed(_ event: ReadAlongSession.Event) {
        guard session != nil else { return }
        let now = UInt64(ProcessInfo.processInfo.systemUptime * 1000)
        let actions = session?.handle(event, now: now) ?? []
        for action in actions {
            switch action {
            case .send(let message):
                radio.send(message)
            case .seekAudio(let milliseconds):
                player.seek(to: TimeInterval(milliseconds) / 1000)
            case .notice(let notice):
                apply(notice)
            }
        }
    }

    /// What the connected reader is called in the person's own words.
    private var deviceName: String { radio.active.defaultName }

    private func apply(_ notice: ReadAlongSession.Notice) {
        switch notice {
        case .noMap:
            if sendMapToKindleNow() {
                self.notice = L("Sending the page map to the Kindle…")
            } else {
                self.notice = L("The reader has no alignment map for this book. Send it again from Firelight.")
            }
        case .bookMismatch: self.notice = L("The book open on the reader isn't this one.")
        case .deviceStatus(let status):
            // The reader says in every status whether it holds a map. A Kindle
            // without one is sent it here, since `.noMap` is only about the
            // phone's own map.
            if !status.flags.contains(.mapLoaded), sendMapToKindleNow() {
                self.notice = L("Sending the page map to the Kindle…")
            } else if status.flags.contains(.bookMatches), status.flags.contains(.mapLoaded),
                      !status.flags.contains(.mapStale) {
                self.notice = nil
            }
        case .jumpedToReader:
            jumpWatch?.cancel()
            show(L("Jumped to the \(deviceName)'s page."))
        case .cannotAct:
            show(L("Not ready yet. Try again in a moment."))
        case .resynced:
            show(L("The \(deviceName) had fallen behind. Moved it to the audio."))
        case .cannotKeepUp:
            show(L("The \(deviceName) keeps falling out of step. Check the sync, then send the book again."))
        case .mapStale:
            if sendMapToKindleNow() {
                self.notice = L("Updating the Kindle's page map…")
            } else {
                self.notice = L("The reader has an older map. Send the book to it again for exact page turns.")
            }
        }
    }

    /// A Kindle that says it has no map, or the wrong one, is sent the right
    /// one over the link already open. Without it the Kindle turns pages from
    /// the phone's coarse position alone and runs many seconds behind. Once
    /// per session; true when a send was started.
    private func sendMapToKindleNow() -> Bool {
        guard radio.active == .kindle, let source = kindleMapSource, !kindleMapAutoSent else { return false }
        switch transfer {
        case .preparing, .uploading: return true
        default: break
        }
        kindleMapAutoSent = true
        Task { [weak self] in
            await self?.sendMapToKindle(
                ebookFile: source.file, ebookItemID: source.itemID, audio: source.audio, window: source.window)
            if case .done = self?.transfer { self?.notice = nil }
        }
        return true
    }
}
