import CoreMedia
import Foundation
import MurmurCore
import os
import Speech

enum DictationError: LocalizedError {
    case noMicrophone
    case microphoneStuck
    case microphoneNotAllowed
    case modelNotInstalled
    case accessibilityNotAllowed

    var errorDescription: String? {
        switch self {
        case .noMicrophone: "No microphone found."
        case .microphoneStuck: "The microphone didn't start. Try again."
        case .microphoneNotAllowed: "Murmur isn't allowed to use the microphone."
        case .modelNotInstalled: "The speech model isn't downloaded yet."
        case .accessibilityNotAllowed: "Murmur needs Accessibility access to type into other apps. The text is in Murmur's menu."
        }
    }
}

/// Recognizer setup shared by every session.
enum TranscriptionEngine {
    /// SpeechTranscriber is the default: on the eval recordings (2026-12-12) it got 85.3% of
    /// words right before vocabulary fixes against 80.1% for DictationTranscriber, which also
    /// drops words at the edges. It ignores recognition hints, so vocabulary only fixes its
    /// output afterwards; DictationTranscriber takes the hints.
    enum Kind: String, CaseIterable, Identifiable {
        case speech, cohere, parakeet, dictation, voted, mixed
        var id: String { rawValue }
        var localModel: LocalModel? { LocalModel(rawValue: rawValue) }
        var title: String {
            switch self {
            case .speech: "Apple Speech"
            case .cohere: "Cohere Transcribe Nano"
            case .parakeet: "Parakeet Ultra"
            case .dictation: "Apple Dictation"
            case .voted: "Apple Speech · Three passes"
            case .mixed: "English + Hinglish"
            }
        }

        static let key = "recognitionEngine"
        static var current: Kind {
            MurmurPreferences.shared.string(forKey: key).flatMap(Kind.init) ?? .speech
        }
    }

    static let locale = Locale(identifier: "en-US")
    static let options = SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .processLifetime)
    private static let log = Logger(subsystem: "io.github.garfield-oo7.Murmur", category: "engine")

    static var usesFastResults: Bool {
        ProcessInfo.processInfo.environment["MURMUR_FAST_RESULTS"] == "1"
    }

    /// Whether a dictation runs the preview recognizer: to show words live, and as a voter in `.voted`
    /// even when nothing shows them.
    static func needsPreview(_ kind: Kind, live: Bool) -> Bool { !usesFastResults && (live || kind == .voted) }

    static func makeAnalyzer(for module: any SpeechModule, vocabulary: Vocabulary) async throws -> SpeechAnalyzer {
        let analyzer = SpeechAnalyzer(modules: [module], options: options)
        if module is DictationTranscriber {
            let context = AnalysisContext()
            context.contextualStrings[.general] = vocabulary.contextualStrings
            try await analyzer.setContext(context)
        }
        return analyzer
    }

    /// Separate analyzer for the live-caption preview module (no contextual strings, so
    /// `prepareToAnalyze` stays under ~10 ms and `SpeechTranscriber` runs untouched).
    static func makeLivePreviewAnalyzer(for module: DictationTranscriber) -> SpeechAnalyzer {
        SpeechAnalyzer(modules: [module], options: options)
    }

    /// Reports guesses as you speak (volatile results) as well as settled text. When live
    /// captions come from the preview module (or are disabled), `liveResults: false` skips
    /// unused volatile decoding on `SpeechTranscriber` without changing its final output.
    static func makeModule(_ kind: Kind = .current, liveResults: Bool = true) -> any SpeechModule {
        switch kind {
        case .dictation:
            return DictationTranscriber(locale: locale, contentHints: [], transcriptionOptions: [.punctuation],
                                        reportingOptions: liveResults ? [.volatileResults] : [], attributeOptions: [])
        case .speech, .cohere, .parakeet:
            let reporting: Set<SpeechTranscriber.ReportingOption> = usesFastResults
                ? [.volatileResults, .fastResults]
                : (liveResults ? [.volatileResults] : [])
            return SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                     reportingOptions: reporting, attributeOptions: [])
        case .voted:
            return wordModule(locale, reporting: [.fastResults])
        case .mixed:
            return wordModule(locale)
        }
    }

    /// `.voted`: the second opinion, the same model without fast results, hearing slower audio.
    static func makeSecondOpinionModule() -> SpeechTranscriber { wordModule(locale) }

    /// The second recognizer for `.mixed`: Apple's multilingual Indian model, which writes
    /// Hindi in Latin script ("mujhe kal ki meeting ke liye") and keeps English words English.
    static let hinglishLocale = Locale(identifier: "mul-IN")
    static func makeHinglishModule() -> SpeechTranscriber { wordModule(hinglishLocale) }

    /// Final results only, with per-word confidence and timing for `WordFusion`.
    private static func wordModule(_ locale: Locale, reporting: Set<SpeechTranscriber.ReportingOption> = []) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: reporting,
                          attributeOptions: [.transcriptionConfidence, .audioTimeRange])
    }

    /// Analyzer for the Hinglish model (no recognition hints: it ignores them).
    static func makeWordAnalyzer(for module: SpeechTranscriber) -> SpeechAnalyzer {
        SpeechAnalyzer(modules: [module], options: options)
    }

    /// Every word a `wordModule` settles on, in order. `onSettled` gets each settled result's
    /// words as it arrives, with the audio time it settles through.
    static func words(of module: SpeechTranscriber,
                      onSettled: (_ words: [RecognizedWord], _ through: Double) -> Void = { _, _ in }) async throws -> [RecognizedWord] {
        var words: [RecognizedWord] = []
        for try await result in module.results where result.isFinal {
            var settled: [RecognizedWord] = []
            for run in result.text.runs {
                let text = String(result.text[run.range].characters)
                guard !text.trimmingCharacters(in: .whitespaces).isEmpty, let range = run.audioTimeRange else { continue }
                settled.append(RecognizedWord(text: text, confidence: run.transcriptionConfidence ?? 0,
                                              start: range.start.seconds, end: range.end.seconds))
            }
            words += settled
            // An invalid or indefinite time sorts above every number; skip it.
            let through = [result.range.end, result.resultsFinalizationTime].filter(\.isNumeric).map(\.seconds).max()
            onSettled(settled, through ?? 0)
        }
        return words
    }

    /// Streaming caption module run in parallel with `SpeechTranscriber`: `DictationTranscriber`
    /// emits words every ~240 ms (and settles sentences during pauses), whereas `SpeechTranscriber`
    /// buffers ~4 s chunks (and `.fastResults` still waits ~2 s while hurting accuracy). Word
    /// times let the caption show only its words for audio the primary hasn't settled yet.
    static func makeLivePreviewModule() -> DictationTranscriber {
        DictationTranscriber(locale: locale, contentHints: [], transcriptionOptions: [.punctuation],
                             reportingOptions: [.volatileResults, .frequentFinalization],
                             attributeOptions: [.audioTimeRange, .transcriptionConfidence])
    }

    /// Every result of either transcriber. A result counts as settled when the
    /// recognizer says so, or when it ends before the point up to which results are
    /// final (on a reused analyzer, `finalize(through:)` results can arrive with
    /// `isFinal == false`).
    /// `onFailure` hears about an error at once, even before anyone reads the stream.
    static func results(of module: any SpeechModule, onFailure: (() -> Void)? = nil) -> AsyncThrowingStream<LiveTranscript.Segment, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                func segment(_ range: CMTimeRange, _ text: AttributedString, _ isFinal: Bool,
                             _ finalizedThrough: CMTime) -> LiveTranscript.Segment {
                    // Punctuation and spaces stay with the word before them; any before the
                    // first timed word go with that word.
                    var words: [RecognizedWord] = []
                    var lead = ""
                    for run in text.runs {
                        let part = String(text[run.range].characters)
                        if let time = run.audioTimeRange, time.start.isNumeric, time.end.isNumeric,
                           part.contains(where: { $0.isLetter || $0.isNumber }) {
                            words.append(RecognizedWord(text: lead + part, confidence: run.transcriptionConfidence ?? 0, start: time.start.seconds, end: time.end.seconds))
                            lead = ""
                        } else if words.isEmpty {
                            lead += part
                        } else {
                            words[words.count - 1].text += part
                        }
                    }
                    let settled = range.end.isNumeric && finalizedThrough.isNumeric && range.end <= finalizedThrough
                    return LiveTranscript.Segment(range: range, text: String(text.characters),
                                                  isFinal: isFinal || settled, words: words)
                }
                do {
                    if let module = module as? DictationTranscriber {
                        for try await r in module.results {
                            continuation.yield(segment(r.range, r.text, r.isFinal, r.resultsFinalizationTime))
                        }
                    } else if let module = module as? SpeechTranscriber {
                        for try await r in module.results {
                            continuation.yield(segment(r.range, r.text, r.isFinal, r.resultsFinalizationTime))
                        }
                    }
                    continuation.finish()
                } catch {
                    onFailure?()
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

nonisolated func ms(_ d: Duration) -> String {
    let c = d.components
    return String(format: "%.0f ms", Double(c.seconds) * 1000 + Double(c.attoseconds) / 1e15)
}
