import Foundation

public enum SleepTimerMode: Sendable, Hashable, Codable {
    case off
    /// A fixed length from when it was set.
    case duration(TimeInterval)
    /// Stops when the current chapter does.
    case endOfChapter

    public static let durationOptions: [TimeInterval] = [
        5 * 60, 10 * 60, 15 * 60, 30 * 60, 45 * 60, 60 * 60, 90 * 60,
    ]
}

/// Works out how long is left on the sleep timer and how loud to be.
///
/// Pure: the ticking lives in the controller, the rules live here where they
/// can be tested without waiting an hour.
public struct SleepTimerCalculator: Sendable, Hashable {
    /// The volume ramps down over the last stretch, so sleep isn't ended by a
    /// sudden silence.
    public var fadeDuration: TimeInterval
    /// Shake-to-extend adds this much.
    public var extendBy: TimeInterval

    public init(fadeDuration: TimeInterval = 30, extendBy: TimeInterval = 5 * 60) {
        self.fadeDuration = fadeDuration
        self.extendBy = extendBy
    }

    /// Seconds remaining, or nil when no timer is running.
    ///
    /// For an end-of-chapter timer the answer depends on the playback rate:
    /// at 2× a ten-minute chapter has five minutes of real time left.
    public func remaining(
        mode: SleepTimerMode,
        endsAt: Date?,
        now: Date,
        position: TimeInterval,
        chapterEnd: TimeInterval?,
        rate: PlaybackRate
    ) -> TimeInterval? {
        switch mode {
        case .off:
            return nil
        case .duration:
            guard let endsAt else { return nil }
            return max(0, endsAt.timeIntervalSince(now))
        case .endOfChapter:
            guard let chapterEnd, chapterEnd > position else { return 0 }
            return (chapterEnd - position) / max(rate.value, 0.01)
        }
    }

    /// 1.0 normally, ramping to 0 across the last `fadeDuration` seconds.
    public func volumeMultiplier(remaining: TimeInterval?) -> Double {
        guard let remaining else { return 1 }
        guard remaining < fadeDuration else { return 1 }
        guard fadeDuration > 0 else { return 0 }
        return min(max(remaining / fadeDuration, 0), 1)
    }

    /// How much of the timer is left, 1 at the start down to 0, for the fire
    /// in the player. `peak` is the most time the timer has ever shown: it
    /// grows when the timer is extended, so adding five minutes feeds the
    /// fire instead of making it jump.
    public static func fractionLeft(remaining: TimeInterval?, peak: TimeInterval) -> Double? {
        guard let remaining else { return nil }
        guard peak > 0 else { return 1 }
        return min(max(remaining / peak, 0), 1)
    }

    public func hasExpired(remaining: TimeInterval?) -> Bool {
        guard let remaining else { return false }
        return remaining <= 0
    }

    /// Extending a fixed timer pushes its end back; extending an
    /// end-of-chapter timer converts it to a fixed one, because "one more
    /// chapter" is a different request from "a bit longer".
    public func extended(mode: SleepTimerMode, endsAt: Date?, now: Date) -> (mode: SleepTimerMode, endsAt: Date?) {
        switch mode {
        case .off:
            return (.off, nil)
        case .duration(let total):
            let base = max(endsAt ?? now, now)
            return (.duration(total + extendBy), base.addingTimeInterval(extendBy))
        case .endOfChapter:
            return (.duration(extendBy), now.addingTimeInterval(extendBy))
        }
    }
}


/// Everything the sleep timer remembers, and the rules for changing it.
///
/// The controller used to keep these as loose fields, and three of its rules
/// were wrong in ways nobody could see without waiting for them:
///
/// - **"End of chapter" could never end.** The chapter's end was looked up
///   from the *current* position on every tick, so the moment playback crossed
///   into the next chapter the target moved with it. The timer faded the
///   volume at the end of each chapter and then forgot it had been asked to
///   stop. The target is now fixed when the timer is set.
/// - **A paused book kept counting down.** Pause for twenty minutes with a
///   fifteen-minute timer running and the first thing that happened on
///   resuming was the book stopping again. A timer measures listening, so it
///   holds while playback is paused.
/// - **Starting one while paused started the clock at once**, for the same
///   reason.
///
/// Pure, so each of those is a test instead of a night's sleep.
public struct SleepTimerState: Sendable, Equatable {
    public private(set) var mode: SleepTimerMode = .off
    /// When a running fixed timer ends. `nil` while paused.
    private var endsAt: Date?
    /// What a fixed timer had left when playback paused, or when it was set
    /// while nothing was playing.
    private var heldRemaining: TimeInterval?
    /// Where the end-of-chapter timer is aiming, in book time.
    private var chapterTarget: TimeInterval?

    /// An end-of-chapter timer stops this close to the boundary rather than
    /// exactly on it: the position is read a couple of times a second, and
    /// waiting for it to be *past* the end means listening to a moment of the
    /// next chapter.
    public static let chapterTolerance: TimeInterval = 0.6

    public init() {}

    public var isActive: Bool { mode != .off }

    // MARK: - Changing

    public mutating func start(
        _ newMode: SleepTimerMode,
        now: Date,
        isPlaying: Bool,
        chapterEnd: TimeInterval?
    ) {
        mode = newMode
        endsAt = nil
        heldRemaining = nil
        chapterTarget = nil
        switch newMode {
        case .off:
            break
        case .duration(let length):
            // Nothing is being listened to yet, so nothing is counting down.
            if isPlaying { endsAt = now.addingTimeInterval(length) } else { heldRemaining = length }
        case .endOfChapter:
            chapterTarget = chapterEnd
        }
    }

    public mutating func cancel() {
        self = SleepTimerState()
    }

    public mutating func playbackPaused(now: Date) {
        guard case .duration = mode, let endsAt else { return }
        heldRemaining = max(0, endsAt.timeIntervalSince(now))
        self.endsAt = nil
    }

    public mutating func playbackResumed(now: Date) {
        guard case .duration = mode, let held = heldRemaining else { return }
        endsAt = now.addingTimeInterval(held)
        heldRemaining = nil
    }

    /// Adds time. A fixed timer is pushed back; an end-of-chapter timer
    /// becomes a fixed one, because "a bit longer" is not "one more chapter".
    public mutating func extend(by amount: TimeInterval, now: Date, isPlaying: Bool) {
        switch mode {
        case .off:
            return
        case .duration(let total):
            mode = .duration(total + amount)
            if let endsAt {
                self.endsAt = max(endsAt, now).addingTimeInterval(amount)
            } else {
                heldRemaining = (heldRemaining ?? 0) + amount
            }
        case .endOfChapter:
            chapterTarget = nil
            mode = .duration(amount)
            if isPlaying { endsAt = now.addingTimeInterval(amount) } else { heldRemaining = amount }
        }
    }

    /// Called as the position moves. A jump well past the target — a seek, not
    /// playback, which would have stopped first — means "the chapter I am in
    /// now", so the timer follows rather than firing at once.
    public mutating func follow(position: TimeInterval, chapterEnd: TimeInterval?) {
        guard case .endOfChapter = mode else { return }
        if let target = chapterTarget, position > target + 2 {
            chapterTarget = chapterEnd
        } else if chapterTarget == nil {
            chapterTarget = chapterEnd
        }
    }

    // MARK: - Reading

    /// Real seconds left, or `nil` with no timer. Position and rate matter
    /// only to the end-of-chapter kind: at 2×, ten minutes of chapter is five
    /// of waiting.
    public func remaining(now: Date, position: TimeInterval, rate: PlaybackRate) -> TimeInterval? {
        switch mode {
        case .off:
            return nil
        case .duration:
            if let endsAt { return max(0, endsAt.timeIntervalSince(now)) }
            return heldRemaining
        case .endOfChapter:
            guard let chapterTarget else { return nil }
            return max(0, chapterTarget - position) / max(rate.value, 0.01)
        }
    }

    public func hasExpired(now: Date, position: TimeInterval, rate: PlaybackRate) -> Bool {
        guard let left = remaining(now: now, position: position, rate: rate) else { return false }
        if case .endOfChapter = mode { return left <= Self.chapterTolerance }
        return left <= 0
    }
}
