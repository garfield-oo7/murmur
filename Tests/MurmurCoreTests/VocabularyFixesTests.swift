import CoreMedia
import Foundation
import Testing
@testable import MurmurCore

@Suite struct VocabularyFixesTests {
    @Test(arguments: [
        ("My wheel form was still on the left-hand side.", "My waveform was still on the left-hand side."),
        ("Place a wheel form on the right side.", "Place a waveform on the right side."),
        ("Center the wheel form while recording.", "Center the waveform while recording."),
        ("Show the audio wave form.", "Show the audio waveform."),
        ("Link OpenCarola to a calendar.", "Link Open Granola to a calendar."),
        ("Connect OpenGranola to Murmur.", "Connect Open Granola to Murmur."),
        ("Use granola for dictation.", "Use Granola for dictation."),
        ("Have Opus 5 fight review the changes.", "Have Opus 5.5 review the changes."),
        ("Have GP 6.3 Astra review it.", "Have GPT-6.3 Astra review it."),
        ("Ask Op. 5.6 to help.", "Ask Opus 5.6 to help."),
        ("Open get up in the browser.", "Open GitHub in the browser."),
        ("Can you open get up in the browser?", "Can you open GitHub in the browser?"),
        ("The 1st thing is to test the 1st draft.", "The first thing is to test the first draft."),
        ("Check the board request and run the tests.", "Check the pull request and run the tests."),
        ("Open Tinder/.cloth slash settings.json.", "Open ~/.claude/settings.json."),
        ("Read tilde slash dot Claude slash settings dot JSON.", "Read ~/.claude/settings.json."),
        ("Open Tilda/.Codex slash config.toml", "Open ~/.codex/config.toml"),
    ])
    func fixesRecurringSpeechErrors(heard: String, expected: String) throws {
        let vocabulary = try Self.loadBundled()
        #expect(vocabulary.canonicalize(heard) == expected)
        #expect(vocabulary.canonicalize(expected) == expected)
    }

    @Test(arguments: [
        "The wheel form fits this tire.", "Inspect the wheel form from the side.", "Get up and open the door.",
        "Tomorrow we get up early.", "She wore a great get up.", "I like granola with fruit.",
        "We submitted a board request for more funding.", "The 1st of June is a Monday.",
        "Check it out, then pull the changes.", "The cloth is dirty.", "Open Tinder and check your messages.",
        "Visit Carola before dinner.", "Take the 1st exit on the right.", "My file is named 1st.csv.",
    ])
    func doesNotChangeOrdinarySpeech(heard: String) throws {
        #expect(try Self.loadBundled().canonicalize(heard) == heard)
    }

    private static func loadBundled() throws -> Vocabulary {
        let url = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../Resources/Vocabulary.txt").standardized
        return Vocabulary(text: try String(contentsOf: url, encoding: .utf8))
    }

    // MARK: - Sentence-start dotted/hyphenated markers

    @Test func dottedAndHyphenatedVersionMarkersWorkAtSentenceStart() throws {
        // Explicit context-gated rule proves sentence-start versioned terms act as technical markers.
        let rules = Vocabulary(text: """
            Opus 5.5
            GPT-6.3
            GLM 5.3
            Sol 6.1
            Fable
            ultracode | ?ultra code
            Sol | ?soul
            """)
        #expect(rules.canonicalize("Create a new thread. Opus 5.5 high with ultra code enabled.")
            == "Create a new thread. Opus 5.5 high with ultracode enabled.")
        #expect(rules.canonicalize("GPT-6.3 high with ultra code enabled.")
            == "GPT-6.3 high with ultracode enabled.")
        #expect(rules.canonicalize("GLM 5.3 high with ultra code enabled.")
            == "GLM 5.3 high with ultracode enabled.")
        #expect(rules.canonicalize("Sol 6.1 with ultra code enabled.")
            == "Sol 6.1 with ultracode enabled.")
        // Single dictionary words capitalized at sentence start must remain non-markers.
        #expect(rules.canonicalize("Fable is a story about my soul.")
            == "Fable is a story about my soul.")

        // Bundled vocabulary: both unconditional `ultra code` and gated `?utter code` work after `Opus 5.5`.
        let bundled = try Self.loadBundled()
        #expect(bundled.canonicalize("Create a new thread. Opus 5.5 high with ultra code enabled.")
            == "Create a new thread. Opus 5.5 high with ultracode enabled.")
        #expect(bundled.canonicalize("Create a new thread. Opus 5.5 high with utter code enabled.")
            == "Create a new thread. Opus 5.5 high with ultracode enabled.")
    }

    // MARK: - Two-pass marker propagation

    @Test func twoPassMarkerPropagationUnlocksNeighboringRules() throws {
        let bundled = try Self.loadBundled()
        #expect(bundled.canonicalize("What do you need from me for the versal and super-based deployment?")
            == "What do you need from me for the Vercel and Supabase deployment?")
        // Without a deployment cue or technical marker, neither should rewrite.
        #expect(bundled.canonicalize("The super-based team visited versal.")
            == "The super-based team visited versal.")
    }

    // MARK: - Narrow list-comma boundary

    @Test func narrowListCommaAllowsShortNonClauseListsOnly() throws {
        let bundled = try Self.loadBundled()
        #expect(bundled.canonicalize("Get sold to review, Astra to build it out, and then Sol and Fable at the end.")
            == "Get Sol to review, Astra to build it out, and then Sol and Fable at the end.")
        #expect(bundled.canonicalize("Put it in an HTML page, not a cloud artifact.")
            == "Put it in an HTML page, not a Claude artifact.")
        // Clause conjunctions after commas still block context markers.
        #expect(bundled.canonicalize("My soul felt light, and I put the notes on GitHub with Claude.")
            == "My soul felt light, and I put the notes on GitHub with Claude.")
        #expect(bundled.canonicalize("I spent time in eleven labs, then checked the API.")
            == "I spent time in eleven labs, then checked the API.")
    }

    // MARK: - SpokenSyntax slash commands

    @Test(arguments: [
        ("Run slash swarm now.", "Run /swarm now."),
        ("Try slash sharpen on this.", "Try /sharpen on this."),
        ("Enable slash poteto mode.", "Enable /poteto mode."),
        ("Start slash council to review.", "Start /council to review."),
        ("Turn on slash ultracode.", "Turn on /ultracode."),
        ("Use/swarm and /Sharpen.", "Use /swarm and /sharpen."),
    ])
    func newSlashCommandsFormat(heard: String, expected: String) {
        #expect(SpokenSyntax.apply(heard) == expected)
    }

    // MARK: - False-positive fixes and new bundled rules

    @Test func falsePositivePreservations() throws {
        let bundled = try Self.loadBundled()
        // R18: plain "11 labs" stays untouched without an audio/API cue.
        #expect(bundled.canonicalize("There were 11 labs in the building.")
            == "There were 11 labs in the building.")
        #expect(bundled.canonicalize("Use the 11 labs API for voice narration.")
            == "Use the ElevenLabs API for voice narration.")
        // P15: "GPT 6.2 so it would be faster" stays untouched.
        #expect(bundled.canonicalize("We tried GPT 6.2 so it would be faster, but it was not.")
            == "We tried GPT 6.2 so it would be faster, but it was not.")
        #expect(bundled.canonicalize("Ask GPT 6.2 so to check it.")
            == "Ask GPT-6.2 Sol to check it.")
        // Everyday speech preserved for newly added gated rules.
        for prose in [
            "The moderators took the chat threats seriously and banned that account.",
            "I just need to fix the plot code so the chart labels show up.",
            "We hiked past the swamp before sunset.",
            "That storm is a real threat to the crops.",
            "Put the bill form above the counter, please.",
            "We watched 11 episodes last weekend.",
            "We visited MoMA yesterday.",
            "A new threat to wildlife has emerged.",
            "I was driving hands free when the cat clawed me.",
            "I was driving hands-free when the cat clawed me.",
            "We drove hands free and then sold the car.",
            "We set it up with push to talk so the soul of the team stayed aligned.",
        ] {
            #expect(bundled.canonicalize(prose) == prose)
        }
        // Technical cues still rewrite the gated rules cleanly.
        #expect(bundled.canonicalize("Open the Spotify threat to check the track.")
            == "Open the Spotify thread to check the track.")
        #expect(bundled.canonicalize("Fix the MOMA ram leak in the dictation app.")
            == "Fix the Murmur ram leak in the dictation app.")
        #expect(bundled.canonicalize("Check the 11 episodes API credits.")
            == "Check the ElevenLabs API credits.")
    }

    @Test func bundledRuleImprovements() throws {
        let bundled = try Self.loadBundled()
        for (heard, expected) in [
            ("The text is still coming above the bill form in the Murmur pill.",
             "The text is still coming above the pill form in the Murmur pill."),
            ("Spawn sub agents and check the STML page on KitHub.",
             "Spawn subagents and check the HTML page on GitHub."),
            ("Use the sharpened skill and sharpened scale for inference engineering.",
             "Use the sharpen skill and sharpen skill for inference engineering."),
            ("Ask Ashra and Mermun to use 11 reader and 11 episodes.",
             "Ask Astra and Murmur to use ElevenReader and ElevenLabs."),
            ("Put the entire A Star project in the folder.",
             "Put the entire A*STAR project in the folder."),
            ("Use Codex with plot code and check the swamp board in T3.",
             "Use Codex with Claude Code and check the swarm board in T3."),
            ("Use slash swarm and slash sharpen in T3.",
             "Use /swarm and /sharpen in T3."),
            ("Open a new threat in T3 and settle the open threats in T3.",
             "Open a new thread in T3 and settle the open threads in T3."),
            ("Add this to clot.md and check the postpress database.",
             "Add this to CLAUDE.md and check the Postgres database."),
            ("Make a separate HTM and document and applaud artifact with HCML.",
             "Make a separate HTML document and Claude artifact with HTML."),
            ("Is this part of poll request number five?",
             "Is this part of pull request number five?"),
        ] {
            #expect(bundled.canonicalize(heard) == expected)
        }
    }

    // MARK: - Vocabulary.load() caching

    @Test func vocabularyLoadCachesAndInvalidatesOnChange() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "murmur-vocab-cache-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let userFile = dir.appending(path: "Vocabulary.txt")
        try "CustomAlpha | !custom alfa\n".write(to: userFile, atomically: true, encoding: .utf8)

        let v1 = Vocabulary.load(userFile: userFile)
        #expect(v1.canonicalize("Run custom alfa.") == "Run CustomAlpha.")

        // Repeated call hits cache and preserves identical behavior.
        let v2 = Vocabulary.load(userFile: userFile)
        #expect(v2.canonicalize("Run custom alfa.") == "Run CustomAlpha.")

        // Modifying the user file invalidates the cache (different size/inode/mtime).
        try "CustomBeta | !custom bayta\n".write(to: userFile, atomically: true, encoding: .utf8)
        let v3 = Vocabulary.load(userFile: userFile)
        #expect(v3.canonicalize("Run custom bayta.") == "Run CustomBeta.")
        #expect(v3.canonicalize("Run custom alfa.") == "Run custom alfa.")
    }

    // MARK: - LiveCaption & LiveTranscript long-text windowing equivalence

    @Test func liveCaptionWindowingMatchesFullCanonicalizationOnLongText() throws {
        let vocab = try Self.loadBundled()
        let sentences = [
            "Open the GitHub repo and check the Linux dev box over tail scale.",
            "Ask Opus 5.5 high with ultra code enabled to review the pull request.",
            "Update CLAUDE.md and AGENTS.md before running cube control on the pods.",
            "Check the SSE streaming endpoint and the postpress database for errors.",
            "What do you need from me for the versal and super-based deployment?",
        ]
        // Build a ~400-word multi-sentence confirmed prefix incrementally.
        var caption = LiveCaption(vocabulary: vocab)
        var confirmed = ""
        for round in 0..<8 {
            let chunk = sentences[round % sentences.count]
            confirmed = confirmed.isEmpty ? chunk : (confirmed + " " + chunk)
            let split = caption.split(confirmed: confirmed, tail: "and check tail")
            let combined = split.settled.isEmpty ? split.pending : (split.pending.isEmpty ? split.settled : split.settled + " " + split.pending)
            #expect(combined == vocab.canonicalize(confirmed + " and check tail"))
        }

        // Cross-boundary fix on long text ("tail" settled, "scale" in volatile tail).
        let withCross = confirmed + " I connected over tail"
        let crossSplit = caption.split(confirmed: withCross, tail: "scale today")
        #expect(crossSplit.pending == "Tailscale today")
        #expect(crossSplit.settled + " " + crossSplit.pending == vocab.canonicalize(withCross + " scale today"))

        // Settled final text with empty tail matches full canonicalization byte-for-byte.
        let finalSplit = caption.split(confirmed: withCross + " scale today.", tail: "")
        #expect(finalSplit == (vocab.canonicalize(withCross + " scale today."), ""))
    }

    @Test func liveCaptionDoesNotSplitMidTermWithoutSafeBoundary() throws {
        let vocab = try Self.loadBundled()
        var caption = LiveCaption(vocabulary: vocab)
        let confirmed = (Array(repeating: "one", count: 20)
            + ["tail", "scale"]
            + Array(repeating: "two", count: 24)).joined(separator: " ")
        let split = caption.split(confirmed: confirmed, tail: "today")
        let expectedConfirmed = vocab.canonicalize(confirmed)
        #expect(expectedConfirmed.contains("Tailscale"))
        #expect(split.settled == expectedConfirmed)
        #expect(split.pending == "today")
        #expect(split.settled + " " + split.pending == vocab.canonicalize(confirmed + " today"))
    }

    @Test func liveTranscriptWindowedOverlapMatchesLongConfirmedText() {
        let prefix = (1...450).map { "word\($0)" }.joined(separator: " ")
        let confirmed = prefix + " then we open the file"
        var t = LiveTranscript()
        let words = [
            RecognizedWord(text: "the ", confidence: 0.9, start: 5.1, end: 5.3),
            RecognizedWord(text: "file ", confidence: 0.9, start: 5.3, end: 5.6),
            RecognizedWord(text: "and ", confidence: 0.9, start: 5.6, end: 5.8),
            RecognizedWord(text: "close ", confidence: 0.9, start: 5.8, end: 6.1),
            RecognizedWord(text: "it", confidence: 0.9, start: 6.1, end: 6.5),
        ]
        t.add(LiveTranscript.Segment(
            range: CMTimeRange(start: CMTime(seconds: 5.1, preferredTimescale: 1000),
                               end: CMTime(seconds: 6.5, preferredTimescale: 1000)),
            text: "the file and close it", isFinal: false, words: words
        ))
        #expect(t.text(after: 5.0, following: confirmed) == "and close it")
    }
}
