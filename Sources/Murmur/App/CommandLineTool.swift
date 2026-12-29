import AVFoundation
import Foundation
import MurmurCore
import ServiceManagement
import Speech
import Synchronization

/// Developer and maintenance commands, run instead of the app:
///
///     Murmur.app/Contents/MacOS/Murmur --transcribe recording.wav
///     echo "board request" | Murmur.app/Contents/MacOS/Murmur --canonicalize
///     Murmur.app/Contents/MacOS/Murmur --unregister-login-item   (used by uninstall.sh)
enum CommandLineTool {
    /// Runs a command if one was given; returns false to start the app normally.
    static func runIfRequested() -> Bool {
        let args = Array(CommandLine.arguments.dropFirst())
        switch args.first {
        case "--transcribe":
            let options = parse(args.dropFirst())
            guard !options.files.isEmpty else { usageError("--transcribe needs at least one audio file") }
            run { try await transcribe(options) }
        case "--canonicalize":
            let options = parse(args.dropFirst())
            guard options.files.isEmpty, !options.json, !options.translate, options.engine == nil,
                  !options.warm, !options.realtime, !options.onRelease, !options.captions, options.wordModel == nil else {
                usageError("--canonicalize only accepts --user-vocabulary")
            }
            canonicalize(Vocabulary.load(userFile: options.userVocabulary))
        case "--status":
            printStatus()
        case "--unregister-login-item":
            run { try await SMAppService.mainApp.unregister() }
        case "--help", "-h":
            print("""
                usage: Murmur [--transcribe [--engine dictation|transcription|voted|hinglish|cohere|parakeet] [--word-model TEXT] [--translate]
                                            [--realtime [--captions | --on-release] [--warm]]
                                            [--user-vocabulary FILE] [--json] AUDIO... |
                               --canonicalize [--user-vocabulary FILE] | --status | --unregister-login-item]
                  --transcribe AUDIO...      print what Murmur would type for each audio file (the raw
                                             recognition goes to stderr as "heard: …")
                    --engine MODE            use dictation, transcription, voted, hinglish, cohere or parakeet
                                             (cohere and parakeet need the bundled helper and local models)
                    --word-model TEXT        use a local text file to break close votes with --engine voted
                                             (voted always processes audio at speaking speed)
                    --translate              use hinglish and translate Hindi with installed language packs
                    --realtime               feed each file at speaking speed, like the mic. With dictation, report
                                             how long words take to appear (JSON: firstWordMs, medianLagMs); otherwise
                                             run a real dictation and report the live caption shown at release and
                                             the last one (JSON: captionAtRelease, lastCaption, releaseMs, and
                                             englishTailSec and hinglishTailSec, the audio each recognizer had
                                             not settled at release, or -1)
                      --captions             also every live caption, in order (JSON: captions)
                      --on-release           run without live typing or captions, like the default UI
                      --warm                 have recognizers ready before each file, like the app between
                                             dictations (JSON: startMs is the wait before the first audio)
                    --json                   instead, print one JSON object per file:
                                             {"file", "heard", "text", "engine"} plus translationMs if translated
                                             (not with --realtime)
                  --canonicalize             apply the vocabulary to each line of stdin, one line out per line in
                  --user-vocabulary FILE     use FILE instead of your vocabulary file (the bundled list still applies)
                  --status                   ask the running app for its status (mic, state) as JSON
                  --unregister-login-item    remove Murmur from login items
                Without arguments, starts the menu bar app.
                """)
            return true
        default:
            return false
        }
        return true
    }

    private struct Options {
        var userVocabulary = Vocabulary.userFileURL
        var engine: TranscriptionEngine.Kind?
        var translate = false
        var json = false
        var realtime = false
        var onRelease = false
        /// `.voted`: how the user writes. Without one, only the recognizers vote.
        var wordModel: WordModel?
        var captions = false
        var warm = false
        var files: [String] = []
    }

    private static func parse(_ args: ArraySlice<String>) -> Options {
        var options = Options()
        var rest = args[...]
        while let arg = rest.popFirst() {
            switch arg {
            case "--engine":
                switch rest.popFirst() {
                case "dictation": options.engine = .dictation
                case "transcription": options.engine = .speech
                case "hinglish": options.engine = .mixed
                case "voted": options.engine = .voted
                case "cohere": options.engine = .cohere
                case "parakeet": options.engine = .parakeet
                default: usageError("--engine needs dictation, transcription, voted, hinglish, cohere or parakeet")
                }
            case "--translate":
                options.translate = true
            case "--json":
                options.json = true
            case "--word-model":
                guard let path = rest.popFirst(), let text = try? String(contentsOfFile: path, encoding: .utf8) else {
                    usageError("--word-model needs a text file")
                }
                options.wordModel = WordModel(texts: [text])
            case "--realtime":
                options.realtime = true
            case "--on-release":
                options.onRelease = true
            case "--captions":
                options.captions = true
            case "--warm":
                options.warm = true
            case "--user-vocabulary":
                guard let path = rest.popFirst() else { usageError("--user-vocabulary needs a file") }
                options.userVocabulary = URL(filePath: path)
            case let flag where flag.hasPrefix("--"):
                usageError("unknown option \(flag)")
            default:
                options.files.append(arg)
            }
        }
        return options
    }

    private static func usageError(_ message: String) -> Never {
        FileHandle.standardError.write(Data("error: \(message) (see --help)\n".utf8))
        exit(2)
    }

    /// Exactly one output line per input line, in order.
    private static func canonicalize(_ vocabulary: Vocabulary) {
        while let line = readLine() {
            print(vocabulary.canonicalize(line))
        }
    }

    /// Runs `body` on the main actor and exits when it finishes. Never returns.
    private static func run(_ body: @escaping () async throws -> Void) {
        Task {
            do {
                try await body()
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
                exit(1)
            }
        }
        dispatchMain()
    }

    /// Asks the running app the way another app would, and prints its answer.
    private static func printStatus() {
        let reply = Mutex<[String: String]?>(nil)
        let center = DistributedNotificationCenter.default()
        let token = center.addObserver(forName: StatusBroadcaster.statusName, object: nil, queue: nil) {
            if let status = $0.userInfo as? [String: String] {
                reply.withLock { $0 = status }
            }
        }
        center.postNotificationName(StatusBroadcaster.requestName, object: nil, userInfo: nil, deliverImmediately: true)
        let deadline = Date.now.addingTimeInterval(2)
        while reply.withLock({ $0 == nil }), Date.now < deadline {
            RunLoop.current.run(until: .now.addingTimeInterval(0.05))
        }
        center.removeObserver(token)
        guard let status = reply.withLock({ $0 }),
              let data = try? JSONSerialization.data(withJSONObject: status, options: [.prettyPrinted, .sortedKeys]) else {
            FileHandle.standardError.write(Data("Murmur isn't running.\n".utf8))
            exit(1)
        }
        print(String(decoding: data, as: UTF8.self))
    }

    /// Same recognizer, vocabulary and formatting as a dictation. Prints the raw
    /// recognition to stderr and the final text to stdout, or both as JSON lines.
    /// Each file gets a fresh analyzer, so its timestamps start at zero.
    private static func transcribe(_ options: Options) async throws {
        let vocabulary = Vocabulary.load(userFile: options.userVocabulary)
        let kind = options.engine ?? (options.translate ? .mixed : TranscriptionEngine.Kind.current)
        if options.translate && kind != .mixed { usageError("--translate requires --engine hinglish") }
        if options.wordModel != nil && kind != .voted { usageError("--word-model requires --engine voted") }
        let live = options.realtime || kind == .voted
        if options.onRelease && (!live || options.captions || kind == .dictation) {
            usageError("--on-release needs --realtime without --captions or --engine dictation")
        }
        if let model = kind.localModel, !(await LocalSpeech.shared.isReady(model)) {
            usageError("The \(kind.title) helper or model is unavailable. Check the installation and MURMUR_MODELS_DIR.")
        }
        if live { await reserveInstalledModels(kind) }
        let spares = SpareRecognizers()
        for file in options.files {
            if kind != .dictation, live {
                if options.warm {
                    await spares.prepare(.init(vocabulary: vocabulary, live: !options.onRelease, engine: kind), vocabulary: vocabulary)
                }
                try await transcribeLive(file, kind: kind, vocabulary: vocabulary, spares: spares, options: options)
                continue
            }
            if let model = kind.localModel {
                let pcm = try await LocalAudio.file(URL(filePath: file))
                guard let raw = await LocalSpeech.shared.recognize(pcm, model: model, deadline: .now + .seconds(5)) else {
                    throw CocoaError(.fileReadUnknown)
                }
                try printResult(file: file, raw: raw, text: vocabulary.canonicalize(raw), kind: kind, options: options, clock: nil)
                continue
            }
            if kind == .mixed {
                async let english = fileWords(file, TranscriptionEngine.makeModule(.mixed) as! SpeechTranscriber)
                async let hinglish = fileWords(file, TranscriptionEngine.makeHinglishModule())
                let raw = WordFusion.fuse(try await english, try await hinglish)
                let start = ContinuousClock.now
                let translation = options.translate ? await HindiTranslation.translate(raw) : nil
                let elapsed = ContinuousClock.now - start
                try printResult(file: file, raw: raw.text, text: vocabulary.canonicalize(translation ?? raw.text),
                                kind: kind, options: options, clock: nil, translationTime: translation == nil ? nil : elapsed)
                continue
            }
            let module = TranscriptionEngine.makeModule(kind, liveResults: kind == .dictation)
            let analyzer = try await TranscriptionEngine.makeAnalyzer(for: module, vocabulary: vocabulary)
            let clock = LatencyClock()
            let collector = Task {
                var transcript = LiveTranscript()
                for try await segment in TranscriptionEngine.results(of: module) {
                    clock.saw(segment)
                    transcript.add(segment)
                }
                return transcript.text
            }
            if options.realtime {
                try await analyzer.prepareToAnalyze(in: await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]))
                let provider = try await AssetInputSequenceProvider.provider(from: AVURLAsset(url: URL(filePath: file)),
                                                                             compatibleWith: [module])
                let pipe = InputPipe()
                let box = Unchecked(value: provider)
                let feed = Task.detached(priority: .userInitiated) {
                    clock.start()
                    var fed = 0.0
                    do {
                        for try await input in box.value.analyzerInputs {
                            fed += input.bufferDuration.seconds
                            try await Task.sleep(until: clock.t0! + .seconds(fed), clock: .continuous)
                            pipe.yield(input)
                        }
                    } catch {}
                    pipe.finish()
                }
                try await analyzer.start(inputSequence: pipe.stream)
                await feed.value
                try await analyzer.finalizeAndFinishThroughEndOfInput()
            } else {
                try await analyzer.start(inputAudioFile: AVAudioFile(forReading: URL(filePath: file)), finishAfterFile: true)
            }
            let raw = try await collector.value
            try printResult(file: file, raw: raw, text: vocabulary.canonicalize(raw), kind: kind, options: options,
                            clock: options.realtime ? clock : nil)
        }
    }

    /// macOS counts a model as installed per app, so a fresh build can't run a dictation session
    /// until it reserves the languages. Only ones already on this Mac: this never downloads.
    private static func reserveInstalledModels(_ kind: TranscriptionEngine.Kind) async {
        let onDisk = await SpeechTranscriber.installedLocales + DictationTranscriber.installedLocales
        for locale in [TranscriptionEngine.locale] + (kind == .mixed ? [TranscriptionEngine.hinglishLocale] : [])
        where onDisk.contains(where: { $0.identifier(.bcp47) == locale.identifier(.bcp47) }) {
            _ = try? await AssetInventory.reserve(locale: locale)
        }
    }

    /// A whole dictation session fed from the file at speaking speed, released when the audio ends.
    private static func transcribeLive(_ file: String, kind: TranscriptionEngine.Kind, vocabulary: Vocabulary,
                                       spares: SpareRecognizers, options: Options) async throws {
        var captions: [(String, String)] = []
        let session = DictationSession(pressedAt: .now, engine: kind, vocabulary: vocabulary,
                                       translatesHindi: options.translate, spares: spares, wordModel: options.wordModel,
                                       testAudio: URL(filePath: file))
        if !options.onRelease { session.onLiveText = { captions.append(($0, $1)) } }
        let pressed = ContinuousClock.now
        try await session.start()
        let startTime = ContinuousClock.now - pressed
        await session.testAudioEnded()
        let atRelease = captions.last ?? ("", "")
        let text = try await session.finish()
        try printResult(file: file, raw: session.heard, text: text, kind: kind, options: options, clock: nil,
                        captions: options.onRelease ? nil : (atRelease, captions), timings: session.timings, startTime: startTime)
    }

    private static func fileWords(_ file: String, _ module: SpeechTranscriber) async throws -> [RecognizedWord] {
        let analyzer = TranscriptionEngine.makeWordAnalyzer(for: module)
        async let words = TranscriptionEngine.words(of: module)
        try await analyzer.start(inputAudioFile: AVAudioFile(forReading: URL(filePath: file)), finishAfterFile: true)
        return try await words
    }

    private static func printResult(file: String, raw: String, text: String, kind: TranscriptionEngine.Kind,
                                    options: Options, clock: LatencyClock?, translationTime: Duration? = nil,
                                    captions: (atRelease: (String, String), all: [(String, String)])? = nil,
                                    timings: DictationSession.Timings? = nil, startTime: Duration? = nil) throws {
        if options.json {
            var object: [String: Any] = ["file": file, "heard": raw, "text": text, "engine": kind.rawValue]
            if let translationTime { object["translationMs"] = translationTime / .milliseconds(1) }
            if let captions {
                object["captionAtRelease"] = [captions.atRelease.0, captions.atRelease.1]
                let last = captions.all.last ?? ("", "")
                object["lastCaption"] = [last.0, last.1]
                if options.captions { object["captions"] = captions.all.map { [$0.0, $0.1] } }
            }
            if let timings {
                object["localModelUsed"] = timings.localModelUsed
                object["voteMs"] = timings.vote.map { Int($0 / .milliseconds(1)) }
                object["opinionsMissing"] = timings.opinionsMissing
                if let startTime { object["startMs"] = startTime / .milliseconds(1) }
                object["prepareMs"] = timings.prepare / .milliseconds(1)
                object["releaseMs"] = Int(timings.releaseToText / .milliseconds(1))
                object["englishTailSec"] = timings.englishTail.map { ($0 * 100).rounded() / 100 } ?? -1
                object["hinglishTailSec"] = timings.hinglishTail.map { ($0 * 100).rounded() / 100 } ?? -1
            }
            if let clock {
                object["firstWordMs"] = clock.firstWordMs ?? -1
                object["medianLagMs"] = clock.medianLagMs ?? -1
            }
            let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
            print(String(decoding: data, as: UTF8.self))
        } else {
            FileHandle.standardError.write(Data("heard: \(raw)\n".utf8))
            print(text)
        }
    }
}

/// For `--realtime`: how far behind the audio the recognizer's text is. Lag of a result is
/// the wall time it arrived minus the moment the audio it covers ended. First word is the
/// wall time of the first non-empty result minus the moment that speech began.
nonisolated final class LatencyClock: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var t0: ContinuousClock.Instant?
    private var first: Double?
    private var lags: [Double] = []

    func start() { lock.withLock { t0 = .now } }

    func saw(_ segment: LiveTranscript.Segment) {
        lock.withLock {
            guard let t0, !segment.text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            let elapsed = (ContinuousClock.now - t0) / .milliseconds(1)
            if first == nil { first = elapsed - segment.range.start.seconds * 1000 }
            if !segment.isFinal { lags.append(elapsed - segment.range.end.seconds * 1000) }
        }
    }

    var firstWordMs: Int? { lock.withLock { first.map { Int($0) } } }
    var medianLagMs: Int? {
        lock.withLock { lags.isEmpty ? nil : Int(lags.sorted()[lags.count / 2]) }
    }
}
