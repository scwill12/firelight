import AudioToolbox
import CoreAudio
import Foundation
import Testing
@testable import PlaybackKit

// MARK: - Helpers

/// Owns the memory behind an `AudioBufferList`, because the leveller works on
/// the real structure a tap is handed and not on a convenient array.
private final class TestBuffers {
    let list: UnsafeMutableAudioBufferListPointer
    private var storage: [UnsafeMutablePointer<Float>] = []
    let frames: Int

    /// `channels` separate mono buffers (non-interleaved, as a tap usually is)
    /// or one buffer with `channels` interleaved.
    init(frames: Int, channels: Int, interleaved: Bool = false) {
        self.frames = frames
        let bufferCount = interleaved ? 1 : channels
        list = AudioBufferList.allocate(maximumBuffers: bufferCount)
        for index in 0..<bufferCount {
            let perBuffer = interleaved ? channels : 1
            let memory = UnsafeMutablePointer<Float>.allocate(capacity: frames * perBuffer)
            memory.initialize(repeating: 0, count: frames * perBuffer)
            storage.append(memory)
            list[index] = AudioBuffer(
                mNumberChannels: UInt32(perBuffer),
                mDataByteSize: UInt32(frames * perBuffer * MemoryLayout<Float>.size),
                mData: UnsafeMutableRawPointer(memory)
            )
        }
    }

    deinit {
        storage.forEach { $0.deallocate() }
        list.unsafeMutablePointer.deallocate()
    }

    func fillSine(buffer: Int = 0, amplitude: Float, sampleRate: Float = 44_100, frequency: Float = 440) {
        let count = Int(list[buffer].mDataByteSize) / MemoryLayout<Float>.size
        let channels = Int(list[buffer].mNumberChannels)
        for frame in 0..<(count / channels) {
            let value = amplitude * sin(2 * .pi * frequency * Float(frame) / sampleRate)
            for channel in 0..<channels { storage[buffer][frame * channels + channel] = value }
        }
    }

    func samples(buffer: Int = 0) -> [Float] {
        let count = Int(list[buffer].mDataByteSize) / MemoryLayout<Float>.size
        return Array(UnsafeBufferPointer(start: storage[buffer], count: count))
    }
}

private func rmsDB(_ samples: [Float]) -> Float {
    guard !samples.isEmpty else { return -.infinity }
    let power = samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)
    return 10 * log10(max(power, 1e-12))
}

/// Runs a steady sine through a fresh leveller for long enough to settle and
/// returns the level of the last tenth of a second, in dB.
private func settledLevel(amplitude: Float, levelling: Bool = true) -> Float {
    let sampleRate = 44_100
    let block = 1024
    var leveler = LoudnessLeveler(sampleRate: Double(sampleRate))
    let scratch = UnsafeMutablePointer<Float>.allocate(capacity: block)
    defer { scratch.deallocate() }

    var last: [Float] = []
    var offset = 0
    for _ in 0..<(sampleRate * 2 / block) {
        let buffers = TestBuffers(frames: block, channels: 1)
        let count = block
        for frame in 0..<count {
            let value = amplitude * sin(2 * .pi * 440 * Float(offset + frame) / Float(sampleRate))
            buffers.list[0].mData!.assumingMemoryBound(to: Float.self)[frame] = value
        }
        offset += count
        _ = leveler.process(buffers.list, frames: block, scratch: scratch, levelling: levelling, ceiling: true)
        last = buffers.samples()
    }
    return rmsDB(last)
}

// MARK: - The leveller

@Suite("Volume leveller")
struct LoudnessLevellerTests {
    @Test("Quiet passages come up and loud ones come down")
    func narrowsTheRange() {
        let quietIn = rmsDB((0..<44_100).map { 0.01 * sin(2 * .pi * 440 * Float($0) / 44_100) })
        let loudIn = rmsDB((0..<44_100).map { 0.5 * sin(2 * .pi * 440 * Float($0) / 44_100) })

        let quietOut = settledLevel(amplitude: 0.01)
        let loudOut = settledLevel(amplitude: 0.5)

        #expect(quietOut > quietIn + 6, "quiet \(quietIn) → \(quietOut)")
        #expect(loudOut < loudIn - 3, "loud \(loudIn) → \(loudOut)")
        // The point of the feature: the gap between them gets smaller.
        #expect((loudOut - quietOut) < (loudIn - quietIn) - 8)
    }

    @Test("With levelling off, a signal below the ceiling is left exactly as it was")
    func offIsTransparent() {
        #expect(abs(settledLevel(amplitude: 0.3, levelling: false)
            - rmsDB((0..<44_100).map { 0.3 * sin(2 * .pi * 440 * Float($0) / 44_100) })) < 0.5)
    }

    @Test("Nothing exceeds full scale, however hot the input")
    func neverClips() {
        let scratch = UnsafeMutablePointer<Float>.allocate(capacity: 4096)
        defer { scratch.deallocate() }
        var leveler = LoudnessLeveler(sampleRate: 44_100)
        let buffers = TestBuffers(frames: 4096, channels: 1)
        buffers.fillSine(amplitude: 8) // +18 dBFS
        let peak = leveler.process(buffers.list, frames: 4096, scratch: scratch, levelling: true, ceiling: true)
        #expect(peak <= 1.0)
        #expect(buffers.samples().allSatisfy { abs($0) <= 1.0 })
    }

    @Test("The ceiling alone also stops the equalizer's boost clipping")
    func ceilingWithoutLevelling() {
        let scratch = UnsafeMutablePointer<Float>.allocate(capacity: 2048)
        defer { scratch.deallocate() }
        var leveler = LoudnessLeveler(sampleRate: 44_100)
        let buffers = TestBuffers(frames: 2048, channels: 1)
        buffers.fillSine(amplitude: 3)
        _ = leveler.process(buffers.list, frames: 2048, scratch: scratch, levelling: false, ceiling: true)
        #expect(buffers.samples().allSatisfy { abs($0) <= 1.0 })
    }

    @Test("Below the ceiling the shaper changes nothing")
    func softCeilingIsTransparentBelowTheKnee() {
        for value: Float in [0, 0.1, -0.5, 0.89, -0.89] {
            #expect(LoudnessLeveler.softCeiling(value) == value)
        }
    }

    @Test("Above the ceiling the shaper rises but never reaches full scale by much, and keeps the sign")
    func softCeilingShape() {
        let a = LoudnessLeveler.softCeiling(0.95)
        let b = LoudnessLeveler.softCeiling(1.5)
        #expect(a > LoudnessLeveler.ceiling && b > a && b <= 1.0)
        #expect(LoudnessLeveler.softCeiling(-1.5) == -b)
    }

    @Test("Silence stays silent")
    func silenceStaysSilent() {
        let scratch = UnsafeMutablePointer<Float>.allocate(capacity: 1024)
        defer { scratch.deallocate() }
        var leveler = LoudnessLeveler(sampleRate: 44_100)
        let buffers = TestBuffers(frames: 1024, channels: 1)
        let peak = leveler.process(buffers.list, frames: 1024, scratch: scratch, levelling: true, ceiling: true)
        #expect(peak == 0)
        #expect(buffers.samples().allSatisfy { $0 == 0 })
    }

    @Test("Room tone is not boosted into hiss")
    func noiseFloorIsNotAmplified() {
        // -80 dBFS is below the noise floor, where make-up gain must be zero.
        #expect(LoudnessLeveler.gainDB(forEnvelope: 0.0001) <= 0.001)
        #expect(LoudnessLeveler.gainDB(forEnvelope: 0) <= 0.001)
    }

    @Test("Make-up gain never exceeds what is configured")
    func gainIsBounded() {
        for exponent in stride(from: -80.0, through: 0.0, by: 2.0) {
            let envelope = Float(pow(10, exponent / 20))
            #expect(LoudnessLeveler.gainDB(forEnvelope: envelope) <= LoudnessLeveler.makeupDB + 0.001)
        }
    }

    @Test("A louder input is never made quieter than a softer one")
    func outputIsMonotonic() {
        var previous = -Float.infinity
        for exponent in stride(from: -70.0, through: 0.0, by: 1.0) {
            let envelope = Float(pow(10, exponent / 20))
            let out = Float(exponent) + LoudnessLeveler.gainDB(forEnvelope: envelope)
            #expect(out >= previous - 0.001, "inverted at \(exponent) dB")
            previous = out
        }
    }

    @Test("Both channels get the same gain, so the stereo image holds")
    func channelsAreLinked() {
        let scratch = UnsafeMutablePointer<Float>.allocate(capacity: 4096)
        defer { scratch.deallocate() }
        var leveler = LoudnessLeveler(sampleRate: 44_100)
        let buffers = TestBuffers(frames: 4096, channels: 2)
        buffers.fillSine(buffer: 0, amplitude: 0.5)
        buffers.fillSine(buffer: 1, amplitude: 0.05)
        let inputRatio = rmsDB(buffers.samples(buffer: 0)) - rmsDB(buffers.samples(buffer: 1))
        _ = leveler.process(buffers.list, frames: 4096, scratch: scratch, levelling: true, ceiling: true)
        let outputRatio = rmsDB(buffers.samples(buffer: 0)) - rmsDB(buffers.samples(buffer: 1))
        #expect(abs(inputRatio - outputRatio) < 0.5)
    }

    @Test("Interleaved audio is handled the same way")
    func interleaved() {
        let scratch = UnsafeMutablePointer<Float>.allocate(capacity: 2048)
        defer { scratch.deallocate() }
        var leveler = LoudnessLeveler(sampleRate: 44_100)
        let buffers = TestBuffers(frames: 2048, channels: 2, interleaved: true)
        buffers.fillSine(amplitude: 6)
        _ = leveler.process(buffers.list, frames: 2048, scratch: scratch, levelling: true, ceiling: true)
        #expect(buffers.samples().allSatisfy { abs($0) <= 1.0 })
    }

    @Test("With neither stage on it only measures, and the samples are untouched")
    func measureOnly() {
        let scratch = UnsafeMutablePointer<Float>.allocate(capacity: 1024)
        defer { scratch.deallocate() }
        var leveler = LoudnessLeveler(sampleRate: 44_100)
        let buffers = TestBuffers(frames: 1024, channels: 1)
        buffers.fillSine(amplitude: 2) // would be rounded off if the ceiling ran
        let before = buffers.samples()
        let peak = leveler.process(buffers.list, frames: 1024, scratch: scratch, levelling: false, ceiling: false)
        #expect(buffers.samples() == before)
        #expect(abs(peak - 2) < 0.01)
    }

    @Test("Zero frames is a no-op")
    func zeroFrames() {
        let scratch = UnsafeMutablePointer<Float>.allocate(capacity: 1)
        defer { scratch.deallocate() }
        var leveler = LoudnessLeveler(sampleRate: 44_100)
        let buffers = TestBuffers(frames: 8, channels: 1)
        #expect(leveler.process(buffers.list, frames: 0, scratch: scratch, levelling: true, ceiling: true) == 0)
    }

    @Test("A nonsense sample rate is clamped rather than producing NaN")
    func sampleRateIsClamped() {
        let scratch = UnsafeMutablePointer<Float>.allocate(capacity: 512)
        defer { scratch.deallocate() }
        var leveler = LoudnessLeveler(sampleRate: 0)
        let buffers = TestBuffers(frames: 512, channels: 1)
        buffers.fillSine(amplitude: 0.3)
        _ = leveler.process(buffers.list, frames: 512, scratch: scratch, levelling: true, ceiling: true)
        #expect(buffers.samples().allSatisfy { $0.isFinite })
    }
}

// MARK: - Silence

@Suite("Silence skipping")
struct SilenceSkipperTests {
    private let loud: Float = 0.2
    private let quiet: Float = 0.001

    @Test("Speech never triggers it")
    func speechIsLeftAlone() {
        var skipper = SilenceSkipper()
        for _ in 0..<100 {
            #expect(skipper.update(peak: loud, sawAudio: true, interval: 0.1) == .unchanged)
        }
        #expect(!skipper.isSkipping)
    }

    @Test("A short pause, like a comma, is left alone")
    func shortPause() {
        var skipper = SilenceSkipper()
        for _ in 0..<3 { // 0.3 s
            #expect(skipper.update(peak: quiet, sawAudio: true, interval: 0.1) == .unchanged)
        }
        #expect(skipper.update(peak: loud, sawAudio: true, interval: 0.1) == .unchanged)
        #expect(!skipper.isSkipping)
    }

    @Test("A long pause speeds up once, and speech brings it back")
    func longPause() {
        var skipper = SilenceSkipper()
        var decisions: [SilenceSkipper.Decision] = []
        for _ in 0..<10 { decisions.append(skipper.update(peak: quiet, sawAudio: true, interval: 0.1)) }
        #expect(decisions.filter { $0 == .speedUp }.count == 1)
        #expect(skipper.isSkipping)
        #expect(skipper.update(peak: loud, sawAudio: true, interval: 0.1) == .restore)
        #expect(!skipper.isSkipping)
    }

    @Test("No audio at all is not silence — a stall must not race ahead")
    func noAudioIsNotSilence() {
        var skipper = SilenceSkipper()
        for _ in 0..<20 {
            #expect(skipper.update(peak: 0, sawAudio: false, interval: 0.1) == .unchanged)
        }
        #expect(!skipper.isSkipping)
    }

    @Test("Audio stopping mid-skip restores the speed")
    func stallDuringSkip() {
        var skipper = SilenceSkipper()
        for _ in 0..<6 { _ = skipper.update(peak: quiet, sawAudio: true, interval: 0.1) }
        #expect(skipper.isSkipping)
        #expect(skipper.update(peak: 0, sawAudio: false, interval: 0.1) == .restore)
    }

    @Test("Resetting, on a seek or a pause, restores too")
    func resetRestores() {
        var skipper = SilenceSkipper()
        for _ in 0..<6 { _ = skipper.update(peak: quiet, sawAudio: true, interval: 0.1) }
        #expect(skipper.reset() == .restore)
        #expect(skipper.reset() == .unchanged)
        #expect(skipper.silentFor == 0)
    }

    @Test("The sped-up rate doubles the listener's but never passes 4×")
    func rates() {
        #expect(SilenceSkipper.rate(base: 1.5, skipping: false) == 1.5)
        #expect(SilenceSkipper.rate(base: 1.5, skipping: true) == 3)
        #expect(SilenceSkipper.rate(base: 2, skipping: true) == 4)
        #expect(SilenceSkipper.rate(base: 3, skipping: true) == 4)
        #expect(SilenceSkipper.rate(base: 1, skipping: true) == 2)
    }
}

@Suite("Level meter")
struct AudioLevelMeterTests {
    @Test("It keeps the loudest peak and counts the buffers")
    func keepsTheMaximum() {
        let meter = AudioLevelMeter()
        meter.record(peak: 0.1)
        meter.record(peak: 0.7)
        meter.record(peak: 0.3)
        let reading = meter.takeReading()
        #expect(reading.peak == 0.7)
        #expect(reading.blocks == 3)
    }

    @Test("Reading it starts a fresh window")
    func resets() {
        let meter = AudioLevelMeter()
        meter.record(peak: 0.9)
        _ = meter.takeReading()
        #expect(meter.takeReading() == .init(peak: 0, blocks: 0))
        meter.record(peak: 0.2)
        #expect(meter.takeReading().peak == 0.2)
    }

    @Test("Peaks from many threads still give the true maximum")
    func concurrentWrites() async {
        let meter = AudioLevelMeter()
        await withTaskGroup(of: Void.self) { group in
            for thread in 0..<8 {
                group.addTask {
                    for step in 0..<1000 { meter.record(peak: Float(thread * 1000 + step) / 8000) }
                }
            }
        }
        let reading = meter.takeReading()
        #expect(reading.blocks == 8000)
        #expect(reading.peak == Float(7999) / 8000)
    }
}

// MARK: - Settings

@Suite("Sound enhancement settings")
struct SoundEnhancementSettingsTests {
    @Test("Both are off by default, so nothing needs a tap")
    func offByDefault() {
        #expect(!SoundEnhancements.default.isAnyEnabled)
        #expect(!AudioEqualizer.needsTap(settings: .default, sound: .default))
    }

    @Test("Either feature, or the equalizer, is enough to need a tap")
    func needsTap() {
        #expect(AudioEqualizer.needsTap(settings: .default.enabled(true), sound: .default))
        #expect(AudioEqualizer.needsTap(settings: .default, sound: .init(evensOutVolume: true, skipsSilence: false)))
        #expect(AudioEqualizer.needsTap(settings: .default, sound: .init(evensOutVolume: false, skipsSilence: true)))
    }

    @Test("A half-written preference keeps what it has")
    func tolerantDecoding() throws {
        let decoded = try JSONDecoder().decode(SoundEnhancements.self, from: Data(#"{"skipsSilence":true}"#.utf8))
        #expect(decoded.skipsSilence)
        #expect(!decoded.evensOutVolume)
    }

    @Test("It survives a round trip through the store")
    func storeRoundTrip() throws {
        let suite = "firelight.tests.sound.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PlaybackSettingsStore(defaults: defaults)
        #expect(store.sound == .default)
        store.sound = .init(evensOutVolume: true, skipsSilence: true)
        #expect(store.sound == .init(evensOutVolume: true, skipsSilence: true))
    }

    @Test("An unreadable preference falls back to the default")
    func unreadable() throws {
        let suite = "firelight.tests.sound.bad.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data("nope".utf8), forKey: "firelight.sound")
        #expect(PlaybackSettingsStore(defaults: defaults).sound == .default)
    }
}
