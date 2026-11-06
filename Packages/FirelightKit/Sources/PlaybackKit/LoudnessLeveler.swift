import AudioToolbox
import CoreAudio
import Foundation

/// Evens out the volume of a voice, and keeps it from clipping.
///
/// Plain Swift rather than a second Apple audio unit chained behind the
/// equalizer, for one reason: this can be tested. A chain of audio units can
/// only be judged by listening; this takes buffers and gives buffers back, so
/// "quiet passages come up", "loud ones come down", "silence stays silent"
/// and "nothing exceeds full scale" are assertions rather than hopes.
///
/// It is a feed-forward compressor — a smoothed peak envelope measured across
/// every channel together, so the stereo image does not lurch — with make-up
/// gain, followed by a soft ceiling. The ceiling also catches the equalizer's
/// volume boost, which could otherwise push a loud passage past full scale.
///
/// Real-time rules apply to everything here: no allocation, no locks, no
/// calls that can block. The caller provides the scratch memory.
struct LoudnessLeveler {
    /// Envelope level, in dBFS, above which the signal is turned down.
    static let thresholdDB: Float = -30
    /// 2.5 dB in for every 1 dB out above the threshold.
    static let ratio: Float = 2.5
    /// Added to everything above the noise floor. This is what raises the quiet
    /// passages; the compression is what stops the loud ones rising with them.
    static let makeupDB: Float = 8
    /// Below this the make-up gain fades out, so a quiet room tone is not
    /// turned into audible hiss.
    static let noiseFloorDB: Float = -60
    /// -1 dBFS. Above it the waveform is rounded off rather than cut.
    static let ceiling: Float = 0.891

    private let attack: Float
    private let release: Float
    private(set) var envelope: Float = 0

    init(sampleRate: Double) {
        let rate = Float(max(sampleRate, 8_000))
        // One-pole smoothing coefficients: 10 ms to react to a rise, 250 ms to
        // let go, so a word's end does not pump the gain.
        attack = 1 - exp(-1 / (rate * 0.010))
        release = 1 - exp(-1 / (rate * 0.250))
    }

    /// The gain, in dB, for a given envelope level. Pure.
    static func gainDB(forEnvelope envelope: Float) -> Float {
        let level = 20 * log10(max(envelope, 1e-6))
        let over = level - thresholdDB
        let reduction = over > 0 ? over * (1 - 1 / ratio) : 0
        // Make-up fades in over the 10 dB above the noise floor.
        let fade = min(max((level - noiseFloorDB) / 10, 0), 1)
        return makeupDB * fade - reduction
    }

    /// Rounds the signal off above the ceiling. Never exceeds full scale.
    @inline(__always)
    static func softCeiling(_ sample: Float) -> Float {
        let magnitude = abs(sample)
        guard magnitude > ceiling else { return sample }
        let headroom = 1 - ceiling
        let shaped = ceiling + headroom * tanh((magnitude - ceiling) / headroom)
        return sample < 0 ? -shaped : shaped
    }

    /// Processes `frames` frames in place and returns the peak of the result.
    ///
    /// `scratch` must have room for `frames` floats. With `levelling` off the
    /// gain stage is skipped, and with `ceiling` off the samples are left
    /// exactly as they were — the call then only measures, for the silence
    /// detector.
    mutating func process(
        _ buffers: UnsafeMutableAudioBufferListPointer,
        frames: Int,
        scratch: UnsafeMutablePointer<Float>,
        levelling: Bool,
        ceiling: Bool
    ) -> Float {
        guard frames > 0 else { return 0 }

        // Pass one: one gain per frame, from the loudest channel.
        if levelling {
            for frame in 0..<frames {
                var level: Float = 0
                for buffer in buffers {
                    guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                    let channels = max(Int(buffer.mNumberChannels), 1)
                    let available = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size / channels
                    guard frame < available else { continue }
                    for channel in 0..<channels {
                        level = max(level, abs(data[frame * channels + channel]))
                    }
                }
                let coefficient = level > envelope ? attack : release
                envelope += (level - envelope) * coefficient
                scratch[frame] = pow(10, Self.gainDB(forEnvelope: envelope) / 20)
            }
        }

        // Pass two: apply it, round off anything over the ceiling, and note
        // the peak for the silence detector.
        var peak: Float = 0
        for buffer in buffers {
            guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let channels = max(Int(buffer.mNumberChannels), 1)
            let available = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size / channels
            let count = min(frames, available)
            for frame in 0..<count {
                let gain: Float = levelling ? scratch[frame] : 1
                for channel in 0..<channels {
                    let index = frame * channels + channel
                    let scaled = data[index] * gain
                    let value = ceiling ? Self.softCeiling(scaled) : scaled
                    if levelling || ceiling { data[index] = value }
                    peak = max(peak, abs(value))
                }
            }
        }
        return peak
    }
}
