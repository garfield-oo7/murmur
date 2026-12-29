import AppKit
import AVFoundation
import Foundation
import MurmurCore
import os
import Speech

/// The next `.speech` or `.voted` dictation's recognizers, created and prepared while Murmur is idle, so a
/// press starts the microphone at once instead of first asking whether the models are installed.
///
/// An analyzer still serves one dictation only: this makes the next one early, it never reuses
/// one. (`.dictation` keeps its analyzer in `PersistentRecognizer`; `.mixed` builds at the press.)
final class SpareRecognizers {
    /// Everything that decides what a pair is built with. A spare with another key is thrown away.
    struct Key: Equatable {
        var engine = TranscriptionEngine.Kind.current
        /// With live words the preview recognizer runs too.
        var live: Bool
        var fastResults = TranscriptionEngine.usesFastResults
        var hints: [String]

        init(vocabulary: Vocabulary, live: Bool, engine: TranscriptionEngine.Kind = .current) {
            self.engine = engine
            self.live = live
            hints = vocabulary.contextualStrings
        }
    }

    final class Spare {
        let key: Key
        let main: any SpeechModule
        let analyzer: SpeechAnalyzer
        let preview: DictationTranscriber?
        let previewAnalyzer: SpeechAnalyzer?
        /// `.voted` only; nil there too if it couldn't be prepared.
        let opinion: SpeechTranscriber?
        let opinionAnalyzer: SpeechAnalyzer?
        let format: AVAudioFormat?
        /// Read from the moment the spare is made: that is how a speech service that dies
        /// meanwhile is noticed. What arrives waits here for the dictation.
        let results: AsyncThrowingStream<LiveTranscript.Segment, any Error>
        let previewResults: AsyncThrowingStream<LiveTranscript.Segment, any Error>?
        let opinionResults: AsyncThrowingStream<LiveTranscript.Segment, any Error>?

        fileprivate init(key: Key, vocabulary: Vocabulary, onFailure: @escaping () -> Void) async throws {
            self.key = key
            let candidate = TranscriptionEngine.needsPreview(key.engine, live: key.live) ? TranscriptionEngine.makeLivePreviewModule() : nil
            let preview: DictationTranscriber? = if let candidate,
                await AssetInventory.status(forModules: [candidate]) == .installed { candidate } else { nil }
            let main = TranscriptionEngine.makeModule(key.engine, liveResults: preview == nil && key.live)
            guard await AssetInventory.status(forModules: [main]) == .installed else { throw DictationError.modelNotInstalled }
            let analyzer = try await TranscriptionEngine.makeAnalyzer(for: main, vocabulary: vocabulary)
            let previewAnalyzer = preview.map { TranscriptionEngine.makeLivePreviewAnalyzer(for: $0) }
            let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [main])
            do {
                try await analyzer.prepareToAnalyze(in: format)
                try await previewAnalyzer?.prepareToAnalyze(in: format)
            } catch {
                await analyzer.cancelAndFinishNow()
                await previewAnalyzer?.cancelAndFinishNow()
                throw error
            }
            var opinion = key.engine == .voted ? TranscriptionEngine.makeSecondOpinionModule() : nil
            var opinionAnalyzer = opinion.map { TranscriptionEngine.makeWordAnalyzer(for: $0) }
            do {
                try await opinionAnalyzer?.prepareToAnalyze(in: format)
            } catch {
                await opinionAnalyzer?.cancelAndFinishNow()
                (opinion, opinionAnalyzer) = (nil, nil)
            }
            (self.opinion, self.opinionAnalyzer) = (opinion, opinionAnalyzer)
            opinionResults = opinion.map { TranscriptionEngine.results(of: $0) }
            (self.main, self.analyzer, self.preview, self.previewAnalyzer, self.format) = (main, analyzer, preview, previewAnalyzer, format)
            results = TranscriptionEngine.results(of: main, onFailure: onFailure)
            previewResults = preview.map { TranscriptionEngine.results(of: $0, onFailure: onFailure) }
        }

        fileprivate func discard() {
            Task { [analyzer, previewAnalyzer, opinionAnalyzer] in
                await analyzer.cancelAndFinishNow()
                await opinionAnalyzer?.cancelAndFinishNow()
                await previewAnalyzer?.cancelAndFinishNow()
            }
        }
    }

    /// Recognizers and microphone are both opened ahead, or neither: one without the other saves almost nothing.
    /// `defaults write io.github.garfield-oo7.Murmur opensMicrophoneAhead -bool YES`. Off until it has been
    /// tried on a real microphone; the sink node, which reads without the 100 ms tap, runs either way.
    static var isOn: Bool { MurmurPreferences.shared.bool(forKey: "opensMicrophoneAhead") }

    private var spare: Spare?
    private var sleepObserver: (any NSObjectProtocol)?

    init() {
        // The speech service may not survive sleep, and a pair made before it would fail at the next press.
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.release() }
        }
    }
    private var building: Key?
    isolated deinit {
        if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }
    }
    /// Incremented when the spare changes hands or is dropped, so a late failure or a finished
    /// build for something no longer wanted is ignored.
    private var generation: UInt64 = 0
    private static let log = Logger(subsystem: "io.github.garfield-oo7.Murmur", category: "recognizer")

    /// Makes a spare for `key` unless there already is one. Errors only cost the head start: the
    /// next dictation then builds its own and reports what's wrong.
    func prepare(_ key: Key, vocabulary: Vocabulary) async {
        guard key.engine == .speech || key.engine == .voted else { return release() }
        guard spare?.key != key, building != key else { return }
        release()
        building = key
        let gen = generation
        do {
            let made = try await Spare(key: key, vocabulary: vocabulary) { [weak self] in
                guard let self, self.generation == gen else { return }
                Self.log.notice("the spare recognizers stopped while waiting; dropping them")
                self.release()
            }
            guard gen == generation else { return made.discard() }
            spare = made
        } catch {
            Self.log.error("no spare recognizers: \(error, privacy: .public)")
        }
        if gen == generation { building = nil }
    }

    /// The waiting spare's audio format and module, for opening the microphone ahead.
    var waiting: (format: AVAudioFormat?, module: any SpeechModule)? { spare.map { ($0.format, $0.main) } }

    /// Hands over the spare if it was built for exactly `key`. The caller finishes or cancels it.
    func take(_ key: Key) -> Spare? {
        guard let spare, spare.key == key else { return nil }
        generation &+= 1
        self.spare = nil
        return spare
    }

    func release() {
        generation &+= 1
        building = nil
        spare?.discard()
        spare = nil
    }
}
