import CoreMedia
import Foundation
import MurmurCore
import os
import Speech

/// One long-lived DictationTranscriber analyzer with the vocabulary compiled in.
///
/// Contextual strings cost ~3.5 ms per term in `prepareToAnalyze` (1,300 terms ≈ 4.5 s),
/// paid by every new analyzer. So we prepare one analyzer in the background and feed it
/// each dictation in turn with `analyzeSequence` + `finalize(through:)`. That works as
/// long as each recording's timestamps come after the previous one's, which holds for
/// the microphone (host-clock timestamps) but not for file tests; those keep using a
/// fresh analyzer per dictation.
///
/// Results go to the current run as they arrive; finalize returning is the signal that
/// everything up to `end` has been delivered.
final class PersistentRecognizer {
    enum State: Equatable {
        case idle
        case compiling
        case ready
        case failed
    }

    private(set) var state = State.idle
    private var analyzer: SpeechAnalyzer?
    /// The dictation the analyzer is currently hearing; results go to it.
    private var current: Run?
    private var collector: Task<Void, Never>?
    /// Identifies the vocabulary the current analyzer was compiled with.
    private var compiledHints: [String]?
    /// Incremented on every `release()` so an in-flight `prepare()` discards stale results.
    private var generation: UInt64 = 0
    /// How long cancelling a run may wait before retiring a stalled shared analyzer.
    private static let cancelLimit: Duration = .milliseconds(1500)
    private static let log = Logger(subsystem: "io.github.garfield-oo7.Murmur", category: "recognizer")

    /// Compiles `vocabulary` into a new analyzer unless the current one already has it.
    /// The previous analyzer keeps serving until the new one is ready.
    func prepare(vocabulary: Vocabulary) async {
        let hints = vocabulary.contextualStrings
        guard hints != compiledHints, state != .compiling else { return }
        let gen = generation
        if analyzer == nil { state = .compiling }

        let module = TranscriptionEngine.makeModule(.dictation)
        let analyzer: SpeechAnalyzer
        let start = ContinuousClock.now
        do {
            let built = try await TranscriptionEngine.makeAnalyzer(for: module, vocabulary: vocabulary)
            guard gen == generation else {
                Task { await built.cancelAndFinishNow() }
                return
            }
            do {
                try await built.prepareToAnalyze(in: await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]))
            } catch {
                Task { await built.cancelAndFinishNow() }
                throw error
            }
            analyzer = built
        } catch {
            Self.log.error("compile failed: \(error, privacy: .public)")
            if gen == generation, self.analyzer == nil { state = .failed }
            return
        }
        guard gen == generation else {
            Self.log.notice("discarding stale compiled analyzer")
            Task { await analyzer.cancelAndFinishNow() }
            return
        }
        Self.log.notice("compiled \(hints.count) terms in \(ms(ContinuousClock.now - start), privacy: .public)")

        // Swap in the new analyzer.
        if let old = self.analyzer {
            Task { await old.cancelAndFinishNow() }
        }
        collector?.cancel()
        self.analyzer = analyzer
        compiledHints = hints
        collector = Task { [weak self] in
            do {
                for try await segment in TranscriptionEngine.results(of: module) {
                    self?.current?.receive(segment)
                }
            } catch {
                Self.log.error("results ended: \(error, privacy: .public)")
            }
        }
        state = .ready
    }

    /// One dictation's worth of audio going through the shared analyzer.
    final class Run {
        fileprivate let analysis: Task<CMTime?, any Error>
        private(set) var transcript = LiveTranscript()
        /// Called with every update while the dictation runs.
        var onUpdate: ((LiveTranscript) -> Void)?

        fileprivate init(analysis: Task<CMTime?, any Error>) {
            self.analysis = analysis
        }

        fileprivate func receive(_ segment: LiveTranscript.Segment) {
            transcript.add(segment)
            onUpdate?(transcript)
        }
    }

    /// Starts analyzing `stream`; nil if the analyzer isn't ready.
    func begin(_ stream: AsyncStream<AnalyzerInput>) -> Run? {
        guard state == .ready, let analyzer else { return nil }
        let run = Run(analysis: Task { try await analyzer.analyzeSequence(stream) })
        current = run
        return run
    }

    /// Waits for the run's audio to be analyzed and returns its text.
    func finish(_ run: Run) async throws -> String {
        guard let analyzer else { return "" }
        if let end = try await run.analysis.value {
            try await analyzer.finalize(through: end)
        }
        // Results normally land before finalize returns; allow a little slack.
        try? await Task.sleep(for: .milliseconds(30))
        if current === run { current = nil }
        run.onUpdate = nil
        return run.transcript.text
    }

    /// Discards the run's audio so it can't leak into the next dictation.
    func cancel(_ run: Run) async {
        if current === run { current = nil }
        run.onUpdate = nil
        guard let analyzer else { return }
        let gen = generation
        let work = Task {
            if let end = try? await run.analysis.value {
                await analyzer.cancelAnalysis(before: end)
            }
        }
        let finished = await Self.wait(for: work, within: Self.cancelLimit)
        if !finished {
            Self.log.error("shared analyzer cancel timed out; retiring analyzer")
            run.analysis.cancel()
            work.cancel()
            if gen == generation { release() }
        }
    }

    /// Waits up to `limit` for `work` to finish; returns true if it finished in time.
    private static func wait(for work: Task<Void, Never>, within limit: Duration) async -> Bool {
        let (results, continuation) = AsyncStream.makeStream(of: Bool.self)
        Task {
            await work.value
            continuation.yield(true)
        }
        let timer = Task {
            guard (try? await Task.sleep(for: limit)) != nil else { return }
            continuation.yield(false)
        }
        defer {
            timer.cancel()
            continuation.finish()
        }
        for await finished in results { return finished }
        return false
    }

    /// Drops the analyzer: after an error it may be unusable, and with another engine chosen
    /// it only holds memory. The next `prepare` compiles a fresh one.
    func release() {
        generation &+= 1
        current = nil
        collector?.cancel()
        collector = nil
        if let analyzer {
            Task { await analyzer.cancelAndFinishNow() }
        }
        analyzer = nil
        compiledHints = nil
        state = .idle
    }
}
