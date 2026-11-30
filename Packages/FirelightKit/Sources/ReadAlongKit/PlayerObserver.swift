import Foundation

/// Turns the player's state, sampled a few times a second, into the events a
/// `ReadAlongSession` wants: started, paused, seeked, rate changed.
///
/// The player reports where it is, not what just happened to it. A seek is
/// recognised by the position being somewhere playback alone could not have
/// taken it since the last sample.
public struct PlayerObserver: Sendable {
    /// How far the position may stray from where playing at the current rate
    /// would put it before the move counts as a seek. Seconds. Sampling jitter
    /// and buffering fit inside it; a skip or a scrub does not.
    public static let seekTolerance: TimeInterval = 1.5

    private var last: Sample?

    public struct Sample: Sendable, Equatable {
        public var isPlaying: Bool
        public var position: TimeInterval
        public var rate: Double
        /// Monotonic seconds.
        public var at: TimeInterval

        public init(isPlaying: Bool, position: TimeInterval, rate: Double, at: TimeInterval) {
            self.isPlaying = isPlaying
            self.position = position
            self.rate = rate
            self.at = at
        }
    }

    public init() {}

    /// Forgets the last sample, so the next one is reported as fresh state, not a change.
    public mutating func reset() { last = nil }

    /// The change since the previous sample, if there is one worth reporting.
    /// A first sample is `.progress`: it says where things are and nothing happened.
    public mutating func observe(_ sample: Sample) -> (ReadAlongSession.Player, ReadAlongSession.Change) {
        defer { last = sample }
        let player = ReadAlongSession.Player(
            isPlaying: sample.isPlaying,
            bookTimeMs: UInt32(clamping: Int((max(sample.position, 0) * 1000).rounded())),
            rate: sample.rate
        )
        guard let previous = last else { return (player, .progress) }

        if sample.isPlaying != previous.isPlaying { return (player, sample.isPlaying ? .started : .paused) }
        if abs(sample.rate - previous.rate) > 0.001 { return (player, .rateChanged) }

        let elapsed = max(sample.at - previous.at, 0)
        let expected = previous.position + (previous.isPlaying ? elapsed * previous.rate : 0)
        if abs(sample.position - expected) > Self.seekTolerance { return (player, .seeked) }
        return (player, .progress)
    }
}
