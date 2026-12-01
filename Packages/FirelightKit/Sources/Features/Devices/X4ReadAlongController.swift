import Foundation
import Observation
import Persistence
import PlaybackKit
import ReadAlongKit
import ReaderKit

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

    public let radio: X4Radio

    @ObservationIgnored private let player: PlaybackController
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let mapDirectory: URL
    @ObservationIgnored private var session: ReadAlongSession?
    @ObservationIgnored private var observer = PlayerObserver()
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var audioID: String?
    @ObservationIgnored private var activeSender: FileSender?
    @ObservationIgnored private var lastFileActivity: TimeInterval = 0

    private static let hostKey = "firelight.x4.host"

    public init(
        player: PlaybackController,
        radio: X4Radio = X4Radio(),
        defaults: UserDefaults = .standard,
        mapDirectory: URL? = nil
    ) {
        self.player = player
        self.radio = radio
        self.defaults = defaults
        self.mapDirectory = mapDirectory
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
                .appendingPathComponent("ReadAlong", isDirectory: true)
        radio.onLink = { [weak self] link in self?.feed(.link(link)) }
        radio.onMessage = { [weak self] message in
            guard let self else { return }
            if case .fileAck(let ack) = message {
                activeSender?.handle(ack)
                lastFileActivity = ProcessInfo.processInfo.systemUptime
            } else {
                feed(.device(message))
            }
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

    /// The map for an audiobook and the ebook beside it, made once and kept.
    func alignmentMap(
        epubFile: URL, audio: LibraryItemSummary, window: (start: Double, end: Double)
    ) async throws -> AlignmentMap {
        let bytes = (try? epubFile.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(UInt32.init(clamping:)) ?? 0
        let key = "\(audio.id)-\(bytes)-\(Int(window.start * 1000))-\(Int(window.end * 1000))"
        let cached = mapDirectory.appendingPathComponent("\(key).align")
        if let data = try? Data(contentsOf: cached), let map = try? AlignmentMap(decoding: data) { return map }

        let documents = try await EPUBSpineText.documents(fileURL: epubFile)
        let map = try AlignmentBuilder.estimated(
            documents: documents,
            durationMs: UInt32(clamping: Int(audio.duration * 1000)),
            epubBytes: bytes,
            window: window
        )
        try? FileManager.default.createDirectory(at: mapDirectory, withIntermediateDirectories: true)
        try? map.encoded().write(to: cached, options: .atomic)
        return map
    }

    // MARK: - Reading along

    /// Starts following `audio` as it plays, and connects to the saved reader.
    public func startReadAlong(
        audio: LibraryItemSummary, ebookFile: URL, window: (start: Double, end: Double)
    ) async {
        notice = nil
        do {
            let map = try await alignmentMap(epubFile: ebookFile, audio: audio, window: window)
            session = ReadAlongSession(map: map, epubBytes: map.epubBytes)
            audioID = audio.id
            observer.reset()
            isReadingAlong = true
            radio.connect()
            startLoop()
        } catch {
            notice = L("Couldn't prepare the book for the reader.")
        }
    }

    public func stopReadAlong() {
        loop?.cancel()
        loop = nil
        radio.send(.bye)
        radio.disconnect()
        session = nil
        isReadingAlong = false
        notice = nil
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

    private func apply(_ notice: ReadAlongSession.Notice) {
        switch notice {
        case .noMap: self.notice = L("The reader has no alignment map for this book. Send it again from Firelight.")
        case .bookMismatch: self.notice = L("The book open on the reader isn't this one.")
        case .deviceStatus(let status):
            if status.flags.contains(.bookMatches) { self.notice = nil }
        }
    }
}
