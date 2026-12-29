@preconcurrency import AVFoundation
import Foundation
import os
import Speech
import Synchronization

// Everything here is explicitly nonisolated: the target defaults to MainActor
// isolation, but audio arrives on capture and realtime threads.

/// A converter produces a fresh buffer for every block. After handoff, all consumers
/// treat the samples as immutable. A second pass can read the same PCM before Speech
/// wraps it in an AnalyzerInput, whose buffer getter would make another copy.
nonisolated struct ConvertedAudio: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer
    let startTime: CMTime?
    var input: AnalyzerInput { AnalyzerInput(buffer: buffer, bufferStartTime: startTime) }

    // Both speech modules request mono Int16. AnalyzerInput traps on the mic’s Float32 format.
    static func supports(_ format: AVAudioFormat) -> Bool {
        format.commonFormat == .pcmFormatInt16 && format.channelCount == 1
    }

    init?(buffer: AVAudioPCMBuffer, startTime: CMTime?) {
        guard Self.supports(buffer.format), buffer.frameLength > 0 else { return nil }
        self.buffer = buffer
        self.startTime = startTime
    }
}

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
        var pendingSamples: AsyncStream<ConvertedAudio>?
        var samples: AsyncStream<ConvertedAudio>.Continuation?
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

    /// Opt in before starting the source so early audio is available during recognizer setup.
    func prepareSamples() {
        state.withLock {
            guard !$0.finished, $0.samples == nil else { return }
            ($0.pendingSamples, $0.samples) = AsyncStream.makeStream(of: ConvertedAudio.self)
        }
    }

    func takeSamples() -> AsyncStream<ConvertedAudio>? {
        state.withLock { $0.pendingSamples.take() }
    }

    func yield(_ audio: ConvertedAudio) { yield(audio.input, samples: audio) }
    func yield(_ input: AnalyzerInput) { yield(input, samples: nil) }

    private func yield(_ input: AnalyzerInput, samples: ConvertedAudio?) {
        let isFirst = state.withLock {
            guard !$0.finished else { return false }
            $0.stats.buffers += 1
            $0.stats.seconds += input.bufferDuration.seconds
            $0.end = (input.bufferStartTime.map { $0 + input.bufferDuration }, input.bufferFormat)
            if $0.retainsInputs { $0.stats.inputs.append(input) }
            for mirror in $0.mirrors { mirror.yield(input) }
            if let samples { $0.samples?.yield(samples) }
            continuation.yield(input)
            guard $0.stats.firstAt == nil else { return false }
            $0.stats.firstAt = .now
            $0.stats.firstStartTime = input.bufferStartTime
            return true
        }
        if isFirst, let handler = firstBufferHandler.withLock({ $0.take() }) { handler() }
    }

    /// For a session that will never replay its audio, once every mirror stream is made:
    /// drops the audio kept so far and keeps no more.
    func stopRetainingInputs() {
        state.withLock {
            $0.retainsInputs = false
            $0.stats.inputs = []
            if $0.pendingSamples != nil {
                $0.pendingSamples = nil
                $0.samples.take()?.finish()
            }
        }
    }

    func markUpstreamEnded() { state.withLock { $0.stats.upstreamEnded = true } }

    /// Ends the audio with this many seconds of silence. The recognizer drops or garbles a last
    /// word that the audio stops right after; silence costs no waiting. Only for an analyzer that
    /// hears one dictation: on a shared one it could overlap the next press.
    func closeWithSilence(_ seconds: Double) { state.withLock { $0.closingSilence = seconds } }

    private static func silence(after state: PipeState) -> ConvertedAudio? {
        guard state.closingSilence > 0, let (time, format) = state.end,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(state.closingSilence * format.sampleRate))
        else { return nil }
        buffer.frameLength = buffer.frameCapacity
        for channel in UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList) {
            if let data = channel.mData { memset(data, 0, Int(channel.mDataByteSize)) }
        }
        return ConvertedAudio(buffer: buffer, startTime: time)
    }

    func finish() {
        let outputs = state.withLock { state -> ([AsyncStream<AnalyzerInput>.Continuation], AsyncStream<ConvertedAudio>.Continuation?)? in
            guard !state.finished else { return nil }
            state.finished = true
            if let silence = Self.silence(after: state) {
                state.samples?.yield(silence)
                let input = silence.input
                for mirror in state.mirrors { mirror.yield(input) }
                continuation.yield(input)
            }
            defer { state.mirrors.removeAll() }
            return (state.mirrors, state.samples.take())
        }
        guard let (mirrors, samples) = outputs else { return }
        continuation.finish()
        samples?.finish()
        for mirror in mirrors { mirror.finish() }
    }
    var stats: Stats { state.withLock { $0.stats } }
}

nonisolated protocol AudioSource: AnyObject, Sendable {
    var pipe: InputPipe { get }
    var name: String { get }
    /// Starts producing audio into `pipe`.
    func start() async throws
    /// Takes the audio up to now and ends `pipe.stream`. The hardware may still be stopping.
    func stop() async
    /// Returns once the hardware has stopped.
    func stopped() async
}

/// A microphone that can be made ready before the press that starts it.
nonisolated protocol SpareSource: AudioSource {
    /// Whether `open()` has finished and `start()` only has to start the hardware.
    var isOpen: Bool { get }
    /// The engine that `AVAudioEngineConfigurationChange` names.
    var engineID: ObjectIdentifier { get }
    /// Everything short of starting the hardware.
    func open() async throws
}

/// Prototype-style escape hatch: these AVFoundation/Speech objects aren't Sendable, but
/// each is only used from one task at a time.
nonisolated struct Unchecked<T>: @unchecked Sendable { let value: T }

private nonisolated let log = Logger(subsystem: "io.github.garfield-oo7.Murmur", category: "audio")

// MARK: - AVAudioEngine (microphone)

/// Records the microphone chosen in settings. `open()` builds everything short of starting the
/// hardware, so it can be done between dictations: the recording indicator, the power assertion
/// and the audio only come with `start()`.
///
/// NOT YET RUN ON A REAL MICROPHONE: the sink node and opening ahead compile but are unproven.
///
/// Replaced CaptureInputSequenceProvider, whose
/// capture session (with the level tap) kept ~3 MB of shared memory per dictation on macOS 27
/// and took 75-161 ms to stop.
nonisolated final class EngineSource: SpareSource, @unchecked Sendable {
    let pipe = InputPipe()
    let name = "engine"
    private let module: any SpeechModule
    /// The recognizer's audio format if already known, which saves asking for it at the press.
    private let format: Unchecked<AVAudioFormat>?
    private let meter: LevelMeter?
    private let engine = AVAudioEngine()
    private let phase = Mutex(Phase.closed)
    private let forwarder = CaptureForwarder()
    /// The device and the sample rate it had when the engine was built around it.
    private let builtFor = Mutex<(device: AudioDeviceID, rate: Double)?>(nil)
    private let stopping = Mutex<Task<Void, Never>?>(nil)

    private enum Phase {
        case closed
        case opening(CheckedContinuation<Void, any Error>)
        /// Built and prepared, hardware not started.
        case opened(HostClockConverter)
        case starting(CheckedContinuation<Void, any Error>, HostClockConverter)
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

    /// A sink node gets the audio every IO cycle (512 frames, ~11 ms) where a tap holds it back
    /// for at least 100 ms ("Supported range is [100, 400] ms", AVAudioNode.h). stop() waits for
    /// the part up to the release, but no longer than this (only a slow, e.g. wireless, mic gets near).
    static let drainLimit: Duration = .milliseconds(120)

    init(module: any SpeechModule, format: AVAudioFormat? = nil, meter: LevelMeter?, openLimit: Duration = .seconds(2)) {
        self.module = module
        self.format = format.map { Unchecked(value: $0) }
        self.meter = meter
        self.openLimit = openLimit
    }

    var engineID: ObjectIdentifier { ObjectIdentifier(engine) }
    var isOpen: Bool { phase.withLock { if case .opened = $0 { true } else { false } } }

    /// Builds and prepares the engine without starting the hardware.
    func open() async throws {
        guard let device = Microphone.resolve() else {
            throw DictationError.noMicrophone
        }
        log.notice("mic: \(device.localizedName, privacy: .public)")
        let deviceID = Microphone.audioDeviceID(of: device)
        if deviceID == nil { log.error("no Core Audio device for the mic; using the system default input") }
        let analyzerFormat: Unchecked<AVAudioFormat?> = if let format { Unchecked(value: format.value) }
            else { Unchecked(value: await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module])) }
        try await guarded { waiter in
            self.phase.withLock { $0 = .opening(waiter) }
        } work: { [self] in
            try build(deviceID, analyzerFormat: analyzerFormat.value)
        }
    }

    func start() async throws {
        let openedAhead = isOpen
        if !openedAhead { try await open() }
        try await guarded { waiter in
            self.phase.withLock { phase in
                if case .opened(let converter) = phase { phase = .starting(waiter, converter) } else { waiter.resume(throwing: CancellationError()) }
            }
        } work: { [self] in
            guard case .starting(_, let converter) = phase.withLock({ $0 }) else { throw CancellationError() }
            // The connection keeps the format it was made with, so a mic that is gone or runs at
            // another rate by now needs a new engine.
            if openedAhead, let built = builtFor.withLock({ $0 }), Self.sampleRate(of: built.device) != built.rate {
                throw DictationError.noMicrophone
            }
            forwarder.start(converter, into: pipe, meter: meter)
            try engine.start()
            return converter
        }
    }

    /// Runs `work` on its own thread, because an opening that never returns would keep one of the
    /// concurrency pool's few threads, and gives up on it after `openLimit`.
    private func guarded(_ begin: (CheckedContinuation<Void, any Error>) -> Void,
                         work: @escaping @Sendable () throws -> HostClockConverter) async throws {
        let timer = Task.detached { [weak self, openLimit] in
            guard (try? await Task.sleep(for: openLimit)) != nil else { return }
            self?.abandon()
        }
        // An opening done ahead must not leave a timer that gives up on a later start.
        defer { timer.cancel() }
        try await withCheckedThrowingContinuation { waiter in
            begin(waiter)
            let thread = Thread { [self] in finish(Result { try work() }) }
            thread.qualityOfService = .userInitiated
            thread.start()
        }
    }

    private func finish(_ result: Result<HostClockConverter, any Error>) {
        let waiter = phase.withLock { phase -> CheckedContinuation<Void, any Error>? in
            switch (phase, result) {
            case (.opening(let waiter), .success(let converter)): phase = .opened(converter); return waiter
            case (.starting(let waiter, _), .success(let converter)): phase = .running(converter); return waiter
            case (.opening(let waiter), .failure), (.starting(let waiter, _), .failure): phase = .closed; return waiter
            default: return nil
            }
        }
        if let waiter {
            if case .failure = result { forwarder.ring.close() }
            waiter.resume(with: result.map { _ in })
            return
        }
        // Too late: nobody will stop this engine.
        guard case .abandoned = phase.withLock({ $0 }) else { return }
        closeEngine()
        Self.stuckOpenings.subtract(1, ordering: .relaxed)
        log.notice("abandoned mic opening returned")
    }

    private func abandon() {
        let waiter = phase.withLock { phase -> CheckedContinuation<Void, any Error>? in
            switch phase {
            case .opening(let waiter), .starting(let waiter, _):
                phase = .abandoned
                Self.stuckOpenings.add(1, ordering: .relaxed)
                return waiter
            default: return nil
            }
        }
        waiter?.resume(throwing: DictationError.microphoneStuck)
    }

    private func closeEngine() {
        engine.stop()
        forwarder.ring.close()
    }

    /// Synchronous so the sink's block isn't actor-isolated: it runs on the audio IO thread.
    private func build(_ deviceID: AudioDeviceID?, analyzerFormat: AVAudioFormat?) throws -> HostClockConverter {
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
        guard format.sampleRate > 0, format.channelCount > 0, format.commonFormat == .pcmFormatFloat32,
              !format.isInterleaved || format.channelCount == 1,
              let mono = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 1),
              let analyzerFormat, let converter = HostClockConverter(from: mono, to: analyzerFormat) else {
            throw DictationError.noMicrophone
        }
        if case .abandoned = phase.withLock({ $0 }) { throw DictationError.microphoneStuck }
        if let deviceID, let rate = Self.sampleRate(of: deviceID) { builtFor.withLock { $0 = (deviceID, rate) } }
        let ring = forwarder.ring
        let ticksPerFrame = Double(AVAudioTime.hostTime(forSeconds: 1)) / format.sampleRate
        // Realtime thread: copy the first channel and leave.
        let sink = AVAudioSinkNode { timestamp, frames, list in
            guard let data = list.pointee.mBuffers.mData else { return noErr }
            let host = timestamp.pointee.mFlags.contains(.hostTimeValid) ? timestamp.pointee.mHostTime : mach_absolute_time()
            ring.write(data.assumingMemoryBound(to: Float.self), count: Int(frames), hostTime: host,
                       endHostTime: host + UInt64(Double(frames) * ticksPerFrame))
            return noErr
        }
        engine.attach(sink)
        // The input node's own format: a sink doesn't convert. Its buffers are deinterleaved.
        try engine.connectNode(node, to: sink, format: format)
        engine.prepare()
        return converter
    }

    /// Nil if the device is gone.
    private static func sampleRate(of device: AudioDeviceID) -> Double? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var rate = 0.0
        var size = UInt32(MemoryLayout<Double>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &rate) == noErr ? rate : nil
    }

    func stop() async {
        let (wasRunning, wasOpened) = phase.withLock { phase in
            switch phase {
            case .running: return (true, false)
            case .opened: phase = .closed; return (false, true)
            default: return (false, false)
            }
        }
        // Refuses later audio, so the recognizers needn't wait for the hardware, which takes
        // ~16 ms to stop.
        if wasRunning { await forwarder.finish(through: mach_absolute_time(), atMost: Self.drainLimit) }
        pipe.finish()
        if wasRunning || wasOpened {
            stopping.withLock { $0 = $0 ?? Task.detached(priority: .userInitiated) { [self] in closeEngine() } }
        }
    }

    func stopped() async { await stopping.withLock { $0 }?.value }
}

/// Converts what the audio thread leaves in the ring, on a thread of its own. Only that thread
/// converts and yields, the converter's remainder included, so nothing is lost or out of order.
nonisolated final class CaptureForwarder: Sendable {
    let ring = SampleRing()
    private let delivered = CaptureDrain()
    private let ended = CaptureDrain()

    func start(_ converter: HostClockConverter, into pipe: InputPipe, meter: LevelMeter?) {
        let box = Unchecked(value: converter.inputFormat)
        let (ring, delivered, ended) = (ring, delivered, ended)
        let thread = Thread {
            // The meter's fall-off is tuned for ~100 ms steps.
            let meterStep = Int(box.value.sampleRate / 10)
            var loudness: [Float] = []
            while ring.read({ samples, count, through in
                defer { delivered.delivered(through: through) }
                guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: box.value, frameCapacity: AVAudioFrameCount(count)) else { return }
                buffer.frameLength = AVAudioFrameCount(count)
                buffer.floatChannelData![0].update(from: samples, count: count)
                if let input = converter.convert(buffer, hostTime: ring.firstHostTime) { pipe.yield(input) }
                if let meter {
                    loudness.append(contentsOf: UnsafeBufferPointer(start: samples, count: count))
                    if loudness.count >= meterStep {
                        loudness.withUnsafeBufferPointer { meter.record(samples: $0.baseAddress!, count: $0.count) }
                        loudness.removeAll(keepingCapacity: true)
                    }
                }
            }) {}
            if let tail = converter.finish() { pipe.yield(tail) }
            ended.delivered(through: 1)
            if ring.droppedCount > 0 { log.error("dropped \(ring.droppedCount) samples: the converter fell behind") }
        }
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    /// Waits up to `limit` for the audio up to `host`, then returns once all that arrived is in the
    /// pipe. The last step only converts what is left (~11 ms of audio); its limit is for a broken converter.
    func finish(through host: UInt64, atMost limit: Duration) async {
        await delivered.wait(through: host, atMost: limit)
        ring.close()
        await ended.wait(through: 1, atMost: .seconds(1))
    }
}

/// Lets stop() wait for the audio up to a moment to arrive: woken by its delivery, not by polling.
nonisolated final class CaptureDrain: Sendable {
    private struct State {
        /// Host time up to which audio has been delivered.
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
    private let state: Mutex<State>
    var inputFormat: AVAudioFormat { state.withLock { Unchecked(value: $0.converter.inputFormat) }.value }

    init?(from input: AVAudioFormat, to output: AVAudioFormat) {
        guard ConvertedAudio.supports(output), let converter = AVAudioConverter(from: input, to: output) else { return nil }
        state = Mutex(State(converter: converter))
    }

    /// Nil once `finish()` has been called, or while the converter is still filling up.
    func convert(_ buffer: AVAudioPCMBuffer, hostTime: UInt64) -> ConvertedAudio? {
        state.withLock { state in
            guard !state.ended else { return nil }
            if state.start == nil { state.start = CMClockMakeHostTimeFromSystemUnits(hostTime) }
            let ratio = state.converter.outputFormat.sampleRate / buffer.format.sampleRate
            var pending: AVAudioPCMBuffer? = buffer
            // The converter holds some audio back, and what doesn't fit in the output is lost: with 64
            // spare frames, a longer buffer after shorter ones lost whole blocks.
            return Self.input(from: &state, capacity: AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 4096) { status in
                status.pointee = pending == nil ? .noDataNow : .haveData
                defer { pending = nil }
                return pending
            }
        }
    }

    /// The audio still inside the converter. Later buffers are dropped.
    func finish() -> ConvertedAudio? {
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
                              feed: @escaping (UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer?) -> ConvertedAudio? {
        guard let start = state.start,
              let out = AVAudioPCMBuffer(pcmFormat: state.converter.outputFormat, frameCapacity: capacity) else { return nil }
        var error: NSError?
        let status = state.converter.convert(to: out, error: &error) { _, status in feed(status) }
        if status == .error { log.error("convert error: \(error?.localizedDescription ?? "unknown", privacy: .public)") }
        guard status != .error, out.frameLength > 0 else { return nil }
        let time = start + CMTime(value: CMTimeValue(state.frames), timescale: CMTimeScale(out.format.sampleRate))
        state.frames += AVAudioFramePosition(out.frameLength)
        return ConvertedAudio(buffer: out, startTime: time)
    }
}

/// The same audio played slower (and lower), so one model gives a second, partly independent guess:
/// on the tuning recordings (2026-12-24) 94% speed kept the accuracy and changed the mistakes.
nonisolated enum SlowedAudio {
    static let speed = 0.94

    static func stream(of audio: AsyncStream<ConvertedAudio>) -> AsyncStream<AnalyzerInput> {
        let (slowed, out) = AsyncStream.makeStream(of: AnalyzerInput.self, bufferingPolicy: .unbounded)
        let box = Unchecked(value: audio)
        Task.detached(priority: .userInitiated) {
            defer { out.finish() }
            var converter: HostClockConverter?
            var relabelled: AVAudioFormat?
            for await input in box.value {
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
                if let slow = converter.convert(copy, hostTime: 0) { out.yield(slow.input) }
            }
            if let tail = converter?.finish() { out.yield(tail.input) }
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

    func stopped() async {}
}
