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
        /// Seconds of audio each recognizer had heard but not settled when asked to finish,
        /// and how long finishing took. Hinglish only with English + Hinglish.
        var englishTail: Double?
        var hinglishTail: Double?
        var englishFinalize: Duration?
        var hinglishFinalize: Duration?
    }

    private(set) var timings = Timings()
    private let pressedAt: ContinuousClock.Instant
    private let engineKind: TranscriptionEngine.Kind
    private var module: any SpeechModule
    private let vocabulary: Vocabulary
    private let translatesHindi: Bool
    private let recognizer: PersistentRecognizer?
    private var run: PersistentRecognizer.Run?
    private var analyzer: SpeechAnalyzer?
    private var previewAnalyzer: SpeechAnalyzer?
    /// `.mixed` only: the Hinglish recognizer, hearing the same audio as `analyzer`.
    private var hinglishAnalyzer: SpeechAnalyzer?
    private var source: (any AudioSource)?
    private var collector: Task<Recognition, any Error>?
    private var previewCollector: Task<Void, Never>?
    /// What the primary recognizers have settled, before vocabulary fixes: the text the
    /// dictation will type for the audio up to `through` seconds.
    private var confirmed = (text: "", through: 0.0)
    /// The preview recognizer's latest guesses. The caption shows them only for audio after
    /// `confirmed.through`.
    private var guesses = LiveTranscript()
    /// Without a preview: the primary recognizer's own guess after `confirmed`.
    private var ownGuess: String?
    private var caption: LiveCaption
    /// The caption last passed to `onLiveText`, so an unchanged one isn't sent again.
    private var shown: (settled: String, pending: String)?
    /// `.mixed` only: each recognizer's settled words, read by both the caption and `finish()`.
    private var fused = FusedTranscript()

    /// Self-test only: read this file instead of the microphone.
    private let testAudio: URL?
    private let meter: LevelMeter?

    init(pressedAt: ContinuousClock.Instant, engine: TranscriptionEngine.Kind = .current,
         vocabulary: Vocabulary = .load(), translatesHindi: Bool = UserDefaults.standard.bool(forKey: HindiTranslation.key),
         recognizer: PersistentRecognizer? = nil, meter: LevelMeter? = nil, testAudio: URL? = nil) {
        self.pressedAt = pressedAt
        self.engineKind = engine
        self.module = TranscriptionEngine.makeModule(engine)
        self.vocabulary = vocabulary
        self.translatesHindi = translatesHindi
        self.caption = LiveCaption(vocabulary: vocabulary)
        self.recognizer = recognizer
        self.meter = meter
        self.testAudio = testAudio
    }

    /// Called on the main actor when the microphone delivers its first audio.
    var onMicLive: (() -> Void)?
    /// Called as words are recognized, with the text that will be typed for the audio
    /// settled so far and the guesses after it, both with vocabulary fixes applied. The last
    /// call, from `finish()`, is the final text with nothing pending.
    var onLiveText: ((_ settled: String, _ pending: String) -> Void)?

    /// A single primary recognizer's transcript changed. Without a preview its own guess is the tail.
    private func publish(primary transcript: LiveTranscript, showingItsGuess: Bool) {
        confirmed = (transcript.settled, transcript.settledThrough)
        ownGuess = showingItsGuess ? transcript.unsettled : nil
        publish()
    }

    private func publish() {
        guard let onLiveText else { return }
        let tail = ownGuess ?? guesses.text(after: confirmed.through, following: confirmed.text)
        let next = caption.split(confirmed: confirmed.text, tail: tail)
        if let shown, shown == next { return }
        shown = next
        if timings.pressToFirstLiveText == nil, !next.settled.isEmpty || !next.pending.isEmpty {
            timings.pressToFirstLiveText = ContinuousClock.now - pressedAt
        }
        onLiveText(next.settled, next.pending)
    }

    /// `.mixed`: streams one recognizer's settled words into `fused`.
    private func collectWords(of module: SpeechTranscriber, english: Bool) async throws {
        _ = try await TranscriptionEngine.words(of: module) { words, through in
            if english { fused.english.add(words, through: through) } else { fused.hinglish.add(words, through: through) }
            guard onLiveText != nil else { return }
            // Even when the settled text is unchanged (silence), guesses before `through` must go.
            let through = fused.settledThrough
            confirmed = (fused.recognition(through: through).text, through)
            publish()
        }
        if english { fused.english.finish() } else { fused.hinglish.finish() }
    }

    func start() async throws {
        do {
            try await startRecognizing()
        } catch {
            // The microphone may already be running and a collector waiting on a recognizer.
            await cancel()
            throw error
        }
    }

    private func startRecognizing() async throws {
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
            run.onUpdate = { [weak self] in self?.publish(primary: $0, showingItsGuess: true) }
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
        // English + Hinglish: both settle on words with confidences; guesses come from the
        // preview alone.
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

        let (analyzer, previewAnalyzer, hinglishAnalyzer, prepareDuration) = try await prepared
        self.analyzer = analyzer
        self.previewAnalyzer = previewAnalyzer
        self.hinglishAnalyzer = hinglishAnalyzer
        timings.prepare = prepareDuration

        // Collect results before starting so nothing early is missed.
        let primaryGuesses = preview == nil
        if let hinglish, let hinglishAnalyzer, let english = module as? SpeechTranscriber {
            collector = Task { [weak self] in
                async let first: Void? = self?.collectWords(of: english, english: true)
                async let second: Void? = self?.collectWords(of: hinglish, english: false)
                _ = try await (first, second)
                return self?.fused.recognition() ?? Recognition("")
            }
            try await hinglishAnalyzer.start(inputSequence: source.pipe.makeMirrorStream())
        } else {
            collector = Task { [weak self] in
                var transcript = LiveTranscript()
                for try await segment in TranscriptionEngine.results(of: module) {
                    transcript.add(segment)
                    self?.publish(primary: transcript, showingItsGuess: primaryGuesses)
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
                        self?.guesses = transcript
                        self?.publish()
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
        let readyPreview = await previewPrep
        do {
            try await mainPrep
            try await hinglishPrep
        } catch {
            // The caller never gets these, so `cancel()` can't reach them.
            await analyzer.cancelAndFinishNow()
            await hinglishAnalyzer?.cancelAndFinishNow()
            await readyPreview?.cancelAndFinishNow()
            throw error
        }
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
                self?.publish(primary: transcript, showingItsGuess: true)
            }
            return Recognition(transcript.text)
        }
        try await analyzer.start(inputSequence: input)
    }

    /// Self-test only: returns once all of `testAudio` has been fed, at speaking speed.
    func testAudioEnded() async {
        await (source as? FileSource)?.forward?.value
    }

    /// What the recognizer heard, before translation or vocabulary fixes. Set by `finish()`.
    private(set) var heard = ""

    /// Key released: stop the mic and wait for the final text.
    func finish() async throws -> String {
        let released = ContinuousClock.now
        // No caption work while finishing, the mic drain included; the last caption is the
        // final text.
        let show = onLiveText
        onLiveText = nil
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
            async let secondDone: Void = finishHinglish()
            timings.englishTail = unsettledSeconds(after: hinglishAnalyzer == nil ? confirmed.through : fused.english.through)
            let started = ContinuousClock.now
            try await analyzer?.finalizeAndFinishThroughEndOfInput()
            timings.englishFinalize = ContinuousClock.now - started
            try await secondDone
            raw = try await collector?.value ?? Recognition("")
        }
        heard = raw.text
        let translation = translatesHindi ? await HindiTranslation.translate(raw) : nil
        let text = vocabulary.canonicalize(translation ?? heard)
        timings.releaseToText = ContinuousClock.now - released
        recordStats()
        // The caption ends on exactly what gets typed.
        show?(text, "")
        return text
    }

    private func finishHinglish() async throws {
        guard let hinglishAnalyzer else { return }
        timings.hinglishTail = unsettledSeconds(after: fused.hinglish.through)
        let started = ContinuousClock.now
        try await hinglishAnalyzer.finalizeAndFinishThroughEndOfInput()
        timings.hinglishFinalize = ContinuousClock.now - started
    }

    /// Audio heard but not settled through `settled`, an audio time from the recognizer. Mic
    /// audio times are host time and start at the first buffer's; a track that has settled
    /// nothing yet reports 0.
    private func unsettledSeconds(after settled: Double) -> Double {
        let stats = source?.pipe.stats
        let heard = stats?.seconds ?? 0
        let start = stats?.firstStartTime.flatMap { $0.isNumeric ? $0.seconds : nil } ?? 0
        return min(max(start + heard - max(settled, start), 0), heard)
    }

    /// Stops everything that was started. Calling it again does nothing.
    func cancel() async {
        onLiveText = nil
        await source?.stop()
        recordStats()
        source = nil
        if let run, let recognizer { await recognizer.cancel(run) }
        run = nil
        previewCollector?.cancel()
        previewCollector = nil
        collector?.cancel()
        collector = nil
        for analyzer in [previewAnalyzer, analyzer, hinglishAnalyzer] { await analyzer?.cancelAndFinishNow() }
        previewAnalyzer = nil
        analyzer = nil
        hinglishAnalyzer = nil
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
