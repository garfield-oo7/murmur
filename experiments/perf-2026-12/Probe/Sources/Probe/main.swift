import AVFoundation
import CoreMedia
import Foundation
import Speech

// Runs Apple's on-device recognizers over audio files and prints everything they report, one JSON
// line per file and recognizer. Reads files only: it never opens a microphone and never downloads.
//
//   Probe info
//   Probe run --rec st:en-US[:alt][:vol][:fast] --rec dt:en-US[:alt][:hints][:freq][:short][:far][:atyp]
//             [--mode file|stream] [--speed 1] [--chunk 0.1] [--tail SECONDS] [--hints FILE]
//             [--nudge SECONDS] [--retention process|linger|use] AUDIO...

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(2)
}

struct Options {
    var recognizers: [String] = []
    var mode = "file"
    var speed = 1.0
    var chunk = 0.1
    /// Seconds of silence appended (positive) or audio cut (negative) at the end.
    var tail = 0.0
    var hints: [String] = []
    /// Stream mode: ask the analyzer to settle audio older than this many seconds.
    var nudge: Double?
    var together = true
    var files: [String] = []
}

func ms(_ from: ContinuousClock.Instant, _ to: ContinuousClock.Instant = .now) -> Double {
    (((to - from) / .milliseconds(1)) * 10).rounded() / 10
}

func r3(_ value: Double) -> Double { (value * 1000).rounded() / 1000 }

func runs(_ text: AttributedString) -> [[String: Any]] {
    text.runs.map { run in
        var out: [String: Any] = ["w": String(text[run.range].characters)]
        if let c = run.transcriptionConfidence { out["c"] = r3(c) }
        if let t = run.audioTimeRange, t.start.isNumeric, t.end.isNumeric {
            out["s"] = r3(t.start.seconds)
            out["e"] = r3(t.end.seconds)
        }
        return out
    }
}

/// The whole file as 16 kHz mono Int16, the format Murmur feeds the analyzer.
func samples(_ file: String, tail: Double) throws -> [Int16] {
    let audio = try AVAudioFile(forReading: URL(filePath: file), commonFormat: .pcmFormatInt16, interleaved: true)
    guard audio.processingFormat.sampleRate == 16000, audio.processingFormat.channelCount == 1 else {
        fail("\(file) isn't 16 kHz mono")
    }
    let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(audio.length))!
    try audio.read(into: buffer)
    var out = Array(UnsafeBufferPointer(start: buffer.int16ChannelData![0], count: Int(buffer.frameLength)))
    if tail > 0 { out += Array(repeating: 0, count: Int(tail * 16000)) }
    if tail < 0 { out.removeLast(min(out.count, Int(-tail * 16000))) }
    return out
}

let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!

func input(_ slice: ArraySlice<Int16>, at frame: Int) -> AnalyzerInput {
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(slice.count))!
    buffer.frameLength = AVAudioFrameCount(slice.count)
    slice.withUnsafeBufferPointer { buffer.int16ChannelData![0].update(from: $0.baseAddress!, count: slice.count) }
    return AnalyzerInput(buffer: buffer, bufferStartTime: CMTime(value: CMTimeValue(frame), timescale: 16000))
}

final class Log: @unchecked Sendable {
    private let lock = NSLock()
    private var rows: [[String: Any]] = []
    func add(_ row: [String: Any]) { lock.withLock { rows.append(row) } }
    var all: [[String: Any]] { lock.withLock { rows } }
}

final class Recognizer {
    let spec: String
    let module: any SpeechModule
    let analyzer: SpeechAnalyzer
    private let usesHints: Bool
    let log = Log()
    private var collector: Task<Void, any Error>?

    init(_ spec: String) async {
        self.spec = spec
        let parts = spec.split(separator: ":").map(String.init)
        let flags = Set(parts.dropFirst(2))
        let locale = Locale(identifier: parts[1])
        switch parts[0] {
        case "st":
            var reporting: Set<SpeechTranscriber.ReportingOption> = []
            if flags.contains("alt") { reporting.insert(.alternativeTranscriptions) }
            if flags.contains("vol") { reporting.insert(.volatileResults) }
            if flags.contains("fast") { reporting.insert(.fastResults) }
            module = SpeechTranscriber(locale: locale, transcriptionOptions: flags.contains("etiq") ? [.etiquetteReplacements] : [],
                                       reportingOptions: reporting,
                                       attributeOptions: flags.contains("plain") ? [] : [.transcriptionConfidence, .audioTimeRange])
        case "dt":
            var reporting: Set<DictationTranscriber.ReportingOption> = []
            if flags.contains("alt") { reporting.insert(.alternativeTranscriptions) }
            if flags.contains("vol") { reporting.insert(.volatileResults) }
            if flags.contains("freq") { reporting.insert(.frequentFinalization) }
            var hints: Set<DictationTranscriber.ContentHint> = []
            if flags.contains("short") { hints.insert(.shortForm) }
            if flags.contains("far") { hints.insert(.farField) }
            if flags.contains("atyp") { hints.insert(.atypicalSpeech) }
            module = DictationTranscriber(locale: locale, contentHints: hints, transcriptionOptions: [.punctuation],
                                          reportingOptions: reporting, attributeOptions: [.transcriptionConfidence, .audioTimeRange])
        default: fail("unknown recognizer \(spec)")
        }
        guard await AssetInventory.status(forModules: [module]) == .installed else { fail("\(spec) isn't installed") }
        usesHints = flags.contains("hints")
        analyzer = SpeechAnalyzer(modules: [module], options: .init(priority: .userInitiated, modelRetention: .processLifetime))
    }

    func prepare(hints: [String]) async throws {
        if usesHints, !hints.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings[.general] = hints
            try await analyzer.setContext(context)
        }
        try await analyzer.prepareToAnalyze(in: format)
    }

    func collect(from t0: ContinuousClock.Instant) {
        let (module, log) = (module, log)
        func row(_ range: CMTimeRange, _ through: CMTime, _ text: AttributedString, _ alternatives: [AttributedString], _ isFinal: Bool) {
            var out: [String: Any] = ["at": ms(t0), "final": isFinal, "s": r3(range.start.seconds), "e": r3(range.end.seconds),
                                      "text": String(text.characters), "runs": runs(text)]
            if through.isNumeric { out["through"] = r3(through.seconds) }
            if alternatives.count > 1 { out["alts"] = alternatives.map { runs($0) } }
            log.add(out)
        }
        collector = Task {
            if let m = module as? SpeechTranscriber {
                for try await r in m.results { row(r.range, r.resultsFinalizationTime, r.text, r.alternatives, r.isFinal) }
            } else if let m = module as? DictationTranscriber {
                for try await r in m.results { row(r.range, r.resultsFinalizationTime, r.text, r.alternatives, r.isFinal) }
            }
        }
    }

    func done() async throws { try await collector?.value }

    var settledThrough: Double { log.all.compactMap { $0["final"] as? Bool == true ? $0["e"] as? Double : nil }.max() ?? 0 }
}

func emit(_ file: String, _ recognizer: Recognizer, _ extra: [String: Any]) throws {
    let rows = recognizer.log.all
    let finals = rows.filter { $0["final"] as? Bool == true }
    var out: [String: Any] = ["id": URL(filePath: file).deletingPathExtension().lastPathComponent, "rec": recognizer.spec,
                              "heard": finals.map { $0["text"] as! String }.joined(), "results": rows]
    out.merge(extra) { $1 }
    let data = try JSONSerialization.data(withJSONObject: out, options: [.sortedKeys, .withoutEscapingSlashes])
    FileHandle.standardOutput.write(data + Data("\n".utf8))
}

/// Reservations belong to this tool, not to Murmur, and only cover languages already on the Mac:
/// reserving one that isn't would be the first step of a download, so that stops the run.
func reserve(_ specs: [String]) async throws {
    let wanted = Set(specs.map { $0.split(separator: ":")[1].replacingOccurrences(of: "-", with: "_") })
    let installed = await Set(SpeechTranscriber.installedLocales.map(\.identifier) + DictationTranscriber.installedLocales.map(\.identifier))
    guard wanted.isSubset(of: installed) else { fail("not on this Mac: \(wanted.subtracting(installed))") }
    for locale in await AssetInventory.reservedLocales where !wanted.contains(locale.identifier) {
        if await AssetInventory.reservedLocales.count + wanted.count <= AssetInventory.maximumReservedLocales { break }
        await AssetInventory.release(reservedLocale: locale)
    }
    for id in wanted { try await AssetInventory.reserve(locale: Locale(identifier: id)) }
}

func run(_ options: Options) async throws {
    try await reserve(options.recognizers)
    for file in options.files {
        let audio = try samples(file, tail: options.tail)
        let seconds = Double(audio.count) / 16000
        var recognizers: [Recognizer] = []
        for spec in options.recognizers { recognizers.append(await Recognizer(spec)) }
        for recognizer in recognizers { try await recognizer.prepare(hints: options.hints) }
        let step = Int(options.chunk * 16000)
        let t0 = ContinuousClock.now
        var feeds: [AsyncStream<AnalyzerInput>.Continuation] = []
        for recognizer in recognizers {
            recognizer.collect(from: t0)
            let (stream, feed) = AsyncStream.makeStream(of: AnalyzerInput.self)
            feeds.append(feed)
            try await recognizer.analyzer.start(inputSequence: stream)
        }
        var frame = 0
        while frame < audio.count {
            let end = min(frame + step, audio.count)
            if options.mode == "stream" {
                try await Task.sleep(until: t0 + .seconds(Double(end) / 16000 / options.speed), clock: .continuous)
            }
            for feed in feeds { feed.yield(input(audio[frame..<end], at: frame)) }
            if options.mode == "stream", let nudge = options.nudge {
                let now = Double(end) / 16000
                for recognizer in recognizers where now - recognizer.settledThrough > 2 * nudge {
                    let through = CMTime(seconds: now - nudge, preferredTimescale: 16000)
                    Task { try? await recognizer.analyzer.finalize(through: through) }
                }
            }
            frame = end
        }
        for feed in feeds { feed.finish() }
        let released = ContinuousClock.now
        try await withThrowingTaskGroup(of: Void.self) { group in
            for recognizer in recognizers {
                let tail = seconds - recognizer.settledThrough
                group.addTask {
                    try await recognizer.analyzer.finalizeAndFinishThroughEndOfInput()
                    try await recognizer.done()
                    try emit(file, recognizer, ["seconds": r3(seconds), "tailSeconds": r3(tail), "finishMs": ms(released), "totalMs": ms(t0)])
                }
            }
            try await group.waitForAll()
        }
    }
}

func info() async {
    print("speech installed:", await SpeechTranscriber.installedLocales.map(\.identifier).sorted())
    print("speech supported:", await SpeechTranscriber.supportedLocales.map(\.identifier).sorted())
    print("dictation installed:", await DictationTranscriber.installedLocales.map(\.identifier).sorted())
    print("dictation supported:", await DictationTranscriber.supportedLocales.map(\.identifier).sorted())
    print("reserved:", await AssetInventory.reservedLocales.map(\.identifier), "of", AssetInventory.maximumReservedLocales)
    for id in ["en-US", "en-IN", "en-GB", "en-SG", "en-AU", "mul-IN", "hi-IN"] {
        let l = Locale(identifier: id)
        let st = SpeechTranscriber(locale: l, preset: .transcription)
        let dt = DictationTranscriber(locale: l, preset: .longDictation)
        print(id, "speech:", await AssetInventory.status(forModules: [st]), "dictation:", await AssetInventory.status(forModules: [dt]),
              "formats:", await st.availableCompatibleAudioFormats.map(\.description))
    }
}

var args = Array(CommandLine.arguments.dropFirst())
switch args.first {
case "info": await info()
case "run":
    var options = Options()
    args.removeFirst()
    while !args.isEmpty {
        let arg = args.removeFirst()
        func value() -> String {
            if args.isEmpty { fail("\(arg) needs a value") }
            return args.removeFirst()
        }
        switch arg {
        case "--rec": options.recognizers.append(value())
        case "--mode": options.mode = value()
        case "--speed": options.speed = Double(value())!
        case "--chunk": options.chunk = Double(value())!
        case "--tail": options.tail = Double(value())!
        case "--nudge": options.nudge = Double(value())!
        case "--hints": options.hints = try String(contentsOfFile: value(), encoding: .utf8).split(separator: "\n").map(String.init)
        case let flag where flag.hasPrefix("--"): fail("unknown option \(flag)")
        default: options.files.append(arg)
        }
    }
    try await run(options)
default: fail("usage: Probe info | run …")
}
