import Foundation

/// Lining the ebook up with the audiobook, in both directions.
///
/// Narration runs at a roughly steady speed, so how far through the audio you
/// are is, to a first approximation, how far through the text. That is the
/// whole model, and it is good enough to land on the right page or the one
/// beside it — the right *place to start looking* — which is all "start where
/// the audiobook is" needs. It is not sentence-level sync: that needs a
/// synchronised text (media overlays), which `MediaOverlays` handles when a
/// book has one.
///
/// Where the listener has calibrated an edition (an audiobook that opens with
/// a foreword the page count does not) the same `window` the print follow-along
/// uses is applied here too, so the two features agree about where the text
/// begins and ends.
public enum AudioTextSync {
    /// The stretch of the audio the text covers, as fractions of it.
    public typealias Window = (start: Double, end: Double)

    public static let whole: Window = (0, 1)

    /// How far through the *text*, 0...1, for how far through the *audio*.
    public static func textProgression(audioProgress: Double, window: Window = whole) -> Double {
        guard audioProgress.isFinite else { return 0 }
        let span = window.end - window.start
        guard span > 0.0001 else { return clamp(audioProgress) }
        return clamp((audioProgress - window.start) / span)
    }

    /// How far through the *audio*, 0...1, for how far through the *text*.
    public static func audioProgress(textProgression: Double, window: Window = whole) -> Double {
        guard textProgression.isFinite else { return 0 }
        let span = window.end - window.start
        guard span > 0.0001 else { return clamp(textProgression) }
        return clamp(window.start + clamp(textProgression) * span)
    }

    /// Seconds into the audiobook for a place in the text.
    public static func audioPosition(textProgression: Double, duration: TimeInterval, window: Window = whole) -> TimeInterval {
        guard duration.isFinite, duration > 0 else { return 0 }
        return audioProgress(textProgression: textProgression, window: window) * duration
    }

    /// The text progression for a position in the audio.
    public static func textProgression(audioPosition: TimeInterval, duration: TimeInterval, window: Window = whole) -> Double {
        guard duration.isFinite, duration > 0, audioPosition.isFinite else { return 0 }
        return textProgression(audioProgress: audioPosition / duration, window: window)
    }

    private static func clamp(_ value: Double) -> Double { min(max(value, 0), 1) }

    // MARK: - Reading along

    /// What a read-along tick should do, given where the audio says the text
    /// is, where the reader actually is, and where the last automatic move
    /// put them.
    public enum Step: Equatable {
        /// Close enough; turning the page for a fraction of a page is noise.
        case stay
        case move(to: Double)
        /// The reader has gone somewhere of their own accord. Following would
        /// drag them back, so it stops and says so.
        case pausedByReader
    }

    /// How far apart the audio and the page may be before the page is moved.
    /// A page of a novel is about a third of a percent of it.
    public static let moveThreshold = 0.004
    /// How far the reader may sit from where the last automatic move left
    /// them before it counts as their own doing.
    public static let readerMovedThreshold = 0.02

    /// - Parameters:
    ///   - target: where the audio says the text is.
    ///   - current: where the reader is now.
    ///   - lastAutomatic: where the last automatic move aimed, if any.
    ///   - previous: where the reader was at the previous tick, if there was one.
    ///
    /// The reader has gone "somewhere of their own" only if they are away from
    /// where we sent them *and have moved since the last look*. A page that
    /// never arrives — a book that fits on one screen, or a chapter the
    /// navigator is still loading — is away from the target too, but it is not
    /// moving, and mistaking it for the reader walking off stopped the
    /// following after its first step.
    public static func step(
        target: Double,
        current: Double,
        lastAutomatic: Double?,
        previous: Double? = nil
    ) -> Step {
        if let lastAutomatic {
            let strayed = abs(current - lastAutomatic) > readerMovedThreshold
            let moved = previous.map { abs(current - $0) > moveThreshold } ?? true
            if strayed, moved { return .pausedByReader }
            // Already sent there; asking again would only repeat the request.
            if abs(target - lastAutomatic) <= moveThreshold { return .stay }
        }
        return abs(target - current) > moveThreshold ? .move(to: target) : .stay
    }
}
