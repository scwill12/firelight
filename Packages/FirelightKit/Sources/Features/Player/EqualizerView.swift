import DesignSystem
import PlaybackKit
import SwiftUI

/// The equalizer.
///
/// Five bands, a handful of named curves, and a boost for narrators recorded
/// too quietly to hear in a car. Every change takes effect on whatever is
/// playing as it is made, because an equalizer you cannot hear while you
/// adjust it is a guessing game.
struct EqualizerView: View {
    @Environment(AppEnvironment.self) private var environment

    private var player: PlaybackController { environment.player }
    private var settings: EqualizerSettings { player.equalizer }

    var body: some View {
        List {
            voiceSection
            switchSection
            if settings.isEnabled {
                presetSection
                bandSection
                boostSection
                resetSection
            }
        }
        .animation(Motion.quick, value: settings.isEnabled)
        .firelightPage()
        .navigationTitle(Text(L("Equalizer and voice")))
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - Voice

    private var voiceSection: some View {
        Section {
            Toggle(L("Even out volume"), isOn: Binding(
                get: { player.sound.evensOutVolume },
                set: {
                    var sound = player.sound
                    sound.evensOutVolume = $0
                    player.setSound(sound)
                }
            ))
            Toggle(L("Skip silence"), isOn: Binding(
                get: { player.sound.skipsSilence },
                set: {
                    var sound = player.sound
                    sound.skipsSilence = $0
                    player.setSound(sound)
                }
            ))
        } header: {
            Text(L("Voice"))
        } footer: {
            Text(L("Even out volume brings up quiet passages and turns down loud ones, so you stop reaching for the volume. Skip silence plays through pauses in the narration faster; the speech itself is untouched."))
        }
    }

    // MARK: - On and off

    private var switchSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { settings.isEnabled },
                set: { player.setEqualizer(settings.enabled($0)) }
            )) {
                Text("Equalizer", bundle: .module)
            }
        } footer: {
            Text(
                "Shapes the sound of every book. Turned off it is not just flat — nothing is added to the audio at all, so it costs no battery.",
                bundle: .module
            )
        }
    }

    // MARK: - Presets

    private var presetSection: some View {
        Section {
            ForEach(EqualizerPreset.named) { preset in
                Button {
                    player.setEqualizer(settings.applying(preset))
                    Haptics.selection()
                } label: {
                    row(for: preset)
                }
                .buttonStyle(.plain)
            }

            // Only shown once it is what you are on. Picking "Custom" from a
            // list would do nothing, since custom has no curve of its own.
            if settings.preset == .custom {
                row(for: .custom)
            }
        } header: {
            Text("Preset", bundle: .module)
        }
    }

    private func row(for preset: EqualizerPreset) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.m) {
            VStack(alignment: .leading, spacing: Spacing.hair) {
                Text(preset.title)
                    .font(Typography.body)
                    .foregroundStyle(Palette.primaryText)
                Text(preset.detail)
                    .font(Typography.caption)
                    .foregroundStyle(Palette.secondaryText)
            }
            Spacer(minLength: Spacing.s)
            if settings.preset == preset {
                Image(systemName: "checkmark")
                    .foregroundStyle(Palette.accent)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(settings.preset == preset ? [.isButton, .isSelected] : .isButton)
    }

    // MARK: - Bands

    private var bandSection: some View {
        Section {
            ForEach(Array(EqualizerBand.all.enumerated()), id: \.element.id) { index, band in
                // Label above the slider rather than beside it: a frequency
                // and a reading either side of a slider collapse into
                // nothing at the larger Dynamic Type sizes.
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    HStack {
                        Text(band.label)
                            .font(Typography.duration)
                            .foregroundStyle(Palette.primaryText)
                        Spacer()
                        Text(Self.decibels(settings.gains[index]))
                            .font(Typography.timecode)
                            .foregroundStyle(Palette.secondaryText)
                    }
                    Slider(
                        value: Binding(
                            get: { settings.gains[index] },
                            set: { player.setEqualizer(settings.settingGain($0, forBandAt: index)) }
                        ),
                        in: -EqualizerSettings.gainLimit...EqualizerSettings.gainLimit,
                        step: 1
                    )
                    .accessibilityLabel(Text(band.label))
                    .accessibilityValue(Text(Self.decibels(settings.gains[index])))
                }
                .padding(.vertical, Spacing.xs)
            }
        } header: {
            Text("Bands", bundle: .module)
        } footer: {
            Text("Zero is the recording as it was made.", bundle: .module)
        }
    }

    // MARK: - Boost

    private var boostSection: some View {
        Section {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                HStack {
                    Text("Boost", bundle: .module)
                        .font(Typography.duration)
                        .foregroundStyle(Palette.primaryText)
                    Spacer()
                    Text(Self.decibels(settings.boost))
                        .font(Typography.timecode)
                        .foregroundStyle(Palette.secondaryText)
                }
                Slider(
                    value: Binding(
                        get: { settings.boost },
                        set: { player.setEqualizer(settings.settingBoost($0)) }
                    ),
                    in: 0...EqualizerSettings.boostLimit,
                    step: 1
                )
                .accessibilityLabel(Text(L("Boost")))
                .accessibilityValue(Text(Self.decibels(settings.boost)))
            }
            .padding(.vertical, Spacing.xs)
        } header: {
            Text("Volume boost", bundle: .module)
        } footer: {
            Text(
                "Lifts a narrator who was recorded too quietly. Past the point where the recording was already loud it distorts, so add only as much as you need.",
                bundle: .module
            )
        }
    }

    // MARK: - Reset

    private var resetSection: some View {
        Section {
            Button {
                player.setEqualizer(settings.reset())
                Haptics.selection()
            } label: {
                Text("Flatten everything", bundle: .module)
            }
            .disabled(settings.isFlat)
        }
    }

    /// "+4 dB", "0 dB". No sign on zero, which would read as a setting rather
    /// than the absence of one.
    private static func decibels(_ value: Double) -> String {
        let rounded = Int(value.rounded())
        let number = rounded.formatted(.number.sign(strategy: .always(includingZero: false)))
        return L("\(number) dB")
    }
}

private extension EqualizerPreset {
    var title: String {
        switch self {
        case .flat: L("Flat")
        case .voice: L("Voice")
        case .warm: L("Warm")
        case .bright: L("Bright")
        case .lessBass: L("Less bass")
        case .custom: L("Custom")
        }
    }

    var detail: String {
        switch self {
        case .flat: L("The recording untouched.")
        case .voice: L("Trims rumble and boom, lifts the consonants.")
        case .warm: L("Takes the edge off a harsh or hissing recording.")
        case .bright: L("More treble, for hearing that has lost some.")
        case .lessBass: L("For bass-heavy earbuds, or a noisy car.")
        case .custom: L("Your own curve.")
        }
    }
}
