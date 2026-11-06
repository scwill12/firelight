import Foundation
import Testing
@testable import PlaybackKit

/// The equalizer's curve, which is the part that can be reasoned about.
///
/// What the audio unit does with the curve cannot be tested here and is not
/// pretended to be: a tap runs on a real-time thread inside AVFoundation, and
/// the only honest check of it is listening to a book on a device. What *is*
/// testable is everything that decides which numbers reach it — the clamping,
/// the preset bookkeeping, and the rule that "off" means flat rather than
/// "whatever was last set".
@Suite("Equalizer settings")
struct EqualizerSettingsTests {
    @Test("Every named preset has one gain per band")
    func presetsCoverEveryBand() throws {
        for preset in EqualizerPreset.named {
            let gains = try #require(preset.gains, "\(preset) has no curve")
            #expect(gains.count == EqualizerBand.count)
        }
    }

    @Test("Custom has no curve of its own — it is whatever the sliders say")
    func customHasNoCurve() {
        #expect(EqualizerPreset.custom.gains == nil)
        #expect(!EqualizerPreset.named.contains(.custom))
    }

    @Test("Flat changes nothing")
    func flatIsFlat() {
        #expect(EqualizerPreset.flat.gains == EqualizerSettings.flatGains)
    }

    @Test("Off by default, but already set to Voice")
    func defaultIsOffAndUseful() {
        // Turning the switch on should do something. Landing on a flat curve
        // would look like a feature that does not work.
        #expect(EqualizerSettings.default.isEnabled == false)
        #expect(EqualizerSettings.default.preset == .voice)
        #expect(EqualizerSettings.default.gains == EqualizerPreset.voice.gains)
    }

    @Test("A gain past the slider's range is clamped, not accepted")
    func gainsClamp() {
        let settings = EqualizerSettings(
            isEnabled: true, preset: .custom, gains: [40, -40, 0, 3, 0]
        )
        #expect(settings.gains[0] == EqualizerSettings.gainLimit)
        #expect(settings.gains[1] == -EqualizerSettings.gainLimit)
        #expect(settings.gains[3] == 3)
    }

    @Test("A curve with the wrong number of bands is padded and truncated")
    func gainsConformToTheBandCount() {
        let short = EqualizerSettings(isEnabled: true, preset: .custom, gains: [5])
        #expect(short.gains.count == EqualizerBand.count)
        #expect(short.gains[0] == 5)
        #expect(short.gains.dropFirst().allSatisfy { $0 == 0 })

        let long = EqualizerSettings(
            isEnabled: true, preset: .custom, gains: [1, 2, 3, 4, 5, 6, 7]
        )
        #expect(long.gains == [1, 2, 3, 4, 5])
    }

    @Test("A gain that is not a number becomes zero")
    func nonFiniteGainsAreRejected() {
        let settings = EqualizerSettings(
            isEnabled: true, preset: .custom, gains: [.nan, .infinity, 0, 0, 0]
        )
        #expect(settings.gains[0] == 0)
        #expect(settings.gains[1] == 0)
    }

    @Test("The boost only goes up")
    func boostClamps() {
        #expect(EqualizerSettings(isEnabled: true, preset: .flat, boost: -6).boost == 0)
        #expect(
            EqualizerSettings(isEnabled: true, preset: .flat, boost: 99).boost
                == EqualizerSettings.boostLimit
        )
    }

    // MARK: - What "off" means

    @Test("Switched off, nothing is applied — but the curve is kept")
    func offIsFlatButNotForgotten() {
        let on = EqualizerSettings(isEnabled: true, preset: .bright, boost: 6)
        let off = on.enabled(false)

        #expect(off.effectiveGains == EqualizerSettings.flatGains)
        #expect(off.effectiveBoost == 0)
        // Switching it back on has to return what the listener had, or the
        // toggle silently destroys their settings.
        #expect(off.gains == on.gains)
        #expect(off.boost == 6)
        #expect(off.enabled(true).effectiveGains == on.gains)
    }

    @Test("Switched on, the curve is what is applied")
    func onAppliesTheCurve() {
        let settings = EqualizerSettings(isEnabled: true, preset: .voice, boost: 3)
        #expect(settings.effectiveGains == EqualizerPreset.voice.gains)
        #expect(settings.effectiveBoost == 3)
    }

    // MARK: - The preset follows the curve

    @Test("Moving a band says Custom")
    func movingABandBecomesCustom() {
        let settings = EqualizerSettings(isEnabled: true, preset: .voice)
            .settingGain(9, forBandAt: 2)
        #expect(settings.preset == .custom)
        #expect(settings.gains[2] == 9)
    }

    @Test("Dragging back onto a named curve says that curve's name again")
    func landingOnAPresetNamesIt() throws {
        let voice = try #require(EqualizerPreset.voice.gains)
        // Off the curve, then back onto it one band at a time.
        var settings = EqualizerSettings(isEnabled: true, preset: .voice)
            .settingGain(9, forBandAt: 3)
        #expect(settings.preset == .custom)

        settings = settings.settingGain(voice[3], forBandAt: 3)
        #expect(settings.preset == .voice, "a label that still said Custom would be a lie")
    }

    @Test("A band that does not exist is a no-op, not a crash")
    func outOfRangeBandIsIgnored() {
        let settings = EqualizerSettings(isEnabled: true, preset: .voice)
        #expect(settings.settingGain(5, forBandAt: 99) == settings)
        #expect(settings.settingGain(5, forBandAt: -1) == settings)
    }

    @Test("Picking a named preset takes its curve and keeps the boost")
    func applyingAPresetTakesItsCurve() {
        let settings = EqualizerSettings(isEnabled: true, preset: .flat, boost: 4)
            .applying(.lessBass)
        #expect(settings.gains == EqualizerPreset.lessBass.gains)
        #expect(settings.boost == 4)
        #expect(settings.isEnabled)
    }

    @Test("Picking Custom keeps the sliders where they are")
    func applyingCustomKeepsTheCurve() {
        let settings = EqualizerSettings(isEnabled: true, preset: .bright)
        #expect(settings.applying(.custom).gains == settings.gains)
    }

    @Test("Flattening clears the curve and the boost but stays switched on")
    func resetFlattensWithoutSwitchingOff() {
        let settings = EqualizerSettings(isEnabled: true, preset: .bright, boost: 8).reset()
        #expect(settings.isFlat)
        #expect(settings.preset == .flat)
        #expect(settings.boost == 0)
        #expect(settings.isEnabled)
    }

    @Test("Flat means flat everywhere, including the boost")
    func isFlatCountsTheBoost() {
        #expect(EqualizerSettings(isEnabled: true, preset: .flat).isFlat)
        // A boost with no curve still changes what you hear, so the Flatten
        // button must not be disabled.
        #expect(!EqualizerSettings(isEnabled: true, preset: .flat, boost: 2).isFlat)
        #expect(!EqualizerSettings(isEnabled: true, preset: .voice).isFlat)
    }

    // MARK: - Bands

    @Test("The bands run low to high, with a shelf at each end")
    func bandsAreOrdered() {
        let frequencies = EqualizerBand.all.map(\.frequency)
        #expect(frequencies == frequencies.sorted())
        #expect(Set(frequencies).count == frequencies.count)
        #expect(EqualizerBand.all.first?.shape == .lowShelf)
        #expect(EqualizerBand.all.last?.shape == .highShelf)
        #expect(EqualizerBand.all.dropFirst().dropLast().allSatisfy { $0.shape == .parametric })
    }

    @Test("Every band has a label with a unit on it")
    func bandsAreLabelled() {
        for band in EqualizerBand.all {
            #expect(band.label.contains("Hz"), "\(band.frequency) read as \(band.label)")
        }
    }

    @Test("Speech sits inside the range the bands cover")
    func bandsCoverSpeech() {
        // The point of these five frequencies is the voice: rumble below it,
        // the consonants that carry intelligibility around 3 kHz, and hiss
        // above. A band set that missed 3 kHz would miss the feature.
        let frequencies = EqualizerBand.all.map(\.frequency)
        #expect(frequencies.contains { $0 <= 100 })
        #expect(frequencies.contains { (2000...5000).contains($0) })
        #expect(frequencies.contains { $0 >= 6000 })
    }

    // MARK: - Storage

    @Test("The settings survive a round trip through JSON")
    func codableRoundTrips() throws {
        let original = EqualizerSettings(
            isEnabled: true, preset: .custom, gains: [1, -2, 3, -4, 5], boost: 7
        )
        let data = try JSONEncoder().encode(original)
        #expect(try JSONDecoder().decode(EqualizerSettings.self, from: data) == original)
    }

    @Test("A stored curve from a build with different bands is conformed, not trusted")
    func decodingConformsTheCurve() throws {
        // Written by a hypothetical three-band build. Decoding it as-is would
        // put a gain meant for 1 kHz onto whatever band three became.
        let data = Data(#"{"isEnabled":true,"preset":"custom","gains":[2,4,6],"boost":200}"#.utf8)
        let decoded = try JSONDecoder().decode(EqualizerSettings.self, from: data)
        #expect(decoded.gains.count == EqualizerBand.count)
        #expect(decoded.gains.prefix(3) == [2, 4, 6])
        #expect(decoded.boost == EqualizerSettings.boostLimit)
    }

    @Test("A half-written preference decodes to something usable")
    func decodingToleratesMissingFields() throws {
        let data = Data(#"{"isEnabled":true}"#.utf8)
        let decoded = try JSONDecoder().decode(EqualizerSettings.self, from: data)
        #expect(decoded.isEnabled)
        #expect(decoded.gains == EqualizerSettings.flatGains)
        #expect(decoded.boost == 0)
    }

    @Test("The settings survive a round trip through the store")
    func storeRoundTrips() throws {
        let suite = "firelight.tests.equalizer.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PlaybackSettingsStore(defaults: defaults)

        #expect(store.equalizer == .default)

        let chosen = EqualizerSettings(isEnabled: true, preset: .warm, boost: 5)
        store.equalizer = chosen
        #expect(store.equalizer == chosen)
    }

    @Test("A preference that cannot be read falls back to the default")
    func unreadablePreferenceFallsBack() throws {
        let suite = "firelight.tests.equalizer.bad.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data("not json".utf8), forKey: "firelight.equalizer")

        #expect(PlaybackSettingsStore(defaults: defaults).equalizer == .default)
    }
}
