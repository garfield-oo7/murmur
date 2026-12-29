import Foundation
import MurmurCore
import Speech
import Testing
@testable import Murmur

@MainActor @Test func spareIsInvalidatedAndSurvivesServiceDeath() async throws {
    let locales = await SpeechTranscriber.installedLocales.map(\.identifier)
    #expect(locales.contains("en_US"))
    try await AssetInventory.reserve(locale: Locale(identifier: "en-US"))
    let dir = FileManager.default.temporaryDirectory
    let a = dir.appending(path: "va-\(UUID()).txt"), b = dir.appending(path: "vb-\(UUID()).txt")
    try "Quuxly\n".write(to: a, atomically: true, encoding: .utf8)
    try "Quuxly\nZorbang\n".write(to: b, atomically: true, encoding: .utf8)
    let va = Vocabulary.load(userFile: a), vb = Vocabulary.load(userFile: b)
    #expect(va.contextualStrings != vb.contextualStrings)
    let spares = SpareRecognizers()
    let ka = SpareRecognizers.Key(vocabulary: va, live: true, engine: .speech)
    let kb = SpareRecognizers.Key(vocabulary: vb, live: true, engine: .speech)
    await spares.prepare(ka, vocabulary: va)
    #expect(spares.take(kb) == nil)                                                   // vocabulary changed
    #expect(spares.take(.init(vocabulary: va, live: false, engine: .speech)) == nil)  // live typing changed
    #expect(spares.take(.init(vocabulary: va, live: true, engine: .mixed)) == nil)    // engine changed
    let first = try #require(spares.take(ka))
    #expect(spares.take(ka) == nil)                                                   // handed over once
    await first.analyzer.cancelAndFinishNow()
    await first.previewAnalyzer?.cancelAndFinishNow()
    await spares.prepare(ka, vocabulary: va)
    await spares.prepare(kb, vocabulary: vb)                                          // rebuilt for the new vocabulary
    #expect(spares.take(ka) == nil)
    #expect(spares.take(kb) != nil)
    await spares.prepare(kb, vocabulary: vb)
    await spares.prepare(.init(vocabulary: vb, live: true, engine: .mixed), vocabulary: vb)
    #expect(spares.take(kb) == nil)                                                   // engine change drops it

    // Its speech service dies while it waits.
    await spares.prepare(ka, vocabulary: va)
    let p = Process(); p.executableURL = URL(filePath: "/bin/launchctl"); p.arguments = ["print", "pid/\(getpid())"]
    let pipe = Pipe(); p.standardOutput = pipe; try p.run()
    let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    let pids = text.split(separator: "\n").compactMap { l -> pid_t? in
        let f = l.split(whereSeparator: \.isWhitespace)
        return f.count == 3 && f[2].contains("localspeechrecognition") ? pid_t(f[0]).flatMap { $0 > 0 ? $0 : nil } : nil
    }
    #expect(!pids.isEmpty)
    for pid in pids { kill(pid, SIGKILL) }
    try await Task.sleep(for: .seconds(2))
    #expect(spares.take(ka) == nil)
    await spares.prepare(ka, vocabulary: va)
    #expect(spares.take(ka) != nil)
}
