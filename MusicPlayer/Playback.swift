import AppKit
import AVFoundation
import MediaPlayer
@preconcurrency import MediaToolbox
import Foundation
import Observation
import Synchronization

struct AudioSpectrum {
    let level: Double
    let bass: Double
    let beat: Double
    let middle: Double
    let treble: Double

    static let silence = AudioSpectrum(level: 0, bass: 0, beat: 0, middle: 0, treble: 0)
}

private final class PlaybackMeter: Sendable {
    // Deliver all six meter values together in a single atomic sample.
    private let sample = Atomic<UInt64>(0)
    private let enabled = Atomic<Bool>(false)

    var spectrum: AudioSpectrum {
        let value = sample.load(ordering: .relaxed)
        return AudioSpectrum(level: Self.component(value, slot: 0), bass: Self.component(value, slot: 1),
                             beat: Self.component(value, slot: 3), middle: Self.component(value, slot: 4),
                             treble: Self.component(value, slot: 5))
    }

    func reset() { sample.store(0, ordering: .relaxed) }

    func setEnabled(_ active: Bool) {
        if enabled.exchange(active, ordering: .relaxed) != active { reset() }
    }

    private func capture<Sample>(_ buffers: UnsafeMutableAudioBufferListPointer, frames: Int, rate: Double,
                                 as type: Sample.Type, normalize: (Sample) -> Float) {
        guard rate.isFinite, rate > 0, frames > 0 else { return }
        let step = 4
        let filter = Float(1 - exp(-2 * Double.pi * 150 * Double(step) / rate))
        let upperFilter = Float(1 - exp(-2 * Double.pi * 1_800 * Double(step) / rate))
        var energy: Float = 0
        var bassEnergy: Float = 0
        var midEnergy: Float = 0
        var trebleEnergy: Float = 0
        var count = 0

        for buffer in buffers {
            let channels = Int(buffer.mNumberChannels)
            guard channels > 0, let data = buffer.mData,
                  Int(buffer.mDataByteSize) / MemoryLayout<Sample>.stride / channels >= frames else { continue }
            let values = data.assumingMemoryBound(to: type)
            for channel in 0..<channels {
                var low: Float = 0
                var lowAndMid: Float = 0
                for frame in stride(from: 0, to: frames, by: step) {
                    let value = normalize(values[frame * channels + channel])
                    low += filter * (value - low)
                    lowAndMid += upperFilter * (value - lowAndMid)
                    let middle = lowAndMid - low
                    let treble = value - lowAndMid
                    energy += value * value
                    bassEnergy += low * low
                    midEnergy += middle * middle
                    trebleEnergy += treble * treble
                    count += 1
                }
            }
        }

        guard count > 0, energy.isFinite, bassEnergy.isFinite, midEnergy.isFinite, trebleEnergy.isFinite else { return }
        let seconds = Double(frames) / rate
        let level = min(1, sqrt(Double(energy) / Double(count)) * 3.5)
        let bass = min(1, sqrt(Double(bassEnergy) / Double(count)) * 5)
        let previous = sample.load(ordering: .relaxed)
        let baseline = Self.component(previous, slot: 2)
        let average = baseline + (bass - baseline) * (1 - exp(-seconds / 0.29))
        let transient = min(1, max(0, (bass - baseline - 0.045) * 3.5))
        let beat = max(transient, Self.component(previous, slot: 3) * exp(-seconds / 0.095))

        sample.store(Self.pack(max(level, Self.component(previous, slot: 0) * exp(-seconds / 0.085)), at: 0)
                     | Self.pack(max(bass, Self.component(previous, slot: 1) * exp(-seconds / 0.10)), at: 1)
                     | Self.pack(average, at: 2) | Self.pack(beat, at: 3)
                     | Self.pack(sqrt(Double(midEnergy) / Double(count)) * 4, at: 4)
                     | Self.pack(sqrt(Double(trebleEnergy) / Double(count)) * 6, at: 5), ordering: .relaxed)
    }

    func capture(_ list: UnsafeMutablePointer<AudioBufferList>, frames: Int, format: AudioStreamBasicDescription) {
        guard enabled.load(ordering: .relaxed), format.mFormatID == kAudioFormatLinearPCM,
              format.mFormatFlags & kAudioFormatFlagIsBigEndian == 0 else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        let isFloat = format.mFormatFlags & kAudioFormatFlagIsFloat != 0
        switch (isFloat, format.mBitsPerChannel) {
        case (true, 32):
            capture(buffers, frames: frames, rate: format.mSampleRate, as: Float.self) { $0 }
        case (true, 64):
            capture(buffers, frames: frames, rate: format.mSampleRate, as: Double.self) { Float($0) }
        case (false, 16) where format.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0:
            capture(buffers, frames: frames, rate: format.mSampleRate, as: Int16.self) { Float($0) / 32768 }
        case (false, 32) where format.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0:
            capture(buffers, frames: frames, rate: format.mSampleRate, as: Int32.self) { Float($0) / 2147483648 }
        default:
            break
        }
    }

    func tap() -> AVAudioNodeTapBlock {
        { [weak self] buffer, _ in
            self?.capture(buffer.mutableAudioBufferList, frames: Int(buffer.frameLength),
                          format: buffer.format.streamDescription.pointee)
        }
    }

    private static func component(_ value: UInt64, slot: Int) -> Double {
        Double((value >> (10 * slot)) & 1023) / 1023
    }

    private static func pack(_ value: Double, at slot: Int) -> UInt64 {
        UInt64((min(1, max(0, value)) * 1023).rounded()) << (10 * slot)
    }
}

private final class StreamAudioTap {
    let meter = PlaybackMeter()
    let equalizer: AVAudioUnitEQ
    let equalizerEnabled = Atomic<Bool>(false)
    // MediaToolbox serializes prepare, process, and unprepare for this tap.
    private var format: AudioStreamBasicDescription?
    private var scratch: AVAudioPCMBuffer?
    private var audioUnit: AudioUnit?
    private var source: UnsafeMutablePointer<AudioBufferList>?
    private var sampleTime: Double = 0

    init(equalizer: AVAudioUnitEQ) { self.equalizer = equalizer }

    func makeTap() -> MTAudioProcessingTap? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passUnretained(self).toOpaque(),
            init: { _, info, storage in
                if let info { storage.pointee = Unmanaged<StreamAudioTap>.fromOpaque(info).retain().toOpaque() }
            },
            finalize: { tap in Unmanaged<StreamAudioTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release() },
            prepare: { tap, maxFrames, format in
                StreamAudioTap.context(for: tap).prepare(format.pointee, maxFrames: maxFrames)
            },
            unprepare: { tap in StreamAudioTap.context(for: tap).unprepare() },
            process: { tap, frames, _, buffers, framesOut, flagsOut in
                let result = MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flagsOut, nil, framesOut)
                guard result == noErr else {
                    framesOut.pointee = 0
                    return
                }
                let state = StreamAudioTap.context(for: tap)
                state.process(buffers, frames: framesOut.pointee, flags: flagsOut.pointee)
            }
        )
        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks,
                                                kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
        withExtendedLifetime(self) {}
        return status == noErr ? tap : nil
    }

    private func prepare(_ format: AudioStreamBasicDescription, maxFrames: CMItemCount) {
        self.format = format
        var description = format
        guard let capacity = AVAudioFrameCount(exactly: maxFrames), capacity > 0,
              let audioFormat = AVAudioFormat(streamDescription: &description),
              let scratch = AVAudioPCMBuffer(pcmFormat: audioFormat, frameCapacity: capacity) else { return }
        let unit = equalizer.auAudioUnit
        let instance = equalizer.audioUnit
        do {
            try unit.inputBusses[0].setFormat(audioFormat)
            try unit.outputBusses[0].setFormat(audioFormat)
            unit.maximumFramesToRender = capacity
            var callback = AURenderCallbackStruct(inputProc: { context, _, _, _, _, buffers in
                let tap = Unmanaged<StreamAudioTap>.fromOpaque(context).takeUnretainedValue()
                guard let source = tap.source, let buffers else { return kAudioUnitErr_NoConnection }
                let input = UnsafeMutableAudioBufferListPointer(source)
                let output = UnsafeMutableAudioBufferListPointer(buffers)
                guard input.count == output.count else { return kAudioUnitErr_FormatNotSupported }
                for index in input.indices {
                    let buffer = input[index]
                    guard let data = buffer.mData else { return kAudioUnitErr_InvalidPropertyValue }
                    if let destination = output[index].mData {
                        let bytes = min(output[index].mDataByteSize, buffer.mDataByteSize)
                        memcpy(destination, data, Int(bytes))
                        output[index].mDataByteSize = bytes
                    } else {
                        output[index] = buffer
                    }
                }
                return noErr
            }, inputProcRefCon: Unmanaged.passUnretained(self).toOpaque())
            guard AudioUnitSetProperty(instance, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0,
                                       &callback, UInt32(MemoryLayout<AURenderCallbackStruct>.size)) == noErr else { return }
            try unit.allocateRenderResources()
        } catch { return }

        self.scratch = scratch
        audioUnit = instance
    }

    private func unprepare() {
        if audioUnit != nil { equalizer.auAudioUnit.deallocateRenderResources() }
        scratch = nil
        audioUnit = nil
        format = nil
        sampleTime = 0
    }

    private func process(_ buffers: UnsafeMutablePointer<AudioBufferList>, frames: CMItemCount,
                         flags: MTAudioProcessingTapFlags) {
        guard let format, frames > 0 else { return }
        if flags & kMTAudioProcessingTapFlag_StartOfStream != 0 { sampleTime += 1 }
        if equalizerEnabled.load(ordering: .relaxed), let audioUnit, let scratch,
           let count = AVAudioFrameCount(exactly: frames), count <= scratch.frameCapacity {
            scratch.frameLength = count
            var timestamp = AudioTimeStamp()
            timestamp.mFlags = .sampleTimeValid
            timestamp.mSampleTime = sampleTime
            var renderFlags: AudioUnitRenderActionFlags = []
            source = buffers
            let result = AudioUnitRender(audioUnit, &renderFlags, &timestamp, 0, count, scratch.mutableAudioBufferList)
            source = nil
            if result == noErr {
                let processedBuffers = UnsafeMutableAudioBufferListPointer(scratch.mutableAudioBufferList)
                for (processed, original) in zip(processedBuffers, UnsafeMutableAudioBufferListPointer(buffers)) {
                    if let input = processed.mData, let output = original.mData, input != output {
                        memcpy(output, input, Int(min(processed.mDataByteSize, original.mDataByteSize)))
                    }
                }
            }
        }
        sampleTime += Double(frames)
        meter.capture(buffers, frames: frames, format: format)
    }

    private static func context(for tap: MTAudioProcessingTap) -> StreamAudioTap {
        Unmanaged<StreamAudioTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    }
}

struct EqualizerPreset: Codable, Identifiable {
    var id = UUID()
    var name: String
    var gains: [Float]
    var preamp: Float
}

@MainActor
@Observable
final class Playback {
    static let frequencies: [Float] = [32, 64, 125, 250, 500, 1_000, 2_000, 4_000, 8_000, 16_000]
    static let builtInPresets: [EqualizerPreset] = [
        EqualizerPreset(name: "Ровный", gains: Array(repeating: 0, count: frequencies.count), preamp: 0),
        EqualizerPreset(name: "Больше баса", gains: [5, 5, 3, 1, 0, 0, 0, 0, 0, 0], preamp: -5),
        EqualizerPreset(name: "Вокал", gains: [-2, -2, -1, 0, 2, 3, 3, 2, 0, -1], preamp: -3)
    ]

    private struct Deck {
        let node = AVAudioPlayerNode()
        var file: AVAudioFile?
        var format: AVAudioFormat?
        var token = UUID()
        var offset: Double = 0
        var duration: Double = 0
    }

    private struct Fade {
        let outgoing: Int
        let duration: Double
    }

    private let engine = AVAudioEngine()
    private let mixer = AVAudioMixerNode()
    private let equalizer = AVAudioUnitEQ(numberOfBands: frequencies.count)
    private let meter = PlaybackMeter()
    private var audioAnalysisClients: Set<UUID> = []
    private var decks = [Deck(), Deck()]
    private var active = 0
    private var fade: Fade?
    private var clock: Timer?
    private var routeObserver: NSObjectProtocol?
    private let streamPlayer = AVPlayer()
    private var streamTap: StreamAudioTap?
    private var streamTask: Task<Void, Never>?
    private var streamStatus: NSKeyValueObservation?
    private var streamEnd: NSObjectProtocol?
    private var streamGeneration = UUID()
    private var streamSeek: (id: UUID, position: Double)?
    struct WaveContinuation {
        enum Reaction: String {
            case like, unlike, dislike, undislike
        }
        enum Event {
            case started(Track)
            case ended(Track, seconds: Double, completed: Bool)
            case reaction(Track, Reaction, seconds: Double?)
        }
        let next: () async throws -> [Track]
        let report: (Event) -> Void
    }

    private struct WaveListening {
        var position: Double
        var seconds: Double
    }

    private var continueQueue: WaveContinuation?
    private var waveListening: WaveListening?
    private var waveTrackEnded = false
    private var continuationTask: Task<Void, Never>?
    var resolveStream: ((MusicStream, YandexPlaybackQuality) async throws -> URL)?
    var localCopy: ((Track) -> Track?)?
    private var queue = PlaybackQueue() {
        didSet { scheduleSystemMediaUpdate() }
    }
    private var systemMediaEnabled = false
    private var systemMediaUpdatePending = false

    private(set) var current: Track? {
        didSet {
            if oldValue?.id != current?.id {
                endWaveTrack(oldValue, completed: false)
                waveTrackEnded = false
            }
            onChange?(current)
            scheduleSystemMediaUpdate()
        }
    }
    var onChange: ((Track?) -> Void)?
    private(set) var isPlaying = false {
        didSet {
            updateAudioAnalysis()
            if isPlaying != oldValue { scheduleSystemMediaUpdate() }
        }
    }
    private(set) var elapsed: Double = 0
    private(set) var duration: Double = 0
    private(set) var isLoadingArtwork = false
    var shuffle: Bool { queue.shuffle }
    var queuedTracks: [Track] { queue.tracks }
    var hasNext: Bool { nextTrack() != nil || continueQueue != nil }
    var autoplay = false {
        didSet { scheduleSystemMediaUpdate() }
    }
    var autoplayTracks: () -> [Track] = { [] }
    private(set) var repeatMode: RepeatMode = .off {
        didSet { scheduleSystemMediaUpdate() }
    }
    var volume: Float = 1 {
        didSet {
            engine.mainMixerNode.outputVolume = volume
            streamPlayer.volume = volume
            if (volume > 0) != (oldValue > 0) { updateAudioAnalysis() }
        }
    }
    var error: String?
    private static let qualityKey = "yandexPlaybackQuality"
    private(set) var yandexQuality = UserDefaults.standard.string(forKey: qualityKey)
        .flatMap(YandexPlaybackQuality.init(rawValue:)) ?? .best

    func setYandexQuality(_ quality: YandexPlaybackQuality) {
        guard yandexQuality != quality else { return }
        yandexQuality = quality
        UserDefaults.standard.set(quality.rawValue, forKey: Self.qualityKey)
        guard let current, let stream = current.stream, stream.service == .yandex,
              streamPlayer.currentItem != nil || streamTask != nil else { return }
        loadStream(current, reference: stream, at: streamPosition(), autoplay: isPlaying)
    }

    var crossfade = UserDefaults.standard.bool(forKey: "crossfade") {
        didSet {
            UserDefaults.standard.set(crossfade, forKey: "crossfade")
            if isPlaying, decks[active].file != nil || streamPlayer.currentItem != nil { startClock() }
        }
    }
    var equalizerEnabled = UserDefaults.standard.bool(forKey: "equalizerEnabled") {
        didSet {
            equalizer.bypass = !equalizerEnabled
            streamTap?.equalizerEnabled.store(equalizerEnabled, ordering: .relaxed)
            UserDefaults.standard.set(equalizerEnabled, forKey: "equalizerEnabled")
        }
    }
    var gains = UserDefaults.standard.array(forKey: "gains") as? [Float] ?? Playback.builtInPresets[0].gains {
        didSet { applyBands() }
    }
    var preamp = UserDefaults.standard.float(forKey: "preamp") {
        didSet {
            equalizer.globalGain = preamp
            streamTap?.equalizer.globalGain = preamp
            UserDefaults.standard.set(preamp, forKey: "preamp")
        }
    }
    var presets: [EqualizerPreset] = (try? JSONDecoder().decode(
        [EqualizerPreset].self, from: UserDefaults.standard.data(forKey: "presets") ?? Data()
    )) ?? [] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(presets), forKey: "presets") }
    }

    init() {
        engine.attach(mixer)
        engine.attach(equalizer)
        decks.forEach { engine.attach($0.node) }
        engine.connect(mixer, to: equalizer, format: nil)
        engine.connect(equalizer, to: engine.mainMixerNode, format: nil)
        // Keep the audio graph stable when a window starts or stops observing the meter.
        equalizer.installTap(onBus: 0, bufferSize: 1024, format: nil, block: meter.tap())
        configureEqualizer(equalizer)
        equalizer.bypass = !equalizerEnabled
        routeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.restoreOutput() }
        }
    }

    func enableSystemMediaControls() {
        guard !systemMediaEnabled else { return }
        systemMediaEnabled = true
        let commands = MPRemoteCommandCenter.shared()
        handle(commands.playCommand) { player in
            if !player.isPlaying { player.togglePlayback() }
        }
        handle(commands.pauseCommand) { player in
            if player.isPlaying { player.togglePlayback() }
        }
        handle(commands.togglePlayPauseCommand) { $0.togglePlayback() }
        handle(commands.nextTrackCommand) { $0.next() }
        handle(commands.previousTrackCommand) { $0.previous() }
        commands.changePlaybackPositionCommand.addTarget { @Sendable [weak self] event in
            guard let positionEvent = event as? MPChangePlaybackPositionCommandEvent,
                  positionEvent.positionTime.isFinite, let self else { return .commandFailed }
            let position = positionEvent.positionTime
            Task { @MainActor in self.seek(position) }
            return .success
        }
        publishSystemMediaState()
    }

    private func handle(_ command: MPRemoteCommand, action: @escaping @MainActor @Sendable (Playback) -> Void) {
        command.addTarget { @Sendable [weak self] _ in
            guard let self else { return .commandFailed }
            Task { @MainActor in action(self) }
            return .success
        }
    }

    private func scheduleSystemMediaUpdate() {
        guard systemMediaEnabled, !systemMediaUpdatePending else { return }
        systemMediaUpdatePending = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            // Publish after the track, position and queue have changed together.
            systemMediaUpdatePending = false
            publishSystemMediaState()
        }
    }

    private func publishSystemMediaState() {
        let infoCenter = MPNowPlayingInfoCenter.default()
        let commands = MPRemoteCommandCenter.shared()
        commands.playCommand.isEnabled = current != nil
        commands.pauseCommand.isEnabled = current != nil
        commands.togglePlayPauseCommand.isEnabled = current != nil
        commands.nextTrackCommand.isEnabled = current != nil && hasNext
        commands.previousTrackCommand.isEnabled = current != nil
        commands.changePlaybackPositionCommand.isEnabled = current != nil

        guard let current else {
            infoCenter.nowPlayingInfo = nil
            infoCenter.playbackState = .stopped
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: current.title,
            MPMediaItemPropertyArtist: current.artist,
            MPMediaItemPropertyAlbumTitle: current.album,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: presentationPosition(),
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]
        if let data = current.artwork, let image = NSImage(data: data) {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { @Sendable _ in
                NSImage(data: data) ?? NSImage(size: .zero)
            }
        }
        infoCenter.nowPlayingInfo = info
        infoCenter.playbackState = isPlaying ? .playing : .paused
    }

    @discardableResult
    func start(_ tracks: [Track], at selected: Track? = nil, shuffled: Bool,
               continuation: WaveContinuation? = nil) -> Bool {
        guard let track = selected ?? (shuffled ? tracks.randomElement() : tracks.first),
              load(track, at: 0, autoplay: true) else { return false }
        stopContinuation()
        continueQueue = continuation
        queue.start(tracks, at: track, shuffled: shuffled)
        return true
    }

    func continueWithWave(after track: Track, continuation: WaveContinuation) {
        guard current?.id == track.id else { return }
        stopContinuation()
        continueQueue = continuation
        queue.start([track], at: track, shuffled: false)
        if !isPlaying, duration > 0, elapsed >= duration { advancePlayback(automatic: false) }
    }

    func toggleShuffle() { queue.toggleShuffle() }
    func cycleRepeat() { repeatMode.cycle() }

    func updateArtwork(from tracks: [String: Track]) {
        queue.updateArtwork(from: tracks)
        if let current, let updated = tracks[current.id], current.artwork != updated.artwork {
            self.current?.artwork = updated.artwork
        }
    }

    func playNext(_ track: Track) {
        if current == nil { start([track], shuffled: false) }
        else { queue.playNext(track) }
    }

    func playFromQueue(_ track: Track) {
        if current?.id == track.id {
            togglePlayback()
        } else if load(track, at: 0, autoplay: true) {
            queue.select(track)
        }
    }

    func removeFromQueue(_ track: Track) {
        queue.remove(track.id)
        guard current?.id == track.id else { return }
        let wasPlaying = isPlaying
        stopStream()
        stopClock()
        stopDeck(0)
        stopDeck(1)
        fade = nil
        engine.pause()
        isPlaying = false
        current = nil
        elapsed = 0
        duration = 0
        if wasPlaying { next() }
    }

    func togglePlayback() {
        guard let current else { return }
        if current.stream != nil, decks[active].file == nil {
            if isPlaying {
                elapsed = streamPosition()
                streamPlayer.pause()
                isPlaying = false
                stopClock()
            } else if let item = streamPlayer.currentItem, item.status != .failed, elapsed < duration || duration == 0 {
                streamPlayer.play()
                isPlaying = true
                startClock()
            } else if streamTask != nil {
                isPlaying = true
            } else {
                _ = load(current, at: elapsed >= duration ? 0 : elapsed, autoplay: true)
            }
            return
        }
        if isPlaying {
            elapsed = position(of: active)
            decks[active].node.pause()
            if let fade { decks[fade.outgoing].node.pause() }
            engine.pause()
            isPlaying = false
            stopClock()
        } else if decks[active].file == nil || elapsed >= duration {
            _ = load(current, at: elapsed >= duration ? 0 : elapsed, autoplay: true)
        } else {
            do {
                if !engine.isRunning { try engine.start() }
            } catch {
                self.error = "Не удалось возобновить воспроизведение: \(error.localizedDescription)"
                return
            }
            if let fade { decks[fade.outgoing].node.play() }
            decks[active].node.play()
            isPlaying = true
            startClock()
        }
    }

    func playOrPauseLibrary(_ tracks: [Track]) {
        if current == nil {
            start(tracks, shuffled: true)
        } else {
            togglePlayback()
        }
    }

    func next() {
        if waveListening != nil, isPlaying { sampleWave(at: presentationPosition()) }
        if nextTrack() == nil, continueQueue != nil { endWaveTrack(current, completed: false) }
        advancePlayback(automatic: false)
    }

    func prepareWaveFeedback(trackID: String, reaction: WaveContinuation.Reaction) -> (() -> Void)? {
        guard let current, YandexMusic.waveID(current) == trackID, waveListening != nil,
              let report = continueQueue?.report else { return nil }
        if reaction == .dislike, isPlaying { sampleWave(at: presentationPosition()) }
        let seconds = reaction == .dislike ? waveListening?.seconds : nil
        return { report(.reaction(current, reaction, seconds: seconds)) }
    }

    private enum NextOrigin { case queue, autoplay, repeatOne }
    private typealias NextTrack = (track: Track, origin: NextOrigin)

    private func nextTrack(automatic: Bool = false) -> NextTrack? {
        if automatic, repeatMode == .one, let current { return (current, .repeatOne) }
        if let track = queue.next(repeating: repeatMode == .all && continueQueue == nil) { return (track, .queue) }
        guard continueQueue == nil else { return nil }
        guard autoplay else { return nil }
        let tracks = autoplayTracks()
        if let current, let index = tracks.firstIndex(where: { $0.id == current.id }) {
            guard tracks.count > 1 else { return nil }
            return (tracks[(index + 1) % tracks.count], .autoplay)
        }
        return tracks.first.map { ($0, .autoplay) }
    }

    private func advance(to next: NextTrack) {
        switch next.origin {
        case .queue: queue.advance(repeating: repeatMode == .all && continueQueue == nil)
        case .autoplay: queue.advanceToAutoplay(next.track)
        case .repeatOne: break
        }
    }

    func previous() {
        if elapsed > 3 || queue.previous == nil {
            seek(0)
        } else {
            skipBack()
        }
    }

    func skipBack() {
        if let track = queue.previous, load(track, at: 0, autoplay: true) {
            queue.rewind()
        }
    }

    func seek(_ time: Double) {
        guard let current else { return }
        waveListening?.position = max(0, min(time, duration))
        if current.stream != nil, streamPlayer.currentItem?.status == .readyToPlay {
            elapsed = max(0, min(time, duration))
            seekStream(to: elapsed)
            scheduleSystemMediaUpdate()
            return
        }
        _ = load(current, at: time, autoplay: isPlaying)
    }

    private func presentationPosition() -> Double {
        guard isPlaying else { return elapsed }
        return current?.stream != nil && decks[active].file == nil ? streamPosition() : position(of: active)
    }

    func audioSpectrum() -> AudioSpectrum {
        guard isPlaying, volume > 0, !audioAnalysisClients.isEmpty else { return .silence }
        if let streamTap { return streamTap.meter.spectrum }
        return decks[active].file != nil ? meter.spectrum : .silence
    }

    func setAudioAnalysis(_ enabled: Bool, for client: UUID) {
        if enabled {
            audioAnalysisClients.insert(client)
        } else {
            audioAnalysisClients.remove(client)
        }
        updateAudioAnalysis()
    }

    private func updateAudioAnalysis() {
        let enabled = isPlaying && volume > 0 && !audioAnalysisClients.isEmpty
        meter.setEnabled(enabled && decks[active].file != nil)
        streamTap?.meter.setEnabled(enabled)
    }

    func apply(_ preset: EqualizerPreset) {
        guard preset.gains.count == Self.frequencies.count else { return }
        gains = preset.gains
        preamp = preset.preamp
        equalizerEnabled = true
    }

    func savePreset(_ name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if let index = presets.firstIndex(where: { $0.name == name }) {
            presets[index].gains = gains
            presets[index].preamp = preamp
        } else {
            presets.append(EqualizerPreset(name: name, gains: gains, preamp: preamp))
        }
    }

    private func configureEqualizer(_ unit: AVAudioUnitEQ) {
        for (index, band) in unit.bands.enumerated() {
            band.filterType = .parametric
            band.frequency = Self.frequencies[index]
            band.bandwidth = 1
            band.gain = gains.indices.contains(index) ? gains[index] : 0
            band.bypass = false
        }
        unit.globalGain = preamp
    }

    private func applyBands() {
        for (band, gain) in zip(equalizer.bands, gains) { band.gain = gain }
        if let streamTap {
            for (band, gain) in zip(streamTap.equalizer.bands, gains) { band.gain = gain }
        }
        UserDefaults.standard.set(gains, forKey: "gains")
    }

    @discardableResult
    private func load(_ track: Track, at time: Double, autoplay: Bool) -> Bool {
        if let stream = track.stream, localCopy?(track) == nil {
            loadStream(track, reference: stream, at: time, autoplay: autoplay)
            return true
        }
        do {
            let file = try AVAudioFile(forReading: localCopy?(track)?.url ?? track.url)
            stopStream()
            stopClock()
            stopDeck(0)
            stopDeck(1)
            fade = nil
            meter.reset()
            try schedule(file, on: active, at: time, volume: 1)
            if autoplay {
                if !engine.isRunning { try engine.start() }
            } else {
                engine.pause()
            }
            duration = decks[active].duration
            elapsed = decks[active].offset
            if current?.id != track.id { current = track }
            if autoplay { decks[active].node.play() }
            isPlaying = autoplay
            if autoplay { startClock() }
            scheduleSystemMediaUpdate()
            return true
        } catch {
            if !decks[active].node.isPlaying && streamPlayer.currentItem == nil && streamTask == nil {
                engine.pause()
                isPlaying = false
            }
            self.error = "Не удалось открыть «\(track.title)»: \(error.localizedDescription)"
            return false
        }
    }

    private func schedule(_ file: AVAudioFile, on index: Int, at time: Double, volume: Float) throws {
        let format = file.processingFormat
        guard file.length > 0, file.length <= Int64(UInt32.max), format.sampleRate > 0 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let start = AVAudioFramePosition(max(0, min(Double(file.length - 1), time * format.sampleRate)))
        let node = decks[index].node
        if decks[index].format != format {
            if decks[index].format != nil { engine.disconnectNodeOutput(node) }
            engine.connect(node, to: mixer, format: format)
            decks[index].format = format
        }
        let token = UUID()
        decks[index].file = file
        decks[index].token = token
        decks[index].offset = Double(start) / format.sampleRate
        decks[index].duration = Double(file.length) / format.sampleRate
        node.volume = volume
        node.scheduleSegment(file, startingFrame: start, frameCount: AVAudioFrameCount(file.length - start),
                             at: nil, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in self?.finished(index, token: token) }
        }
    }

    private func finished(_ index: Int, token: UUID) {
        guard decks[index].token == token else { return }
        if fade?.outgoing == index {
            completeFade()
        } else if index == active {
            finishTrack()
        }
    }

    private func finishTrack() {
        endWaveTrack(current, completed: true)
        stopDeck(active)
        completeFade()
        isPlaying = false
        elapsed = duration
        stopClock()
        advancePlayback(automatic: true)
        if !isPlaying { engine.pause() }
    }

    private func stopDeck(_ index: Int) {
        decks[index].token = UUID()
        decks[index].node.stop()
        decks[index].file = nil
    }

    private func completeFade() {
        guard let fade else { return }
        stopDeck(fade.outgoing)
        decks[active].node.volume = 1
        self.fade = nil
    }

    private func position(of index: Int) -> Double {
        let deck = decks[index]
        guard let renderTime = deck.node.lastRenderTime,
              let playerTime = deck.node.playerTime(forNodeTime: renderTime) else { return deck.offset }
        return min(deck.duration, deck.offset + max(0, Double(playerTime.sampleTime) / playerTime.sampleRate))
    }

    private func tick() {
        guard isPlaying else { return }
        if streamPlayer.currentItem != nil {
            let position = streamPosition()
            if streamPlayer.timeControlStatus == .playing { sampleWave(at: position) }
            if abs(elapsed - position) >= 0.15 { elapsed = position }
            return
        }
        let position = position(of: active)
        if decks[active].node.isPlaying { sampleWave(at: position) }
        if abs(elapsed - position) >= 0.15 { elapsed = position }
        if let fade {
            let progress = Float(min(1, position / fade.duration))
            decks[active].node.volume = progress
            decks[fade.outgoing].node.volume = 1 - progress
            if progress == 1 { completeFade() }
        } else if crossfade, !errorDuringFade, let next = nextTrack(automatic: true),
                  next.origin != .repeatOne, next.track.stream == nil {
            let window = min(3, duration / 2, next.track.duration / 2)
            let remaining = duration - position
            if remaining > 0, remaining <= window { beginFade(to: next, duration: remaining) }
        }
    }

    private func beginFade(to next: NextTrack, duration: Double) {
        let track = next.track
        let incoming = 1 - active
        do {
            let file = try AVAudioFile(forReading: track.url)
            try schedule(file, on: incoming, at: 0, volume: 0)
            guard engine.isRunning else {
                stopDeck(incoming)
                return
            }
            decks[incoming].node.play()
            endWaveTrack(current, completed: true)
            fade = Fade(outgoing: active, duration: duration)
            active = incoming
            advance(to: next)
            elapsed = 0
            self.duration = decks[incoming].duration
            current = track
        } catch {
            stopDeck(incoming)
            errorDuringFade = true
        }
    }

    private var errorDuringFade = false

    private func startClock() {
        stopClock()
        errorDuringFade = false
        let interval = crossfade && streamPlayer.currentItem == nil ? 0.035 : 0.15
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = interval / 5
        RunLoop.main.add(timer, forMode: .common)
        clock = timer
    }

    private func stopClock() {
        clock?.invalidate()
        clock = nil
    }

    private func restoreOutput() {
        guard let current, streamPlayer.currentItem == nil, streamTask == nil, !engine.isRunning else { return }
        if isPlaying {
            _ = load(current, at: elapsed, autoplay: true)
        } else {
            stopDeck(0)
            stopDeck(1)
            fade = nil
        }
    }

    private func advancePlayback(automatic: Bool) {
        if let next = nextTrack(automatic: automatic) {
            if load(next.track, at: 0, autoplay: true) {
                if next.origin == .repeatOne { waveTrackEnded = false }
                advance(to: next)
            }
            return
        }
        guard let continueQueue, continuationTask == nil else { return }
        continuationTask = Task { [weak self] in
            do {
                let tracks = try await continueQueue.next()
                try Task.checkCancellation()
                guard let self else { return }
                continuationTask = nil
                queue.trimHistory(keeping: 35)
                guard queue.append(tracks) else { throw YandexMusicAPI.Failure.empty }
                advancePlayback(automatic: false)
            } catch {
                guard !Task.isCancelled, let self else { return }
                continuationTask = nil
                self.error = error.localizedDescription
            }
        }
    }

    private func stopContinuation() {
        endWaveTrack(current, completed: false)
        waveTrackEnded = false
        continuationTask?.cancel()
        continuationTask = nil
        continueQueue = nil
    }

    private func sampleWave(at position: Double) {
        guard let continueQueue, let current, !waveTrackEnded, position.isFinite, position > 0 else { return }
        if var listening = waveListening {
            let delta = position - listening.position
            if delta > 0, delta < 1.5 { listening.seconds += delta }
            listening.position = position
            waveListening = listening
        } else {
            waveListening = WaveListening(position: position, seconds: min(position, 0.2))
            continueQueue.report(.started(current))
        }
    }

    private func endWaveTrack(_ track: Track?, completed: Bool) {
        guard let track, let listening = waveListening else { return }
        waveListening = nil
        waveTrackEnded = true
        continueQueue?.report(.ended(track, seconds: listening.seconds, completed: completed))
    }

    func disconnect(_ service: MusicService) {
        stopContinuation()
        queuedTracks.filter { $0.stream?.service == service && $0.id != current?.id }.forEach(removeFromQueue)
        if let current, current.stream?.service == service { removeFromQueue(current) }
    }

    private func loadStream(_ track: Track, reference: MusicStream, at time: Double, autoplay: Bool) {
        let knownDuration = current?.id == track.id && duration > 0 ? duration : track.duration
        stopClock()
        stopDeck(0)
        stopDeck(1)
        engine.pause()
        stopStream()
        fade = nil
        meter.reset()
        isLoadingArtwork = track.artwork == nil && reference.coverURL != nil
        current = track
        elapsed = max(0, knownDuration > 0 ? min(time, knownDuration) : time)
        duration = knownDuration
        isPlaying = autoplay
        let generation = streamGeneration
        let quality = yandexQuality
        streamTask = Task { [weak self] in
            defer {
                if let self, self.streamGeneration == generation { self.isLoadingArtwork = false }
            }
            do {
                guard let resolveStream = self?.resolveStream else { throw YandexMusicAPI.Failure.authorization }
                let url = try await resolveStream(reference, quality)
                try Task.checkCancellation()
                let asset = AVURLAsset(url: url)
                let audioTrack = try? await asset.loadTracks(withMediaType: .audio).first
                try Task.checkCancellation()
                guard let self, streamGeneration == generation else { return }
                streamTask = nil
                let item = AVPlayerItem(asset: asset)
                // Set the mix once before playback, including when the visualizer is hidden.
                if let audioTrack {
                    let unit = AVAudioUnitEQ(numberOfBands: Self.frequencies.count)
                    configureEqualizer(unit)
                    let processor = StreamAudioTap(equalizer: unit)
                    processor.equalizerEnabled.store(equalizerEnabled, ordering: .relaxed)
                    if let tap = processor.makeTap() {
                        let input = AVMutableAudioMixInputParameters(track: audioTrack)
                        input.audioTapProcessor = tap
                        let mix = AVMutableAudioMix()
                        mix.inputParameters = [input]
                        item.audioMix = mix
                        streamTap = processor
                    }
                }
                streamPlayer.replaceCurrentItem(with: item)
                updateAudioAnalysis()
                if elapsed > 0 { seekStream(to: elapsed) }
                observeStream(item, generation: generation)
                if isPlaying { streamPlayer.play(); startClock() }
                if track.artwork == nil, let coverURL = reference.coverURL,
                   let artwork = try? await YandexMusicAPI.artwork(coverURL),
                   streamGeneration == generation { current?.artwork = artwork }
            } catch {
                guard !Task.isCancelled, let self else { return }
                streamFailed(generation, message: error.localizedDescription)
            }
        }
    }

    private func observeStream(_ item: AVPlayerItem, generation: UUID) {
        streamStatus = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            let status = item.status
            let length = item.duration.seconds
            Task { @MainActor in
                guard let self, self.streamGeneration == generation else { return }
                if status == .failed { self.streamFailed(generation) }
                if status == .readyToPlay, length.isFinite, length > 0 {
                    self.duration = length
                    self.scheduleSystemMediaUpdate()
                }
            }
        }
        streamEnd = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
                                                           object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.streamGeneration == generation else { return }
                self.finishTrack()
            }
        }
    }

    private func streamFailed(_ generation: UUID, message: String = "Не удалось воспроизвести поток Яндекс Музыки.") {
        guard streamGeneration == generation else { return }
        stopStream()
        stopClock()
        isPlaying = false
        error = message
    }

    private func seekStream(to position: Double) {
        let id = UUID()
        streamSeek = (id, position)
        streamPlayer.seek(to: CMTime(seconds: position, preferredTimescale: 600),
                          toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.streamSeek?.id == id else { return }
                self.streamSeek = nil
            }
        }
    }

    private func streamPosition() -> Double {
        if let streamSeek { return streamSeek.position }
        guard streamPlayer.currentItem?.status == .readyToPlay else { return elapsed }
        let position = streamPlayer.currentTime().seconds
        return position.isFinite ? position : elapsed
    }

    private func stopStream() {
        streamGeneration = UUID()
        streamSeek = nil
        isLoadingArtwork = false
        streamTap?.meter.setEnabled(false)
        streamTap = nil
        streamTask?.cancel()
        streamTask = nil
        streamStatus = nil
        if let streamEnd { NotificationCenter.default.removeObserver(streamEnd) }
        streamEnd = nil
        streamPlayer.pause()
        streamPlayer.replaceCurrentItem(with: nil)
    }
}
