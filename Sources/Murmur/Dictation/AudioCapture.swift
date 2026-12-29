@preconcurrency import AVFoundation
import Foundation
import os
import Speech
import Synchronization

// Everything here is explicitly nonisolated: the target defaults to MainActor
// isolation, but audio arrives on capture and realtime threads.

/// The stream handed to `SpeechAnalyzer.start(inputSequence:)`. We own it (rather than
/// passing a provider's sequence straight through) so that releasing the hotkey ends
/// the input deterministically.
nonisolated final class InputPipe: Sendable {
    struct Stats {
        var buffers = 0
        var seconds = 0.0
        var firstAt: ContinuousClock.Instant?
        /// The upstream sequence ended by itself (vs. us cutting it off).
        var upstreamEnded = false
        /// Audio timestamp of the first buffer, if the source provides one.
        var firstStartTime: CMTime?
        /// Everything yielded, kept so a failed analysis can be replayed into a fresh
        /// analyzer (~2 MB per minute at 16 kHz), until `stopRetainingInputs()`.
        var inputs: [AnalyzerInput] = []
    }

    private struct PipeState {
        var stats = Stats()
        var mirrors: [AsyncStream<AnalyzerInput>.Continuation] = []
        var finished = false
        var retainsInputs = true
        /// Where the audio so far ends, and in what format.
        var end: (time: CMTime?, format: AVAudioFormat)?
        var closingSilence = 0.0
    }

    let stream: AsyncStream<AnalyzerInput>
    private let continuation: AsyncStream<AnalyzerInput>.Continuation
    private let state = Mutex(PipeState())
    private let firstBufferHandler = Mutex<(@Sendable () -> Void)?>(nil)

    /// Called once, from the capture thread, when the first audio arrives.
    func onFirstBuffer(_ handler: @escaping @Sendable () -> Void) {
        firstBufferHandler.withLock { $0 = handler }
    }

    init() {
        (stream, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self, bufferingPolicy: .unbounded)
    }

    /// A second stream that receives every buffer in order (including any already captured)
    /// so a live-caption recognizer can run alongside the primary one.
    func makeMirrorStream() -> AsyncStream<AnalyzerInput> {
        let (mirror, cont) = AsyncStream.makeStream(of: AnalyzerInput.self, bufferingPolicy: .unbounded)
        state.withLock {
            for input in $0.stats.inputs { cont.yield(input) }
            if $0.finished {
                cont.finish()
            } else {
                $0.mirrors.append(cont)
            }
        }
        return mirror
    }

    func yield(_ input: AnalyzerInput) {
        let isFirst = state.withLock {
            $0.stats.buffers += 1
            $0.stats.seconds += input.bufferDuration.seconds
            $0.end = (input.bufferStartTime.map { $0 + input.bufferDuration }, input.buffer.format)
            if $0.retainsInputs { $0.stats.inputs.append(input) }
            for mirror in $0.mirrors { mirror.yield(input) }
            guard $0.stats.firstAt == nil else { return false }
            $0.stats.firstAt = .now
            $0.stats.firstStartTime = input.bufferStartTime
            return true
        }
        continuation.yield(input)
        if isFirst, let handler = firstBufferHandler.withLock({ $0.take() }) { handler() }
    }

    /// For a session that will never replay its audio, once every mirror stream is made:
    /// drops the audio kept so far and keeps no more.
    func stopRetainingInputs() {
        state.withLock {
            $0.retainsInputs = false
            $0.stats.inputs = []
        }
    }

    func markUpstreamEnded() { state.withLock { $0.stats.upstreamEnded = true } }

    /// Ends the audio with this many seconds of silence. The recognizer drops or garbles a last
    /// word that the audio stops right after; silence costs no waiting. Only for an analyzer that
    /// hears one dictation: on a shared one it could overlap the next press.
    func closeWithSilence(_ seconds: Double) { state.withLock { $0.closingSilence = seconds } }

    private func silence() -> AnalyzerInput? {
        state.withLock {
            guard !$0.finished, $0.closingSilence > 0, let (time, format) = $0.end,
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount($0.closingSilence * format.sampleRate))
            else { return nil }
            buffer.frameLength = buffer.frameCapacity
            for channel in UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList) {
                if let data = channel.mData { memset(data, 0, Int(channel.mDataByteSize)) }
            }
            let input = AnalyzerInput(buffer: buffer, bufferStartTime: time)
            for mirror in $0.mirrors { mirror.yield(input) }
            return input
        }
    }

    func finish() {
        if let silence = silence() { continuation.yield(silence) }
        continuation.finish()
        let list = state.withLock {
            $0.finished = true
            let current = $0.mirrors
            $0.mirrors.removeAll()
            return current
        }
        for mirror in list { mirror.finish() }
    }
    var stats: Stats { state.withLock { $0.stats } }
}

nonisolated protocol AudioSource: AnyObject, Sendable {
    var pipe: InputPipe { get }
    var name: String { get }
    /// Starts producing audio into `pipe`.
    func start() async throws
    /// Stops capture and ends `pipe.stream`.
    func stop() async
}

/// Prototype-style escape hatch: these AVFoundation/Speech objects aren't Sendable, but
/// each is only used from one task at a time.
nonisolated struct Unchecked<T>: @unchecked Sendable { let value: T }

private nonisolated let log = Logger(subsystem: "io.github.garfield-oo7.Murmur", category: "audio")

// MARK: - AVAudioEngine (microphone)

/// Records the microphone chosen in settings. Replaced CaptureInputSequenceProvider, whose
/// capture session (with the level tap) kept ~3 MB of shared memory per dictation on macOS 27
/// and took 75-161 ms to stop.
nonisolated final class EngineSource: AudioSource, @unchecked Sendable {
    let pipe = InputPipe()
    let name = "engine"
    private let module: any SpeechModule
    /// The recognizer's audio format if already known, which saves asking for it at the press.
    private let format: Unchecked<AVAudioFormat>?
    private let meter: LevelMeter?
    private let engine = AVAudioEngine()
    private let phase = Mutex(Phase.closed)
    private let drain = TapDrain()

    private enum Phase {
        case closed
        case opening(CheckedContinuation<Void, any Error>)
        case running(HostClockConverter)
        /// Opening took longer than `openLimit`. Only the opening thread may still touch `engine`:
        /// it can hold the engine's lock for good.
        case abandoned
    }

    /// `AVAudioEngine.inputNode` never returns if Core Audio refuses a listener on its private
    /// default-device aggregate (seen on macOS 27.0.1). The built-in mic opens in 60-440 ms.
    private let openLimit: Duration
    private static let stuckOpenings = Atomic<Int>(0)
    /// An abandoned opening is still running, which costs about a third of a CPU core until
    /// Murmur quits.
    static var hasStuckOpening: Bool { stuckOpenings.load(ordering: .relaxed) > 0 }

    /// The tap hands audio over ~100 ms at a time, however small a buffer is asked for, so
    /// stop() waits for the part up to the release, but no longer than this.
    static let drainLimit: Duration = .milliseconds(120)

    init(module: any SpeechModule, format: AVAudioFormat? = nil, meter: LevelMeter?, openLimit: Duration = .seconds(2)) {
        self.module = module
        self.format = format.map { Unchecked(value: $0) }
        self.meter = meter
        self.openLimit = openLimit
    }

    func start() async throws {
        guard let device = Microphone.resolve() else {
            throw DictationError.noMicrophone
        }
        log.notice("mic: \(device.localizedName, privacy: .public)")
        let deviceID = Microphone.audioDeviceID(of: device)
        if deviceID == nil { log.error("no Core Audio device for the mic; using the system default input") }
        let analyzerFormat: Unchecked<AVAudioFormat?> = if let format { Unchecked(value: format.value) }
            else { Unchecked(value: await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module])) }
        try await withCheckedThrowingContinuation { waiter in
            phase.withLock { $0 = .opening(waiter) }
            // Its own thread, because an opening that never returns would keep one of the
            // concurrency pool's few threads.
            let thread = Thread { [self] in finishOpening(Result { try open(deviceID, analyzerFormat: analyzerFormat.value) }) }
            thread.qualityOfService = .userInitiated
            thread.start()
            Task.detached { [weak self, openLimit] in
                try? await Task.sleep(for: openLimit)
                self?.abandonOpening()
            }
        }
    }

    private func finishOpening(_ result: Result<HostClockConverter, any Error>) {
        let waiter = phase.withLock { phase -> CheckedContinuation<Void, any Error>? in
            guard case .opening(let waiter) = phase else { return nil }
            phase = if case .success(let converter) = result { .running(converter) } else { .closed }
            return waiter
        }
        if let waiter {
            waiter.resume(with: result.map { _ in })
            return
        }
        // Too late: nobody will stop this engine.
        if case .success = result { closeEngine() }
        Self.stuckOpenings.subtract(1, ordering: .relaxed)
        log.notice("abandoned mic opening returned")
    }

    private func abandonOpening() {
        let waiter = phase.withLock { phase -> CheckedContinuation<Void, any Error>? in
            guard case .opening(let waiter) = phase else { return nil }
            phase = .abandoned
            Self.stuckOpenings.add(1, ordering: .relaxed)
            return waiter
        }
        waiter?.resume(throwing: DictationError.microphoneStuck)
    }

    private func closeEngine() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    /// Synchronous so the tap closure isn't actor-isolated: it runs on an audio thread.
    private func open(_ deviceID: AudioDeviceID?, analyzerFormat: AVAudioFormat?) throws -> HostClockConverter {
        let node = engine.inputNode
        if var deviceID {
            let status = node.withAudioUnit { unit in
                guard let unit else { return kAudioUnitErr_Uninitialized }
                return AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global,
                                            0, &deviceID, UInt32(MemoryLayout<AudioDeviceID>.size))
            }
            if status != noErr { log.error("couldn't select the mic (\(status)); using the system default input") }
        }
        let format = node.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              let converter = HostClockConverter(from: format, to: analyzerFormat ?? format) else {
            throw DictationError.noMicrophone
        }
        if case .abandoned = phase.withLock({ $0 }) { throw DictationError.microphoneStuck }
        let pipe = self.pipe
        let meter = self.meter
        let drain = self.drain
        let rate = format.sampleRate
        // Deprecated in macOS 27 in favour of installTapOnBus:…:error:block:, but that one is
        // NS_REFINED_FOR_SWIFT and the SDK ships no Swift overlay for it yet.
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, when in
            if let meter, let samples = buffer.floatChannelData {
                meter.record(samples: samples[0], count: Int(buffer.frameLength))
            }
            let hostTime = when.isHostTimeValid ? when.hostTime : mach_absolute_time()
            if let input = converter.convert(buffer, hostTime: hostTime) { pipe.yield(input) }
            drain.delivered(through: hostTime + AVAudioTime.hostTime(forSeconds: Double(buffer.frameLength) / rate))
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            node.removeTap(onBus: 0)
            throw error
        }
        return converter
    }

    func stop() async {
        if case .running(let converter) = phase.withLock({ $0 }) {
            await drain.wait(through: mach_absolute_time(), atMost: Self.drainLimit)
            closeEngine()
            if let tail = converter.finish() { pipe.yield(tail) }
        }
        pipe.finish()
    }
}

/// Lets stop() wait for the tap to deliver the audio up to a moment: woken by the tap itself,
/// not by polling.
nonisolated final class TapDrain: Sendable {
    private struct State {
        /// Host time up to which the tap has delivered audio.
        var through: UInt64 = 0
        var until: UInt64 = .max
        var waiter: CheckedContinuation<Void, Never>?
        var expired = false
    }
    private let state = Mutex(State())

    func delivered(through host: UInt64) {
        let waiter = state.withLock {
            $0.through = max($0.through, host)
            return $0.through >= $0.until ? $0.waiter.take() : nil
        }
        waiter?.resume()
    }

    func wait(through host: UInt64, atMost limit: Duration) async {
        let timer = Task.detached { [self] in
            guard (try? await Task.sleep(for: limit)) != nil else { return }
            state.withLock {
                $0.expired = true
                return $0.waiter.take()
            }?.resume()
        }
        await withCheckedContinuation { waiter in
            let ready = state.withLock {
                guard $0.through < host, !$0.expired else { return true }
                $0.until = host
                $0.waiter = waiter
                return false
            }
            if ready { waiter.resume() }
        }
        timer.cancel()
    }
}

/// Converts microphone buffers to the analyzer's format and stamps them on the host clock,
/// one contiguous timeline from the first buffer. The shared `.dictation` analyzer needs each
/// recording's timestamps to come after the previous one's; AnalyzerInputConverter starts
/// every recording at zero (and traps on an AVAudioTime with only a host time).
nonisolated final class HostClockConverter: Sendable {
    private struct State {
        let converter: AVAudioConverter
        var start: CMTime?
        var frames: AVAudioFramePosition = 0
        var ended = false
    }
    // A lock, not confinement: stop() flushes while a last tap callback may still be running.
    private let state: Mutex<State>

    init?(from input: AVAudioFormat, to output: AVAudioFormat) {
        guard let converter = AVAudioConverter(from: input, to: output) else { return nil }
        state = Mutex(State(converter: converter))
    }

    /// Nil once `finish()` has been called, or while the converter is still filling up.
    func convert(_ buffer: AVAudioPCMBuffer, hostTime: UInt64) -> AnalyzerInput? {
        state.withLock { state in
            guard !state.ended else { return nil }
            if state.start == nil { state.start = CMClockMakeHostTimeFromSystemUnits(hostTime) }
            let ratio = state.converter.outputFormat.sampleRate / buffer.format.sampleRate
            var pending: AVAudioPCMBuffer? = buffer
            return Self.input(from: &state, capacity: AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64) { status in
                status.pointee = pending == nil ? .noDataNow : .haveData
                defer { pending = nil }
                return pending
            }
        }
    }

    /// The audio still inside the converter. Later buffers are dropped.
    func finish() -> AnalyzerInput? {
        state.withLock { state in
            guard !state.ended else { return nil }
            state.ended = true
            return Self.input(from: &state, capacity: 4096) { status in
                status.pointee = .endOfStream
                return nil
            }
        }
    }

    private static func input(from state: inout State, capacity: AVAudioFrameCount,
                              feed: @escaping (UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer?) -> AnalyzerInput? {
        guard let start = state.start,
              let out = AVAudioPCMBuffer(pcmFormat: state.converter.outputFormat, frameCapacity: capacity) else { return nil }
        var error: NSError?
        let status = state.converter.convert(to: out, error: &error) { _, status in feed(status) }
        if status == .error { log.error("convert error: \(error?.localizedDescription ?? "unknown", privacy: .public)") }
        guard status != .error, out.frameLength > 0 else { return nil }
        let time = start + CMTime(value: CMTimeValue(state.frames), timescale: CMTimeScale(out.format.sampleRate))
        state.frames += AVAudioFramePosition(out.frameLength)
        return AnalyzerInput(buffer: out, bufferStartTime: time)
    }
}

/// The same audio played slower (and lower), so one model gives a second, partly independent guess:
/// on the tuning recordings (2026-12-24) 94% speed kept the accuracy and changed the mistakes.
nonisolated enum SlowedAudio {
    static let speed = 0.94

    static func stream(of audio: AsyncStream<AnalyzerInput>) -> AsyncStream<AnalyzerInput> {
        let (slowed, out) = AsyncStream.makeStream(of: AnalyzerInput.self, bufferingPolicy: .unbounded)
        let box = Unchecked(value: audio)
        Task.detached(priority: .userInitiated) {
            defer { out.finish() }
            var converter: HostClockConverter?
            var relabelled: AVAudioFormat?
            for await input in box.value {
                // `input.buffer` makes a new copy each time, so one is held while its memory is read.
                let heard = input.buffer
                let format = heard.format
                if converter == nil {
                    // The same samples, said to be recorded at a lower rate, then brought back up.
                    relabelled = AVAudioFormat(commonFormat: format.commonFormat, sampleRate: (format.sampleRate * speed).rounded(),
                                               channels: format.channelCount, interleaved: format.isInterleaved)
                    converter = relabelled.flatMap { HostClockConverter(from: $0, to: format) }
                }
                guard let converter, let relabelled,
                      let copy = AVAudioPCMBuffer(pcmFormat: relabelled, frameCapacity: heard.frameLength) else { return }
                copy.frameLength = heard.frameLength
                withExtendedLifetime(heard) {
                    let from = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: heard.audioBufferList))
                    for (source, target) in zip(from, UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)) {
                        if let a = source.mData, let b = target.mData { memcpy(b, a, Int(min(source.mDataByteSize, target.mDataByteSize))) }
                    }
                }
                if let slow = converter.convert(copy, hostTime: 0) { out.yield(slow) }
            }
            if let tail = converter?.finish() { out.yield(tail) }
        }
        return slowed
    }
}

// MARK: - Audio file (self-test only)

/// Feeds a file in real time, for `--test-dictation N --test-audio PATH` runs where no
/// one is speaking (e.g. AirPods as the mic). Not used in normal operation.
nonisolated final class FileSource: AudioSource, @unchecked Sendable {
    let pipe = InputPipe()
    let name = "file"
    private let module: any SpeechModule
    private let url: URL
    /// Ends once the whole file has been handed over.
    private(set) var forward: Task<Void, Never>?

    init(module: any SpeechModule, url: URL) {
        self.module = module
        self.url = url
    }

    func start() async throws {
        let file = try AVAudioFile(forReading: url)
        let from = file.processingFormat
        // 100 ms buffers of our own, as from the mic. (Buffers from `AssetInputSequenceProvider`
        // trap when their samples are read, which the slowed second opinion does.)
        let step = AVAudioFrameCount(from.sampleRate / 10)
        guard let to = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]),
              let converter = HostClockConverter(from: from, to: to) else { throw DictationError.noMicrophone }
        let box = Unchecked(value: file)
        let pipe = self.pipe
        forward = Task.detached(priority: .userInitiated) {
            // A buffer is handed over once the audio it covers has "happened", like a mic.
            let t0 = ContinuousClock.now
            var fed = 0.0
            do {
                while box.value.framePosition < box.value.length {
                    guard let buffer = AVAudioPCMBuffer(pcmFormat: box.value.processingFormat, frameCapacity: step) else { break }
                    try box.value.read(into: buffer, frameCount: step)
                    fed += Double(buffer.frameLength) / buffer.format.sampleRate
                    try await Task.sleep(until: t0 + .seconds(fed), clock: .continuous)
                    if let input = converter.convert(buffer, hostTime: 0) { pipe.yield(input) }
                }
                if let tail = converter.finish() { pipe.yield(tail) }
                pipe.markUpstreamEnded()
            } catch {
                log.error("file input error: \(error, privacy: .public)")
            }
        }
    }

    func stop() async {
        pipe.finish()
        forward?.cancel()
    }
}
