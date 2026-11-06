import Foundation

/// One band of the equalizer: a fixed point on the spectrum whose gain the
/// listener moves.
///
/// Five of them, at fixed frequencies, on purpose. A thirty-band graphic EQ is
/// a toy on a phone: speech lives in a narrow part of the spectrum, and the
/// three things a listener actually wants from an audiobook — less rumble,
/// clearer consonants, less hiss — need one slider each. Five fit on one
/// screen at the largest Dynamic Type size, where ten would not.
public struct EqualizerBand: Sendable, Hashable, Identifiable {
    /// The shape of the filter around `frequency`.
    ///
    /// The two ends are shelves rather than bells because that is what the
    /// ends mean: "everything below 80 Hz", not "a bump at 80 Hz". A bell at
    /// the bottom of the range leaves the rumble underneath it untouched,
    /// which is the opposite of what pulling that slider down is for.
    public enum Shape: String, Sendable, Hashable, Codable {
        case lowShelf
        case parametric
        case highShelf
    }

    /// Centre frequency, in hertz.
    public let frequency: Double
    public let shape: Shape
    /// Width in octaves. Ignored by the two shelves, which have no width.
    public let bandwidth: Double

    public var id: Double { frequency }

    public init(frequency: Double, shape: Shape, bandwidth: Double = 1) {
        self.frequency = frequency
        self.shape = shape
        self.bandwidth = bandwidth
    }

    /// "80 Hz", "3.2 kHz".
    ///
    /// Formatted rather than written out: the space before the unit and the
    /// decimal mark are not the same in every locale, and a frequency is a
    /// measurement, not a string to translate.
    public var label: String {
        let isKilo = frequency >= 1000
        let measurement = Measurement(
            value: isKilo ? frequency / 1000 : frequency,
            unit: isKilo ? UnitFrequency.kilohertz : UnitFrequency.hertz
        )
        return measurement.formatted(.measurement(width: .abbreviated))
    }

    /// The bands, low to high. The order is the order of every gain array in
    /// this file, and changing it changes what a stored curve means.
    public static let all: [EqualizerBand] = [
        EqualizerBand(frequency: 80, shape: .lowShelf),
        EqualizerBand(frequency: 250, shape: .parametric, bandwidth: 1.2),
        EqualizerBand(frequency: 1000, shape: .parametric, bandwidth: 1.2),
        EqualizerBand(frequency: 3200, shape: .parametric, bandwidth: 1.2),
        EqualizerBand(frequency: 8000, shape: .highShelf),
    ]

    public static var count: Int { all.count }
}

/// A named curve. Their display names live in the Features module, which is
/// the one with a String Catalog.
public enum EqualizerPreset: String, Sendable, Hashable, Codable, CaseIterable, Identifiable {
    /// No change to the spectrum. Still useful with a boost: some narrators
    /// are only recorded too quietly.
    case flat
    /// Trims rumble and boom, lifts the consonants.
    case voice
    /// Takes the edge off a harsh or sibilant recording.
    case warm
    /// More treble, for hearing that has lost some of it.
    case bright
    /// For bass-heavy earbuds, or a car.
    case lessBass
    /// Wherever the listener has dragged the sliders to.
    case custom

    public var id: String { rawValue }

    /// The ones the picker offers. `custom` is not among them: it is where
    /// moving a slider lands you, not something to choose.
    public static let named: [EqualizerPreset] = [.flat, .voice, .warm, .bright, .lessBass]

    /// Gains in decibels, one per band of `EqualizerBand.all`.
    ///
    /// `nil` for `custom`, which has no curve of its own — it *is* whatever
    /// the listener set.
    public var gains: [Double]? {
        switch self {
        case .flat: [0, 0, 0, 0, 0]
        case .voice: [-4, -2, 0, 4, 1]
        case .warm: [2, 2, 0, -1, -3]
        case .bright: [-2, -1, 0, 3, 5]
        case .lessBass: [-8, -4, 0, 0, 0]
        case .custom: nil
        }
    }
}

/// What the equalizer is set to. Pure, so the curve can be reasoned about and
/// tested without an audio unit anywhere near it.
public struct EqualizerSettings: Sendable, Hashable, Codable {
    /// ±12 dB per band. The audio unit itself allows -96 to +24; a slider that
    /// wide is unusable, and the top of its range clips anything already
    /// mastered near full scale.
    public static let gainLimit: Double = 12
    /// A boost only goes up. Turning the whole thing *down* is what the
    /// volume control is for.
    public static let boostLimit: Double = 12

    public var isEnabled: Bool
    public var preset: EqualizerPreset
    /// One gain in decibels per band, in `EqualizerBand.all` order.
    public var gains: [Double]
    /// Overall gain in decibels, 0 to 12 — for a narrator recorded too
    /// quietly to hear in a car.
    public var boost: Double

    /// Off, but already set to Voice, so turning it on does something useful
    /// instead of landing on a flat curve that changes nothing.
    public static let `default` = EqualizerSettings(isEnabled: false, preset: .voice)

    public static let flatGains = [Double](repeating: 0, count: EqualizerBand.count)

    /// Gains are clamped, and padded or truncated to the number of bands, so
    /// a curve stored by a build with a different band count cannot put a
    /// gain on the wrong frequency.
    public init(
        isEnabled: Bool,
        preset: EqualizerPreset,
        gains: [Double]? = nil,
        boost: Double = 0
    ) {
        self.isEnabled = isEnabled
        self.preset = preset
        let resolved = gains ?? preset.gains ?? Self.flatGains
        self.gains = Self.conform(resolved)
        self.boost = min(max(boost, 0), Self.boostLimit)
    }

    private static func conform(_ gains: [Double]) -> [Double] {
        (0..<EqualizerBand.count).map { index in
            guard index < gains.count, gains[index].isFinite else { return 0 }
            return min(max(gains[index], -gainLimit), gainLimit)
        }
    }

    // MARK: - What the engine applies

    /// The gains to hand the audio unit: flat while the equalizer is off.
    ///
    /// The curve is kept rather than cleared when it is switched off, so
    /// turning it back on returns what the listener had. Zeroing it here
    /// rather than at the call site means "off" cannot be half-applied by a
    /// bypass that failed to take.
    public var effectiveGains: [Double] { isEnabled ? gains : Self.flatGains }

    public var effectiveBoost: Double { isEnabled ? boost : 0 }

    /// True when the settings would change nothing even switched on.
    public var isFlat: Bool { gains.allSatisfy { $0 == 0 } && boost == 0 }

    // MARK: - Changing them

    public func enabled(_ isEnabled: Bool) -> EqualizerSettings {
        EqualizerSettings(isEnabled: isEnabled, preset: preset, gains: gains, boost: boost)
    }

    /// Switching to a named preset takes its curve. Switching to `custom`
    /// keeps whatever is on the sliders, which is the only thing it could
    /// mean.
    public func applying(_ preset: EqualizerPreset) -> EqualizerSettings {
        EqualizerSettings(
            isEnabled: isEnabled,
            preset: preset,
            gains: preset.gains ?? gains,
            boost: boost
        )
    }

    /// Moves one band.
    ///
    /// The preset follows the curve rather than the other way round: moving a
    /// slider off a named curve says Custom, and dragging it back onto one
    /// says that curve's name again. A preset label that keeps claiming
    /// "Voice" after the listener has changed three bands is a lie about what
    /// they are hearing.
    public func settingGain(_ gain: Double, forBandAt index: Int) -> EqualizerSettings {
        guard EqualizerBand.all.indices.contains(index) else { return self }
        var updated = gains
        updated[index] = gain
        return EqualizerSettings(
            isEnabled: isEnabled,
            preset: Self.preset(matching: Self.conform(updated)),
            gains: updated,
            boost: boost
        )
    }

    public func settingBoost(_ boost: Double) -> EqualizerSettings {
        EqualizerSettings(isEnabled: isEnabled, preset: preset, gains: gains, boost: boost)
    }

    /// Back to a flat curve and no boost, leaving the equalizer switched on.
    public func reset() -> EqualizerSettings {
        EqualizerSettings(isEnabled: isEnabled, preset: .flat, boost: 0)
    }

    /// The named preset with exactly this curve, or `custom`.
    static func preset(matching gains: [Double]) -> EqualizerPreset {
        EqualizerPreset.named.first { $0.gains == gains } ?? .custom
    }

    // MARK: - Codable

    /// Decoded through the validating initialiser, so a stored curve from an
    /// older build — or a hand-edited defaults plist — cannot arrive with the
    /// wrong number of bands or a gain outside the slider's range.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            isEnabled: try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false,
            preset: try container.decodeIfPresent(EqualizerPreset.self, forKey: .preset) ?? .custom,
            gains: try container.decodeIfPresent([Double].self, forKey: .gains),
            boost: try container.decodeIfPresent(Double.self, forKey: .boost) ?? 0
        )
    }
}
