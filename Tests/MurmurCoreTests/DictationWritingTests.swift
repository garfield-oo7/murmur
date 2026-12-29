import MurmurCore
import Testing

struct DictationWritingTests {
    @Test(arguments: [
        ("Um, please check the the message.", "Please check the message."),
        ("I, I need an answer.", "I need an answer."),
        ("Can you uh send me the update?", "Can you send me the update?"),
        ("I had had enough of that.", "I had had enough of that."),
        ("It was very very good.", "It was very very good."),
        ("Type the word um twice.", "Type the word um twice."),
        ("The UM team has an update.", "The UM team has an update."),
        ("Use ~/Desktop/um here.", "Use ~/Desktop/um here."),
        ("Send a message to Alina.", "Send a message to Alina."),
        ("Uh-huh, that works.", "Uh-huh, that works."),
    ])
    func editsOnlyNarrowSpeechPatterns(input: String, expected: String) {
        #expect(DictationWriting.format(input, style: .natural, removeFillers: true, allowLineBreaks: true) == expected)
        #expect(DictationWriting.format(input, style: .natural, removeFillers: false, allowLineBreaks: true) == input)
    }

    @Test func chatPreservesQuestionsAcronymsAndLinks() {
        for text in ["All good?", "Use U.S.", "Try https://murmur.test.", "Great!", "Ship v1.2."] {
            #expect(DictationWriting.format(text, style: .compact, removeFillers: true, allowLineBreaks: false) == text)
        }
        #expect(DictationWriting.format("Thank you.", style: .compact, removeFillers: true, allowLineBreaks: false) == "Thank you")
    }

    @Test func lineBreaksAreOnlyForSafeInsertions() {
        let tasks = "First, pay. Second, pack. Third, leave."
        let greeting = "Hi Sam, Thanks for your help."
        for input in [tasks, greeting] {
            #expect(DictationWriting.format(input, style: .structured, removeFillers: true, allowLineBreaks: false) == input)
        }
        #expect(DictationWriting.format(tasks, style: .structured, removeFillers: false, allowLineBreaks: true)
            == "1. pay\n2. pack\n3. leave.")
        #expect(DictationWriting.format(greeting, style: .structured, removeFillers: false, allowLineBreaks: true)
            == "Hi Sam,\n\nThanks for your help.")
    }

    @Test func noStylingInEditorsOrTerminals() {
        #expect(DictationWriting.Destination.forApp("com.apple.Terminal") == nil)
        #expect(DictationWriting.Destination.forApp("com.t3tools.mac") == nil)
        #expect(DictationWriting.Destination.forApp("com.apple.mail") == .mail)
        #expect(DictationWriting.Destination.forApp("com.apple.iChat") == .personal)
        #expect(DictationWriting.Destination.forApp("com.tinyspeck.slackmacgap") == .work)
        #expect(DictationWriting.Destination.forApp("unknown") == .other)
    }
}
