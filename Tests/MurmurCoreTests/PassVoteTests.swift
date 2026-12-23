@testable import MurmurCore
import Foundation
import Testing

@Suite struct PassVoteTests {
    private func heard(_ text: String, _ confidence: Double = 0.9) -> [PassVote.Word] {
        text.split(separator: " ").map { PassVote.Word(String($0), confidence: confidence) }
    }
    private let weights = [1, 0.9, 0.6]
    private func combine(_ passes: [[PassVote.Word]], _ model: WordModel? = nil) -> String {
        PassVote.combine(passes, weights: weights, model: model) { $0 }
    }

    @Test func twoPassesOutvoteTheFirst() {
        #expect(combine([heard("Open the poor request."), heard("open the pull request"), heard("Open the pull request.")]) == "Open the pull request.")
    }

    @Test func theFirstPassWinsATieAndSetsPunctuation() {
        #expect(combine([heard("Run it, now."), heard("run at now"), heard("run ant now")]) == "Run it, now.")
        // The replacement takes the comma and the capital of the word it replaces.
        #expect(combine([heard("Ran, it now."), heard("run it now"), heard("run it now")]) == "Run, it now.")
    }

    @Test func aWordOnlyOnePassHeardNeedsConfidence() {
        let others = [heard("fix the build"), heard("fix the build")]
        #expect(combine([heard("Fix the the build", 0.5)] + others) == "Fix the build")
        #expect(combine([heard("Fix the whole build", 0.95)] + others) == "Fix the whole build")
    }

    /// The scores behind this came from experiments/perf-2026-12; `vote_cases.py` there wrote these.
    @Test func matchesTheHarnessItWasTunedIn() throws {
        struct Cases: Decodable {
            struct Case: Decodable { var passes: [[String]], confidence: [[Double]], voted: String, withModel: String }
            var learned: [String], cases: [Case]
        }
        let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "VoteCases.json")
        let all = try JSONDecoder().decode(Cases.self, from: Data(contentsOf: file))
        let model = WordModel(texts: all.learned.map { $0.replacing(/[.!?]/, with: "") })
        for one in all.cases {
            let passes = zip(one.passes, one.confidence).map { zip($0, $1).map { PassVote.Word($0, confidence: $1) } }
            #expect(combine(passes) == one.voted)
            #expect(combine(passes, model) == one.withModel)
        }
        #expect(all.cases.count == 300)
    }

    @Test func aSilentPassHasNoSay() {
        #expect(combine([heard("Yes please."), [], []]) == "Yes please.")
        #expect(combine([[], heard("Yes please."), []]) == "Yes please.")
        #expect(combine([[], [], []]) == "")
    }

    @Test func theUsersOwnWordsBreakACloseVote() {
        let model = WordModel(texts: Array(repeating: "Check the merge queue again.", count: 40))
        let passes = [heard("Check the merge cue again.", 0.6), heard("Check the merge queue again.", 0.6)]
        #expect(PassVote.combine(passes, weights: [1, 0.9], model: nil) { $0 } == "Check the merge cue again.")
        #expect(PassVote.combine(passes, weights: [1, 0.9], model: model) { $0 } == "Check the merge queue again.")
    }

    @Test func theModelCannotAddAWordNobodyHeard() {
        let model = WordModel(texts: Array(repeating: "Ship the release today.", count: 40))
        #expect(combine([heard("Ship the lease today."), heard("Ship the lease today."), heard("Ship the lease today.")], model) == "Ship the lease today.")
    }

    @Test func wordsAreRebuiltFromRunsAndKeepTheLowestConfidence() {
        let words = PassVote.words(runs: [("Hel", 0.9), ("lo, wor", 0.4), ("ld", 0.8)])
        #expect(words.map(\.text) == ["Hello,", "world"])
        #expect(words.map(\.confidence) == [0.4, 0.4])
        #expect(words.map(\.key) == ["hello", "world"])
    }

    @Test(arguments: [("Use the 1st one.", "Use the first one."), ("1st, open it.", "First, open it."), ("Done. 2nd try", "Done. Second try"),
                      ("On May 1st we ship", "On May 1st we ship"), ("the 3rd of June", "the 3rd of June"), ("the 21st one", "the 21st one"),
                      ("Take the 4th and 5th.", "Take the fourth and fifth."), ("no numbers", "no numbers")])
    func ordinalsAreSpelledOutExceptInDates(text: String, expected: String) {
        #expect(Ordinals.spelledOut(text) == expected)
    }
}
