import ABSKit
import AVFoundation
import Foundation
import Observation

/// Wraps AVFoundation and speaks in *book* time.
///
/// A book is many files, so the queue is rebuilt from whichever track a seek
/// lands in, and every position that leaves this type has the track's
/// `startOffset` already folded in. Nothing above this layer needs to know
/// that files exist.
@MainActor
@Observable
public final class AudioEngine {
    public private(set) var state: PlaybackState = .idle
    /// Seconds into the book.
    public private(set) var position: TimeInterval = 0
    public private(set) var duration: TimeInterval = 0
    public private(set) var isBuffering = false

    /// Set when playback failed, for the UI to show.
    public private(set) var failure: String?

    @ObservationIgnored private let player = AVQueuePlayer()
    @ObservationIgnored private var timeline = TrackTimeline(tracks: [])
    @ObservationIgnored private var currentTrackIndex = 0
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var rateObservation: NSKeyValueObservation?
    @ObservationIgnored private let equalizer = AudioEqualizer()
    @ObservationIgnored private var equalizerSettings: EqualizerSettings = .default
    @ObservationIgnored private var soundEnhancements: SoundEnhancements = .default
    @ObservationIgnored private var silenceSkipper = SilenceSkipper()
    @ObservationIgnored private var silenceWatch: Task<Void, Never>?

    /// Called on every tick, with book time. The controller uses it to sync
    /// progress, fire haptics at chapter marks and run the sleep timer.
    public var onPositionChange: (@MainActor (TimeInterval) -> Void)?
    /// Called when the book finishes.
    public var onFinished: (@MainActor () -> Void)?

    public init() {
        player.actionAtItemEnd = .advance
        player.automaticallyWaitsToMinimizeStalling = true
        observePlayer()
    }

    // MARK: - Loading

    /// One track, already resolved to something playable — a streaming URL or
    /// a file on disk. The engine does not care which, which is what makes
    /// offline playback the same code path as streaming.
    public struct ResolvedTrack: Sendable, Hashable {
        public let url: URL
        public let offset: TimeInterval
        public let duration: TimeInterval

        public init(url: URL, offset: TimeInterval, duration: TimeInterval) {
            self.url = url
            self.offset = offset
            self.duration = duration
        }
    }

    /// Prepares tracks for playback without starting them.
    public func load(
        tracks: [ResolvedTrack],
        duration totalDuration: TimeInterval,
        startingAt bookTime: TimeInterval
    ) {
        resolvedTracks = tracks.sorted { $0.offset < $1.offset }
        timeline = TrackTimeline(resolved: resolvedTracks)
        duration = totalDuration > 0 ? totalDuration : timeline.totalDuration
        failure = nil

        guard !resolvedTracks.isEmpty else {
            state = .failed
            failure = "This item has no audio files."
            return
        }

        state = .loading
        rebuildQueue(startingAtBookTime: bookTime)
    }

    /// Streams a server session.
    public func load(
        session: ABSPlaybackSession,
        baseURL: URL,
        accessToken: String?,
        startingAt bookTime: TimeInterval
    ) {
        let tracks = session.orderedTracks.compactMap { track -> ResolvedTrack? in
            guard let path = track.contentUrl,
                  let url = ABSEndpoint.mediaURL(baseURL: baseURL, contentPath: path, accessToken: accessToken)
            else { return nil }
            return ResolvedTrack(url: url, offset: track.offset, duration: track.length)
        }
        load(tracks: tracks, duration: session.resolvedDuration, startingAt: bookTime)
    }

    @ObservationIgnored private var resolvedTracks: [ResolvedTrack] = []

    /// Rebuilds the queue from the track containing `bookTime`.
    ///
    /// Every remaining track is queued so transitions between files are
    /// seamless; a book should not pause between chapters because it was
    /// split into 60 MP3s.
    private func rebuildQueue(startingAtBookTime bookTime: TimeInterval) {
        guard let location = timeline.location(forBookTime: bookTime) else { return }

        player.removeAllItems()
        currentTrackIndex = location.trackIndex

        for index in location.trackIndex..<resolvedTracks.count {
            player.insert(AVPlayerItem(url: resolvedTracks[index].url), after: nil)
        }
        attachEqualizer()

        position = Self.playableSeconds(bookTime) ?? 0
        if location.timeInTrack > 0, let time = Self.playableTime(location.timeInTrack) {
            player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    // MARK: - Guarding AVFoundation

    // `AVPlayer.seek` with a non-numeric `CMTime` raises an Objective-C
    // exception, which Swift cannot catch — the app is killed outright. A NaN
    // reaches here the moment any arithmetic upstream touches an indefinite
    // duration, so every seconds-to-`CMTime` conversion goes through here
    // and a bad value turns into a no-op instead of a crash.

    /// The value back, or nil when it could never be played.
    nonisolated static func playableSeconds(_ seconds: TimeInterval) -> TimeInterval? {
        seconds.isFinite ? seconds : nil
    }

    nonisolated static func playableTime(_ seconds: TimeInterval) -> CMTime? {
        guard let seconds = playableSeconds(seconds), seconds >= 0 else { return nil }
        return CMTime(seconds: seconds, preferredTimescale: 600)
    }

    /// Clamps into 0...limit, treating a non-finite limit as "no limit" rather
    /// than letting it poison the comparison — `max(.nan, 0)` is `.nan`.
    nonisolated static func clamp(_ value: TimeInterval, to limit: TimeInterval) -> TimeInterval {
        guard let value = playableSeconds(value) else { return 0 }
        let lower = Swift.max(value, 0)
        guard let limit = playableSeconds(limit), limit > 0 else { return lower }
        return Swift.min(lower, limit)
    }

    // MARK: - Transport

    public func play() {
        guard !timeline.isEmpty else { return }
        configureAudioSession()
        if Self.isSilenced { player.volume = 0 }
        player.play()
        state = .playing
    }

    public func pause() {
        player.pause()
        state = .paused
    }

    /// Seeks in book time.
    public func seek(to bookTime: TimeInterval) {
        guard Self.playableSeconds(bookTime) != nil,
              let location = timeline.location(forBookTime: bookTime)
        else { return }

        if location.trackIndex != currentTrackIndex {
            let wasPlaying = state == .playing
            rebuildQueue(startingAtBookTime: bookTime)
            if wasPlaying { player.play() }
            return
        }

        guard let time = Self.playableTime(location.timeInTrack) else { return }
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        position = Self.clamp(bookTime, to: duration)
        onPositionChange?(position)
    }

    public func skip(by seconds: TimeInterval) {
        guard let from = Self.playableSeconds(position),
              let by = Self.playableSeconds(seconds)
        else { return }
        seek(to: Self.clamp(from + by, to: duration))
    }

    public func setRate(_ rate: PlaybackRate) {
        pendingRate = rate
        // Setting `rate` on a paused player starts it, which is not what a
        // speed change means.
        if state == .playing {
            player.rate = effectiveRate
        }
    }

    @ObservationIgnored private var pendingRate: PlaybackRate = .normal

    /// The listener's speed, or a faster one while a silence is being skipped.
    private var effectiveRate: Float {
        Float(SilenceSkipper.rate(base: pendingRate.value, skipping: silenceSkipper.isSkipping))
    }

    // MARK: - Equalizer

    /// Takes effect on whatever is already playing. No reload, no gap.
    public func setEqualizer(_ settings: EqualizerSettings) {
        equalizerSettings = settings
        equalizer.apply(settings)
        attachEqualizer()
    }

    /// Volume levelling and silence skipping, which share the equalizer's tap.
    public func setSoundEnhancements(_ enhancements: SoundEnhancements) {
        soundEnhancements = enhancements
        equalizer.apply(enhancements)
        attachEqualizer()
        updateSilenceWatch()
    }

    /// Polls the tap's level meter while a book plays and speeds the player up
    /// through pauses. Ten times a second is plenty for something measured in
    /// tenths of a second, and the task only exists while the option is on.
    private func updateSilenceWatch() {
        silenceWatch?.cancel()
        silenceWatch = nil
        endSilenceSkipping()
        guard soundEnhancements.skipsSilence else { return }

        let interval: TimeInterval = 0.1
        silenceWatch = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, !Task.isCancelled else { return }
                self.watchSilence(interval: interval)
            }
        }
    }

    private func watchSilence(interval: TimeInterval) {
        let reading = equalizer.meter.takeReading()
        let decision: SilenceSkipper.Decision
        if state == .playing {
            decision = silenceSkipper.update(
                peak: reading.peak, sawAudio: reading.blocks > 0, interval: interval
            )
        } else {
            decision = silenceSkipper.reset()
        }
        guard decision != .unchanged, state == .playing else { return }
        player.rate = effectiveRate
    }

    private func endSilenceSkipping() {
        guard silenceSkipper.reset() == .restore, state == .playing else { return }
        player.rate = effectiveRate
    }

    /// Gives the item that is playing, and the next couple behind it, a tap.
    ///
    /// Nothing is attached while the equalizer is off, so the feature costs
    /// an install that never turns it on exactly nothing. Switching it off
    /// again leaves the taps in place and flattens them instead of detaching:
    /// taking a mix off a playing item rebuilds the audio graph, which is
    /// audible, and a transparent tap is not.
    /// The URL comes off the item's own asset rather than from
    /// `resolvedTracks[currentTrackIndex + offset]`. The queue advances itself,
    /// so an index into the track list can be one ahead of what the queue
    /// actually holds for as long as it takes the end-of-item notification to
    /// arrive — and a tap carrying the wrong file's track id matches nothing
    /// and silently does nothing.
    private func attachEqualizer() {
        guard AudioEqualizer.needsTap(settings: equalizerSettings, sound: soundEnhancements) else { return }
        for item in player.items().prefix(AudioEqualizer.lookahead) {
            guard let asset = item.asset as? AVURLAsset else { continue }
            equalizer.attach(to: item, url: asset.url)
        }
    }

    /// 0...1, used by the sleep timer's fade.
    public func setVolume(_ volume: Double) {
        guard !Self.isSilenced else { return }
        player.volume = Float(min(max(volume, 0), 1))
    }

    /// True when the process was launched to make no sound.
    ///
    /// The screenshot run drives the app into playback so the player screen
    /// has a loaded book to photograph, and the simulator plays through the
    /// speakers of whoever is sitting at the Mac. There is no `simctl` mute
    /// and no simulator audio preference, so the app has to honour it — and
    /// honouring it here, rather than pausing afterwards, means killing the
    /// run part-way cannot leave sound behind.
    ///
    /// Launch with `-FirelightSilent` to use it. It affects nothing else.
    nonisolated static let isSilenced =
        ProcessInfo.processInfo.arguments.contains("-FirelightSilent")

    public func stop() {
        player.pause()
        player.removeAllItems()
        state = .idle
        position = 0
        duration = 0
    }

    /// Releases the observers. Swift 6 forbids touching them from `deinit`, so
    /// the owner calls this when it is finished with the engine.
    public func tearDown() {
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        statusObservation?.invalidate()
        rateObservation?.invalidate()
        stop()
    }

    // MARK: - Observation

    private func observePlayer() {
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.handleTick(trackTime: time.seconds)
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleItemEnded()
            }
        }

        // These two are KVO, and KVO is delivered on whichever thread changed
        // the value. `AVPlayer` changes `rate` and `timeControlStatus` from its
        // own queues, so `MainActor.assumeIsolated` here *trapped* — the app was
        // killed the instant playback started. The periodic and notification
        // observers above are safe because they were given `queue: .main`;
        // `observe(_:options:changeHandler:)` takes no queue, so the hop has to
        // be made by hand. Read the values here, act on them on the main actor:
        // an `AVPlayer` is not `Sendable` and must not cross.
        rateObservation = player.observe(\.rate, options: [.new]) { [weak self] player, _ in
            let rate = player.rate
            Task { @MainActor [weak self] in
                guard let self else { return }
                if rate > 0, self.state != .playing { self.state = .playing }
            }
        }

        statusObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let status = player.timeControlStatus
            let rate = player.rate
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isBuffering = status == .waitingToPlayAtSpecifiedRate
                if status == .playing {
                    // Re-apply the speed: AVPlayer resets rate to 1 whenever it
                    // resumes from a stall or a new item.
                    if abs(rate - self.effectiveRate) > 0.001 {
                        self.player.rate = self.effectiveRate
                    }
                }
            }
        }
    }

    private func handleTick(trackTime: TimeInterval) {
        guard trackTime.isFinite else { return }
        let bookTime = timeline.bookTime(forTrackIndex: currentTrackIndex, timeInTrack: trackTime)
        position = min(max(bookTime, 0), max(duration, 0))
        onPositionChange?(position)
    }

    private func handleItemEnded() {
        // The queue advances itself; follow it so book time stays right.
        if currentTrackIndex + 1 < resolvedTracks.count {
            currentTrackIndex += 1
            if state == .playing { player.rate = Float(pendingRate.value) }
            // The queue has moved on, so the file after the lookahead window
            // is now inside it.
            attachEqualizer()
        } else {
            state = .ended
            position = duration
            onFinished?()
        }
    }

    private func configureAudioSession() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        do {
            // `.spokenAudio` is what tells the system this is speech: it gets
            // the right ducking behaviour and the right CarPlay treatment.
            try session.setCategory(.playback, mode: .spokenAudio, policy: .longFormAudio)
            try session.setActive(true)
        } catch {
            failure = "Couldn't start audio."
        }
        #endif
    }
}
