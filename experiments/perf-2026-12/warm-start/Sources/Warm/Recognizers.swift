import AVFoundation
import CoreMedia
import CryptoKit
import Foundation
import Speech

let locale = Locale(identifier: "en-US")
let speechFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
let options = SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .processLifetime)

/// The two analyzers one Murmur dictation uses, built with the same options as the app
/// (TranscriptionEngine.makeModule(.speech, liveResults: false) and makeLivePreviewModule()).
struct Pair {
    let main: SpeechTranscriber
    let mainAnalyzer: SpeechAnalyzer
    let preview: DictationTranscriber
    let previewAnalyzer: SpeechAnalyzer
    var statusMs = 0.0, createMs = 0.0, formatMs = 0.0, prepareMs = 0.0

    static func build(prepare: Bool = true) async throws -> Pair {
        var t = ContinuousClock.now
        let main = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [])
        let preview = DictationTranscriber(locale: locale, contentHints: [], transcriptionOptions: [.punctuation],
                                           reportingOptions: [.volatileResults, .frequentFinalization],
                                           attributeOptions: [.audioTimeRange])
        // Never download: stop unless both models are on this Mac.
        guard await AssetInventory.status(forModules: [main]) == .installed,
              await AssetInventory.status(forModules: [preview]) == .installed else { fail("a model isn't installed") }
        let statusMs = ms(t)
        t = .now
        var pair = Pair(main: main, mainAnalyzer: SpeechAnalyzer(modules: [main], options: options),
                        preview: preview, previewAnalyzer: SpeechAnalyzer(modules: [preview], options: options))
        pair.statusMs = statusMs
        pair.createMs = ms(t)
        t = .now
        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [main])
        pair.formatMs = ms(t)
        if prepare {
            t = .now
            let (a, b) = (pair.mainAnalyzer, pair.previewAnalyzer)
            async let first: Void = a.prepareToAnalyze(in: format)
            async let second: Void = b.prepareToAnalyze(in: format)
            _ = try await (first, second)
            pair.prepareMs = ms(t)
        }
        return pair
    }

    func cancel() async {
        await mainAnalyzer.cancelAndFinishNow()
        await previewAnalyzer.cancelAndFinishNow()
    }
}

/// Reserving belongs to this tool alone and is only done for a language already on this Mac:
/// for any other it would be the first step of a download, so that stops the run.
func reserveInstalledLocale() async throws {
    let id = "en_US"
    let speech = await SpeechTranscriber.installedLocales.map(\.identifier)
    let dictation = await DictationTranscriber.installedLocales.map(\.identifier)
    guard speech.contains(id), dictation.contains(id) else { fail("the en-US models aren't on this Mac") }
    if await !AssetInventory.reservedLocales.map(\.identifier).contains(id) { try await AssetInventory.reserve(locale: locale) }
}

struct Clip {
    let name: String
    let samples: [Int16]
    /// Seconds before the first 20 ms that is louder than a tenth of the loudest 20 ms.
    let onset: Double

    init(_ path: String, seconds: Double) throws {
        name = URL(filePath: path).deletingPathExtension().lastPathComponent
        let file = try AVAudioFile(forReading: URL(filePath: path), commonFormat: .pcmFormatInt16, interleaved: true)
        guard file.processingFormat.sampleRate == 16000, file.processingFormat.channelCount == 1 else { fail("clip isn't 16 kHz mono") }
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        let all = Array(UnsafeBufferPointer(start: buffer.int16ChannelData![0], count: Int(buffer.frameLength)))
        let kept = Array(all.prefix(Int(seconds * 16000)))
        samples = kept
        let rms = stride(from: 0, to: kept.count - 320, by: 320).map { i in
            (kept[i..<i + 320].reduce(0.0) { $0 + Double($1) * Double($1) } / 320).squareRoot()
        }
        let loud = (rms.max() ?? 0) / 10
        onset = Double(rms.firstIndex { $0 > loud } ?? 0) * 0.02
    }

    func input(_ range: Range<Int>, offset: CMTime = .zero) -> AnalyzerInput {
        let buffer = AVAudioPCMBuffer(pcmFormat: speechFormat, frameCapacity: AVAudioFrameCount(range.count))!
        buffer.frameLength = AVAudioFrameCount(range.count)
        samples[range].withUnsafeBufferPointer { buffer.int16ChannelData![0].update(from: $0.baseAddress!, count: range.count) }
        return AnalyzerInput(buffer: buffer, bufferStartTime: offset + CMTime(value: CMTimeValue(range.lowerBound), timescale: 16000))
    }
}

/// Feeds one clip at speaking speed and times what comes back. Reports no recognized text, only
/// a hash of it, so runs can be compared.
func dictate(_ pair: Pair, clip: Clip, chunk: Double, alreadyStarted: [AsyncStream<AnalyzerInput>.Continuation]? = nil) async throws -> [String: Any] {
    let words = Bag<(ContinuousClock.Instant, String)>()
    let settled = Bag<String>()
    let (main, preview) = (pair.main, pair.preview)
    let mainTask = Task { for try await r in main.results where r.isFinal { settled.add(String(r.text.characters)) } }
    let previewTask = Task {
        for try await r in preview.results {
            let text = String(r.text.characters)
            if text.contains(where: \.isLetter) { words.add((.now, text)) }
        }
    }
    let t = ContinuousClock.now
    let feeds: [AsyncStream<AnalyzerInput>.Continuation]
    if let alreadyStarted {
        feeds = alreadyStarted
    } else {
        feeds = try await startPair(pair)
    }
    let startMs = ms(t)
    // The audio "happens" from here; each chunk is handed over when its last sample has happened.
    let audio0 = ContinuousClock.now
    let step = max(1, Int(chunk * 16000))
    var frame = 0
    while frame < clip.samples.count {
        let end = min(frame + step, clip.samples.count)
        try await Task.sleep(until: audio0 + .seconds(Double(end) / 16000), tolerance: .zero, clock: .continuous)
        for feed in feeds { feed.yield(clip.input(frame..<end)) }
        frame = end
    }
    for feed in feeds { feed.finish() }
    let released = ContinuousClock.now
    try await pair.mainAnalyzer.finalizeAndFinishThroughEndOfInput()
    try await mainTask.value
    let finalizeMs = ms(released)
    let first = words.all.first
    previewTask.cancel()
    await pair.previewAnalyzer.cancelAndFinishNow()
    let text = settled.all.joined()
    let digest = SHA256.hash(data: Data(text.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
    return ["clip": clip.name, "startMs": startMs, "chunkMs": chunk * 1000, "finalizeMs": finalizeMs, "textHash": digest, "textChars": text.count,
            "speechOnsetMs": r2(clip.onset * 1000), "previewResults": words.all.count,
            "firstWordFromAudioStartMs": first.map { ms(audio0, $0.0) } as Any,
            "firstWordFromFirstAudioFedMs": first.map { r2(ms(audio0, $0.0) - chunk * 1000) } as Any]
}

func startPair(_ pair: Pair) async throws -> [AsyncStream<AnalyzerInput>.Continuation] {
    let (a, b) = (AsyncStream.makeStream(of: AnalyzerInput.self), AsyncStream.makeStream(of: AnalyzerInput.self))
    try await pair.mainAnalyzer.start(inputSequence: a.stream)
    try await pair.previewAnalyzer.start(inputSequence: b.stream)
    return [a.continuation, b.continuation]
}

/// `path`: warm = build the pair at the press, as Murmur does today (the first repetition of a
/// process is therefore a cold start); prebuilt = built and prepared before the press, then left
/// idle; started = also started on an empty stream before the press.
func recognizers(path: String, clip: Clip, reps: Int, idle: Double, chunk: Double, spare: Bool) async throws {
    try await reserveInstalledLocale()
    for rep in 0..<reps {
        var ready: Pair?
        var feeds: [AsyncStream<AnalyzerInput>.Continuation]?
        if path != "warm" {
            ready = try await Pair.build()
            if path == "started" { feeds = try await startPair(ready!) }
            try await Task.sleep(for: .seconds(idle))
        }
        let press = ContinuousClock.now
        let pair: Pair
        if let ready { pair = ready } else { pair = try await Pair.build() }
        let readyMs = ms(press)
        // A second prepared pair held during the dictation: does the system allow four analyzers?
        var row: [String: Any] = [:]
        var extra: Pair?
        if spare {
            do { extra = try await Pair.build(); row["spare"] = "ok" } catch { row["spare"] = "\(error)" }
        }
        do {
            row.merge(try await dictate(pair, clip: clip, chunk: chunk, alreadyStarted: feeds)) { $1 }
        } catch { row["error"] = "\(error)" }
        await extra?.cancel()
        row.merge(["mode": "recognizers", "path": path == "warm" && rep == 0 ? "cold" : path, "rep": rep, "idleS": idle,
                   "statusMs": pair.statusMs, "createMs": pair.createMs, "formatMs": pair.formatMs, "prepareMs": pair.prepareMs,
                   "pressToReadyMs": readyMs]) { $1 }
        emit(row)
    }
}

/// Memory of this process and its own speech services in each state.
func memory(clip: Clip) async throws {
    try await reserveInstalledLocale()
    func snapshot(_ state: String) {
        let own = footprint(getpid())
        var row: [String: Any] = ["mode": "memory", "state": state, "selfMB": own?.mb as Any, "selfNeuralMB": own?.neuralMB as Any,
                                  "selfCpuMs": own?.cpuMs as Any, "selfWakeups": own?.wakeups as Any]
        var total = 0.0
        let services = ownServices().map { s -> [String: Any] in
            let f = footprint(s.pid)
            total += f?.mb ?? 0
            return ["name": s.name, "pid": Int(s.pid), "MB": f?.mb as Any, "neuralMB": f?.neuralMB as Any,
                    "cpuMs": f?.cpuMs as Any, "wakeups": f?.wakeups as Any]
        }
        row["services"] = services
        row["servicesMB"] = r2(total)
        emit(row)
    }
    snapshot("launched")
    var pair = try await Pair.build(prepare: false)
    snapshot("created")
    await pair.cancel()
    pair = try await Pair.build()
    try await Task.sleep(for: .seconds(1))
    snapshot("prepared, never used")
    let running = Task { [pair] in try await dictate(pair, clip: clip, chunk: 0.1) }
    try await Task.sleep(for: .seconds(max(0.5, Double(clip.samples.count) / 16000 - 0.5)))
    snapshot("running")
    _ = try await running.value
    try await Task.sleep(for: .seconds(2))
    snapshot("finished, models retained (today's idle)")
    pair = try await Pair.build()
    try await Task.sleep(for: .seconds(2))
    snapshot("next pair prepared (proposed idle)")
    try await Task.sleep(for: .seconds(15))
    snapshot("next pair prepared, 15 s later")
    await pair.cancel()
    for _ in 0..<5 { _ = try await dictate(try await Pair.build(), clip: clip, chunk: 0.1) }
    try await Task.sleep(for: .seconds(2))
    snapshot("after 5 more dictations")
    await SpeechModels.endRetention()
    try await Task.sleep(for: .seconds(3))
    snapshot("after SpeechModels.endRetention()")
}

/// What a prepared pair does if its speech service dies while it waits: kills only this process's
/// own service, then dictates with the old pair and with a new one.
func serviceDeath(clip: Clip) async throws {
    try await reserveInstalledLocale()
    let pair = try await Pair.build()
    let results = pair.main.results
    let watcher = Task { () -> String in
        do { for try await _ in results {}; return "ended" } catch { return "threw \(type(of: error))" }
    }
    let ended = Bag<String>()
    Task { ended.add(await watcher.value) }
    try await Task.sleep(for: .seconds(1))
    let mine = ownServices().filter { $0.name.contains("localspeechrecognition") }
    guard !mine.isEmpty else { fail("own speech service not found") }
    for service in mine { kill(service.pid, SIGKILL) }
    try await Task.sleep(for: .seconds(2))
    let noticed = ended.all.first ?? "nothing"
    watcher.cancel()
    var row: [String: Any] = ["mode": "service-death", "killed": mine.count, "resultsStreamWhileIdle": noticed]
    let old = Task { () -> [String: Any] in
        do { return try await dictate(pair, clip: clip, chunk: 0.1) } catch { return ["error": "\(error)"] }
    }
    let limit = Task { try await Task.sleep(for: .seconds(15)); old.cancel() }
    row["oldPair"] = await old.value
    limit.cancel()
    do { row["newPair"] = try await dictate(try await Pair.build(), clip: clip, chunk: 0.1) } catch { row["newPair"] = "\(error)" }
    emit(row)
}
