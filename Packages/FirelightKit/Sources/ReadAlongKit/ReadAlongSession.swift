import Foundation

/// The phone's half of a read-along: what to tell the X4 Pro, and when.
///
/// Pure on purpose. Nothing here touches CoreBluetooth or the player; the
/// owner feeds it events with a monotonic clock and does whatever actions come
/// back. That is what makes the timing rules testable without a device.
///
/// The model is event-based, because BLE is slow and unreliable for anything
/// streaming. The device runs its own clock; the phone only has to say when
/// that clock should change:
///
/// - **play, pause, seek, rate change**: sent the moment they happen, each
///   with the rate and the book time, so the device never has to guess.
/// - **heartbeat**: every `heartbeatInterval` while playing, so a missed
///   message or a drifting clock is corrected within a couple of seconds.
/// - **link comes back**: the current state is sent again at once.
///
/// And in the other direction, a page turned on the device becomes a seek, while the
/// audio is playing. Paused, the two are independent.
public struct ReadAlongSession: Sendable {
    public struct Configuration: Sendable, Equatable {
        /// Milliseconds between heartbeats while playing.
        public var heartbeatInterval: UInt64 = 1_500

        public init(heartbeatInterval: UInt64 = 1_500) {
            self.heartbeatInterval = heartbeatInterval
        }
    }

    public enum Link: Sendable, Equatable {
        case disconnected
        /// Connected and subscribed; messages can be written.
        case ready
    }

    /// The player, as the session needs to see it.
    public struct Player: Sendable, Equatable {
        public var isPlaying: Bool
        /// Book time, in milliseconds.
        public var bookTimeMs: UInt32
        public var rate: Double

        public init(isPlaying: Bool, bookTimeMs: UInt32, rate: Double) {
            self.isPlaying = isPlaying
            self.bookTimeMs = bookTimeMs
            self.rate = rate
        }
    }

    /// Why the player's state is being reported.
    public enum Change: Sendable, Equatable {
        case started
        case paused
        case seeked
        case rateChanged
        /// Nothing changed; the periodic update the player already makes.
        case progress
    }

    public enum Event: Sendable, Equatable {
        case link(Link)
        case player(Player, Change)
        case device(DeviceMessage)
        /// The map changed, or arrived. Sent when a book's map is made or loaded.
        case map(AlignmentMap?)
        /// Time has passed with nothing else to say.
        case tick
        /// The listener asked for something.
        case user(UserRequest)
    }

    /// What the listener can ask of the pair.
    public enum UserRequest: Sendable, Equatable {
        /// Put the reader at the place the audio has reached, whether or not it is playing.
        case moveReaderHere
        /// Put the audio at the page the reader is showing.
        case jumpToReader
    }

    public enum Notice: Sendable, Equatable {
        /// The device moved and there is no map to translate it with.
        case noMap
        /// The device says its copy of the book is not the one the phone has.
        case bookMismatch
        /// The reader answered a `jumpToReader`.
        case jumpedToReader
        /// A request was made with nothing to act on: no map, or nothing playing.
        case cannotAct
        case deviceStatus(DeviceStatus)
    }

    public enum Action: Sendable, Equatable {
        case send(PhoneMessage)
        /// Move the audio to this book time and carry on as it was.
        case seekAudio(toMs: UInt32)
        case notice(Notice)
    }

    public private(set) var link: Link = .disconnected
    public private(set) var deviceStatus: DeviceStatus?

    private let configuration: Configuration
    private let epubBytes: UInt32
    private var map: AlignmentMap?
    private var player: Player?
    private var lastSentAt: UInt64?
    private var announced = false
    /// A `where` is out and its answer should move the audio, playing or not.
    private var awaitingReport = false

    public init(map: AlignmentMap?, epubBytes: UInt32, configuration: Configuration = Configuration()) {
        self.map = map
        self.epubBytes = epubBytes
        self.configuration = configuration
    }

    /// - Parameter now: a monotonic clock in milliseconds, such as `ContinuousClock` converted.
    public mutating func handle(_ event: Event, now: UInt64) -> [Action] {
        switch event {
        case .link(let newLink):
            return handleLink(newLink, now: now)
        case .map(let newMap):
            map = newMap
            return []
        case .player(let state, let change):
            player = state
            return handlePlayer(state, change: change, now: now)
        case .device(let message):
            return handleDevice(message)
        case .tick:
            return heartbeat(now: now)
        case .user(let request):
            return handleUser(request, now: now)
        }
    }

    // MARK: - Link

    private mutating func handleLink(_ newLink: Link, now: UInt64) -> [Action] {
        link = newLink
        guard newLink == .ready else {
            announced = false
            awaitingReport = false
            deviceStatus = nil
            return []
        }
        var actions: [Action] = [.send(.hello(epubBytes: epubBytes))]
        announced = true
        lastSentAt = now
        // Say where things stand right away: a device that has just joined
        // must not wait for the next event to learn that the book is playing.
        if let player, let message = stateMessage(for: player, change: player.isPlaying ? .started : .seeked) {
            actions.append(.send(message))
        }
        return actions
    }

    // MARK: - Player

    private mutating func handlePlayer(_ state: Player, change: Change, now: UInt64) -> [Action] {
        guard link == .ready, announced else { return [] }
        if change == .progress { return heartbeat(now: now) }
        guard let message = stateMessage(for: state, change: change) else { return [] }
        lastSentAt = now
        return [.send(message)]
    }

    private mutating func heartbeat(now: UInt64) -> [Action] {
        guard link == .ready, announced, let player, player.isPlaying else { return [] }
        if let lastSentAt, now &- lastSentAt < configuration.heartbeatInterval { return [] }
        guard let message = stateMessage(for: player, change: .progress) else { return [] }
        lastSentAt = now
        return [.send(message)]
    }

    private func stateMessage(for player: Player, change: Change) -> PhoneMessage? {
        guard let position = map?.position(atMs: player.bookTimeMs) else { return nil }
        let state = PlaybackState(audioMs: player.bookTimeMs, position: position, rate: player.rate)
        switch change {
        case .started: return .play(state)
        case .paused: return .pause(state)
        case .seeked, .rateChanged: return player.isPlaying ? .seek(state) : .pause(state)
        case .progress: return .heartbeat(state)
        }
    }

    // MARK: - The listener

    private mutating func handleUser(_ request: UserRequest, now: UInt64) -> [Action] {
        guard link == .ready, announced else { return [.notice(.cannotAct)] }
        switch request {
        case .moveReaderHere:
            guard let player, let message = stateMessage(for: player, change: .seeked) else {
                return [.notice(.cannotAct)]
            }
            lastSentAt = now
            return [.send(message), .send(.goTo)]
        case .jumpToReader:
            guard map != nil else { return [.notice(.cannotAct)] }
            awaitingReport = true
            return [.send(.where)]
        }
    }

    // MARK: - Device

    private mutating func handleDevice(_ message: DeviceMessage) -> [Action] {
        switch message {
        case .status(let status):
            deviceStatus = status
            var actions: [Action] = [.notice(.deviceStatus(status))]
            if !status.flags.contains(.bookMatches) { actions.append(.notice(.bookMismatch)) }
            return actions
        case .fileAck, .pageText:
            // File transfer is its own conversation, and the page-text check is the owner's;
            // the session has no part in either.
            return []
        case .position(let position, let reason):
            // Hearing it counts as proof the link is up, but a position from a
            // device we have not said hello to is not ours to act on.
            guard announced else { return [] }
            if reason == .report {
                // The answer to a question: act on it once, whatever the audio is doing.
                guard awaitingReport else { return [] }
                awaitingReport = false
                guard let map, let time = map.time(at: position) else { return [.notice(.noMap)] }
                return [.seekAudio(toMs: time), .notice(.jumpedToReader)]
            }
            // Paused, the reader is being read on its own. Moving the audio to match would
            // lose the listener's place for no reason; it follows only while playing.
            guard player?.isPlaying == true else { return [] }
            guard let map, let time = map.time(at: position) else { return [.notice(.noMap)] }
            return [.seekAudio(toMs: time)]
        }
    }
}
