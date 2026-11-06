import Foundation

/// The two voice-oriented options that sit beside the equalizer: levelling the
/// volume of the narration, and moving through its silences faster.
///
/// Both are off by default, and neither costs anything while off: the audio
/// tap that does the work is only attached when at least one thing that needs
/// it is switched on.
public struct SoundEnhancements: Sendable, Hashable, Codable {
    /// Quiet passages brought up and loud ones brought down, with a ceiling so
    /// nothing clips.
    public var evensOutVolume: Bool
    /// Pauses in the narration played faster. The speech itself is untouched.
    public var skipsSilence: Bool

    public static let `default` = SoundEnhancements(evensOutVolume: false, skipsSilence: false)

    public init(evensOutVolume: Bool, skipsSilence: Bool) {
        self.evensOutVolume = evensOutVolume
        self.skipsSilence = skipsSilence
    }

    public var isAnyEnabled: Bool { evensOutVolume || skipsSilence }

    /// Tolerant: a preference written by another build keeps what it has.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            evensOutVolume: try container.decodeIfPresent(Bool.self, forKey: .evensOutVolume) ?? false,
            skipsSilence: try container.decodeIfPresent(Bool.self, forKey: .skipsSilence) ?? false
        )
    }
}
