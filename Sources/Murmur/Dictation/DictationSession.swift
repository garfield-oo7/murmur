import CoreMedia
import Foundation
import MurmurCore
import os
import Speech

/// One hold-to-talk recording: start on key-down, finish (or cancel) on key-up.
final class DictationSession {
    struct Timings {
        var prepare: Duration = .zero
        var captureStart: Duration = .zero
        var pressToFirstAudio: Duration?
        var pressToFirstLiveText: Duration?
        var releaseToText: Duration = .zero
        var audioSeconds = 0.0
        var buffers = 0
        var source = ""
        var drainEndedEarly = false
        var sharedAnalyzer = false
        var firstTimestamp: Double?
    }

    private(set) var timings = Timings()
    private let pressedAt: ContinuousClock.Instant
    private let engineKind = TranscriptionEngine.Kind.current
    private var module = TranscriptionEngine.makeModule()
    private let vocabulary = Vocabulary.load()
    private let recognizer: PersistentRecognizer?
    private var run: PersistentRecognizer.Run?
    private var analyzer: SpeechAnalyzer?
    private var previewAnalyzer: SpeechAnalyzer?
    /// `.mixed` only: the Hinglish recognizer, hearing the same audio as `analyzer`.
    private var hinglishAnalyzer: SpeechAnalyzer?
    private var source: (any AudioSource)?
    private var collector: Task<Recognition, any Error>?
    private var previewCollector: Task<Void, Never>?
    /// Settled text after vocabulary fixes, cached: it only changes when a segment settles.
    private var displayedSettled = (raw: "", fixed: "")

    /// Self-test only: read this file instead of the microphone.
    private let testAudio: URL?
    private let meter: LevelMeter?

    init(pressedAt: ContinuousClock.Instant, recognizer: PersistentRecognizer? = nil,
         meter: LevelMeter? = nil, testAudio: URL? = nil) {
        self.pressedAt = pressedAt
        self.recognizer = recognizer
        self.meter = meter
        self.testAudio = testAudio
    }

    /// Called on the main actor when the microphone delivers its first audio.
    var onMicLive: (() -> Void)?
    /// Called as words are recognized, with settled text and the current guess, both
    /// with vocabulary fixes applied.
    var onLiveText: ((_ settled: String, _ pending: String) -> Void)?

    private func publish(_ transcript: LiveTranscript) {
        guard let onLiveText else { return }
        let settled = transcript.settled
        if settled != displayedSettled.raw {
            displayedSettled = (settled, vocabulary.canonicalize(settled))
        }
        let fixedSettled = displayedSettled.fixed
        let fixedPending = vocabulary.canonicalize(transcript.unsettled)
        if timings.pressToFirstLiveText == nil,
           !fixedSettled.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
           !fixedPending.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            timings.pressToFirstLiveText = ContinuousClock.now - pressedAt
        }
        onLiveText(fixedSettled, fixedPending)
    }

    func start() async throws {
        guard await AssetInventory.status(forModules: [module]) == .installed else {
            throw DictationError.modelNotInstalled
        }

        if engineKind != .dictation {
            try await startSpeechSession()
            return
        }

        // Mic first: it's the slow part, and buffers queue in the pipe until the
        // analyzer is ready.
        let t = ContinuousClock.now
        let source = try await startCapture(for: module)
        self.source = source
        timings.captureStart = ContinuousClock.now - t
        timings.source = source.name

        // The shared analyzer has the recognition hints compiled in and costs nothing to
        // start. It needs timestamps that keep increasing, i.e. the capture provider.
        if module is DictationTranscriber, source is CaptureSource,
           let recognizer, let run = recognizer.begin(source.pipe.stream) {
            run.onUpdate = { [weak self] in self?.publish($0) }
            self.run = run
            timings.sharedAnalyzer = true
            return
        }
        try await startFreshAnalyzer(input: source.pipe.stream)
    }

    /// Runs `SpeechTranscriber` in its own fresh analyzer (full accuracy, never reused across
    /// dictations) alongside a lightweight `DictationTranscriber` for smooth word-by-word live
    /// captions. Preparing both overlaps with microphone warmup.
    private func startSpeechSession() async throws {
        let preview: DictationTranscriber?
        if !TranscriptionEngine.usesFastResults, onLiveText != nil {
            let candidate = TranscriptionEngine.makeLivePreviewModule()
            preview = await AssetInventory.status(forModules: [candidate]) == .installed ? candidate : nil
        } else {
            preview = nil
        }

        let module = TranscriptionEngine.makeModule(engineKind, liveResults: preview == nil && onLiveText != nil)
        self.module = module
        // English + Hinglish: both settle on words with confidences at the end; live text
        // comes from the preview alone.
        let hinglish = engineKind == .mixed ? TranscriptionEngine.makeHinglishModule() : nil

        let captureStart = ContinuousClock.now
        async let captured = startCapture(for: module)
        async let prepared = prepareSpeechAnalyzers(module: module, preview: preview, hinglish: hinglish)

        let source: any AudioSource
        do {
            source = try await captured
        } catch {
            if let (main, live, second, _) = try? await prepared {
                await main.cancelAndFinishNow()
                await live?.cancelAndFinishNow()
                await second?.cancelAndFinishNow()
            }
            throw error
        }
        self.source = source
        timings.captureStart = ContinuousClock.now - captureStart
        timings.source = source.name

        let (analyzer, previewAnalyzer, hinglishAnalyzer, prepareDuration): (SpeechAnalyzer, SpeechAnalyzer?, SpeechAnalyzer?, Duration)
        do {
            (analyzer, previewAnalyzer, hinglishAnalyzer, prepareDuration) = try await prepared
        } catch {
            await source.stop()
            throw error
        }
        self.analyzer = analyzer
        self.previewAnalyzer = previewAnalyzer
        self.hinglishAnalyzer = hinglishAnalyzer
        timings.prepare = prepareDuration

        // Collect results before starting so nothing early is missed.
        let publishPrimary = preview == nil
        if let hinglish, let hinglishAnalyzer, let english = module as? SpeechTranscriber {
            collector = Task {
                async let first = TranscriptionEngine.words(of: english)
                async let second = TranscriptionEngine.words(of: hinglish)
                return WordFusion.fuse(try await first, try await second)
            }
            try await hinglishAnalyzer.start(inputSequence: source.pipe.makeMirrorStream())
        } else {
            collector = Task { [weak self] in
                var transcript = LiveTranscript()
                for try await segment in TranscriptionEngine.results(of: module) {
                    transcript.add(segment)
                    if publishPrimary { self?.publish(transcript) }
                }
                return Recognition(transcript.text)
            }
        }
        if let preview, let previewAnalyzer {
            previewCollector = Task { [weak self] in
                var transcript = LiveTranscript()
                do {
                    for try await segment in TranscriptionEngine.results(of: preview) {
                        transcript.add(segment)
                        self?.publish(transcript)
                    }
                } catch {}
            }
            try await analyzer.start(inputSequence: source.pipe.stream)
            do {
                try await previewAnalyzer.start(inputSequence: source.pipe.makeMirrorStream())
            } catch {
                previewCollector?.cancel()
                previewCollector = nil
                self.previewAnalyzer = nil
                await previewAnalyzer.cancelAndFinishNow()
            }
        } else {
            try await analyzer.start(inputSequence: source.pipe.stream)
        }
    }

    private func prepareSpeechAnalyzers(
        module: any SpeechModule,
        preview: DictationTranscriber?,
        hinglish: SpeechTranscriber?
    ) async throws -> (SpeechAnalyzer, SpeechAnalyzer?, SpeechAnalyzer?, Duration) {
        let analyzer = try await TranscriptionEngine.makeAnalyzer(for: module, vocabulary: vocabulary)
        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module])
        let hinglishAnalyzer = hinglish.map { TranscriptionEngine.makeWordAnalyzer(for: $0) }
        let previewAnalyzer = preview.map { TranscriptionEngine.makeLivePreviewAnalyzer(for: $0) }
        let t = ContinuousClock.now
        async let mainPrep: Void = analyzer.prepareToAnalyze(in: format)
        async let previewPrep: SpeechAnalyzer? = {
            guard let previewAnalyzer else { return nil }
            do {
                try await previewAnalyzer.prepareToAnalyze(in: format)
                return previewAnalyzer
            } catch {
                await previewAnalyzer.cancelAndFinishNow()
                return nil
            }
        }()
        async let hinglishPrep: Void = hinglishAnalyzer?.prepareToAnalyze(in: format) ?? ()
        try await mainPrep
        try await hinglishPrep
        let readyPreview = await previewPrep
        return (analyzer, readyPreview, hinglishAnalyzer, ContinuousClock.now - t)
    }

    private func startFreshAnalyzer(input: some AsyncSequence<AnalyzerInput, Never> & Sendable) async throws {
        let analyzer = try await TranscriptionEngine.makeAnalyzer(for: module, vocabulary: vocabulary)
        self.analyzer = analyzer
        let t = ContinuousClock.now
        try await analyzer.prepareToAnalyze(in: await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]))
        timings.prepare = ContinuousClock.now - t

        // Collect results before starting so nothing early is missed.
        let module = self.module
        collector = Task { [weak self] in
            var transcript = LiveTranscript()
            for try await segment in TranscriptionEngine.results(of: module) {
                transcript.add(segment)
                self?.publish(transcript)
            }
            return Recognition(transcript.text)
        }
        try await analyzer.start(inputSequence: input)
    }

    /// What the recognizer heard, before translation or vocabulary fixes. Set by `finish()`.
    private(set) var heard = ""

    /// Key released: stop the mic and wait for the final text.
    func finish() async throws -> String {
        let released = ContinuousClock.now
        await source?.stop()
        // Live preview is done once the key is released; cancel it off the critical path
        // so release-to-text waits only on the primary recognizer.
        let preview = previewAnalyzer
        previewAnalyzer = nil
        previewCollector?.cancel()
        previewCollector = nil
        if let preview {
            Task { await preview.cancelAndFinishNow() }
        }
        let raw: Recognition
        if let run, let recognizer {
            do {
                raw = Recognition(try await recognizer.finish(run))
            } catch {
                // Don't lose the dictation: replay the recorded audio into a fresh analyzer.
                Logger(subsystem: "io.github.garfield-oo7.Murmur", category: "recognizer")
                    .error("shared analyzer failed (\(error, privacy: .public)); replaying")
                recognizer.invalidate()
                let inputs = source?.pipe.stats.inputs ?? []
                try await startFreshAnalyzer(input: AsyncStream { c in inputs.forEach { c.yield($0) }; c.finish() })
                try await analyzer?.finalizeAndFinishThroughEndOfInput()
                raw = try await collector?.value ?? Recognition("")
            }
        } else {
            let second = hinglishAnalyzer
            async let secondDone: Void = second?.finalizeAndFinishThroughEndOfInput() ?? ()
            try await analyzer?.finalizeAndFinishThroughEndOfInput()
            try await secondDone
            raw = try await collector?.value ?? Recognition("")
        }
        heard = raw.text
        let translate = UserDefaults.standard.bool(forKey: HindiTranslation.key)
        let translation = translate ? await HindiTranslation.translate(raw) : nil
        let text = vocabulary.canonicalize(translation ?? heard)
        timings.releaseToText = ContinuousClock.now - released
        recordStats()
        return text
    }

    func cancel() async {
        await source?.stop()
        if let run, let recognizer { await recognizer.cancel(run) }
        await previewAnalyzer?.cancelAndFinishNow()
        previewAnalyzer = nil
        previewCollector?.cancel()
        previewCollector = nil
        await analyzer?.cancelAndFinishNow()
        await hinglishAnalyzer?.cancelAndFinishNow()
        collector?.cancel()
        recordStats()
    }

    private func startCapture(for module: any SpeechModule) async throws -> any AudioSource {
        if let testAudio {
            let file = FileSource(module: module, url: testAudio)
            try await begin(file)
            return file
        }
        let capture = CaptureSource(module: module, meter: meter)
        do {
            try await begin(capture)
            return capture
        } catch {
            // e.g. SFSpeechError.cannotConfigureAudioSystem; fall back to AVAudioEngine.
            Logger(subsystem: "io.github.garfield-oo7.Murmur", category: "audio")
                .error("capture provider failed (\(error, privacy: .public)); using AVAudioEngine")
            await capture.stop()
            let engine = EngineSource(module: module, meter: meter)
            try await begin(engine)
            return engine
        }
    }

    private func begin(_ source: some AudioSource) async throws {
        if let onMicLive {
            let live = Unchecked(value: onMicLive)
            source.pipe.onFirstBuffer { Task { @MainActor in live.value() } }
        }
        try await source.start()
    }

    private func recordStats() {
        guard let stats = source?.pipe.stats else { return }
        timings.audioSeconds = stats.seconds
        timings.buffers = stats.buffers
        timings.pressToFirstAudio = stats.firstAt.map { $0 - pressedAt }
        timings.drainEndedEarly = stats.upstreamEnded
        timings.firstTimestamp = stats.firstStartTime?.seconds
    }
}
