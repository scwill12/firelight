import AVFoundation
import AudioToolbox
import Foundation
import MediaToolbox
import os
import Synchronization

/// The equalizer, as `AVPlayer` can actually have one.
///
/// `AVPlayer` has no equalizer and no way to add an effect to its output. The
/// only seam into its audio is an `MTAudioProcessingTap`, attached to a player
/// item through an `AVAudioMix`, and inside that tap this file runs Apple's
/// own `kAudioUnitSubType_NBandEQ`. Everything awkward here follows from that:
///
/// 1. **The process callback is a real-time audio thread.** It must not
///    allocate, lock, or call anything that might block. So it does two
///    things: pull the source audio and render it through the audio unit.
///    Gains are not read there — they are pushed into the audio unit from
///    outside, which is what `AudioUnitSetParameter` is for.
/// 2. **The callbacks are C function pointers**, so they are top-level
///    functions reached through the tap's storage pointer. They cannot be
///    closures written inside this type: a closure inherits the isolation of
///    where it was written, and the executor check that inherits with it
///    traps when a framework calls back on its own queue. That is the same
///    trap as `MPMediaItemArtwork`'s request handler and the two KVO
///    handlers in `AudioEngine`.
/// 3. **A book is many files, so there are many taps.** The queue holds a
///    player item per file and each gets its own tap and its own audio unit.
///    The settings live here, once, and every prepared tap registers its
///    audio unit so a slider drag reaches all of them.
///
/// **It costs nothing while switched off.** No tap is attached until the
/// listener turns the equalizer on, so the default install never pays for the
/// extra asset read or the extra pass over every sample.
public final class AudioEqualizer: Sendable {
    /// An audio unit handle that can cross into the lock's closure.
    ///
    /// Swift 6 does not make `OpaquePointer` `Sendable`, and an `AudioUnit`
    /// is exactly that — a pointer whose safe use is what the lock is for.
    /// Carried as its bit pattern, which is `Sendable`, and turned back into
    /// a handle only under the lock.
    private struct UnitHandle: Sendable, Hashable {
        let address: UInt

        init(_ unit: AudioUnit) {
            address = UInt(bitPattern: unit)
        }

        var unit: AudioUnit? { AudioUnit(bitPattern: address) }
    }

    private struct State: Sendable {
        var settings: EqualizerSettings = .default
        var sound: SoundEnhancements = .default
        /// The audio unit of every tap that is currently prepared, keyed by
        /// the address of the tap storage that owns it.
        var units: [UInt: UnitHandle] = [:]
    }

    /// `OSAllocatedUnfairLock` rather than a stored `os_unfair_lock`: the
    /// latter needs a stable address, which a class property does not
    /// promise. The audio thread never takes this lock — only the main actor
    /// setting parameters and the tap's prepare/unprepare, neither of which
    /// is real-time.
    private let state = OSAllocatedUnfairLock(initialState: State())

    /// What the audio thread does to each buffer, as bits it can read without
    /// a lock: 1 = even out the volume, 2 = round off above -1 dBFS, 4 =
    /// measure the level for the silence detector. Zero means the tap only
    /// passes audio through the equalizer.
    private let processingMode = Atomic<Int>(0)

    /// The loudest sound heard, for the silence detector.
    let meter = AudioLevelMeter()

    public init() {}

    fileprivate var mode: Int { processingMode.load(ordering: .relaxed) }

    private static func mode(for settings: EqualizerSettings, sound: SoundEnhancements) -> Int {
        var mode = 0
        if sound.evensOutVolume { mode |= 1 }
        // The ceiling guards the equalizer's boost as well as the leveller's
        // make-up gain, either of which can push a loud passage past full scale.
        if sound.evensOutVolume || (settings.isEnabled && settings.effectiveBoost > 0) { mode |= 2 }
        if sound.skipsSilence { mode |= 4 }
        return mode
    }

    /// Whether any tap needs to exist at all. Nothing is attached otherwise.
    public static func needsTap(settings: EqualizerSettings, sound: SoundEnhancements) -> Bool {
        settings.isEnabled || sound.isAnyEnabled
    }

    public func apply(_ sound: SoundEnhancements) {
        state.withLock { state in
            state.sound = sound
            processingMode.store(Self.mode(for: state.settings, sound: sound), ordering: .relaxed)
        }
    }

    /// How many items ahead of the one playing get a tap.
    ///
    /// Attaching a tap means reading the file's track table, which for a
    /// streaming book is an HTTP round trip. A book split into sixty MP3s
    /// would be sixty of them at once, for files that may not be reached for
    /// hours — so only what is about to play is prepared, and
    /// `AudioEngine` runs this again each time the queue advances.
    static let lookahead = 3

    // MARK: - Settings

    public var settings: EqualizerSettings {
        state.withLock { $0.settings }
    }

    /// Pushes the curve into every live audio unit.
    public func apply(_ settings: EqualizerSettings) {
        state.withLock { state in
            state.settings = settings
            processingMode.store(Self.mode(for: settings, sound: state.sound), ordering: .relaxed)
            for handle in state.units.values {
                guard let unit = handle.unit else { continue }
                Self.setCurve(settings, on: unit)
            }
        }
    }

    fileprivate func register(_ unit: AudioUnit, forStorage key: UInt) {
        let handle = UnitHandle(unit)
        state.withLock { state in
            state.units[key] = handle
            if let unit = handle.unit { Self.setCurve(state.settings, on: unit) }
        }
    }

    /// Called before the unit is disposed, so a concurrent `apply` cannot set
    /// a parameter on a unit that is going away.
    fileprivate func unregister(storage key: UInt) {
        state.withLock { $0.units[key] = nil }
    }

    /// The gains, the boost and the bypass. The band frequencies and shapes
    /// are fixed and set once, in `prepare`.
    private static func setCurve(_ settings: EqualizerSettings, on unit: AudioUnit) {
        let gains = settings.effectiveGains
        for index in EqualizerBand.all.indices {
            let parameter = AudioUnitParameterID(kAUNBandEQParam_Gain) + AudioUnitParameterID(index)
            AudioUnitSetParameter(unit, parameter, kAudioUnitScope_Global, 0, AudioUnitParameterValue(gains[index]), 0)

            // Bypassed rather than only flattened, so a switched-off
            // equalizer stops running five biquads over every sample for the
            // length of a book. The flat gains above are the belt to this
            // braces: a bypass that failed to take cannot leave a curve
            // applied.
            let bypass = AudioUnitParameterID(kAUNBandEQParam_BypassBand) + AudioUnitParameterID(index)
            AudioUnitSetParameter(unit, bypass, kAudioUnitScope_Global, 0, settings.isEnabled ? 0 : 1, 0)
        }
        AudioUnitSetParameter(
            unit,
            AudioUnitParameterID(kAUNBandEQParam_GlobalGain),
            kAudioUnitScope_Global,
            0,
            AudioUnitParameterValue(settings.effectiveBoost),
            0
        )
    }

    // MARK: - Attaching

    /// Gives one player item a tap, unless it already has one.
    ///
    /// The track id is read from a second, throwaway `AVURLAsset` built from
    /// the same URL. An `AVAudioMix` matches its parameters to a track by id,
    /// and the only other way to learn the id is to load the playing asset's
    /// tracks — which hands back an `AVAssetTrack`, a type Swift 6 will not
    /// let cross an isolation boundary. A track id is an `Int32`, which
    /// will. The cost is one metadata read: free for a downloaded file, a
    /// range request for a streamed one.
    @MainActor
    public func attach(to item: AVPlayerItem, url: URL) {
        guard item.audioMix == nil else { return }
        Task { @MainActor in
            guard let trackID = await Self.audioTrackID(url: url),
                  item.audioMix == nil,
                  let tap = Self.makeTap(for: self)
            else { return }

            let parameters = AVMutableAudioMixInputParameters()
            parameters.trackID = trackID
            parameters.audioTapProcessor = tap
            let mix = AVMutableAudioMix()
            mix.inputParameters = [parameters]
            item.audioMix = mix
        }
    }

    private nonisolated static func audioTrackID(url: URL) async -> CMPersistentTrackID? {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio) else { return nil }
        return tracks.first?.trackID
    }

    private static func makeTap(for equalizer: AudioEqualizer) -> MTAudioProcessingTap? {
        // Assigned field by field, not built as a literal: the header warns
        // that on 64-bit the struct's function pointers are misaligned and a
        // static initialiser can fail to link.
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passUnretained(equalizer).toOpaque(),
            init: equalizerTapInit,
            finalize: equalizerTapFinalize,
            prepare: equalizerTapPrepare,
            unprepare: equalizerTapUnprepare,
            process: equalizerTapProcess
        )

        var tap: MTAudioProcessingTap?
        // Post-effects: after the rate change, so the equalizer shapes what
        // the listener will actually hear at 1.5×, not the untouched file.
        let status = MTAudioProcessingTapCreate(
            kCFAllocatorDefault,
            &callbacks,
            kMTAudioProcessingTapCreationFlag_PostEffects,
            &tap
        )
        return status == noErr ? tap : nil
    }
}

// MARK: - The tap's own state

/// What one tap owns. Reached from the C callbacks through the tap's storage
/// pointer, never shared with another tap.
///
/// The init callback hands this to the tap retained and the finalize callback
/// releases it, which is the lifetime the tap's documentation describes.
private final class EqualizerTapStorage {
    /// Strong: the settings outlive any one player item, and the tap is what
    /// keeps this object alive.
    let equalizer: AudioEqualizer
    var unit: AudioUnit?
    /// The tap itself, unmanaged, so the render callback can pull source
    /// audio. The tap owns this object, so a strong reference back would be a
    /// cycle that neither side could break.
    var tap: UnsafeMutableRawPointer?
    /// Where the audio unit thinks it is. It only has to rise.
    var timeStamp = AudioTimeStamp()
    /// Carried out of the render callback so `process` can report it.
    var sourceFlags: MTAudioProcessingTapFlags = 0

    /// The volume leveller and ceiling. Touched only by the audio thread once
    /// prepared.
    var leveler = LoudnessLeveler(sampleRate: 44_100)
    /// One gain per frame, allocated in prepare so the audio thread never has to.
    var scratch: UnsafeMutablePointer<Float>?
    var scratchCapacity = 0
    /// The leveller works on 32-bit float samples, which is what a tap is
    /// normally handed. Anything else is left alone rather than reinterpreted.
    var canProcessFloat = false

    deinit {
        scratch?.deallocate()
    }

    /// Levelling, the ceiling and the level meter, after the equalizer.
    func postProcess(_ list: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        let mode = equalizer.mode
        guard mode != 0, canProcessFloat, let scratch, frames > 0, frames <= scratchCapacity else { return }
        let peak = leveler.process(
            UnsafeMutableAudioBufferListPointer(list),
            frames: frames,
            scratch: scratch,
            levelling: mode & 1 != 0,
            ceiling: mode & 2 != 0
        )
        equalizer.meter.record(peak: peak)
    }

    init(equalizer: AudioEqualizer) {
        self.equalizer = equalizer
        timeStamp.mFlags = .sampleTimeValid
    }

    /// This object's own address: the render callback's `refCon`, and the
    /// key it registers its audio unit under.
    var pointer: UnsafeMutableRawPointer {
        Unmanaged.passUnretained(self).toOpaque()
    }

    var key: UInt { UInt(bitPattern: pointer) }
}

private func storage(of tap: MTAudioProcessingTap) -> EqualizerTapStorage {
    Unmanaged<EqualizerTapStorage>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
}

// MARK: - The C callbacks

private func equalizerTapInit(
    tap: MTAudioProcessingTap,
    clientInfo: UnsafeMutableRawPointer?,
    storageOut: UnsafeMutablePointer<UnsafeMutableRawPointer?>
) {
    // `clientInfo` is only unretained because this callback runs before
    // `MTAudioProcessingTapCreate` returns — the header says so — so the
    // equalizer that is being passed cannot have gone away yet.
    guard let clientInfo else { return }
    let equalizer = Unmanaged<AudioEqualizer>.fromOpaque(clientInfo).takeUnretainedValue()
    storageOut.pointee = Unmanaged.passRetained(EqualizerTapStorage(equalizer: equalizer)).toOpaque()
}

private func equalizerTapFinalize(tap: MTAudioProcessingTap) {
    let unmanaged = Unmanaged<EqualizerTapStorage>.fromOpaque(MTAudioProcessingTapGetStorage(tap))
    // Belt to `unprepare`'s braces. The header promises prepare and unprepare
    // are paired, so this should already be gone — but a registry entry that
    // outlived its audio unit would mean setting a parameter on freed memory,
    // which is worth one redundant line to make impossible.
    let storage = unmanaged.takeUnretainedValue()
    storage.equalizer.unregister(storage: storage.key)
    unmanaged.release()
}

/// Builds the audio unit. Can be called more than once for one tap, whenever
/// the audio machinery is torn down and rebuilt — which is what happens when
/// a mix is attached to an item that is already playing.
private func equalizerTapPrepare(
    tap: MTAudioProcessingTap,
    maxFrames: CMItemCount,
    processingFormat: UnsafePointer<AudioStreamBasicDescription>
) {
    let storage = storage(of: tap)
    storage.tap = Unmanaged.passUnretained(tap).toOpaque()
    storage.timeStamp = AudioTimeStamp()
    storage.timeStamp.mFlags = .sampleTimeValid

    // The leveller and meter are independent of the equalizer's audio unit, so
    // they are set up first: a device that cannot build the unit still gets
    // them.
    let layout = processingFormat.pointee
    storage.canProcessFloat = layout.mFormatID == kAudioFormatLinearPCM
        && layout.mFormatFlags & kAudioFormatFlagIsFloat != 0
        && layout.mBitsPerChannel == 32
    storage.leveler = LoudnessLeveler(sampleRate: layout.mSampleRate)
    storage.scratch?.deallocate()
    storage.scratchCapacity = max(Int(maxFrames), 0)
    storage.scratch = storage.scratchCapacity > 0
        ? UnsafeMutablePointer<Float>.allocate(capacity: storage.scratchCapacity)
        : nil

    var description = AudioComponentDescription(
        componentType: kAudioUnitType_Effect,
        componentSubType: kAudioUnitSubType_NBandEQ,
        componentManufacturer: kAudioUnitManufacturer_Apple,
        componentFlags: 0,
        componentFlagsMask: 0
    )
    guard let component = AudioComponentFindNext(nil, &description) else { return }

    var unit: AudioUnit?
    guard AudioComponentInstanceNew(component, &unit) == noErr, let unit else { return }

    var bandCount = UInt32(EqualizerBand.count)
    var format = processingFormat.pointee
    var maximumFrames = UInt32(maxFrames)
    var renderCallback = AURenderCallbackStruct(
        inputProc: equalizerRenderInput,
        inputProcRefCon: storage.pointer
    )

    let configured =
        AudioUnitSetProperty(
            unit, kAUNBandEQProperty_NumberOfBands, kAudioUnitScope_Global, 0,
            &bandCount, UInt32(MemoryLayout<UInt32>.size)
        ) == noErr
        && AudioUnitSetProperty(
            unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0,
            &format, UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        ) == noErr
        && AudioUnitSetProperty(
            unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0,
            &format, UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        ) == noErr
        && AudioUnitSetProperty(
            unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0,
            &maximumFrames, UInt32(MemoryLayout<UInt32>.size)
        ) == noErr
        && AudioUnitSetProperty(
            unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0,
            &renderCallback, UInt32(MemoryLayout<AURenderCallbackStruct>.size)
        ) == noErr

    guard configured, AudioUnitInitialize(unit) == noErr else {
        AudioComponentInstanceDispose(unit)
        // `storage.unit` stays nil, and the process callback passes the audio
        // through untouched. A failure here costs the equalizer, never the
        // book.
        return
    }

    for (index, band) in EqualizerBand.all.enumerated() {
        let offset = AudioUnitParameterID(index)
        AudioUnitSetParameter(
            unit, AudioUnitParameterID(kAUNBandEQParam_FilterType) + offset,
            kAudioUnitScope_Global, 0, AudioUnitParameterValue(band.filterType), 0
        )
        AudioUnitSetParameter(
            unit, AudioUnitParameterID(kAUNBandEQParam_Frequency) + offset,
            kAudioUnitScope_Global, 0, AudioUnitParameterValue(band.frequency), 0
        )
        AudioUnitSetParameter(
            unit, AudioUnitParameterID(kAUNBandEQParam_Bandwidth) + offset,
            kAudioUnitScope_Global, 0, AudioUnitParameterValue(band.bandwidth), 0
        )
    }

    storage.unit = unit
    storage.equalizer.register(unit, forStorage: storage.key)
}

private func equalizerTapUnprepare(tap: MTAudioProcessingTap) {
    let storage = storage(of: tap)
    // Unregister first: once this returns, no `apply` can be holding this
    // unit, so disposing it below cannot race a parameter change.
    storage.equalizer.unregister(storage: storage.key)
    if let unit = storage.unit {
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
        storage.unit = nil
    }
    storage.tap = nil
}

/// Feeds the audio unit. Called synchronously from inside `AudioUnitRender`,
/// which is itself called from the process callback — which is the only place
/// `MTAudioProcessingTapGetSourceAudio` may be called from.
private func equalizerRenderInput(
    _ refCon: UnsafeMutableRawPointer,
    _ actionFlags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
    _ timeStamp: UnsafePointer<AudioTimeStamp>,
    _ bus: UInt32,
    _ frames: UInt32,
    _ data: UnsafeMutablePointer<AudioBufferList>?
) -> OSStatus {
    let storage = Unmanaged<EqualizerTapStorage>.fromOpaque(refCon).takeUnretainedValue()
    guard let tapPointer = storage.tap, let data else { return noErr }
    let tap = Unmanaged<MTAudioProcessingTap>.fromOpaque(tapPointer).takeUnretainedValue()

    var flags: MTAudioProcessingTapFlags = 0
    let status = MTAudioProcessingTapGetSourceAudio(
        tap, CMItemCount(frames), data, &flags, nil, nil
    )
    storage.sourceFlags = flags
    return status
}

/// The real-time one. No allocation, no locks, no Swift runtime calls beyond
/// the unmanaged pointer reads.
///
/// A discontinuity — a seek, or resuming after a stall — is not announced to
/// the audio unit, and that is deliberate: the only state a biquad carries is
/// its last two input samples, so at worst 45 µs of the old audio smears into
/// the new. `AudioUnitReset` is not documented as real-time safe, and calling
/// it from here to avoid something inaudible would be the worse trade.
private func equalizerTapProcess(
    tap: MTAudioProcessingTap,
    numberFrames: CMItemCount,
    flags: MTAudioProcessingTapFlags,
    bufferListInOut: UnsafeMutablePointer<AudioBufferList>,
    numberFramesOut: UnsafeMutablePointer<CMItemCount>,
    flagsOut: UnsafeMutablePointer<MTAudioProcessingTapFlags>
) {
    let storage = storage(of: tap)

    // No audio unit means the unit could not be built on this device. Hand
    // the source audio straight through rather than returning silence.
    guard let unit = storage.unit else {
        var provided: CMItemCount = 0
        MTAudioProcessingTapGetSourceAudio(
            tap, numberFrames, bufferListInOut, flagsOut, nil, &provided
        )
        numberFramesOut.pointee = provided
        storage.postProcess(bufferListInOut, frames: Int(provided))
        return
    }

    var renderFlags = AudioUnitRenderActionFlags()
    let status = AudioUnitRender(
        unit, &renderFlags, &storage.timeStamp, 0, UInt32(numberFrames), bufferListInOut
    )

    guard status == noErr else {
        // Same fallback, one buffer at a time: a render that failed must not
        // turn into a gap in the book.
        var provided: CMItemCount = 0
        MTAudioProcessingTapGetSourceAudio(
            tap, numberFrames, bufferListInOut, flagsOut, nil, &provided
        )
        numberFramesOut.pointee = provided
        storage.postProcess(bufferListInOut, frames: Int(provided))
        return
    }

    storage.timeStamp.mSampleTime += Float64(numberFrames)
    numberFramesOut.pointee = numberFrames
    storage.postProcess(bufferListInOut, frames: Int(numberFrames))
    // End of stream has to be passed on, or the queue never learns the track
    // finished.
    flagsOut.pointee = storage.sourceFlags
}

// MARK: - Band shapes, in the audio unit's terms

private extension EqualizerBand {
    /// The `kAUNBandEQFilterType` for this band's shape. Kept here so
    /// `EqualizerBand` itself stays free of AudioToolbox and testable
    /// anywhere.
    var filterType: UInt32 {
        switch shape {
        case .lowShelf: UInt32(kAUNBandEQFilterType_LowShelf)
        case .parametric: UInt32(kAUNBandEQFilterType_Parametric)
        case .highShelf: UInt32(kAUNBandEQFilterType_HighShelf)
        }
    }
}
