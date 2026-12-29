import AVFoundation
import Foundation
import FoundationModels
import Speech

@main
struct SpeechProbe {
    static func main() async throws {
        let args = Array(CommandLine.arguments.dropFirst())
        let cmd = args.first ?? "info"
        switch cmd {
        case "info":
            await printInfo()
        case "transcribe":
            try await runTranscribe(Array(args.dropFirst()))
        case "build-lm":
            try await runBuildLM(Array(args.dropFirst()))
        case "llm-fix":
            try await runLLMFix(Array(args.dropFirst()))
        case "llm-nbest":
            try await runLLMNBest(Array(args.dropFirst()))
        case "sf-transcribe":
            try await runSFTranscribe(Array(args.dropFirst()))
        default:
            fputs("unknown cmd: \(cmd)\n", stderr)
            exit(2)
        }
    }

    static func ensureLocaleReserved(_ locale: Locale) async throws {
        let reserved = await AssetInventory.reservedLocales
        if reserved.contains(where: { $0.identifier == locale.identifier }) { return }
        try await AssetInventory.reserve(locale: locale)
    }

    static func printInfo() async {
        print("=== SpeechTranscriber ===")
        print("isAvailable:", SpeechTranscriber.isAvailable)
        let stSup = await SpeechTranscriber.supportedLocales.map(\.identifier).sorted()
        let stInst = await SpeechTranscriber.installedLocales.map(\.identifier).sorted()
        print("supportedLocales (\(stSup.count)):", stSup.joined(separator: ", "))
        print("installedLocales (\(stInst.count)):", stInst.joined(separator: ", "))

        print("\n=== DictationTranscriber ===")
        let dtSup = await DictationTranscriber.supportedLocales.map(\.identifier).sorted()
        let dtInst = await DictationTranscriber.installedLocales.map(\.identifier).sorted()
        print("supportedLocales (\(dtSup.count)):", dtSup.joined(separator: ", "))
        print("installedLocales (\(dtInst.count)):", dtInst.joined(separator: ", "))

        print("\n=== AssetInventory ===")
        print("maximumReservedLocales:", AssetInventory.maximumReservedLocales)
        let res = await AssetInventory.reservedLocales.map(\.identifier).sorted()
        print("reservedLocales (\(res.count)):", res.joined(separator: ", "))

        print("\n=== FoundationModels ===")
        print("SystemLanguageModel.default availability:", SystemLanguageModel.default.availability)
    }

    static func runBuildLM(_ args: [String]) async throws {
        var localeId = "en-US"
        var phrasesFile: String? = nil
        var pronFile: String? = nil
        let folder = ProcessInfo.processInfo.environment["MURMUR_RESEARCH_DIR"]
            .map { URL(filePath: ($0 as NSString).expandingTildeInPath) }
            ?? URL.homeDirectory.appending(path: "scratch/murmur-recognition")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var outData = folder.appending(path: "custom.lmdata").path
        var outLM = folder.appending(path: "custom.lm").path
        var outVocab: String? = folder.appending(path: "custom.vocab").path
        var id = "murmur.exp.lm"
        var version = "1.0"

        var i = 0
        while i < args.count {
            switch args[i] {
            case "--locale": i += 1; localeId = args[i]
            case "--phrases": i += 1; phrasesFile = args[i]
            case "--pronunciations": i += 1; pronFile = args[i]
            case "--out-data": i += 1; outData = args[i]
            case "--out-lm": i += 1; outLM = args[i]
            case "--out-vocab": i += 1; outVocab = args[i]
            case "--no-vocab": outVocab = nil
            case "--id": i += 1; id = args[i]
            case "--version": i += 1; version = args[i]
            default: fputs("unknown arg \(args[i])\n", stderr); exit(2)
            }
            i += 1
        }

        let loc = Locale(identifier: localeId)
        let eq = await DictationTranscriber.supportedLocale(equivalentTo: loc) ?? loc
        try await ensureLocaleReserved(eq)

        let t0 = ContinuousClock.now
        let data = SFCustomLanguageModelData(locale: eq, identifier: id, version: version)
        var phraseCount = 0
        if let pf = phrasesFile {
            let content = try String(contentsOfFile: pf, encoding: .utf8)
            for line in content.split(whereSeparator: \.isNewline) {
                let parts = line.split(separator: "\t", maxSplits: 1)
                if parts.count == 2, let c = Int(parts[1].trimmingCharacters(in: .whitespaces)) {
                    let ph = String(parts[0]).trimmingCharacters(in: .whitespaces)
                    if !ph.isEmpty && c > 0 {
                        data.insert(phraseCount: .init(phrase: ph, count: c))
                        phraseCount += 1
                    }
                } else {
                    let ph = String(line).trimmingCharacters(in: .whitespaces)
                    if !ph.isEmpty {
                        data.insert(phraseCount: .init(phrase: ph, count: 1))
                        phraseCount += 1
                    }
                }
            }
        }
        var pronCount = 0
        if let prf = pronFile {
            let content = try String(contentsOfFile: prf, encoding: .utf8)
            for line in content.split(whereSeparator: \.isNewline) {
                let parts = line.split(separator: "\t", maxSplits: 1)
                if parts.count == 2 {
                    let g = String(parts[0]).trimmingCharacters(in: .whitespaces)
                    let phs = parts[1].split(separator: "|").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    if !g.isEmpty && !phs.isEmpty {
                        data.insert(term: .init(grapheme: g, phonemes: phs))
                        pronCount += 1
                    }
                }
            }
        }
        let dataURL = URL(filePath: outData)
        let lmURL = URL(filePath: outLM)
        let vocabURL = outVocab.map { URL(filePath: $0) }
        try? FileManager.default.removeItem(at: dataURL)
        try? FileManager.default.removeItem(at: lmURL)
        if let v = vocabURL { try? FileManager.default.removeItem(at: v) }

        try await data.export(to: dataURL)
        let tExport = ContinuousClock.now
        let cfg = SFSpeechLanguageModel.Configuration(languageModel: lmURL, vocabulary: vocabURL)
        try await SFSpeechLanguageModel.prepareCustomLanguageModel(for: dataURL, configuration: cfg, ignoresCache: true)
        let tPrep = ContinuousClock.now

        let dataSize = (try? FileManager.default.attributesOfItem(atPath: outData)[.size] as? Int) ?? 0
        let lmSize = (try? FileManager.default.attributesOfItem(atPath: outLM)[.size] as? Int) ?? 0
        let vocabSize = outVocab.flatMap { (try? FileManager.default.attributesOfItem(atPath: $0)[.size] as? Int) } ?? 0
        print("Built custom LM for \(eq.identifier): \(phraseCount) phrases, \(pronCount) pronunciations")
        print("  export: \(Int((tExport - t0) / .milliseconds(1))) ms (\(dataSize) bytes)")
        print("  prepare: \(Int((tPrep - tExport) / .milliseconds(1))) ms (lm=\(lmSize) bytes, vocab=\(vocabSize) bytes)")
    }

    static func runTranscribe(_ args: [String]) async throws {
        var engine = "speech"
        var localeId = "en-US"
        var hintsFile: String? = nil
        var lmFile: String? = nil
        var lmVocabFile: String? = nil
        var lmWeight: Double? = nil
        var contentHints: Set<String> = []
        var alternatives = false
        var speechDetector = false
        var fastResults = false
        var wordTimes = false
        var noPunct = false
        var files: [String] = []

        var i = 0
        while i < args.count {
            switch args[i] {
            case "--engine": i += 1; engine = args[i]
            case "--locale": i += 1; localeId = args[i]
            case "--hints-file": i += 1; hintsFile = args[i]
            case "--lm": i += 1; lmFile = args[i]
            case "--lm-vocab": i += 1; lmVocabFile = args[i]
            case "--lm-weight": i += 1; lmWeight = Double(args[i])
            case "--hint": i += 1; contentHints.insert(args[i])
            case "--alternatives": alternatives = true
            case "--vad": speechDetector = true
            case "--fast": fastResults = true
            case "--word-times": wordTimes = true
            case "--no-punct": noPunct = true
            default: files.append(args[i])
            }
            i += 1
        }

        let loc = Locale(identifier: localeId)
        let eq: Locale
        if engine == "speech" {
            eq = await SpeechTranscriber.supportedLocale(equivalentTo: loc) ?? loc
        } else {
            eq = await DictationTranscriber.supportedLocale(equivalentTo: loc) ?? loc
        }
        try await ensureLocaleReserved(eq)

        var hints: [String] = []
        if let hf = hintsFile {
            hints = try String(contentsOfFile: hf, encoding: .utf8)
                .split(whereSeparator: \.isNewline)
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        }

        let options = SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .processLifetime)

        for file in files {
            let t0 = ContinuousClock.now
            var modules: [any SpeechModule] = []
            var stMod: SpeechTranscriber? = nil
            var dtMod: DictationTranscriber? = nil

            if engine == "speech" {
                var rep: Set<SpeechTranscriber.ReportingOption> = []
                if alternatives { rep.insert(.alternativeTranscriptions) }
                if fastResults { rep.insert(.fastResults) }
                let m = SpeechTranscriber(locale: eq, transcriptionOptions: [], reportingOptions: rep,
                                          attributeOptions: [.transcriptionConfidence, .audioTimeRange])
                stMod = m
                modules.append(m)
            } else if engine == "dictation" {
                var ch: Set<DictationTranscriber.ContentHint> = []
                if contentHints.contains("shortForm") { ch.insert(.shortForm) }
                if contentHints.contains("farField") { ch.insert(.farField) }
                if contentHints.contains("atypicalSpeech") { ch.insert(.atypicalSpeech) }
                if let lm = lmFile {
                    let lmURL = URL(filePath: lm)
                    let vocabURL = lmVocabFile.map { URL(filePath: $0) }
                    let cfg: SFSpeechLanguageModel.Configuration
                    if let w = lmWeight {
                        cfg = SFSpeechLanguageModel.Configuration(languageModel: lmURL, vocabulary: vocabURL, weight: NSNumber(value: w))
                    } else if let v = vocabURL {
                        cfg = SFSpeechLanguageModel.Configuration(languageModel: lmURL, vocabulary: v)
                    } else {
                        cfg = SFSpeechLanguageModel.Configuration(languageModel: lmURL)
                    }
                    ch.insert(.customizedLanguage(modelConfiguration: cfg))
                }
                var rep: Set<DictationTranscriber.ReportingOption> = []
                if alternatives { rep.insert(.alternativeTranscriptions) }
                let topts: Set<DictationTranscriber.TranscriptionOption> = noPunct ? [] : [.punctuation]
                let m = DictationTranscriber(locale: eq, contentHints: ch, transcriptionOptions: topts,
                                             reportingOptions: rep, attributeOptions: [.transcriptionConfidence, .audioTimeRange])
                dtMod = m
                modules.append(m)
            } else {
                fputs("unknown engine: \(engine)\n", stderr)
                exit(2)
            }

            if speechDetector {
                modules.append(SpeechDetector(detectionOptions: .init(sensitivityLevel: .medium), reportResults: false))
            }

            let analyzer = SpeechAnalyzer(modules: modules, options: options)
            if !hints.isEmpty {
                let ctx = AnalysisContext()
                ctx.contextualStrings[.general] = hints
                try await analyzer.setContext(ctx)
            }

            struct WordInfo: Sendable {
                let w: String
                let c: Double?
                let s: Double?
                let e: Double?
                func dict() -> [String: Any] {
                    var d: [String: Any] = ["w": w]
                    if let c { d["c"] = c }
                    if let s { d["s"] = s }
                    if let e { d["e"] = e }
                    return d
                }
            }
            let wantAlts = alternatives
            let wantWords = wordTimes
            let stCopy = stMod
            let dtCopy = dtMod
            let collector = Task<(String, [[String]], [WordInfo]), any Error> {
                var pieces: [String] = []
                var altsList: [[String]] = []
                var wordsOut: [WordInfo] = []
                func extractWords(_ attr: AttributedString) {
                    guard wantWords else { return }
                    for run in attr.runs {
                        let str = String(attr[run.range].characters)
                        guard !str.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
                        let c = run.transcriptionConfidence.map { round($0 * 1000) / 1000 }
                        var s: Double? = nil
                        var e: Double? = nil
                        if let r = run.audioTimeRange, r.start.isNumeric, r.end.isNumeric {
                            s = round(r.start.seconds * 1000) / 1000
                            e = round(r.end.seconds * 1000) / 1000
                        }
                        wordsOut.append(WordInfo(w: str, c: c, s: s, e: e))
                    }
                }
                if let m = stCopy {
                    for try await r in m.results where r.isFinal {
                        pieces.append(String(r.text.characters))
                        extractWords(r.text)
                        if wantAlts {
                            altsList.append(r.alternatives.map { String($0.characters) })
                        }
                    }
                } else if let m = dtCopy {
                    for try await r in m.results where r.isFinal {
                        pieces.append(String(r.text.characters))
                        extractWords(r.text)
                        if wantAlts {
                            altsList.append(r.alternatives.map { String($0.characters) })
                        }
                    }
                }
                return (pieces.joined(), altsList, wordsOut)
            }

            let prepStart = ContinuousClock.now
            let audioFile = try AVAudioFile(forReading: URL(filePath: file))
            try await analyzer.prepareToAnalyze(in: audioFile.processingFormat)
            try await analyzer.start(inputAudioFile: audioFile, finishAfterFile: true)
            let (raw, altsList, wordsOut) = try await collector.value
            let elapsedMs = Int((ContinuousClock.now - t0) / .milliseconds(1))
            let runMs = Int((ContinuousClock.now - prepStart) / .milliseconds(1))

            var obj: [String: Any] = [
                "file": file,
                "heard": raw,
                "engine": engine,
                "locale": eq.identifier,
                "elapsedMs": elapsedMs,
                "runMs": runMs,
            ]
            if alternatives { obj["alternatives"] = altsList }
            if wordTimes { obj["words"] = wordsOut.map { $0.dict() } }
            let data = try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes])
            print(String(decoding: data, as: UTF8.self))
        }
    }

    static func runLLMFix(_ args: [String]) async throws {
        var instructionsFile: String? = nil
        var inputJsonl: String? = nil
        var field = "text"
        var i = 0
        while i < args.count {
            switch args[i] {
            case "--instructions": i += 1; instructionsFile = args[i]
            case "--input": i += 1; inputJsonl = args[i]
            case "--field": i += 1; field = args[i]
            default: fputs("unknown arg \(args[i])\n", stderr); exit(2)
            }
            i += 1
        }
        guard let instPath = instructionsFile, let inPath = inputJsonl else {
            fputs("usage: llm-fix --instructions FILE --input JSONL [--field text|heard]\n", stderr)
            exit(2)
        }
        let instructions = try String(contentsOfFile: instPath, encoding: .utf8)
        let lines = try String(contentsOfFile: inPath, encoding: .utf8).split(whereSeparator: \.isNewline)
        let opts = GenerationOptions(samplingMode: .greedy, temperature: 0.0)
        for line in lines {
            guard let data = line.data(using: .utf8),
                  var obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let src = obj[field] as? String else { continue }
            let session = LanguageModelSession(instructions: instructions)
            let t0 = ContinuousClock.now
            let fixed: String
            var errMsg: String? = nil
            do {
                let resp = try await session.respond(to: src, options: opts)
                fixed = resp.content.trimmingCharacters(in: .whitespacesAndNewlines)
            } catch {
                fixed = src
                errMsg = error.localizedDescription
            }
            let ms = Int((ContinuousClock.now - t0) / .milliseconds(1))
            obj["text_before_llm"] = src
            obj["text"] = fixed
            obj["llmMs"] = ms
            if let e = errMsg { obj["llmError"] = e }
            let outData = try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes])
            print(String(decoding: outData, as: UTF8.self))
        }
    }

    static func runLLMNBest(_ args: [String]) async throws {
        var instructionsFile: String? = nil
        var inputJsonl: String? = nil
        var i = 0
        while i < args.count {
            switch args[i] {
            case "--instructions": i += 1; instructionsFile = args[i]
            case "--input": i += 1; inputJsonl = args[i]
            default: fputs("unknown arg \(args[i])\n", stderr); exit(2)
            }
            i += 1
        }
        guard let instPath = instructionsFile, let inPath = inputJsonl else {
            fputs("usage: llm-nbest --instructions FILE --input JSONL\n", stderr)
            exit(2)
        }
        let instructions = try String(contentsOfFile: instPath, encoding: .utf8)
        let lines = try String(contentsOfFile: inPath, encoding: .utf8).split(whereSeparator: \.isNewline)
        let opts = GenerationOptions(samplingMode: .greedy, temperature: 0.0)
        for line in lines {
            guard let data = line.data(using: .utf8),
                  var obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let prompt = obj["llm_prompt"] as? String,
                  let fallback = obj["text"] as? String else { continue }
            let session = LanguageModelSession(instructions: instructions)
            let t0 = ContinuousClock.now
            let fixed: String
            var errMsg: String? = nil
            do {
                let resp = try await session.respond(to: prompt, options: opts)
                fixed = resp.content.trimmingCharacters(in: .whitespacesAndNewlines)
            } catch {
                fixed = fallback
                errMsg = error.localizedDescription
            }
            let ms = Int((ContinuousClock.now - t0) / .milliseconds(1))
            obj["text_before_llm"] = fallback
            obj["text"] = fixed
            obj["llmMs"] = ms
            if let e = errMsg { obj["llmError"] = e }
            let outData = try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes])
            print(String(decoding: outData, as: UTF8.self))
        }
    }

    static func runSFTranscribe(_ args: [String]) async throws {
        var localeId = "en-US"
        var lmFile: String? = nil
        var lmVocabFile: String? = nil
        var lmWeight: Double? = nil
        var hintsFile: String? = nil
        var files: [String] = []
        var i = 0
        while i < args.count {
            switch args[i] {
            case "--locale": i += 1; localeId = args[i]
            case "--lm": i += 1; lmFile = args[i]
            case "--lm-vocab": i += 1; lmVocabFile = args[i]
            case "--lm-weight": i += 1; lmWeight = Double(args[i])
            case "--hints-file": i += 1; hintsFile = args[i]
            default: files.append(args[i])
            }
            i += 1
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeId)) else {
            fputs("no SFSpeechRecognizer for \(localeId)\n", stderr); exit(1)
        }
        var hints: [String] = []
        if let hf = hintsFile {
            hints = try String(contentsOfFile: hf, encoding: .utf8)
                .split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
        }
        for file in files {
            let t0 = ContinuousClock.now
            let req = SFSpeechURLRecognitionRequest(url: URL(filePath: file))
            req.requiresOnDeviceRecognition = true
            req.shouldReportPartialResults = false
            req.addsPunctuation = true
            if !hints.isEmpty { req.contextualStrings = hints }
            if let lm = lmFile {
                let lmURL = URL(filePath: lm)
                let vURL = lmVocabFile.map { URL(filePath: $0) }
                if let w = lmWeight {
                    req.customizedLanguageModel = SFSpeechLanguageModel.Configuration(languageModel: lmURL, vocabulary: vURL, weight: NSNumber(value: w))
                } else {
                    req.customizedLanguageModel = SFSpeechLanguageModel.Configuration(languageModel: lmURL, vocabulary: vURL)
                }
            }
            let text: String = try await withCheckedThrowingContinuation { cont in
                var resumed = false
                recognizer.recognitionTask(with: req) { result, error in
                    if resumed { return }
                    if let error {
                        resumed = true
                        cont.resume(throwing: error)
                    } else if let result, result.isFinal {
                        resumed = true
                        cont.resume(returning: result.bestTranscription.formattedString)
                    }
                }
            }
            let elapsedMs = Int((ContinuousClock.now - t0) / .milliseconds(1))
            let obj: [String: Any] = ["file": file, "heard": text, "engine": "sfspeech", "locale": localeId, "elapsedMs": elapsedMs]
            let data = try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes])
            print(String(decoding: data, as: UTF8.self))
        }
    }
}
