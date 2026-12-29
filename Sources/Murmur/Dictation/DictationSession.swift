import AVFoundation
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
        var localModelUsed: Bool?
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
        /// `.voted`: choosing between the recognizers, vocabulary fixes included.
        var vote: Duration?
        /// `.voted`: opinions that came too late.
        var opinionsMissing: Int?
        /// From the last loud buffer to the last one: how long after speaking the key was let go.
        var quietAtEnd: Duration?
    }

    private(set) var timings = Timings()
    private let pressedAt: ContinuousClock.Instant
    private let engineKind: TranscriptionEngine.Kind
    private var localAudio: Task<Data?, Never>?
    var finalEngine: TranscriptionEngine.Kind { timings.localModelUsed == false ? .speech : engineKind }
    private var module: any SpeechModule
    private let vocabulary: Vocabulary
    private let translatesHindi: Bool
    private let recognizer: PersistentRecognizer?
    private let spares: SpareRecognizers?
    private let spareMicrophone: SpareMicrophone?
    private var run: PersistentRecognizer.Run?
    private var analyzer: SpeechAnalyzer?
    private var previewAnalyzer: SpeechAnalyzer?
    /// `.mixed` only: the Hinglish recognizer, hearing the same audio as `analyzer`.
    private var hinglishAnalyzer: SpeechAnalyzer?
    /// `.voted` only: the same model as `analyzer`, hearing the audio slowed down.
    private var opinionAnalyzer: SpeechAnalyzer?
    private var opinionCollector: Task<LiveTranscript, any Error>?
    private var source: (any AudioSource)?
    private var collector: Task<Recognition, any Error>?
    private var previewCollector: Task<Void, Never>?
    /// What the primary recognizers have settled, before vocabulary fixes: the text the
    /// dictation will type for the audio up to `through` seconds.
    private var confirmed = (text: "", through: 0.0)
    /// The preview recognizer's latest guesses. The caption shows them only for audio after
    /// `confirmed.through`.
    private var guesses = LiveTranscript()
    /// Primary transcript, including word confidence when the engine votes.
    private var lead = LiveTranscript()
    private let wordModel: WordModel?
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
         vocabulary: Vocabulary = .load(), translatesHindi: Bool = MurmurPreferences.shared.bool(forKey: HindiTranslation.key),
         recognizer: PersistentRecognizer? = nil, spares: SpareRecognizers? = nil, spareMicrophone: SpareMicrophone? = nil,
         wordModel: WordModel? = nil,
         meter: LevelMeter? = nil, testAudio: URL? = nil) {
        self.pressedAt = pressedAt
        self.engineKind = engine
        self.module = TranscriptionEngine.makeModule(engine)
        self.vocabulary = vocabulary
        self.translatesHindi = translatesHindi
        self.caption = LiveCaption(vocabulary: vocabulary)
        self.recognizer = recognizer
        self.spares = spares
        self.wordModel = wordModel
        self.spareMicrophone = spareMicrophone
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

    /// `.mixed`: streams one recognizer's settled words into `fused`. If the recognizer fails,
    /// its words are dropped so the other one's are typed, and the error is returned.
    private func collectWords(of module: SpeechTranscriber, english: Bool) async -> (any Error)? {
        do {
            _ = try await TranscriptionEngine.words(of: module) { words, through in
                if english { fused.english.add(words, through: through) } else { fused.hinglish.add(words, through: through) }
                guard onLiveText != nil else { return }
                // Even when the settled text is unchanged (silence), guesses before `through` must go.
                let through = fused.settledThrough
                confirmed = (fused.recognition(through: through).text, through)
                publish()
            }
        } catch {
            Self.log.error("\(english ? "English" : "Hinglish", privacy: .public) recognizer failed (\(error, privacy: .public)); using the other")
            if english { fused.english = FusedTranscript().english } else { fused.hinglish = FusedTranscript().hinglish }
            if english { fused.english.finish() } else { fused.hinglish.finish() }
            return error
        }
        if english { fused.english.finish() } else { fused.hinglish.finish() }
        return nil
    }

    func start() async throws {
        if let model = engineKind.localModel { LocalSpeech.shared.prepare(model) }
        do {
            try await startRecognizing()
        } catch {
            // The microphone may already be running and a collector waiting on a recognizer.
            await cancel()
            throw error
        }
    }

    private func startRecognizing() async throws {
        // Made while idle, models already checked: go straight to the microphone.
        if engineKind == .speech || engineKind == .voted,
           let spare = spares?.take(.init(vocabulary: vocabulary, live: onLiveText != nil, engine: engineKind)) {
            recognizer?.release()
            let show = onLiveText
            do {
                try await startSpeechSession(spare)
                return
            } catch where source != nil {
                // The microphone is fine, so the spare's recognizers went stale: start over with new ones.
                Self.log.error("the spare recognizers didn't start (\(error, privacy: .public)); making new ones")
                await cancel()
                onLiveText = show
            }
        }

        if await AssetInventory.status(forModules: [module]) != .installed {
            await SpeechModel.reserveInstalledLocales(for: engineKind)
            guard await AssetInventory.status(forModules: [module]) == .installed else {
                throw DictationError.modelNotInstalled
            }
        }

        if engineKind != .dictation {
            // The shared analyzer only serves `.dictation`; don't keep it in memory meanwhile.
            recognizer?.release()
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
        // start. It needs timestamps that keep increasing, i.e. the microphone's host clock.
        if module is DictationTranscriber, source is EngineSource,
           let recognizer, let run = recognizer.begin(source.pipe.stream) {
            run.onUpdate = { [weak self] in self?.publish(primary: $0, showingItsGuess: true) }
            self.run = run
            timings.sharedAnalyzer = true
            return
        }
        try await startFreshAnalyzer(input: source.pipe.stream)
        // Only a failed shared analyzer replays the audio.
        source.pipe.stopRetainingInputs()
    }

    /// Runs `SpeechTranscriber` in its own fresh analyzer (full accuracy, never reused across
    /// dictations) alongside a lightweight `DictationTranscriber` for smooth word-by-word live
    /// captions. Preparing both overlaps with microphone warmup.
    private func startSpeechSession(_ spare: SpareRecognizers.Spare? = nil) async throws {
        let preview: DictationTranscriber?
        if let spare {
            preview = spare.preview
        } else if TranscriptionEngine.needsPreview(engineKind, live: onLiveText != nil) {
            let candidate = TranscriptionEngine.makeLivePreviewModule()
            preview = await AssetInventory.status(forModules: [candidate]) == .installed ? candidate : nil
        } else {
            preview = nil
        }

        let module = spare?.main ?? TranscriptionEngine.makeModule(engineKind, liveResults: preview == nil && onLiveText != nil)
        self.module = module
        // English + Hinglish: both settle on words with confidences; guesses come from the
        // preview alone.
        let hinglish = engineKind == .mixed ? TranscriptionEngine.makeHinglishModule() : nil

        let captureStart = ContinuousClock.now
        async let captured = startCapture(for: module, format: spare?.format)
        async let prepared = prepareSpeechAnalyzers(module: module, preview: preview, hinglish: hinglish, spare: spare)
        let opinion = spare?.opinion ?? (engineKind == .voted ? TranscriptionEngine.makeSecondOpinionModule() : nil)
        async let preparedOpinion = prepareOpinion(opinion, spare: spare)

        let source: any AudioSource
        do {
            source = try await captured
        } catch {
            await preparedOpinion?.cancelAndFinishNow()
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
        source.pipe.closeWithSilence(Self.closingSilence)

        if engineKind.localModel != nil, let samples = source.pipe.takeSamples() {
            localAudio = LocalAudio.collect(samples)
        }

        opinionAnalyzer = await preparedOpinion
        let (analyzer, previewAnalyzer, hinglishAnalyzer, prepareDuration) = try await prepared
        self.analyzer = analyzer
        self.previewAnalyzer = previewAnalyzer
        self.hinglishAnalyzer = hinglishAnalyzer
        timings.prepare = prepareDuration

        // Collect results before starting so nothing early is missed.
        let primaryGuesses = preview == nil
        if let hinglish, let hinglishAnalyzer, let english = module as? SpeechTranscriber {
            collector = Task { [weak self] in
                async let first = self?.collectWords(of: english, english: true)
                async let second = self?.collectWords(of: hinglish, english: false)
                // One recognizer failing still leaves the other's words.
                if case let (error?, _?) = await (first, second) { throw error }
                return self?.fused.recognition() ?? Recognition("")
            }
            try await hinglishAnalyzer.start(inputSequence: source.pipe.makeMirrorStream())
        } else {
            collector = Task { [weak self] in
                for try await segment in spare?.results ?? TranscriptionEngine.results(of: module) {
                    guard let self else { break }
                    self.lead.add(segment)
                    self.publish(primary: self.lead, showingItsGuess: primaryGuesses)
                }
                return Recognition(self?.lead.text ?? "")
            }
        }
        if let opinion, let opinionAnalyzer, let samples = source.pipe.takeSamples() {
            opinionCollector = Task {
                var transcript = LiveTranscript()
                for try await segment in spare?.opinionResults ?? TranscriptionEngine.results(of: opinion) { transcript.add(segment) }
                return transcript
            }
            do {
                try await opinionAnalyzer.start(inputSequence: SlowedAudio.stream(of: samples))
            } catch {
                Self.log.error("second opinion didn't start (\(error, privacy: .public)); going without it")
                opinionCollector?.cancel()
                opinionCollector = nil
                self.opinionAnalyzer = nil
                await Self.cancelAnalyzers([opinionAnalyzer])
            }
        }
        if let preview, let previewAnalyzer {
            previewCollector = Task { [weak self] in
                do {
                    for try await segment in spare?.previewResults ?? TranscriptionEngine.results(of: preview) {
                        self?.guesses.add(segment)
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
                await Self.cancelAnalyzers([previewAnalyzer])
            }
        } else {
            try await analyzer.start(inputSequence: source.pipe.stream)
        }
        // Every mirror is made and nothing replays this audio: stop holding it in memory.
        source.pipe.stopRetainingInputs()
    }

    /// Nil if it can't be prepared: a dictation never fails for want of a second opinion.
    private func prepareOpinion(_ module: SpeechTranscriber?, spare: SpareRecognizers.Spare?) async -> SpeechAnalyzer? {
        if let spare { return spare.opinionAnalyzer }
        guard let module else { return nil }
        let analyzer = TranscriptionEngine.makeWordAnalyzer(for: module)
        do {
            try await analyzer.prepareToAnalyze(in: await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]))
            return analyzer
        } catch {
            await Self.cancelAnalyzers([analyzer])
            return nil
        }
    }

    private func prepareSpeechAnalyzers(
        module: any SpeechModule,
        preview: DictationTranscriber?,
        hinglish: SpeechTranscriber?,
        spare: SpareRecognizers.Spare?
    ) async throws -> (SpeechAnalyzer, SpeechAnalyzer?, SpeechAnalyzer?, Duration) {
        if let spare { return (spare.analyzer, spare.previewAnalyzer, nil, .zero) }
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
                await Self.cancelAnalyzers([previewAnalyzer])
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
            let stale = [analyzer, hinglishAnalyzer, readyPreview].compactMap { $0 }
            await Self.cancelAnalyzers(stale)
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
        if engineKind == .voted {
            let text = try await finishVoting()
            await source?.stopped()
            timings.releaseToText = ContinuousClock.now - released
            recordStats()
            show?(text, "")
            return text
        }
        let secondPass = localRecognition()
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
                let shared = Task { try await recognizer.finish(run) }
                if let text = try await Self.value(of: shared, within: Self.finalizeLimit) {
                    raw = Recognition(text)
                } else {
                    Self.log.error("shared analyzer didn't finish in time; typing what it had heard")
                    recognizer.release()
                    raw = Recognition(run.transcript.text)
                }
            } catch {
                // Don't lose the dictation: replay the recorded audio into a fresh analyzer.
                Self.log.error("shared analyzer failed (\(error, privacy: .public)); replaying")
                recognizer.release()
                let inputs = source?.pipe.stats.inputs ?? []
                try await startFreshAnalyzer(input: AsyncStream { c in inputs.forEach { c.yield($0) }; c.finish() })
                raw = try await finishAnalyzers()
            }
        } else {
            raw = try await finishAnalyzers()
        }
        // Normally long over: finalizing takes longer than the hardware needs to stop.
        await source?.stopped()
        heard = raw.text
        if let secondPass {
            let remaining = max(.zero, secondPass.deadline - ContinuousClock.now)
            let extra = try? await Self.value(of: secondPass.work, within: remaining)
            let preferred = LocalModel.preferred(extra, over: heard)
            timings.localModelUsed = preferred != nil
            if let preferred { heard = preferred }
            secondPass.work.cancel()
            localAudio = nil
        }
        let translation = translatesHindi ? await HindiTranslation.translate(raw) : nil
        let text = vocabulary.canonicalize(translation ?? heard)
        timings.releaseToText = ContinuousClock.now - released
        recordStats()
        // The caption ends on exactly what gets typed.
        show?(text, "")
        return text
    }

    /// Run beside Apple's finalization. A cold model or a long recording cannot hold up typing.
    private func localRecognition() -> (work: Task<String, any Error>, deadline: ContinuousClock.Instant)? {
        guard let model = engineKind.localModel, let localAudio else { return nil }
        let deadline = ContinuousClock.now + .milliseconds(600)
        let work = Task<String, any Error> {
            guard let data = await localAudio.value, !Task.isCancelled else { return "" }
            return await LocalSpeech.shared.recognize(data, model: model, deadline: deadline) ?? ""
        }
        return (work, deadline)
    }

    /// How long the other opinions may take once the primary recognizer has finished.
    private static let opinionLimit: Duration = .milliseconds(150)
    /// The preview is asked only with this many seconds or less unsettled. Up to there it finished as
    /// fast as the others; with 8-28 s, common in long dictations, it took 0.5-1.9 s and its vote
    /// changed nothing (2026-12-24).
    private static let previewVoteLimit = 8.0
    /// See `InputPipe.closeWithSilence`. On the tuning recordings cut right at the end of speech
    /// (2026-12-24), 0.1 s saved 4 of 87 closing words, all in 3 of 29 recordings; cut 50 or 100 ms later
    /// it also lost 2 words of one. Thin evidence, but it costs no time.
    private static let closingSilence = 0.1

    /// `.voted`: finishes the recognizers side by side and lets them vote. The primary one is waited
    /// for as usual; a late or failed opinion is left out.
    private func finishVoting() async throws -> String {
        let (slowed, preview) = (opinionAnalyzer, previewAnalyzer)
        let (slowedCollector, previewCollector) = (opinionCollector, previewCollector)
        opinionAnalyzer = nil
        previewAnalyzer = nil
        opinionCollector = nil
        self.previewCollector = nil
        let second = Task {
            try await slowed?.finalizeAndFinishThroughEndOfInput()
            return try await slowedCollector?.value ?? LiveTranscript()
        }
        let asksPreview = unsettledSeconds(after: guesses.settledThrough) <= Self.previewVoteLimit
        let third = Task {
            guard asksPreview else {
                previewCollector?.cancel()
                if let preview { Task { await preview.cancelAndFinishNow() } }
                return LiveTranscript()
            }
            try await preview?.finalizeAndFinishThroughEndOfInput()
            await previewCollector?.value
            return self.guesses
        }
        var failure: (any Error)?
        do { _ = try await finishAnalyzers() } catch { failure = error }
        // The others are all there is if the primary one failed, so they get as long as it would have.
        let deadline = ContinuousClock.now + (failure == nil ? Self.opinionLimit : Self.finalizeLimit)
        func votes(_ work: Task<LiveTranscript, any Error>, _ analyzer: SpeechAnalyzer?, _ name: String) async -> [PassVote.Word] {
            if let heard = try? await Self.value(of: work, within: max(deadline - .now, .milliseconds(10))) { return heard.votes }
            Self.log.error("\(name, privacy: .public) opinion missing; voting without it")
            timings.opinionsMissing = (timings.opinionsMissing ?? 0) + 1
            if let analyzer { Task { await analyzer.cancelAndFinishNow() } }
            return []
        }
        timings.opinionsMissing = 0
        var passes = await [failure == nil ? lead.votes : [], votes(second, slowed, "second"), votes(third, preview, "third")]
        if let failure {
            if passes.allSatisfy(\.isEmpty) { passes = [lead.votes] }
            guard passes.contains(where: { !$0.isEmpty }) else { throw failure }
            Self.log.error("primary recognizer failed (\(failure, privacy: .public)); using the other opinions")
        }
        let started = ContinuousClock.now
        heard = PassVote.combine(passes, weights: [1, 0.9, 0.6], model: wordModel, typed: vocabulary.canonicalize)
        let text = vocabulary.canonicalize(heard)
        timings.vote = ContinuousClock.now - started
        return text
    }

    /// How long finishing may take before the dictation settles for what was recognized so far,
    /// so a stalled speech service can't leave it finalizing forever.
    private static let finalizeLimit: Duration = .seconds(5)
    /// How long cancelling analyzers may wait before moving on so teardown never stalls.
    private static let cancelLimit: Duration = .milliseconds(1500)
    private static let log = Logger(subsystem: "io.github.garfield-oo7.Murmur", category: "recognizer")

    /// `work`'s value, or nil if it takes longer than `limit`; it is left running.
    private static func value<T: Sendable>(of work: Task<T, any Error>, within limit: Duration) async throws -> T? {
        let (results, continuation) = AsyncStream.makeStream(of: Result<T, any Error>?.self)
        Task { continuation.yield(await work.result) }
        let timer = Task {
            guard (try? await Task.sleep(for: limit)) != nil else { return }
            continuation.yield(nil)
        }
        defer {
            timer.cancel()
            continuation.finish()
        }
        for await first in results { return try first?.get() }
        return nil
    }

    /// Finishes the per-dictation analyzers and returns their text, or what they had settled if
    /// that takes longer than `finalizeLimit`.
    private func finishAnalyzers() async throws -> Recognition {
        let finishing = Task { try await finalizeAnalyzers() }
        if let recognition = try await Self.value(of: finishing, within: Self.finalizeLimit) {
            return recognition
        }
        Self.log.error("recognizer didn't finish in time; typing what it had settled")
        collector?.cancel()
        for analyzer in [analyzer, hinglishAnalyzer] {
            if let analyzer { Task { await analyzer.cancelAndFinishNow() } }
        }
        return hinglishAnalyzer == nil ? Recognition(confirmed.text) : fused.recognition()
    }

    private func finalizeAnalyzers() async throws -> Recognition {
        async let hinglishError = finishHinglish()
        timings.englishTail = unsettledSeconds(after: hinglishAnalyzer == nil ? confirmed.through : fused.english.through)
        let started = ContinuousClock.now
        do {
            try await analyzer?.finalizeAndFinishThroughEndOfInput()
        } catch {
            // `.mixed`: the Hinglish recognizer alone can still give the text.
            guard hinglishAnalyzer != nil, await hinglishError == nil else { throw error }
            Self.log.error("English recognizer failed to finish (\(error, privacy: .public)); using Hinglish")
        }
        timings.englishFinalize = ContinuousClock.now - started
        _ = await hinglishError
        return try await collector?.value ?? Recognition("")
    }

    /// The error if the Hinglish recognizer fails to finish; the English one's words are then typed.
    private func finishHinglish() async -> (any Error)? {
        guard let hinglishAnalyzer else { return nil }
        timings.hinglishTail = unsettledSeconds(after: fused.hinglish.through)
        let started = ContinuousClock.now
        do {
            try await hinglishAnalyzer.finalizeAndFinishThroughEndOfInput()
        } catch {
            Self.log.error("Hinglish recognizer failed to finish (\(error, privacy: .public)); using English")
            return error
        }
        timings.hinglishFinalize = ContinuousClock.now - started
        return nil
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
        localAudio?.cancel()
        localAudio = nil
        // Always stop the microphone first so audio capture releases immediately.
        if let activeSource = source {
            source = nil
            await activeSource.stop()
            await activeSource.stopped()
            recordStats(from: activeSource)
        }
        if let run, let recognizer {
            self.run = nil
            await recognizer.cancel(run)
        }
        previewCollector?.cancel()
        previewCollector = nil
        collector?.cancel()
        collector = nil
        opinionCollector?.cancel()
        opinionCollector = nil
        let analyzers = [previewAnalyzer, analyzer, hinglishAnalyzer, opinionAnalyzer].compactMap { $0 }
        opinionAnalyzer = nil
        previewAnalyzer = nil
        analyzer = nil
        hinglishAnalyzer = nil
        await Self.cancelAnalyzers(analyzers)
    }

    private static func cancelAnalyzers(_ analyzers: [SpeechAnalyzer]) async {
        guard !analyzers.isEmpty else { return }
        let tasks = analyzers.map { analyzer in
            Task { await analyzer.cancelAndFinishNow() }
        }
        let teardown = Task<Void, any Error> {
            for task in tasks { await task.value }
        }
        if (try? await Self.value(of: teardown, within: Self.cancelLimit)) == nil {
            Self.log.error("analyzer cancel timed out")
            teardown.cancel()
            for task in tasks { task.cancel() }
        }
    }

    private func startCapture(for module: any SpeechModule, format: AVAudioFormat? = nil) async throws -> any AudioSource {
        if let testAudio { return try await begin(FileSource(module: module, url: testAudio)) }
        // Whatever is wrong with the one opened ahead, a fresh one gets its full chance.
        if let ready = await spareMicrophone?.start({ try await begin($0) }) { return ready }
        do {
            return try await begin(EngineSource(module: module, format: format, meter: meter))
        } catch DictationError.microphoneStuck {
            // Only that engine is stuck; a new one opens normally. It gets longer, in case the mic
            // is slow rather than stuck.
            Self.log.error("the mic didn't open in time; trying once more")
            return try await begin(EngineSource(module: module, format: format, meter: meter, openLimit: .seconds(8)))
        }
    }

    private func begin(_ source: some AudioSource) async throws -> any AudioSource {
        if engineKind.localModel != nil || engineKind == .voted { source.pipe.prepareSamples() }
        if let onMicLive {
            let live = Unchecked(value: onMicLive)
            source.pipe.onFirstBuffer { Task { @MainActor in live.value() } }
        }
        do {
            try await source.start()
        } catch {
            await source.stop()
            throw error
        }
        return source
    }

    private func recordStats(from activeSource: (any AudioSource)? = nil) {
        guard let stats = (activeSource ?? source)?.pipe.stats else { return }
        timings.audioSeconds = stats.seconds
        timings.quietAtEnd = meter?.quietAtEnd
        timings.buffers = stats.buffers
        timings.pressToFirstAudio = stats.firstAt.map { $0 - pressedAt }
        timings.drainEndedEarly = stats.upstreamEnded
        timings.firstTimestamp = stats.firstStartTime?.seconds
    }
}
