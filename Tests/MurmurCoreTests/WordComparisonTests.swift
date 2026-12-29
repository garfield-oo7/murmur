import MurmurCore
import Testing

struct WordComparisonTests {
    @Test func punctuationCaseAndSmartQuotesDoNotChangeTheResult() throws {
        let score = try #require(WordComparison(expected: "They're here, right?", actual: "THEY’RE here right."))
        #expect(score.referenceWords == 3)
        #expect(score.edits == 0)
        #expect(score.accuracy == 1)
        #expect(WordComparison(expected: "!!!", actual: "Hello") == nil)
    }

    @Test func extraMissedAndReplacedWordsCountAgainstTheReference() throws {
        let score = try #require(WordComparison(expected: "Please call me on Friday", actual: "Please call on Monday"))
        #expect(score.edits == 2)
        #expect(score.referenceWords == 5)
        #expect(score.accuracy == 0.6)
        #expect(WordComparison(expected: "Good morning", actual: "Good bright morning")?.edits == 1)
        #expect(WordComparison(expected: "Good morning", actual: "")?.accuracy == 0)
        #expect(WordComparison(expected: "Hello", actual: "Good morning today")?.edits == 3)
    }

    @Test func identicalLongInputDoesNotNeedAnEditMatrix() {
        let text = String(repeating: "Try the microphone. ", count: 2000)
        #expect(WordComparison(expected: text, actual: text)?.edits == 0)
    }
}
