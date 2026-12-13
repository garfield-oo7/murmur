import AVFoundation
import Foundation
import MurmurCore
import ServiceManagement
import Speech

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
            guard options.files.isEmpty, !options.json, !options.translate, options.engine == nil else {
                usageError("--canonicalize only accepts --user-vocabulary")
            }
            canonicalize(Vocabulary.load(userFile: options.userVocabulary))
        case "--status":
            printStatus()
        case "--unregister-login-item":
            run { try await SMAppService.mainApp.unregister() }
        case "--help", "-h":
            print("""
                usage: Murmur [--transcribe [--engine dictation|transcription|hinglish] [--translate] [--user-vocabulary FILE] [--json] AUDIO... |
                               --canonicalize [--user-vocabulary FILE] | --status | --unregister-login-item]
                  --transcribe AUDIO...      print what Murmur would type for each audio file (the raw
                                             recognition goes to stderr as "heard: …")
                    --engine MODE            use dictation, transcription or hinglish for this command only
                    --translate              use hinglish and translate Hindi with installed language packs
                  --realtime               feed each file at speaking speed, like the mic, and report how
                                           long words take to appear (JSON: firstWordMs, medianLagMs); with
                                           hinglish, run a real dictation and report the live caption shown at
                                           release and the last one (JSON: captionAtRelease, lastCaption)
                    --json                   instead, print one JSON object per file:
                                             {"file", "heard", "text", "engine"} plus translationMs if translated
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
                default: usageError("--engine needs dictation, transcription or hinglish")
                }
            case "--translate":
                options.translate = true
            case "--json":
                options.json = true
            case "--realtime":
                options.realtime = true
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
        var reply: [AnyHashable: Any]?
        let center = DistributedNotificationCenter.default()
        let token = center.addObserver(forName: StatusBroadcaster.statusName, object: nil, queue: nil) {
            reply = $0.userInfo
        }
        center.postNotificationName(StatusBroadcaster.requestName, object: nil, userInfo: nil, deliverImmediately: true)
        let deadline = Date.now.addingTimeInterval(2)
        while reply == nil, Date.now < deadline { RunLoop.current.run(until: .now.addingTimeInterval(0.05)) }
        center.removeObserver(token)
        guard let reply, let data = try? JSONSerialization.data(withJSONObject: reply, options: [.prettyPrinted, .sortedKeys]) else {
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
        for file in options.files {
            if kind == .mixed, options.realtime {
                guard !options.translate else { usageError("--realtime doesn't support --translate") }
                try await transcribeLive(file, kind: kind, options: options)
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
            let preview: DictationTranscriber?
            if options.realtime, kind == .speech, !TranscriptionEngine.usesFastResults {
                let candidate = TranscriptionEngine.makeLivePreviewModule()
                preview = await AssetInventory.status(forModules: [candidate]) == .installed ? candidate : nil
            } else {
                preview = nil
            }
            let module = TranscriptionEngine.makeModule(kind, liveResults: preview == nil && (options.realtime || kind == .dictation))
            let analyzer = try await TranscriptionEngine.makeAnalyzer(for: module, vocabulary: vocabulary)
            let clock = LatencyClock()
            let measurePrimary = preview == nil
            let collector = Task {
                var transcript = LiveTranscript()
                for try await segment in TranscriptionEngine.results(of: module) {
                    if measurePrimary { clock.saw(segment) }
                    transcript.add(segment)
                }
                return transcript.text
            }
            if options.realtime {
                let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module])
                let previewAnalyzer = preview.map { TranscriptionEngine.makeLivePreviewAnalyzer(for: $0) }
                try await analyzer.prepareToAnalyze(in: format)
                if let previewAnalyzer { try await previewAnalyzer.prepareToAnalyze(in: format) }

                let previewCollector = preview.map { previewModule in
                    Task {
                        do {
                            for try await segment in TranscriptionEngine.results(of: previewModule) {
                                clock.saw(segment)
                            }
                        } catch {}
                    }
                }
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
                if let previewAnalyzer {
                    try await previewAnalyzer.start(inputSequence: pipe.makeMirrorStream())
                }
                await feed.value
                previewCollector?.cancel()
                async let cancelPreview: Void = {
                    if let previewAnalyzer { await previewAnalyzer.cancelAndFinishNow() }
                }()
                try await analyzer.finalizeAndFinishThroughEndOfInput()
                await cancelPreview
            } else {
                try await analyzer.start(inputAudioFile: AVAudioFile(forReading: URL(filePath: file)), finishAfterFile: true)
            }
            let raw = try await collector.value
            try printResult(file: file, raw: raw, text: vocabulary.canonicalize(raw), kind: kind, options: options,
                            clock: options.realtime ? clock : nil)
        }
    }

    /// A whole dictation session fed from the file at speaking speed, released when the audio ends.
    private static func transcribeLive(_ file: String, kind: TranscriptionEngine.Kind, options: Options) async throws {
        var caption = ("", "")
        let session = DictationSession(pressedAt: .now, engine: kind, testAudio: URL(filePath: file))
        session.onLiveText = { caption = ($0, $1) }
        try await session.start()
        let audio = try AVAudioFile(forReading: URL(filePath: file))
        try await Task.sleep(for: .seconds(Double(audio.length) / audio.processingFormat.sampleRate + 0.2))
        let atRelease = caption
        let text = try await session.finish()
        try printResult(file: file, raw: session.heard, text: text, kind: kind, options: options, clock: nil,
                        captions: (atRelease, caption))
    }

    private static func fileWords(_ file: String, _ module: SpeechTranscriber) async throws -> [RecognizedWord] {
        let analyzer = TranscriptionEngine.makeWordAnalyzer(for: module)
        async let words = TranscriptionEngine.words(of: module)
        try await analyzer.start(inputAudioFile: AVAudioFile(forReading: URL(filePath: file)), finishAfterFile: true)
        return try await words
    }

    private static func printResult(file: String, raw: String, text: String, kind: TranscriptionEngine.Kind,
                                    options: Options, clock: LatencyClock?, translationTime: Duration? = nil,
                                    captions: (atRelease: (String, String), last: (String, String))? = nil) throws {
        if options.json {
            var object: [String: Any] = ["file": file, "heard": raw, "text": text, "engine": kind.rawValue]
            if let translationTime { object["translationMs"] = translationTime / .milliseconds(1) }
            if let captions {
                object["captionAtRelease"] = [captions.atRelease.0, captions.atRelease.1]
                object["lastCaption"] = [captions.last.0, captions.last.1]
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
