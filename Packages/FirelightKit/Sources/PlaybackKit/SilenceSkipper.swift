import Foundation

/// Decides when to move through a pause faster.
///
/// A pure state machine fed a reading every tenth of a second: the loudest
/// sample heard since the last reading, and whether any audio flowed at all.
/// The second matters as much as the first. A paused or stalled player
/// produces no audio, which looks exactly like silence, and treating it as
/// silence would race through the first moments after every resume.
struct SilenceSkipper {
    /// About -45 dBFS. Room tone in a studio recording sits well below it;
    /// quiet speech well above.
    static let threshold: Float = 0.0056
    /// A comma is under half a second of silence. Waiting this long means the
    /// natural rhythm of speech is left alone and only real pauses are sped up.
    static let minimumSilence: TimeInterval = 0.4
    /// How much faster to play through a pause.
    static let speedup: Double = 2
    /// The statistics treat anything past 4× as a skip rather than listening,
    /// so the sped-up rate never goes beyond it.
    static let maximumRate: Double = 4

    enum Decision: Equatable {
        case unchanged
        case speedUp
        case restore
    }

    private(set) var silentFor: TimeInterval = 0
    private(set) var isSkipping = false

    /// `peak` is the loudest sample since the last reading; `sawAudio` is
    /// whether the tap processed anything in that time.
    mutating func update(peak: Float, sawAudio: Bool, interval: TimeInterval) -> Decision {
        guard sawAudio, peak < Self.threshold else {
            silentFor = 0
            return endSkipping()
        }
        silentFor += interval
        guard silentFor >= Self.minimumSilence, !isSkipping else { return .unchanged }
        isSkipping = true
        return .speedUp
    }

    /// Forgets everything, for a seek or a new item.
    mutating func reset() -> Decision {
        silentFor = 0
        return endSkipping()
    }

    private mutating func endSkipping() -> Decision {
        guard isSkipping else { return .unchanged }
        isSkipping = false
        return .restore
    }

    static func rate(base: Double, skipping: Bool) -> Double {
        skipping ? min(base * speedup, max(base, maximumRate)) : base
    }
}
