import ApplicationServices
import CoreMedia
import Foundation
import Testing
@testable import MurmurCore

/// A small vocabulary in the same format as Resources/Vocabulary.txt.
private let vocabulary = Vocabulary(text: """
    ## Test
    Tailscale
    vLLM
    LangGraph
    LangChain
    Claude
    Claude Code
    Claude Opus 4.5
    Claude Sonnet
    GPT-4o mini
    DeepSeek-V4-Pro
    Qwen3.5-Coder
    pgvector
    Hugging Face
    Linear
    /compact
    CLAUDE.md
    AGENTS.md

    ## Corrections
    kubectl | !cube control
    Claude Sonnet | clots on it
    Murmur | !mural
    CLAUDE.md | claw.md
    AGENTS.md | agents.d
    Postgres | post gress
    """)

@Suite struct CanonicalizationTests {
    @Test(arguments: [
        ("I connected over tail scale and served it with VLLM.", "I connected over Tailscale and served it with vLLM."),
        ("The agent runs on Langgraph with lang chain.", "The agent runs on LangGraph with LangChain."),
        ("Use claude opus 4.5 or GPT 4o mini.", "Use Claude Opus 4.5 or GPT-4o mini."),
        ("Deploy deep seek v4 pro from hugging face.", "Deploy DeepSeek-V4-Pro from Hugging Face."),
        ("Store embeddings in PG vector.", "Store embeddings in pgvector."),
        ("Run cube control get pods.", "Run kubectl get pods."),
        ("Save it in post gress.", "Save it in Postgres."),
    ])
    func fixesSpelling(heard: String, expected: String) {
        #expect(vocabulary.canonicalize(heard) == expected)
    }

    @Test(arguments: [
        "I want to go home and draw a linear plot.",
        "Make it compact and clear.",
        "The blood clots on it were dark.",
        "My soul felt light, so I wrote a letter.",
        "Read the input/output and/or the docs.",
    ])
    func leavesProseAlone(sentence: String) {
        #expect(vocabulary.canonicalize(sentence) == sentence)
    }

    @Test func realWordMishearingsNeedATechnicalSentence() {
        #expect(vocabulary.canonicalize("Open ~/.claude and ask the clots on it.")
            == "Open ~/.claude and ask the Claude Sonnet.")
        #expect(vocabulary.canonicalize("The clots on it were dark.") == "The clots on it were dark.")
    }

    @Test(arguments: ["Fable", "Opus", "Sol", "Neon", "Astra"])
    func exactMidSentenceModelNameIsAMarker(model: String) {
        let rules = Vocabulary(text: model + "\nSol | ?soul")
        #expect(rules.canonicalize("Compare " + model + " and soul") == "Compare " + model + " and Sol")
    }

    @Test func bangForcesACorrectionEverywhere() {
        #expect(vocabulary.canonicalize("I'm testing mural right now.") == "I'm testing Murmur right now.")
    }

    @Test func fileNames() {
        #expect(vocabulary.canonicalize("Edit the claw.MD and agents.D files")
            == "Edit the CLAUDE.md and AGENTS.md files")
    }
}

@Suite struct SpokenSyntaxTests {
    @Test(arguments: [
        ("Open Tilda/.Claude/settings.Jason", "Open ~/.claude/settings.json"),
        ("check Hilda/project/murmur.", "check ~/project/murmur."),
        ("Run slash advisor, then Run/advisor.", "Run /advisor, then Run /advisor."),
        ("Ask my advisor about the slash in that URL.", "Ask my advisor about the slash in that URL."),
        ("Save that as blind underscore start dot C S V dot G Z.", "Save that as blind_start.csv.gz."),
        ("Read ~/MixedCase/Table dot CSV dot GZ.", "Read ~/MixedCase/Table.csv.gz."),
        ("The file Table dot C S V dot G Z is ready.", "The file Table.csv.gz is ready."),
        ("Say dot C S V dot G Z out loud.", "Say dot C S V dot G Z out loud."),
        ("Keep .env, README.md and ~/.claude.", "Keep .env, README.md and ~/.claude."),
        ("Run/model and switch it", "Run /model and switch it"),
        ("Use/compact then/clear,", "Use /compact then /clear,"),
        ("Set /Model to Opus.", "Set /model to Opus."),
        ("Read input/output and/or docs.", "Read input/output and/or docs."),
        ("Read ~/Local/Git/Report.JSON.", "Read ~/Local/Git/Report.json."),
        ("See ~/Library/Application.", "See ~/Library/Application."),
    ])
    func formats(heard: String, expected: String) {
        #expect(SpokenSyntax.apply(heard) == expected)
    }
}

@Suite struct RecognitionHintTests {
    @Test func ranksShortUserTermsIncludingBundledDuplicates() {
        let terms = (1...150).map { "Term\($0)" }.joined(separator: "\n")
        let vocabulary = Vocabulary(text: terms, userText: "Term150\nPersonal jargon\nA phrase longer than four words")
        let hints = vocabulary.contextualStrings
        #expect(hints.count == 100)
        #expect(Array(hints.prefix(3)) == ["Term150", "Personal jargon", "Term1"])
        #expect(Set(hints).count == hints.count)
        #expect(!hints.contains("A phrase longer than four words"))
        #expect(vocabulary.canonicalize("Use term140.") == "Use Term140.")
    }

    @Test func recognitionOnlyPhrasesDoNotRewriteProse() {
        let vocabulary = Vocabulary(text: "# Hints: Project update | some jargon\nOtherTerm", userText: "MyTerm")
        #expect(vocabulary.contextualStrings == ["MyTerm", "Project update", "some jargon", "OtherTerm"])
        #expect(vocabulary.canonicalize("We need a project update.") == "We need a project update.")
    }

    // The live microphone and the file CLI cannot be driven by the core test target.
    // Enforce the shared analyzer factory at each of those entry points.
    @Test(arguments: ["Dictation/PersistentRecognizer", "Dictation/DictationSession", "App/CommandLineTool"])
    func usesSharedAnalyzer(path: String) throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Sources/Murmur")
        let source = try String(contentsOf: root.appending(path: path + ".swift"), encoding: .utf8)
        #expect(source.contains("TranscriptionEngine.makeAnalyzer(for: module, vocabulary: vocabulary)"))
        #expect(!source.contains("SpeechAnalyzer(modules:"))
        #expect(!source.contains("setContext("))
    }
}

@Suite struct DictionaryTests {
    @Test(arguments: ["clots", "murals", "deployed", "running", "compact", "/compact"])
    func knowsInflectedWords(word: String) {
        #expect(Vocabulary.isDictionaryWord(word))
    }

    @Test(arguments: ["Tailscale", "vLLM", "kubectl"])
    func rejectsJargon(word: String) {
        #expect(!Vocabulary.isDictionaryWord(word))
    }
}

@Suite struct BundledVocabularyTests {
    /// Transcribing a call with friends must come out as said: no bundled rule may rewrite
    /// everyday speech, even next to a technical word.
    @Test func everydaySpeechIsLeftAlone() throws {
        let here = URL(filePath: #filePath).deletingLastPathComponent()
        let bundled = Vocabulary(text: try String(contentsOf: here.appending(path: "../../Resources/Vocabulary.txt").standardized,
                                                  encoding: .utf8))
        let lines = try String(contentsOf: here.appending(path: "EverydaySpeech.txt"), encoding: .utf8)
            .split(separator: "\n").map(String.init).filter { !$0.isEmpty && !$0.hasPrefix("#") }
        #expect(lines.count > 400)
        for line in lines {
            #expect(bundled.canonicalize(line) == line)
            let technical = line.dropLast() + ", and I put the notes on GitHub with Claude."
            #expect(bundled.canonicalize(String(technical)) == String(technical))
        }
    }

    /// The shipped list parses and has no term that would rewrite plain English.
    @Test func bundledFileLoads() throws {
        let url = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../Resources/Vocabulary.txt").standardized
        let bundled = Vocabulary(text: try String(contentsOf: url, encoding: .utf8))
        #expect(bundled.terms.count > 100)
        for prose in [
            "A Linux dev box has eleven labs and a pool request.",
            "My soul felt better after the walk.",
            "Run the pool request past the swim team, then open GitHub.",
            "I spent time in eleven labs, then checked the API.",
            "She studied in eleven labs.",
            "X high tide is at noon.",
            "The super bass sounded great and the super base held.",
            "Install 11 apps and go home.",
            "Keep the box skill exercise in the lesson.",
            "Open ~/.claude/MixedCase/.env and ~/Library/MyProject/README.md.",
            "Open ~/MixedCase/Keep-github.txt and ~/Git/my-pstack.py.",
            "Fable is a story about my soul.",
            "Open GitHub and ask the other people at the table whether this particular story makes a reader feel the soul within.",
            "We deployed the model to the server, then reviewed the plan with the team.",
            "What I am trying to do is put it in a box, as I said, so let me do it.",
            "I sent it to my mama as a minor favor, a lost cause.",
            "My soul felt light after the long walk.",
            "We can brainstorm and get up to speed tomorrow.",
            "The joke landed and the full room laughed.",
            "Log the full request body, then meet at 7:20 p.m. by the main map.",
            "Send the spec back to the client by Friday.",
            "The tide left flat mud along the river bank.",
            "The rapper played an HDMI cable trick on stage.",
            "Put it in the .env file and open ~/.claude settings.",
        ] {
            #expect(bundled.canonicalize(prose) == prose)
        }
        for (heard, expected) in [
            ("Use the box skill for this video.", "Use the Vox skill for this video."),
            ("Start the walk thread and try the man skills.", "Start the Vox thread and try the Manim skills."),
            ("Fetch the Geetha Reppo and local gate repos.", "Fetch the git repos and local git repos."),
            ("Please use favor to review that.", "Please use Fable to review that."),
            ("Check the clubhouse EPI filings.", "Check the Companies House API filings."),
            ("Check the clubhouse API.", "Check the Companies House API."),
            ("Check the company house API.", "Check the Companies House API."),
            ("Read the super base tables with the super Bass key.", "Read the Supabase tables with the Supabase key."),
            ("Use the 11 apps voice API.", "Use the ElevenLabs voice API."),
            ("Open Esta MD.", "Open AGENTS.md."),
        ] {
            #expect(bundled.canonicalize(heard) == expected)
        }
        #expect(bundled.canonicalize("Do checks using Fable and soul.") == "Do checks using Fable and Sol.")
        #expect(bundled.canonicalize("Use Opus and soul in the council.") == "Use Opus and Sol in the council.")
        #expect(bundled.canonicalize("Make soul 6.1 review it.") == "Make Sol 6.1 review it.")
        #expect(bundled.canonicalize("Add it to the touch desk app in T3.") == "Add it to the TouchDeck app in T3.")
        #expect(bundled.canonicalize("Run the quiz on the staff box over Tailscale.") == "Run the quiz on the dev box over Tailscale.")
        #expect(bundled.canonicalize("Compare Claude Opus and clot on it.") == "Compare Claude Opus and Claude Sonnet.")
        #expect(bundled.canonicalize("Which SONEET versions exist?") == "Which Sonnet versions exist?")
        #expect(bundled.canonicalize("So it goes, a sonnet a day.") == "So it goes, a sonnet a day.")
        #expect(bundled.canonicalize("Get GPT 6.1 soul X high in fast mode to review it.") == "Get GPT-6.1 Sol xhigh in fast mode to review it.")
        #expect(bundled.canonicalize("Run an Op. 5.5 audit on the Lennox death box.") == "Run an Opus 5.5 audit on the Linux dev box.")
        #expect(bundled.canonicalize("Sell it after anti-three and keep the hanging chair.") == "Sell it after ante 3 and keep the Hanging Chad.")
        #expect(bundled.canonicalize("Use the 11 labs API and fix the URUX.") == "Use the ElevenLabs API and fix the UI/UX.")
        // A lowercase phrase keeps its capital at the start of a sentence.
        #expect(bundled.canonicalize("Merge the PRS. Board request number two is next.") == "Merge the PRs. Pull request number two is next.")
        // Mishearings from the 2026-11-26 review of 800 dictations.
        #expect(bundled.canonicalize("Ask GPT 6.2 so to check it, then GB six Luna.") == "Ask GPT-6.2 Sol to check it, then GPT-6 Luna.")
        #expect(bundled.canonicalize("Compare JLM and GLM 553 in a council.") == "Compare GLM and GLM 5.3 in a council.")
        #expect(bundled.canonicalize("Open the threads in G3 code and make an HDMI page.") == "Open the threads in T3 Code and make an HTML page.")
        #expect(bundled.canonicalize("Use the peace tax and potato skills here with Claude.") == "Use the pstack and poteto skills here with Claude.")
        #expect(bundled.canonicalize("Do you need the solar password for Superbase?") == "Do you need the sudo password for Supabase?")
        #expect(bundled.canonicalize("I will open the spec pack and buy the cabin dish joker.") == "I will open the spectral pack and buy the Cavendish joker.")
        #expect(bundled.canonicalize("Keep the male rebate and the next month joker.") == "Keep the Mail-In Rebate and the xmult joker.")
        #expect(bundled.canonicalize("A flat mud joker beats the Steve Jacob here.") == "A flat mult joker beats the Steel Joker here.")
        #expect(bundled.canonicalize("Add the Anthropic EBI key to the cold base.") == "Add the Anthropic API key to the codebase.")
        #expect(bundled.canonicalize("Install anti-gravity and opencode on the dev box.") == "Install Antigravity and OpenCode on the dev box.")
        #expect(bundled.canonicalize("Fix the env file.") == "Fix the .env file.")
    }
}

@Suite struct HistoryFileTests {
    private func makeFile() -> HistoryFile {
        HistoryFile(url: FileManager.default.temporaryDirectory
            .appending(path: "murmur-tests-\(UUID().uuidString)/History.jsonl"))
    }

    @Test func appendsAndLoadsInOrder() throws {
        let file = makeFile()
        defer { try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent()) }
        #expect(file.load().isEmpty)
        let first = HistoryEntry(date: Date(timeIntervalSince1970: 1_000), app: "Notes", heard: "tail scale",
                                 text: "Tailscale", outcome: .inserted, heldSeconds: 1.5, latencyMs: 120)
        let second = HistoryEntry(date: Date(timeIntervalSince1970: 2_000), heard: "hi\nthere", text: "hi\nthere",
                                  outcome: .notInserted, error: "blocked")
        try file.append(first)
        try file.append(second)
        #expect(file.load() == [first, second])
        let mode = try FileManager.default.attributesOfItem(atPath: file.url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test func prunesOldEntriesAndSkipsDamagedLines() throws {
        let file = makeFile()
        defer { try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent()) }
        let old = HistoryEntry(date: Date(timeIntervalSince1970: 1_000), heard: "a", text: "a", outcome: .inserted)
        let new = HistoryEntry(date: Date(timeIntervalSince1970: 5_000), heard: "b", text: "b", outcome: .failed)
        try file.append(old)
        let handle = try FileHandle(forWritingTo: file.url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("not json\n".utf8))
        try handle.close()
        try file.append(new)
        #expect(file.load() == [old, new])
        #expect(try file.prune(olderThan: Date(timeIntervalSince1970: 3_000)) == [new])
        #expect(file.load() == [new])
        try file.clear()
        #expect(file.load().isEmpty)
    }
}

@Suite struct LiveTranscriptTests {
    private func segment(_ start: Double, _ end: Double, _ text: String, final: Bool) -> LiveTranscript.Segment {
        LiveTranscript.Segment(range: CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 1000),
                                                  end: CMTime(seconds: end, preferredTimescale: 1000)),
                               text: text, isFinal: final)
    }

    @Test func guessesReplaceEachOtherUntilSettled() {
        var t = LiveTranscript()
        t.add(segment(0, 1, "I", final: false))
        t.add(segment(0, 2, "I connected over tail", final: false))
        #expect(t.settled == "" && t.unsettled == "I connected over tail")
        t.add(segment(0, 3, "I connected over Tailscale.", final: true))
        #expect(t.settled == "I connected over Tailscale." && t.unsettled == "")
        t.add(segment(3, 4, " Then", final: false))
        #expect(t.text == "I connected over Tailscale. Then")
    }

    @Test func ignoresLateGuessesForSettledAudio() {
        var t = LiveTranscript()
        t.add(segment(0, 3, "Hello there.", final: true))
        t.add(segment(0, 2, "Hello th", final: false))
        #expect(t.text == "Hello there.")
    }

    @Test func keepsAnUnsettledTailAtTheEnd() {
        var t = LiveTranscript()
        t.add(segment(0, 2, "First part.", final: true))
        t.add(segment(2, 3, " and the end", final: false))
        #expect(t.text == "First part. and the end")
    }

    @Test func promotesAGuessThatWasSettledWithoutBeingMarked() {
        var t = LiveTranscript()
        t.add(segment(0, 2, "One two", final: false))
        t.add(segment(2, 3, " three", final: false))
        #expect(t.text == "One two three")
        // The real settled segment for 0–2 replaces the promoted guess.
        t.add(segment(0, 2, "One, two", final: true))
        #expect(t.text == "One, two three")
    }
}

@Suite struct WordFusionTests {
    private func w(_ text: String, _ confidence: Double, _ start: Double, _ end: Double) -> RecognizedWord {
        RecognizedWord(text: text, confidence: confidence, start: start, end: end)
    }

    @Test func picksTheSurerRecognizerForEachStretch() {
        let english = [w("Mujhe,", 0.52, 0.0, 0.5), w("meeting", 0.93, 0.8, 1.1), w("Dekh", 0.24, 1.7, 1.9)]
        let hinglish = [w("mujhe", 0.99, 0.0, 0.4), w("meeting", 0.98, 0.84, 1.0), w("deck", 0.86, 1.5, 1.9)]
        #expect(WordFusion.fuse(english, hinglish, penalty: 0.2).text == "mujhe meeting deck")
    }

    @Test func penaltyKeepsEnglishWhenBothAreSure() {
        let english = [w("review,", 0.85, 1.8, 2.1)]
        let hinglish = [w("review", 0.95, 1.8, 2.1)]
        #expect(WordFusion.fuse(english, hinglish, penalty: 0.2).text == "review,")
        #expect(WordFusion.fuse(english, hinglish, penalty: 0).text == "review")
    }

    @Test func overlappingWordsDecideTogether() {
        // One recognizer hears two words where the other hears one: the stretch is decided as a whole.
        let english = [w("Machkalki,", 0.14, 0.6, 1.4)]
        let hinglish = [w("majh", 0.6, 0.48, 0.9), w("kal", 0.9, 0.9, 1.3)]
        #expect(WordFusion.fuse(english, hinglish, penalty: 0.2).text == "majh kal")
    }

    @Test func weakEnglishIslandDoesNotBreakHindi() {
        let english = [w("much", 0.1, 0, 1), w("or", 0.9, 1, 2), w("call", 0.1, 2, 3)]
        let hinglish = [w("mujhe", 0.95, 0, 1), w("aur", 0.7, 1, 2), w("kal", 0.95, 2, 3)]
        let result = WordFusion.fuse(english, hinglish)
        #expect(result.text == "mujhe aur kal")
        #expect(result.containsHindi)
    }

    @Test func sustainedEnglishCanPayForBothSwitches() {
        let english = [w("much", 0.1, 0, 1), w("sales", 0.9, 1, 2), w("report", 0.9, 2, 3), w("call", 0.1, 3, 4)]
        let hinglish = [w("mujhe", 0.95, 0, 1), w("sails", 0.4, 1, 2), w("riport", 0.4, 2, 3), w("kal", 0.95, 3, 4)]
        #expect(WordFusion.fuse(english, hinglish).text == "mujhe sales report kal")
    }

    @Test func missingWordsCompeteWithSilence() {
        let hindi = [w("aaj", 0.99, 0, 1), w("batao", 0.99, 2, 3)]
        let english = [w("age", 0.1, 0, 1), w("budget", 0.98, 1, 2), w("but", 0.1, 2, 3), w("Ke.", 0.48, 3, 4)]
        #expect(WordFusion.fuse(english, hindi).text == "aaj budget batao")
        #expect(WordFusion.fuse([english[0], english[3]], [hindi[0]]).text == "aaj")
    }

    @Test func switchingDoesNotRepeatAWronglyTimedWord() {
        let english = [w("say", 0.1, 0, 1), w("Follow", 0.98, 1, 2)]
        let hinglish = [w("se", 0.98, 0, 0.5), w("follow", 0.9, 0.5, 1), w("up", 0.2, 1, 2)]
        #expect(WordFusion.fuse(english, hinglish).text == "se follow up")
        #expect(WordFusion.fuse([w("go", 0.95, 0, 1), w("go", 0.95, 1, 2)], []).text == "go go")
    }

    @Test func aMinorHinglishCorrectionDoesNotTriggerTranslation() {
        let english = [w("can", 1, 0, 1), w("you", 1, 1, 2), w("please", 1, 2, 3), w("check", 1, 3, 4), w("it", 0.1, 4, 5)]
        let hinglish = [w("kya", 0.1, 0, 4), w("this", 1, 4, 5)]
        let result = WordFusion.fuse(english, hinglish)
        #expect(result.text == "can you please check this")
        #expect(!result.containsHindi)
    }

    @Test func keepsWordsOnlyOneRecognizerHeard() {
        let english = [w("Hello", 0.9, 0.0, 0.4)]
        let hinglish = [w("yaar", 0.8, 1.0, 1.3)]
        #expect(WordFusion.fuse(english, hinglish, penalty: 0.2).text == "Hello yaar")
        #expect(WordFusion.fuse([], [w(" kal ", 0.3, 0, 1)]).text == "kal")
        #expect(WordFusion.fuse([], [], penalty: 0.2).text == "")
    }
}

@Suite struct LiveCaptionTests {
    private func w(_ text: String, _ start: Double, _ end: Double, _ confidence: Double = 0.9) -> RecognizedWord {
        RecognizedWord(text: text, confidence: confidence, start: start, end: end)
    }

    private func segment(_ start: Double, _ end: Double, _ text: String, words: [RecognizedWord] = [],
                         final: Bool = false) -> LiveTranscript.Segment {
        LiveTranscript.Segment(range: CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 1000),
                                                  end: CMTime(seconds: end, preferredTimescale: 1000)),
                               text: text, isFinal: final, words: words)
    }

    @Test func confirmedTextSettlesAndGuessesStayPending() {
        var caption = LiveCaption(vocabulary: vocabulary)
        #expect(caption.split(confirmed: " I connected over it. ", tail: " and then") == ("I connected over it.", "and then"))
        // A recognizer's own guess is shown as it is, even where it repeats a word.
        #expect(caption.split(confirmed: "by itself.", tail: "itself. Use") == ("by itself.", "itself. Use"))
        #expect(caption.split(confirmed: "for December", tail: ". Open") == ("for", "December. Open"))
    }

    @Test func vocabularyFixesRunOnceAcrossTheBoundary() {
        // "tail" is settled and "scale" is still a guess: the caption shows the fixed phrase, pending.
        var caption = LiveCaption(vocabulary: vocabulary)
        let split = caption.split(confirmed: "I connected over tail", tail: "scale today")
        #expect(split == ("I connected over", "Tailscale today"))
        #expect(split.settled + " " + split.pending == vocabulary.canonicalize("I connected over tail scale today"))
    }

    @Test func aFullySettledCaptionIsTheFinalText() {
        var caption = LiveCaption(vocabulary: vocabulary)
        let heard = "open claw.md and cube control"
        #expect(caption.split(confirmed: heard, tail: "") == (vocabulary.canonicalize(heard), ""))
        #expect(caption.split(confirmed: "", tail: "") == ("", ""))
        #expect(caption.split(confirmed: "", tail: "just guessing") == ("", "just guessing"))
    }

    @Test func guessesAfterASettledTimeDropWhatIsAlreadySettled() {
        // Spaces and punctuation stay with the word before them, as the recognizer reports them.
        var t = LiveTranscript()
        t.add(segment(0, 2, "Hello there. ", words: [w("Hello ", 0, 0.5), w("there. ", 0.6, 2)]))
        t.add(segment(2, 4, "How are you", words: [w("How ", 2, 2.5), w("are ", 2.5, 3.2), w("you", 3.2, 4)]))
        #expect(t.text(after: 0, following: "") == "Hello there. How are you")
        #expect(t.text(after: 1.2, following: "") == "there. How are you")
        // A word straddling the settled time counts after it when most of it is.
        #expect(t.text(after: 2.7, following: "") == "are you")
        #expect(t.text(after: 3, following: "") == "you")
        #expect(t.text(after: 4, following: "") == "")
        // Timed words that repeat the settled text's last word are dropped once.
        #expect(t.text(after: 2, following: "I said hello.") == "How are you")
        #expect(t.text(after: 2.1, following: "and how") == "are you")
    }

    @Test func aGuessWithOneTimeSpanIsCutWhereItMatchesTheSettledText() {
        let guess = "the scale make the chart move, finish the draft with the box scale he"
        let settled = "The menu scale make the chart move, finish the draft with the work scale."
        var t = LiveTranscript()
        t.add(segment(28.8, 34.44, guess, words: [w(guess, 28.8, 34.44)]))
        #expect(t.text(after: 32.58, following: settled) == "he")
        t.add(segment(28.8, 35.04, guess + " told a joke", words: [w(guess + " told a joke", 28.8, 35.04)]))
        #expect(t.text(after: 32.58, following: settled) == "he told a joke")

        // The recognizers often disagree on the last words before the cut.
        let link = "link it onto detail? Is this part of the"
        var other = LiveTranscript()
        other.add(segment(10, 14, link, words: [w(link, 10, 14)]))
        #expect(other.text(after: 11, following: "open a request for this and link it on GitHub?") == "Is this part of the")

        // Time alone would also drop "five six", which isn't settled yet.
        var early = LiveTranscript()
        early.add(segment(0, 4, "one two three four five six seven eight", words: [w("one two three four five six seven eight", 0, 4)]))
        #expect(early.text(after: 3, following: "one two three four") == "five six seven eight")
        // With nothing to match, the words are assumed evenly spaced.
        #expect(early.text(after: 3, following: "alpha beta") == "seven eight")
        // A few shared words far from where time puts the cut aren't enough.
        var late = LiveTranscript()
        late.add(segment(0, 3, "and then close the file please", words: [w("and then close the file please", 0, 3)]))
        #expect(late.text(after: 0.5, following: "please go and open the file") == "then close the file please")
        #expect(early.text(after: 3, following: "") == "seven eight")
    }

    @Test func onlyGuessesRightAfterTheSettledTimeMayRepeatIt() {
        // "No" said again two seconds later is new speech.
        var later = LiveTranscript()
        later.add(segment(3, 4, "No thanks", words: [w("No ", 3, 3.4), w("thanks", 3.4, 4)]))
        #expect(later.text(after: 1, following: "No.") == "No thanks")
        // A guess just after the settled time can repeat its last few words.
        var drift = LiveTranscript()
        drift.add(segment(5.1, 6.5, "the file and close it",
                          words: [w("the ", 5.1, 5.3), w("file ", 5.3, 5.6), w("and ", 5.6, 5.8), w("close ", 5.8, 6.1), w("it", 6.1, 6.5)]))
        #expect(drift.text(after: 5, following: "then we open the file") == "and close it")
    }

    @Test func punctuationSegmentsJoinTheWordBefore() {
        var t = LiveTranscript()
        t.add(segment(0, 1, "for December", words: [w("for ", 0, 0.4), w("December", 0.4, 1)], final: true))
        t.add(segment(1, 1.2, ".", final: true))
        t.add(segment(1.2, 2, " open the file"))
        #expect(t.text(after: 0, following: "") == "for December. open the file")
        // Punctuation that ends the settled text isn't repeated.
        #expect(t.text(after: 1, following: "for December") == "open the file")
    }

    @Test func missingTimesNeverCrash() {
        var t = LiveTranscript()
        t.add(segment(0, 1, "Hello there", words: [w("Hello ", .nan, .nan), w("there", 0.5, .infinity)], final: true))
        #expect(t.text(after: .nan, following: "") == "Hello there")
        #expect(t.text(after: 0.7, following: "") == "Hello there")
        #expect(t.settledThrough == 1)
        t.add(LiveTranscript.Segment(range: CMTimeRange(start: CMTime(seconds: 1, preferredTimescale: 1000), end: .invalid),
                                     text: " again", isFinal: true))
        #expect(t.settledThrough == 1)
    }

    @Test func fusedCaptionSettlesOnlyWhatBothRecognizersHaveHeard() {
        var fused = FusedTranscript()
        fused.english.add([w("mujhe", 0, 0.5, 0.5), w("meeting", 0.6, 1.0)], through: 1.0)
        fused.english.add([w("deck", 1.5, 1.9, 0.3)], through: 2.0)
        fused.hinglish.add([w("mujhe", 0, 0.5, 0.99), w("meeting", 0.6, 1.0)], through: 1.0)
        #expect(fused.settledThrough == 1.0)
        #expect(fused.recognition(through: fused.settledThrough).text == "mujhe meeting")

        fused.hinglish.add([w("dekh", 1.5, 1.9, 0.95)], through: 2.0)
        fused.english.finish()
        fused.hinglish.finish()
        #expect(fused.recognition(through: fused.settledThrough).text == "mujhe meeting dekh")
        #expect(fused.recognition(through: .nan).text == "")
    }
}

@Suite struct LiveEditTests {
    /// What a field holding `field` shows after the edit: one ⌫ per deleted character, then the typing.
    private func applying(_ edit: LiveEdit.Edit, to field: String) -> String {
        String(field.dropLast(edit.deleting)) + edit.typing
    }

    @Test func aGuessThatStartsASentenceIsCapitalized() {
        #expect(LiveEdit.text(settled: "", pending: "the words should go") == "The words should go")
        #expect(LiveEdit.text(settled: "It works.", pending: "the words") == "It works. The words")
        #expect(LiveEdit.text(settled: "Really?", pending: " is it") == "Really? Is it")
        #expect(LiveEdit.text(settled: "So I said", pending: "the words") == "So I said the words")
        #expect(LiveEdit.text(settled: "Hello", pending: ", there") == "Hello, there")
        #expect(LiveEdit.text(settled: "Hello there.", pending: "") == "Hello there.")
        #expect(LiveEdit.text(settled: "", pending: "") == "")
    }

    @Test func lineBreaksAreTypedAsSpaces() {
        #expect(LiveEdit.text(settled: "One\ntwo", pending: "three\r\nfour") == "One two three four")
        #expect(LiveEdit.typeable("a\nb\r\nc\rd") == "a b c d")
    }

    @Test func aSentenceSettlingOnlyAddsItsPunctuation() {
        // As measured: the guess is lowercase with no full stop until the sentence settles.
        let typed = LiveEdit.text(settled: "It works.", pending: "the words should go where I am speaking")
        let settled = LiveEdit.text(settled: "It works. The words should go where I am speaking.", pending: "")
        let edit = LiveEdit.edit(from: typed, to: settled)
        #expect(edit == LiveEdit.Edit(deleting: 0, typing: "."))
        #expect(applying(edit, to: typed) == settled)
    }

    @Test func aRevisedSettledTextIsRetypedFromWhereItChanged() {
        let typed = "So I wanna be talking"
        let revised = "So I'm going to be talking"
        let edit = LiveEdit.edit(from: typed, to: revised)
        #expect(edit == LiveEdit.Edit(deleting: 17, typing: "'m going to be talking"))
        #expect(applying(edit, to: "Earlier text. " + typed) == "Earlier text. " + revised)
    }

    @Test func aShorterGuessDeletesOnlyTheEnd() {
        #expect(LiveEdit.edit(from: "Hello there friend", to: "Hello there") == LiveEdit.Edit(deleting: 7, typing: ""))
        #expect(LiveEdit.edit(from: "Hello", to: "") == LiveEdit.Edit(deleting: 5, typing: ""))
        #expect(LiveEdit.edit(from: "", to: "Hello") == LiveEdit.Edit(deleting: 0, typing: "Hello"))
        #expect(LiveEdit.edit(from: "Same", to: "Same").isEmpty)
    }

    @Test func emojiAndCombinedMarksDeleteAsOneCharacter() {
        let edit = LiveEdit.edit(from: "Nice 👍🏽 cafe", to: "Nice 👍🏽 café")
        #expect(edit == LiveEdit.Edit(deleting: 1, typing: "é"))
        #expect(LiveEdit.edit(from: "Hi 👨‍👩‍👧", to: "Hi") == LiveEdit.Edit(deleting: 2, typing: ""))
        // A precomposed and a combining é are the same character: nothing to fix.
        #expect(LiveEdit.edit(from: "caf\u{E9}", to: "cafe\u{301}").isEmpty)
    }

    @Test func theFieldStillHoldsWhatWasTypedDespiteSmartQuotesAndCapitals() {
        #expect(LiveEdit.matches(fieldText: " Don’t say “hi”", typed: " don't say \"hi\""))
        #expect(LiveEdit.matches(fieldText: "", typed: ""))
        #expect(!LiveEdit.matches(fieldText: " don't say hi", typed: " don't say ho"))
        #expect(!LiveEdit.matches(fieldText: "don't", typed: " don't"))
    }

    @Test func everyStepOfALiveDictationLeavesTheFieldOnTheNewestWords() {
        let captions: [(String, String)] = [
            ("", "so"), ("", "so i wanna"), ("", "so i wanna be talking"),
            ("So I wanna be talking.", ""), ("So I'm going to be talking.", "and then"),
            ("So I'm going to be talking.", "and that's"), ("So I'm going to be talking. And that's it.", ""),
        ]
        var field = "Notes: "
        var typed = ""
        for (settled, pending) in captions {
            let target = LiveEdit.text(settled: settled, pending: pending)
            field = applying(LiveEdit.edit(from: typed, to: target), to: field)
            typed = target
            #expect(field == "Notes: " + target)
        }
    }
}

@Suite struct CaretPanelLayoutTests {
    private let screen = CGRect(x: 0, y: 0, width: 1800, height: 1140)

    @Test func accessibilityRectsFlipToAppKit() {
        // T3 Code's composer as the Accessibility API reported it, on a 1169 pt tall screen.
        let rect = CaretPanelLayout.appKitRect(fromAccessibility: CGRect(x: 653, y: 1039, width: 778, height: 59),
                                               primaryScreenHeight: 1169)
        #expect(rect == CGRect(x: 653, y: 71, width: 778, height: 59))
    }

    @Test func goesBelowTheCaretLineWhenItFitsElseAbove() {
        let field = CGRect(x: 100, y: 60, width: 500, height: 600)
        let middle = CaretPanelLayout.frame(caret: CGRect(x: 300, y: 500, width: 1, height: 16), field: field,
                                            height: 84, screen: screen)
        #expect(middle.below && middle.frame == CGRect(x: 100, y: 412, width: 500, height: 84))
        let low = CaretPanelLayout.frame(caret: CGRect(x: 300, y: 80, width: 1, height: 16), field: field,
                                         height: 84, screen: screen)
        #expect(!low.below && low.frame.minY == 100)
    }

    @Test func goesAboveAFieldWhenItFitsElseBelow() {
        let composer = CaretPanelLayout.frame(caret: nil, field: CGRect(x: 653, y: 71, width: 778, height: 59),
                                              height: 84, screen: screen)
        #expect(!composer.below && composer.frame == CGRect(x: 653, y: 134, width: 640, height: 84))
        let top = CaretPanelLayout.frame(caret: nil, field: CGRect(x: 1700, y: 1100, width: 80, height: 30),
                                         height: 84, screen: screen)
        #expect(top.below && top.frame == CGRect(x: 1480, y: 1012, width: 320, height: 84))
    }
}

@Suite struct TextTailTests {
    private func caret(_ location: Int) -> CFRange { CFRange(location: location, length: 0) }

    @Test func caretAtTheEndAllowsOnlyTrailingSpaceOrLineBreaks() {
        #expect(TextTail.isAtEnd(value: "", selection: caret(0)))
        #expect(TextTail.isAtEnd(value: "\n", selection: caret(0))) // T3 Code's empty composer
        #expect(TextTail.isAtEnd(value: "abc", selection: caret(3)))
        #expect(TextTail.isAtEnd(value: "abc\n", selection: caret(3)))
        #expect(TextTail.isAtEnd(value: "abc\n", selection: caret(4)))
        #expect(TextTail.isAtEnd(value: "abc \n", selection: caret(4)))
        #expect(!TextTail.isAtEnd(value: "abc", selection: caret(2)))
        #expect(!TextTail.isAtEnd(value: "a", selection: caret(0)))
        #expect(!TextTail.isAtEnd(value: "abc", selection: CFRange(location: 1, length: 2)))
    }

    @Test func offsetsOutsideTheValueOrInsideACharacterFail() {
        #expect(!TextTail.isAtEnd(value: "abc", selection: caret(4)))
        #expect(!TextTail.isAtEnd(value: "abc", selection: caret(-1)))
        #expect(!TextTail.isAtLineStart(value: "abc", location: 9))
        #expect(!TextTail.needsLeadingSpace(value: "abc", location: 9))
        // Offsets count UTF-16 units: the emoji is two.
        #expect(TextTail.isAtEnd(value: "hi 😀", selection: caret(5)))
        #expect(!TextTail.isAtEnd(value: "hi 😀", selection: caret(4)))
    }

    @Test func blankMeansOnlySpacesAndLineBreaks() {
        #expect(TextTail.isBlank(value: ""))
        #expect(TextTail.isBlank(value: "\n"))
        #expect(TextTail.isBlank(value: " \r\n\t"))
        #expect(!TextTail.isBlank(value: "abc"))
        #expect(!TextTail.isBlank(value: "abc\n"))
    }

    @Test func aLineStartIsABlankValueOrAfterALineBreak() {
        #expect(TextTail.isAtLineStart(value: "", location: 0))
        #expect(TextTail.isAtLineStart(value: "\n", location: 0))
        #expect(TextTail.isAtLineStart(value: "  ", location: 2))
        #expect(TextTail.isAtLineStart(value: "abc\n", location: 4))
        #expect(TextTail.isAtLineStart(value: "abc\r", location: 4))
        #expect(!TextTail.isAtLineStart(value: "abc", location: 3))
        #expect(!TextTail.isAtLineStart(value: "abc ", location: 4))
    }

    @Test func theWordsGetASpaceAfterAWordButNotAfterASpaceOrOpening() {
        #expect(TextTail.needsLeadingSpace(value: "abc", location: 3))
        #expect(TextTail.needsLeadingSpace(value: "done.", location: 5))
        #expect(TextTail.needsLeadingSpace(value: "hi 😀", location: 5))
        #expect(!TextTail.needsLeadingSpace(value: "", location: 0))
        #expect(!TextTail.needsLeadingSpace(value: "abc ", location: 4))
        #expect(!TextTail.needsLeadingSpace(value: "abc\n", location: 4))
        #expect(!TextTail.needsLeadingSpace(value: "see (", location: 5))
        #expect(!TextTail.needsLeadingSpace(value: "src/", location: 4))
    }
}

@Suite struct InBoxLayoutTests {
    /// The probe's T3 Code rects are Accessibility coordinates on a 1169 pt tall screen.
    private func ax(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
        CaretPanelLayout.appKitRect(fromAccessibility: CGRect(x: x, y: y, width: width, height: height),
                                    primaryScreenHeight: 1169)
    }
    /// A fixed-advance font: 8 pt per character.
    private let measure: (String) -> CGFloat = { CGFloat($0.count) * 8 }

    private func layout(_ caption: String, _ line: CaretLine, _ area: CGRect, leadingSpace: Bool = false,
                        multiLine: Bool = false, hasBackdrop: Bool = false, ceiling: CGFloat = 1130) -> InBoxLayout {
        InBoxLayout(caption: caption, caret: line.caret, lineHeight: line.lineHeight, textArea: area,
                    leadingSpace: leadingSpace, multiLine: multiLine, hasBackdrop: hasBackdrop, ceiling: ceiling,
                    measure: measure)
    }

    @Test func aThinRectIsTheCaret() throws {
        let line = try #require(CaretLine(caretBounds: ax(954, 1072, 0, 18), atLineStart: false))
        #expect(line.caret == CGRect(x: 954, y: 79, width: 0, height: 18))
        #expect(line.lineHeight == 18 * 1.4)
        #expect(CaretLine(caretBounds: CGRect(x: 10, y: 10, width: 2, height: 16), atLineStart: false)?.caret.minX == 10)
        #expect(CaretLine(caretBounds: CGRect(x: 0, y: 1169, width: 0, height: 0), atLineStart: true) == nil)
    }

    @Test func aLineBoxIsTheCaretOnlyAtALineStart() throws {
        // T3 Code's empty composer answers with the whole line.
        let line = try #require(CaretLine(caretBounds: ax(657, 1043, 770, 25), atLineStart: true))
        #expect(line.caret == CGRect(x: 657, y: 101, width: 0, height: 25))
        #expect(line.lineHeight == 25)
        #expect(CaretLine(caretBounds: ax(657, 1043, 770, 25), atLineStart: false) == nil)
    }

    @Test func theCharacterBeforeTheCaretPutsItAtItsRightEdge() throws {
        let line = try #require(CaretLine(characterBefore: CGRect(x: 100, y: 50, width: 7, height: 16)))
        #expect(line.caret == CGRect(x: 107, y: 50, width: 0, height: 16))
        #expect(CaretLine(characterBefore: CGRect(x: 100, y: 50, width: 7, height: 0)) == nil)
    }

    @Test func theReportedFontSizeWinsUnlessTheCaretSaysOtherwise() throws {
        let caret = try #require(CaretLine(caretBounds: ax(954, 1072, 0, 18), atLineStart: false))
        #expect(caret.fontSize(reported: 14) == 14)
        // Zoomed: the field reports 14 but its caret is twice as tall.
        let zoomed = try #require(CaretLine(caretBounds: CGRect(x: 0, y: 0, width: 0, height: 36), atLineStart: false))
        #expect(zoomed.fontSize(reported: 14) == 36 / 1.3)
        // Nothing reported: the estimate, kept to 11-20 pt.
        let empty = try #require(CaretLine(caretBounds: ax(657, 1043, 770, 25), atLineStart: true))
        #expect(empty.fontSize(reported: nil) == 25 / 1.8)
        #expect(zoomed.fontSize(reported: nil) == 20)
        #expect(CaretLine(caretBounds: CGRect(x: 0, y: 0, width: 0, height: 8), atLineStart: false)?
            .fontSize(reported: nil) == 11)
    }

    @Test func aZeroWidthCaretOnTheEdgeIsEnclosed() {
        let area = CGRect(x: 657, y: 101, width: 770, height: 25)
        #expect(area.encloses(CGRect(x: 657, y: 101, width: 0, height: 25)))
        #expect(area.encloses(CGRect(x: 1427, y: 105, width: 0, height: 18)))
        #expect(!area.encloses(CGRect(x: 656, y: 105, width: 0, height: 18)))
        #expect(!area.encloses(CGRect(x: 700, y: 100, width: 0, height: 18)))
    }

    @Test func aRectWithinAPointIsClose() {
        let rect = CGRect(x: 10, y: 10, width: 100, height: 20)
        #expect(rect.isClose(to: rect.offsetBy(dx: 0.5, dy: -1)))
        #expect(!rect.isClose(to: rect.offsetBy(dx: 0, dy: 2)))
        #expect(!rect.isClose(to: rect.insetBy(dx: 0, dy: -1.5)))
    }

    @Test func theEmptyT3ComposerShowsOneLineFromItsLeftEdge() throws {
        let line = try #require(CaretLine(caretBounds: ax(657, 1043, 770, 25), atLineStart: true))
        let area = ax(657, 1043, 770, 25)
        #expect(InBoxLayout.lineCount(caret: line.caret, lineHeight: line.lineHeight, textArea: area, multiLine: true) == 1)
        let result = layout("hello world", line, area)
        #expect(result.frame == area)
        #expect(result.lines == [.init(text: "hello world", rect: CGRect(x: 0, y: 0, width: 770, height: 25))])
    }

    @Test func withTextTheWordsStartAtTheCaretOnTheLastLine() throws {
        let line = try #require(CaretLine(caretBounds: ax(954, 1072, 0, 18), atLineStart: false))
        let area = ax(657, 1019, 770, 75)
        #expect(InBoxLayout.lineCount(caret: line.caret, lineHeight: line.lineHeight, textArea: area, multiLine: true) == 1)
        #expect(InBoxLayout.hasRoom(caret: line.caret, lineHeight: line.lineHeight, textArea: area, fontSize: 14,
                                    multiLine: true))
        let result = layout("hello world", line, area)
        // The caret's line is centred 13 pt above the area's bottom (AppKit y 88 in 75...150).
        #expect(result.lines == [.init(text: "hello world", rect: CGRect(x: 297, y: 13 - line.lineHeight / 2,
                                                                         width: 473, height: line.lineHeight))])
    }

    @Test func aLeadingSpaceIndentsTheWordsUnlessTheyStartWithPunctuation() throws {
        let line = try #require(CaretLine(caretBounds: ax(954, 1072, 0, 18), atLineStart: false))
        let area = ax(657, 1019, 770, 75)
        #expect(layout("hello", line, area, leadingSpace: true).lines.first?.rect.minX == 305) // 297 + one space
        #expect(layout(", hello", line, area, leadingSpace: true).lines.first?.rect.minX == 297)
    }

    @Test func overflowDropsWholeLeadingWords() {
        let area = ax(657, 1043, 770, 25)
        let line = CaretLine(caretBounds: area, atLineStart: true)!
        let words = (1...30).map { String(format: "word%02d", $0) }
        // "…" + 13 six-letter words + 12 spaces = 91 characters = 728 pt; 14 would be 784 pt.
        let result = layout(words.joined(separator: " "), line, area)
        #expect(result.lines.map(\.text) == ["…" + words[17...].joined(separator: " ")])
    }

    @Test func aWordLongerThanTheLineKeepsItsEnd() {
        let area = CGRect(x: 0, y: 0, width: 100, height: 20)
        let line = CaretLine(caretBounds: area, atLineStart: true)!
        let result = layout("see https://example.com/a/long/path", line, area)
        // 12 characters fit in 100 pt: "…" and the last 11.
        #expect(result.lines.map(\.text) == ["…a/long/path"])
    }

    @Test func shortAndPunctuationOnlyCaptions() {
        let area = CGRect(x: 0, y: 0, width: 100, height: 20)
        let line = CaretLine(caretBounds: area, atLineStart: true)!
        #expect(layout("?", line, area).lines.map(\.text) == ["?"])
        #expect(layout("Hello", line, area).lines.map(\.text) == ["Hello"])
        #expect(layout("  ", line, area).lines.isEmpty)
        #expect(layout("", line, area).lines.isEmpty)
    }

    @Test func wordsWrapOntoWholeLinesBelowTheCaretInAMultiLineField() {
        // A three-line area with the caret near the end of its top line.
        let area = CGRect(x: 0, y: 0, width: 200, height: 66)
        let line = CaretLine(caretBounds: CGRect(x: 180, y: 46, width: 1, height: 16), atLineStart: false)!
        let lh = line.lineHeight // 22.4: two whole lines fit below the top one
        #expect(InBoxLayout.lineCount(caret: line.caret, lineHeight: lh, textArea: area, multiLine: true) == 3)
        // 2.5 em left on the top line, but lines below: there is room.
        #expect(InBoxLayout.hasRoom(caret: line.caret, lineHeight: lh, textArea: area, fontSize: 8, multiLine: true))
        // "one" doesn't fit in the 20 pt after the caret, so both words go on the next line.
        let result = layout("one two", line, area, multiLine: true)
        #expect(result.lines == [.init(text: "one two", rect: CGRect(x: 0, y: 54 - lh - lh / 2, width: 200, height: lh))])
    }

    @Test func noRoomNearTheRightEdgeOfTheLastLine() {
        let area = ax(657, 1019, 770, 75)
        let caret = ax(1400, 1072, 0, 18)
        #expect(!InBoxLayout.hasRoom(caret: caret, lineHeight: 25, textArea: area, fontSize: 14, multiLine: true))
        #expect(InBoxLayout.hasRoom(caret: ax(1371, 1072, 0, 18), lineHeight: 25, textArea: area, fontSize: 14,
                                    multiLine: true))
    }

    @Test func aTallSingleLineFieldKeepsOneLine() {
        // A 60 pt search field with a 16 pt caret centred near its right edge: two 22.4 pt rows would fit.
        let area = CGRect(x: 0, y: 0, width: 200, height: 60)
        let line = CaretLine(caretBounds: CGRect(x: 180, y: 22, width: 1, height: 16), atLineStart: false)!
        #expect(InBoxLayout.lineCount(caret: line.caret, lineHeight: line.lineHeight, textArea: area, multiLine: false) == 1)
        #expect(!InBoxLayout.hasRoom(caret: line.caret, lineHeight: line.lineHeight, textArea: area, fontSize: 8,
                                     multiLine: false))
        // Laid out anyway, the words stay on the caret's line: only the "…" tail that fits after it.
        let result = layout("one two", line, area)
        #expect(result.lines.count == 1 && result.lines[0].rect.minX == 180)
    }

    @Test func theWholeCaptionShowsWhenItFitsEvenIfATailWithAnEllipsisWouldNot() {
        // 3 characters after the caret, then a 5-character line. "ab" + "cdefg" fits; "…cdefg" fits neither line.
        let area = CGRect(x: 0, y: 0, width: 64, height: 45)
        let line = CaretLine(caretBounds: CGRect(x: 40, y: 25, width: 1, height: 16), atLineStart: false)!
        let result = layout("ab cdefg", line, area, multiLine: true)
        #expect(result.lines.map(\.text) == ["ab", "cdefg"])
    }

    @Test func overflowInSeveralLinesKeepsTheLongestTailThatFits() {
        // Three 13-word lines, "…" included: of 40 words, only the first is dropped.
        let line = CaretLine(caretBounds: emptyT3, atLineStart: true)!
        let list = words(40)
        let result = layout(list.joined(separator: " "), line, emptyT3, multiLine: true, hasBackdrop: true,
                            ceiling: 101 + 75 + 6.25)
        let expected: [String] = ["…" + list[1..<14].joined(separator: " "), list[14..<27].joined(separator: " "),
                                  list[27...].joined(separator: " ")]
        #expect(result.lines.map(\.text) == expected)
    }

    @Test func theEllipsisMovingOntoAFullLineWordStillKeepsTheLongestTail() {
        // Two 10-character rows. "…abcdefghij" fits no row, but "…a" and "abcdefghij" do.
        let rows = CGRect(x: 0, y: 0, width: 80, height: 45)
        let atStart = CaretLine(caretBounds: CGRect(x: 0, y: 25, width: 1, height: 16), atLineStart: true)!
        #expect(layout("123456789 a abcdefghij", atStart, rows, multiLine: true).lines.map(\.text)
                == ["…a", "abcdefghij"])
        // 5 characters after the caret, then a 10-character row: "…" pushes "bbbbb" off the first row from
        // "…aa", but not "aa" itself.
        let midLine = CaretLine(caretBounds: CGRect(x: 40, y: 25, width: 1, height: 16), atLineStart: false)!
        #expect(layout("zzzzz aa bbbbb cccc", midLine, rows, multiLine: true).lines.map(\.text)
                == ["…aa", "bbbbb cccc"])
    }

    @Test func aLongCaptionIsLaidOutInAFewThousandMeasurements() {
        // TextEdit-like: 40 lines below the caret, with a 300-word caption.
        let area = CGRect(x: 0, y: 0, width: 770, height: 1010)
        let line = CaretLine(caretBounds: CGRect(x: 0, y: 990, width: 1, height: 18), atLineStart: true)!
        let caption = words(300).joined(separator: " ")
        func calls(width: CGFloat) -> Int {
            var count = 0
            _ = InBoxLayout(caption: caption, caret: line.caret, lineHeight: line.lineHeight,
                            textArea: CGRect(x: 0, y: 0, width: width, height: 1010), leadingSpace: false,
                            multiLine: true, hasBackdrop: false, ceiling: 1130) { count += 1; return measure($0) }
            return count
        }
        #expect(InBoxLayout.lineCount(caret: line.caret, lineHeight: line.lineHeight, textArea: area, multiLine: true) == 40)
        #expect(calls(width: 770) < 1000) // fits whole: one pass
        #expect(calls(width: 200) < 5000) // overflows: a search over the tails
    }

    /// T3 Code's empty composer: one 25 pt line at AppKit y 101, 96 characters wide.
    private let emptyT3 = CGRect(x: 657, y: 101, width: 770, height: 25)
    /// Six-letter words: 13 to a line.
    private func words(_ count: Int) -> [String] { (1...count).map { String(format: "w%05d", $0) } }

    @Test func anEmptyMultiLineFieldGrowsUpwardLineByLine() throws {
        let line = try #require(CaretLine(caretBounds: emptyT3, atLineStart: true))
        let one = layout("hello world", line, emptyT3, multiLine: true, hasBackdrop: true)
        #expect(one.frame == emptyT3)
        #expect(one.lines == [.init(text: "hello world", rect: CGRect(x: 0, y: 0, width: 770, height: 25))])
        #expect(one.backdrop == CGRect(x: 0, y: 0, width: 770, height: 25) && one.topCornerRadius == 0)

        let list = words(30)
        let three = layout(list.joined(separator: " "), line, emptyT3, multiLine: true, hasBackdrop: true)
        // Read top to bottom; the last line stays on the caret's line.
        #expect(three.lines.map(\.text) == [list[0..<13], list[13..<26], list[26...]].map { $0.joined(separator: " ") })
        #expect(three.lines.map(\.rect.minY) == [50, 25, 0])
        // The window and the backdrop grow to the top line plus a quarter line, with rounded top corners.
        #expect(three.frame == CGRect(x: 657, y: 101, width: 770, height: 81.25))
        #expect(three.backdrop == CGRect(x: 0, y: 0, width: 770, height: 81.25) && three.topCornerRadius == 6.25)
    }

    @Test func growingStopsAtEightLinesOrTheScreenTopThenDropsLeadingWords() throws {
        let line = try #require(CaretLine(caretBounds: emptyT3, atLineStart: true))
        let list = words(150)
        let tall = layout(list.joined(separator: " "), line, emptyT3, multiLine: true, hasBackdrop: true)
        #expect(tall.lines.count == InBoxLayout.maxGrownLines)
        #expect(tall.lines.first?.text.hasPrefix("…") == true && tall.lines.last?.text.hasSuffix(list[149]) == true)
        #expect(tall.frame.height == 8 * 25 + 6.25)
        // Room for the caret's line and two more under the ceiling, padding included.
        let low = layout(list.joined(separator: " "), line, emptyT3, multiLine: true, hasBackdrop: true,
                         ceiling: 101 + 75 + 6.25)
        #expect(low.lines.count == 3 && low.lines.first?.text.hasPrefix("…") == true)
        #expect(low.frame.maxY == 101 + 75 + 6.25)
    }

    @Test func aSingleLineFieldOrAFieldWithTextNeverGrows() throws {
        let line = try #require(CaretLine(caretBounds: emptyT3, atLineStart: true))
        let long = words(30).joined(separator: " ")
        let single = layout(long, line, emptyT3, multiLine: false, hasBackdrop: true)
        #expect(single.frame == emptyT3 && single.lines.count == 1 && single.lines[0].text.hasPrefix("…"))
        #expect(single.backdrop == CGRect(x: 0, y: 0, width: 770, height: 25) && single.topCornerRadius == 0)
        // A caret's line taller than a tight field's area leaves the window the area.
        let tight = CGRect(x: 0, y: 0, width: 200, height: 18)
        let caretLine = try #require(CaretLine(caretBounds: CGRect(x: 0, y: 1, width: 1, height: 16), atLineStart: true))
        #expect(layout(long, caretLine, tight, hasBackdrop: true).frame == tight)
        // Text in the field means no backdrop: the words stay on the lines from the caret down.
        let caret = try #require(CaretLine(caretBounds: ax(954, 1072, 0, 18), atLineStart: false))
        let area = ax(657, 1019, 770, 75)
        let withText = layout(long, caret, area, multiLine: true, hasBackdrop: false)
        #expect(withText == layout(long, caret, area))
        #expect(withText.frame == area && withText.lines.count == 1 && withText.lines[0].text.hasPrefix("…"))
    }

    @Test func thePillMovesBelowTheWordsElseAboveThem() {
        let screen = CGRect(x: 0, y: 0, width: 1800, height: 1169)
        let capsule = CGRect(x: 852.5, y: 26, width: 95, height: 36)
        let line = CGRect(x: 657, y: 50, width: 770, height: 25)
        #expect(InBoxLayout.capsule(capsule, clearOf: line, screen: screen) == CGRect(x: 852.5, y: 8, width: 95, height: 36))
        #expect(InBoxLayout.capsule(capsule, clearOf: CGRect(x: 0, y: 500, width: 1800, height: 25), screen: screen) == capsule)
        // Above a Dock 72 pt tall there are only 29 pt below T3 Code's line: the capsule goes above it.
        let visible = CGRect(x: 0, y: 72, width: 1800, height: 1058)
        #expect(InBoxLayout.capsule(CGRect(x: 852.5, y: 92, width: 95, height: 36), clearOf: emptyT3, screen: visible)
            == CGRect(x: 852.5, y: 132, width: 95, height: 36))
    }

    @Test func pendingOnlyCaptionsStartAtTheCaret() {
        #expect(InBoxLayout.caption(settled: "", pending: " hello") == "hello")
        #expect(InBoxLayout.caption(settled: "Hello", pending: "world") == "Hello world")
        #expect(InBoxLayout.caption(settled: "Hello ", pending: " world") == "Hello world")
    }
}

@Suite struct WriteSafetyTests {
    /// A focused element: the app's pid and which of its fields.
    private struct Field: Equatable { var pid: Int32, id: String }
    private typealias Reads = WriteSafety.Reads<Field>
    private let field = Field(pid: 1, id: "composer")

    /// `answer`: the newest completed answer from earlier reads or the hold.
    private func decide(_ reads: Reads, answer: (Field, secure: Bool)? = nil) -> WriteSafety.Decision {
        let evidence = WriteSafety.Evidence<Field>()
        if let answer { evidence.record(answer.secure ? .secure : .notSecure, about: answer.0) }
        return WriteSafety.decide(reads, evidence: evidence)
    }

    @Test func aCompletedSubroleReadDecides() {
        #expect(decide(.element(field, .secure)) == .refuse(.passwordField))
        #expect(decide(.element(field, .notSecure)) == .write)
        #expect(decide(.element(field, .secure), answer: (field, secure: false)) == .refuse(.passwordField))
    }

    @Test func aFieldWithNoSubroleIsNotAPasswordField() {
        #expect(decide(.element(field, .failed(.noValue))) == .write)
        #expect(decide(.element(field, .failed(.attributeUnsupported))) == .write)
    }

    /// Both readers, during the hold and before writing, sort a subrole read the same way.
    @Test func onlyASubroleReadThatSucceedsAnswers() {
        #expect(WriteSafety.Subrole(.success, subrole: "AXSecureTextField") == .secure)
        #expect(WriteSafety.Subrole(.success, subrole: "AXSearchField") == .notSecure)
        #expect(WriteSafety.Subrole(.noValue, subrole: nil) == .failed(.noValue))
        #expect(WriteSafety.Subrole(.attributeUnsupported, subrole: nil) == .failed(.attributeUnsupported))
    }

    @Test func anAppThatSaysNoFieldHasFocusGetsTheText() {
        #expect(decide(.noElement(.noValue)) == .write)
        #expect(decide(.noElement(.attributeUnsupported)) == .write)
        #expect(decide(.noElement(.success)) == .write) // answered with something that isn't an element
    }

    @Test func aTimeoutWritesOnlyIntoTheFieldTheHoldFoundNotSecure() {
        let timeout = Reads.element(field, .failed(.cannotComplete))
        #expect(decide(timeout, answer: (field, secure: false)) == .write)
        #expect(decide(timeout, answer: (field, secure: true)) == .refuse(.passwordField))
        #expect(decide(timeout) == .refuse(.unconfirmedField))
        #expect(decide(timeout, answer: (Field(pid: 1, id: "search"), secure: false)) == .refuse(.unconfirmedField))
        #expect(decide(timeout, answer: (Field(pid: 2, id: "composer"), secure: false)) == .refuse(.unconfirmedField))
    }

    @Test func noFocusedElementAfterATimeoutIsRefusedWhateverTheHoldFound() {
        #expect(decide(.noElement(.cannotComplete)) == .refuse(.unconfirmedField))
        #expect(decide(.noElement(.cannotComplete), answer: (field, secure: false)) == .refuse(.unconfirmedField))
    }

    /// Every error but a timeout is an answer: apps without Accessibility support keep getting the text.
    @Test(arguments: [AXError.failure, .illegalArgument, .invalidUIElement, .invalidUIElementObserver,
                      .actionUnsupported, .notificationUnsupported, .notImplemented, .notificationAlreadyRegistered,
                      .notificationNotRegistered, .apiDisabled, .parameterizedAttributeUnsupported, .notEnoughPrecision])
    func otherErrorsWriteAsToday(error: AXError) {
        #expect(decide(.noElement(error)) == .write)
        #expect(decide(.element(field, .failed(error))) == .write)
        #expect(decide(.element(field, .failed(error)), answer: (field, secure: true)) == .refuse(.passwordField))
    }

    /// A run of the checks before writing against a scripted app. Focus reads answer `focused`
    /// (and leave `front` as the front app); each field's subrole reads answer its `subroles` in
    /// turn, the last again after that (`.notSecure` for a field not listed). `onRead` runs while
    /// a read is out, so it can move focus or bring a new answer from the hold.
    private struct Run {
        /// The nth read of who has focus, or of a field's subrole (by its id), counting from 1.
        enum Read: Equatable { case focus(Int), subrole(String, Int) }

        var front: Int32 = 1
        var focused: WriteSafety.Focus<Field>
        var subroles: [String: [WriteSafety.Subrole]] = [:]
        let evidence = WriteSafety.Evidence<Field>()
        var onRead: (inout Run, Read) -> Void = { _, _ in }
        private(set) var reads: [Read] = []
        private(set) var spacedFor: [Field?] = []
        private(set) var moves = 0

        init(focused: WriteSafety.Focus<Field>, subroles: [String: [WriteSafety.Subrole]] = [:],
             held: (Field, secure: Bool)? = nil) {
            self.focused = focused
            self.subroles = subroles
            if let held { hold(held.0, secure: held.secure) }
        }

        /// A read during the hold, as the controller records it.
        func hold(_ field: Field, _ subrole: WriteSafety.Subrole) {
            evidence.record(subrole, about: field)
        }

        func hold(_ field: Field, secure: Bool) {
            hold(field, secure ? .secure : .notSecure)
        }

        mutating func check() async -> WriteSafety.Check<Int32, Field> {
            await WriteSafety.check(
                frontmost: { front },
                focused: { _ in
                    let read = Read.focus(reads.count { if case .focus = $0 { true } else { false } } + 1)
                    reads.append(read)
                    onRead(&self, read)
                    return focused
                },
                subrole: { field in
                    let count = reads.count { if case .subrole(field.id, _) = $0 { true } else { false } }
                    let read = Read.subrole(field.id, count + 1)
                    reads.append(read)
                    onRead(&self, read)
                    let answers = subroles[field.id] ?? [.notSecure]
                    return answers[min(count, answers.count - 1)]
                },
                spaced: { field in
                    spacedFor.append(field)
                    return field.map { " text for \($0.id)" } ?? "text"
                },
                evidence: evidence,
                moved: { _, _ in moves += 1 })
        }
    }

    private func written(_ check: WriteSafety.Check<Int32, Field>) -> (app: Int32?, field: Field?, text: String)? {
        if case .write(let app, let field, let text) = check { (app, field, text) } else { nil }
    }

    private func refusal(_ check: WriteSafety.Check<Int32, Field>) -> WriteSafety.Refusal? {
        if case .refuse(let refusal, _) = check { refusal } else { nil }
    }

    private let password = Field(pid: 1, id: "password")
    private let search = Field(pid: 1, id: "search")

    @Test func theSameFieldBeforeAndAfterTheSpaceIsWrittenWithItsSpace() async {
        var run = Run(focused: .element(field))
        let result = written(await run.check())
        #expect(result?.app == 1 && result?.field == field && result?.text == " text for composer")
        #expect(run.moves == 0)
    }

    @Test func theLastReadBeforeWritingIsOfWhoHasFocus() async {
        var run = Run(focused: .element(field))
        _ = await run.check()
        #expect(run.reads.last == .focus(2))
    }

    @Test func aCompletedReadWinsOverAnOlderAnswerFromTheHold() async {
        var revealed = Run(focused: .element(field), held: (field, secure: true))
        #expect(written(await revealed.check())?.field == field)
        var hidden = Run(focused: .element(field), subroles: ["composer": [.secure]], held: (field, secure: false))
        #expect(refusal(await hidden.check()) == .passwordField)
    }

    @Test func aPasswordAnswerThatArrivesDuringTheReadDecides() async {
        // Field A was checked during the hold; field B takes focus, the hold's read finds B secure while
        // the release's read is out, and B's subrole read then fails with an error that isn't a timeout.
        var run = Run(focused: .element(password), subroles: ["password": [.failed(.failure)]],
                      held: (field, secure: false))
        run.onRead = { run, read in if read == .subrole("password", 1) { run.hold(password, secure: true) } }
        #expect(refusal(await run.check()) == .passwordField)
        #expect(run.spacedFor.isEmpty)
    }

    @Test func aPasswordAnswerThatArrivesDuringTheSecondReadDecides() async {
        // The first read finds the field not secure; the hold then finds it secure (a "show password"
        // toggle) while the read after the space is out, and that read fails.
        var run = Run(focused: .element(field), subroles: ["composer": [.notSecure, .failed(.failure)]])
        run.onRead = { run, read in if read == .subrole("composer", 2) { run.hold(field, secure: true) } }
        #expect(refusal(await run.check()) == .passwordField)
    }

    @Test func theSamePasswordAnswerAgainFromTheHoldIsStillNew() async {
        // The hold found the field secure; the first read finds it not secure (revealed); the user hides
        // it again and the hold confirms secure, the same answer as before; the read after the space fails.
        var run = Run(focused: .element(field), subroles: ["composer": [.notSecure, .failed(.failure)]],
                      held: (field, secure: true))
        run.onRead = { run, read in if read == .subrole("composer", 2) { run.hold(field, secure: true) } }
        #expect(refusal(await run.check()) == .passwordField)
    }

    @Test func aPasswordAnswerThatArrivesDuringTheLastFocusReadDecides() async {
        var run = Run(focused: .element(field))
        run.onRead = { run, read in if read == .focus(2) { run.hold(field, secure: true) } }
        #expect(refusal(await run.check()) == .passwordField)
    }

    @Test func aNotSecureAnswerFromTheHoldNeverOutranksTheChecksOwnSecureRead() async {
        // The hold's read may have asked before the check's own read did, even when it comes back after.
        var run = Run(focused: .element(field), subroles: ["composer": [.notSecure, .secure]])
        run.onRead = { run, read in if read == .focus(2) { run.hold(field, secure: false) } }
        #expect(refusal(await run.check()) == .passwordField)
        // Nor after a retry: B answers secure, focus moves away and back, and B's reads then fail.
        var retry = Run(focused: .element(password), subroles: ["password": [.notSecure, .secure, .failed(.failure)]])
        retry.onRead = { run, read in
            if read == .focus(2) { run.focused = .element(search) }
            if read == .focus(3) { run.focused = .element(password); run.hold(password, secure: false) }
        }
        #expect(refusal(await retry.check()) == .passwordField)
    }

    @Test func anAnswerFromTheHoldAboutAnotherFieldDoesNotDecide() async {
        // The first read finds the field not secure; the hold then answers about the search field, and the
        // read after the space times out: the first read still vouches for the field.
        var run = Run(focused: .element(field), subroles: ["composer": [.notSecure, .failed(.cannotComplete)]])
        run.onRead = { run, read in if read == .subrole("composer", 2) { run.hold(search, secure: false) } }
        #expect(written(await run.check())?.field == field)
    }

    @Test func aFieldThatBecomesAPasswordFieldDuringTheSpaceReadIsRefused() async {
        var run = Run(focused: .element(field), subroles: ["composer": [.notSecure, .secure]])
        #expect(refusal(await run.check()) == .passwordField)
    }

    @Test func aPasswordFieldThatTakesFocusAfterTheSpaceReadIsRefusedEvenIfItThenFails() async {
        // A is read not secure; focus moves to B, which answers secure once and then fails.
        var run = Run(focused: .element(field),
                      subroles: ["password": [.secure, .failed(.failure), .failed(.failure)]])
        run.onRead = { run, read in if read == .focus(2) { run.focused = .element(password) } }
        #expect(refusal(await run.check()) == .passwordField)
    }

    /// A password field whose second read says so is refused even when the last focus read
    /// then fails and keeps failing.
    @Test func aPasswordAnswerIsNotUndoneByAFailedFocusRead() async {
        var run = Run(focused: .element(password), subroles: ["password": [.failed(.failure), .secure]])
        run.onRead = { run, read in if read == .focus(2) { run.focused = .noElement(.failure) } }
        #expect(refusal(await run.check()) == .passwordField)
    }

    /// Focus moves to a password field the hold confirms, then focus reads keep failing: with no
    /// field to name, the newest answer about that field still refuses.
    @Test func aPasswordFieldThatTookFocusIsRefusedWhenFocusStopsAnswering() async {
        var run = Run(focused: .element(field))
        run.onRead = { run, read in
            if read == .focus(2) { run.focused = .element(password); run.hold(password, secure: true) }
            if read == .focus(3) { run.focused = .noElement(.failure) }
        }
        #expect(refusal(await run.check()) == .passwordField)
        #expect(run.moves == 1)
    }

    /// The same, but the hold then finds that field is not a password field after all: it writes.
    @Test func aNewerNotSecureAnswerLetsAFieldlessWriteGoAhead() async {
        var run = Run(focused: .element(field))
        run.onRead = { run, read in
            if read == .focus(2) { run.focused = .element(password); run.hold(password, secure: true) }
            if read == .focus(3) { run.focused = .noElement(.failure); run.hold(password, secure: false) }
        }
        let result = written(await run.check())
        #expect(result != nil)
        #expect(result?.field == nil)
    }

    /// The hold finds a password field, then another field; at release focus is back on the
    /// password field and its reads fail. The answer about the other field doesn't clear it.
    @Test func aPasswordAnswerFromTheHoldOutlivesAnAnswerAboutAnotherField() async {
        var fieldless = Run(focused: .noElement(.failure))
        fieldless.hold(password, secure: true)
        fieldless.hold(field, secure: false)
        #expect(refusal(await fieldless.check()) == .passwordField)
        var named = Run(focused: .element(password), subroles: ["password": [.failed(.failure)]])
        named.hold(password, secure: true)
        named.hold(field, secure: false)
        #expect(refusal(await named.check()) == .passwordField)
    }

    /// A hold read that finds no subrole is no answer, so the password answer stands through
    /// timeouts at release. A completed read that finds it isn't one (revealed) replaces it.
    @Test func onlyACompletedReadReplacesAPasswordAnswer() async {
        var missing = Run(focused: .element(password), subroles: ["password": [.failed(.cannotComplete)]])
        missing.hold(password, secure: true)
        missing.hold(password, .failed(.noValue))
        #expect(refusal(await missing.check()) == .passwordField)
        var revealed = Run(focused: .element(password), subroles: ["password": [.failed(.cannotComplete)]])
        revealed.hold(password, secure: true)
        revealed.hold(password, secure: false)
        #expect(written(await revealed.check())?.field == password)
    }

    @Test func focusThatMovesDuringTheLastSubroleReadIsNotWritten() async {
        // The field's last subrole read answers not secure, but focus moves to a password field meanwhile.
        var run = Run(focused: .element(field), subroles: ["password": [.secure]])
        run.onRead = { run, read in if read == .subrole("composer", 2) { run.focused = .element(password) } }
        #expect(refusal(await run.check()) == .passwordField)
        #expect(run.moves == 1)
    }

    @Test func anotherFieldAfterTheSpaceReadIsCheckedAgainWithoutTheOldSpace() async {
        var run = Run(focused: .element(field))
        run.onRead = { run, read in if read == .focus(2) { run.focused = .element(search) } }
        let result = written(await run.check())
        #expect(result?.field == search && result?.text == " text for search")
        #expect(run.spacedFor == [field, search])
        #expect(run.moves == 1)
    }

    @Test func anotherAppAfterTheSpaceReadIsCheckedAgain() async {
        let other = Field(pid: 2, id: "notes")
        var run = Run(focused: .element(field))
        run.onRead = { run, read in
            if read == .focus(2) { (run.front, run.focused) = (2, .element(other)) }
        }
        let result = written(await run.check())
        #expect(result?.app == 2 && result?.field == other)
    }

    @Test func focusThatMovesTwiceIsRefused() async {
        var run = Run(focused: .element(field))
        run.onRead = { run, read in
            if read == .focus(2) { run.focused = .element(search) }
            if read == .focus(4) { run.focused = .element(field) }
        }
        #expect(refusal(await run.check()) == .unconfirmedField)
        #expect(run.moves == 2)
    }

    @Test func aTimeoutAfterTheSpaceReadIsVouchedForByTheReadBeforeIt() async {
        // The first read found the field not secure, newer than the hold's answer.
        var run = Run(focused: .element(field), subroles: ["composer": [.notSecure, .failed(.cannotComplete)]],
                      held: (field, secure: true))
        #expect(written(await run.check())?.field == field)
        // With no completed read at all, the hold's answer decides, as at the first read.
        var slow = Run(focused: .element(field), subroles: ["composer": [.failed(.cannotComplete)]],
                       held: (field, secure: false))
        #expect(written(await slow.check())?.field == field)
        var unvouched = Run(focused: .element(field), subroles: ["composer": [.failed(.cannotComplete)]])
        #expect(refusal(await unvouched.check()) == .unconfirmedField)
    }

    /// A second check, after the clipboard changed or the app refused an Accessibility write,
    /// still counts the first one's reads: the field it found not secure is written to even if
    /// its reads now time out.
    @Test func aSecondCheckCountsTheFirstChecksAnswers() async {
        var run = Run(focused: .element(field), subroles: ["composer": [.notSecure, .notSecure, .failed(.cannotComplete)]])
        #expect(written(await run.check())?.field == field)
        #expect(written(await run.check())?.field == field)
    }

    @Test func anAppWithoutAccessibilitySupportStillGetsTheText() async {
        var run = Run(focused: .noElement(.attributeUnsupported))
        let result = written(await run.check())
        #expect(result?.app == 1 && result?.field == nil && result?.text == "text")
    }

    @Test func anAppThatStopsAnsweringBeforeWritingIsRefused() async {
        var run = Run(focused: .noElement(.noValue))
        run.onRead = { run, read in if read == .focus(2) { run.focused = .noElement(.cannotComplete) } }
        #expect(refusal(await run.check()) == .unconfirmedField)
    }

    @Test func typingGoesOnOnlyInTheSameFieldWhileItIsNotSecure() {
        #expect(WriteSafety.mayKeepTyping(into: field, now: .element(field, .notSecure)))
        #expect(WriteSafety.mayKeepTyping(into: field, now: .element(field, .failed(.attributeUnsupported))))
        #expect(!WriteSafety.mayKeepTyping(into: field, now: .element(field, .secure)))
        #expect(!WriteSafety.mayKeepTyping(into: field, now: .element(field, .failed(.cannotComplete))))
        #expect(!WriteSafety.mayKeepTyping(into: field, now: .element(Field(pid: 1, id: "search"), .notSecure)))
        #expect(!WriteSafety.mayKeepTyping(into: field, now: .noElement(.noValue)))
    }

    @Test func typingWithNoFocusedFieldStopsWhenOneAppearsOrTheAppStopsAnswering() {
        #expect(WriteSafety.mayKeepTyping(into: Field?.none, now: .noElement(.noValue)))
        #expect(!WriteSafety.mayKeepTyping(into: nil, now: .element(field, .notSecure)))
        #expect(!WriteSafety.mayKeepTyping(into: Field?.none, now: .noElement(.cannotComplete)))
    }

    @Test func aClipboardChangedOnceIsSavedAgainAndTwiceIsLeftAlone() {
        #expect(WriteSafety.clipboardStep(changed: false, retried: false) == .write)
        #expect(WriteSafety.clipboardStep(changed: true, retried: false) == .snapshotAgain)
        #expect(WriteSafety.clipboardStep(changed: false, retried: true) == .write)
        #expect(WriteSafety.clipboardStep(changed: true, retried: true) == .leaveIt)
    }
}
