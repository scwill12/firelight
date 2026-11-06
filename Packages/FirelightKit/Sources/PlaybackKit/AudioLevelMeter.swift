import Foundation
import Synchronization

/// What the audio tap tells the rest of the app about the sound going by.
///
/// Written from the real-time audio thread and read from the main actor, so it
/// is built from atomics alone: no lock the audio thread could wait on.
/// A non-negative float's bit pattern orders the same way as its value, which
/// is what lets "keep the largest" be a compare-and-swap on integers.
final class AudioLevelMeter: Sendable {
    private let peakBits = Atomic<UInt32>(0)
    private let blocks = Atomic<UInt64>(0)

    struct Reading: Equatable {
        /// The loudest sample since the previous reading.
        let peak: Float
        /// How many buffers were processed in that time.
        let blocks: UInt64
    }

    /// Audio thread. Lock-free and allocation-free.
    func record(peak: Float) {
        let bits = peak.bitPattern
        var current = peakBits.load(ordering: .relaxed)
        while bits > current {
            let (exchanged, original) = peakBits.compareExchange(
                expected: current, desired: bits, ordering: .relaxed
            )
            if exchanged { break }
            current = original
        }
        blocks.add(1, ordering: .relaxed)
    }

    /// Main actor. Returns what was heard since the last call and starts again.
    func takeReading() -> Reading {
        let bits = peakBits.exchange(0, ordering: .relaxed)
        let count = blocks.exchange(0, ordering: .relaxed)
        return Reading(peak: Float(bitPattern: bits), blocks: count)
    }
}
