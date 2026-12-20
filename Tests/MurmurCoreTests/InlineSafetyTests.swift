import ApplicationServices
import Foundation
import Testing
@testable import MurmurCore

@Suite struct InlineSafetyTests {
    private struct Field: Equatable { var pid: Int32; var id: String }

    private func applying(_ edit: LiveEdit.Edit, to field: String) -> String {
        String(field.dropLast(edit.deleting)) + edit.typing
    }

    // MARK: - Electron same-PID element rebind & password-field guarantees

    @Test func rebindAllowsRegeneratedNonSecureElementInSameAppWithMatchingText() {
        let old = Field(pid: 59587, id: "composer-v1")
        let regenerated = Field(pid: 59587, id: "composer-v2")
        let evidence = WriteSafety.Evidence<Field>()
        evidence.record(.notSecure, about: old)

        #expect(WriteSafety.mayRebind(
            from: old, to: regenerated, sameApp: true,
            subrole: .notSecure, evidence: evidence, textBeforeCaretMatches: true
        ))
        // Chromium/Electron textareas commonly return .noValue (-25212) or .attributeUnsupported for AXSubrole.
        #expect(WriteSafety.mayRebind(
            from: old, to: regenerated, sameApp: true,
            subrole: .failed(.noValue), evidence: evidence, textBeforeCaretMatches: true
        ))
        #expect(WriteSafety.mayRebind(
            from: old, to: regenerated, sameApp: true,
            subrole: .failed(.attributeUnsupported), evidence: evidence, textBeforeCaretMatches: true
        ))
    }

    @Test func rebindRefusesDifferentAppOrFocusJumpToOtherField() {
        let old = Field(pid: 59587, id: "composer-v1")
        let otherField = Field(pid: 59587, id: "search-box")
        let otherAppField = Field(pid: 99999, id: "notes")
        let evidence = WriteSafety.Evidence<Field>()
        evidence.record(.notSecure, about: old)

        // Focus jumped to another field in the same app (text before caret doesn't match).
        #expect(!WriteSafety.mayRebind(
            from: old, to: otherField, sameApp: true,
            subrole: .notSecure, evidence: evidence, textBeforeCaretMatches: false
        ))
        // Frontmost app changed, even if the text happens to match.
        #expect(!WriteSafety.mayRebind(
            from: old, to: otherAppField, sameApp: false,
            subrole: .notSecure, evidence: evidence, textBeforeCaretMatches: true
        ))
        // Same element is handled by mayKeepTyping, not rebind.
        #expect(!WriteSafety.mayRebind(
            from: old, to: old, sameApp: true,
            subrole: .notSecure, evidence: evidence, textBeforeCaretMatches: true
        ))
        // Timed-out subrole read cannot be confirmed.
        #expect(!WriteSafety.mayRebind(
            from: old, to: otherField, sameApp: true,
            subrole: .failed(.cannotComplete), evidence: evidence, textBeforeCaretMatches: true
        ))
    }

    @Test func rebindPreservesAllPasswordFieldRefusals() {
        let old = Field(pid: 59587, id: "composer")
        let password = Field(pid: 59587, id: "password")
        let regenerated = Field(pid: 59587, id: "composer-v2")

        // Direct secure subrole on the replacement element is refused.
        let cleanEvidence = WriteSafety.Evidence<Field>()
        cleanEvidence.record(.notSecure, about: old)
        #expect(!WriteSafety.mayRebind(
            from: old, to: password, sameApp: true,
            subrole: .secure, evidence: cleanEvidence, textBeforeCaretMatches: true
        ))

        // Previously observed secure element in evidence is refused even if its subrole read fails.
        let knownPassword = WriteSafety.Evidence<Field>()
        knownPassword.record(.secure, about: password)
        #expect(!WriteSafety.mayRebind(
            from: old, to: password, sameApp: true,
            subrole: .failed(.noValue), evidence: knownPassword, textBeforeCaretMatches: true
        ))

        // Any currently-secure field seen during this dictation blocks rebinding anywhere.
        #expect(!WriteSafety.mayRebind(
            from: old, to: regenerated, sameApp: true,
            subrole: .notSecure, evidence: knownPassword, textBeforeCaretMatches: true
        ))

        // Once that field is confirmed non-secure (e.g. password revealed), rebind is allowed again.
        knownPassword.record(.notSecure, about: password)
        #expect(WriteSafety.mayRebind(
            from: old, to: regenerated, sameApp: true,
            subrole: .notSecure, evidence: knownPassword, textBeforeCaretMatches: true
        ))
    }

    // MARK: - Smart punctuation, NBSP, contractions & caret reconciliation

    @Test func matchesToleratesSmartPunctuationAndNonBreakingSpaces() {
        #expect(LiveEdit.matches(fieldText: "I\u{00A0}don’t know… really—yes", typed: "i don't know... really--yes"))
        #expect(LiveEdit.matches(fieldText: "It\u{02BC}s “fine”\u{202F}now", typed: "it's \"fine\" now"))
        #expect(!LiveEdit.matches(fieldText: "I don't know", typed: "I didn't know"))
    }

    @Test func reconcileEditPreservesSmartPunctuationWithoutUnnecessaryDeletes() {
        // Curly apostrophe and NBSP stay in place; only the trailing period is typed.
        let smartQuote = LiveEdit.reconcileEdit(from: " Don’t\u{00A0}worry", to: " Don't worry.")
        #expect(smartQuote == LiveEdit.Edit(deleting: 0, typing: "."))
        #expect(applying(smartQuote, to: "Hi. Don’t\u{00A0}worry") == "Hi. Don’t\u{00A0}worry.")

        // Smart ellipsis and em-dash stay in place without deleting back through them.
        let ellipsis = LiveEdit.reconcileEdit(from: "Wait… ok—done", to: "Wait... ok--done!")
        #expect(ellipsis == LiveEdit.Edit(deleting: 0, typing: "!"))

        // Case differences are still corrected.
        let capitalization = LiveEdit.reconcileEdit(from: "don’t worry", to: "Don't worry.")
        #expect(capitalization == LiveEdit.Edit(deleting: 11, typing: "Don't worry."))
    }

    @Test func matchBeforeCaretHandlesLengthChangingSmartPunctuationAndTrimmedSpace() {
        // `...` became `…` (2 fewer UTF-16 units), with earlier text before it.
        let matched = LiveEdit.matchBeforeCaret(
            beforeCaret: "Earlier note. Wait… don’t stop",
            typed: "Wait... don't stop"
        )
        #expect(matched == "Wait… don’t stop")

        // Leading space trimmed at the start of an empty composer.
        let trimmedAtStart = LiveEdit.matchBeforeCaret(
            beforeCaret: "Don’t worry",
            typed: " Don't worry"
        )
        #expect(trimmedAtStart == "Don’t worry")

        // Leading space missing right after another word is NOT blindly matched.
        let gluedToWord = LiveEdit.matchBeforeCaret(
            beforeCaret: "helloDon't worry",
            typed: " Don't worry"
        )
        #expect(gluedToWord == nil)
    }

    @Test func matchBeforeCaretHealsDroppedApostropheWithoutAllowingLetterOrDigitEdits() {
        // Short contraction where one apostrophe dropped still recovers cleanly.
        let shortMatched = LiveEdit.matchBeforeCaret(
            beforeCaret: "Prefix: dont",
            typed: "don't",
            ownedByAnchor: "dont"
        )
        #expect(shortMatched == "dont")

        // Long dictation with smart quotes and a single dropped apostrophe still reconciles cleanly.
        let prefix = "Existing message. "
        let fieldSpan = "So I’m going to check the pull request and make sure we dont break any of the safety tests"
        let typed = "So I'm going to check the pull request and make sure we don't break any of the safety tests"
        let finalTarget = "So I'm going to check the pull request and make sure we don't break any of the safety tests."

        let anchored = LiveEdit.matchBeforeCaret(
            beforeCaret: prefix + fieldSpan,
            typed: typed,
            ownedByAnchor: fieldSpan
        )
        #expect(anchored == fieldSpan)

        let unanchored = LiveEdit.matchBeforeCaret(
            beforeCaret: prefix + fieldSpan,
            typed: typed,
            ownedByAnchor: nil
        )
        #expect(unanchored == fieldSpan)

        let edit = LiveEdit.reconcileEdit(from: unanchored!, to: finalTarget)
        // Smart apostrophe in "I’m" is preserved without unnecessary deletes; only from "dont" onward is rewritten.
        #expect(applying(edit, to: prefix + fieldSpan) ==
                prefix + "So I’m going to check the pull request and make sure we don't break any of the safety tests.")

        // Extra or substituted letters are NEVER treated as matching drift.
        let letterInsertion = LiveEdit.matchBeforeCaret(
            beforeCaret: "So I'mm going to check the pull request",
            typed: "So I'm going to check the pull request",
            ownedByAnchor: "So I'mm going to check the pull request"
        )
        #expect(letterInsertion == nil)
    }

    @Test func matchBeforeCaretRejectsDeliberateUserEditsToNumbersOrWords() {
        // Astra P1-1: user edited "100" -> "500"; finalization must NOT overwrite it back to "100.".
        #expect(LiveEdit.matchBeforeCaret(
            beforeCaret: "I need 500",
            typed: "I need 100",
            ownedByAnchor: "I need 500"
        ) == nil)
        #expect(LiveEdit.matchBeforeCaret(
            beforeCaret: "Please transfer I need 500",
            typed: "I need 100",
            ownedByAnchor: nil
        ) == nil)

        // Numeric punctuation or sign edits must also be rejected.
        #expect(LiveEdit.matchBeforeCaret(
            beforeCaret: "I need -100",
            typed: "I need 100",
            ownedByAnchor: "I need -100"
        ) == nil)
        #expect(LiveEdit.matchBeforeCaret(
            beforeCaret: "I need 100.5",
            typed: "I need 1005",
            ownedByAnchor: "I need 100.5"
        ) == nil)

        // Deliberate word edit in a longer sentence must not fuzzy-match.
        #expect(LiveEdit.matchBeforeCaret(
            beforeCaret: "Please send the report to Bob tomorrow morning",
            typed: "Please send the report to Rob tomorrow morning",
            ownedByAnchor: "Please send the report to Bob tomorrow morning"
        ) == nil)
    }

    @Test func matchBeforeCaretNeverSwallowsPreSpanTextOnStaleAnchor() {
        // Opus P1-2: stale anchor 3 chars early with a dropped letter in the typed span
        // must NEVER return "abc ..." and erase user's existing text.
        let typed = "please send the report"
        let fieldWithDroppedLetter = "Note abc please snd the report"
        #expect(LiveEdit.matchBeforeCaret(
            beforeCaret: fieldWithDroppedLetter,
            typed: typed,
            ownedByAnchor: "abc please snd the report"
        ) == nil)

        // Even with a dropped apostrophe and a stale anchor including "abc ", only the
        // aligned span is returned — never the pre-span "abc ".
        let matched = LiveEdit.matchBeforeCaret(
            beforeCaret: "Note abc dont worry",
            typed: "don't worry",
            ownedByAnchor: "abc dont worry"
        )
        #expect(matched == "dont worry")

        // Exact typed text after "Note abc " with a stale anchor returns only the typed span.
        let exact = LiveEdit.matchBeforeCaret(
            beforeCaret: "Note abc please send the report",
            typed: typed,
            ownedByAnchor: "abc please send the report"
        )
        #expect(exact == typed)
    }

    @Test func rebindMatcherRefusesShortMidWordAndAmbiguousMatches() {
        // Astra P1-2: dictating "a", then moving focus to another field in the same app
        // containing "data" must NEVER match the trailing "a".
        #expect(LiveEdit.matchBeforeCaretForRebind(
            beforeCaret: "data",
            typed: "a",
            selectionLocation: 4,
            previousAnchor: 3
        ) == nil)
        #expect(LiveEdit.matchBeforeCaretForRebind(
            beforeCaret: "data",
            typed: "a",
            selectionLocation: 4,
            previousAnchor: nil
        ) == nil)

        // Short span without matching anchor is refused even on a word boundary.
        #expect(LiveEdit.matchBeforeCaretForRebind(
            beforeCaret: "foo a",
            typed: "a",
            selectionLocation: 5,
            previousAnchor: nil
        ) == nil)
        #expect(LiveEdit.matchBeforeCaretForRebind(
            beforeCaret: "foo a",
            typed: "a",
            selectionLocation: 5,
            previousAnchor: 0
        ) == nil)
        #expect(LiveEdit.matchBeforeCaretForRebind(
            beforeCaret: "a",
            typed: "a",
            selectionLocation: 1,
            previousAnchor: 5
        ) == nil)
        // Leading space + 1 char does not bypass short-span continuity.
        #expect(LiveEdit.matchBeforeCaretForRebind(
            beforeCaret: "foo a",
            typed: " a",
            selectionLocation: 5,
            previousAnchor: nil
        ) == nil)

        // Mid-word match is refused even for long spans.
        #expect(LiveEdit.matchBeforeCaretForRebind(
            beforeCaret: "helloworld",
            typed: "world",
            selectionLocation: 10,
            previousAnchor: 5
        ) == nil)

        // Punctuation drift is refused on rebind (exact folded matches only).
        #expect(LiveEdit.matchBeforeCaretForRebind(
            beforeCaret: "Prefix: dont worry",
            typed: "don't worry",
            selectionLocation: 18,
            previousAnchor: 8
        ) == nil)

        // Valid rebind cases:
        // 1. Short span at start of field with exact anchor == 0.
        #expect(LiveEdit.matchBeforeCaretForRebind(
            beforeCaret: "a",
            typed: "a",
            selectionLocation: 1,
            previousAnchor: 0
        ) == "a")
        // 2. Short span on word boundary with exact anchor match.
        #expect(LiveEdit.matchBeforeCaretForRebind(
            beforeCaret: "foo a",
            typed: "a",
            selectionLocation: 5,
            previousAnchor: 4
        ) == "a")
        // 3. Longer span (>= 4 chars) with smart punctuation on a word boundary.
        #expect(LiveEdit.matchBeforeCaretForRebind(
            beforeCaret: "Earlier note. Wait… don’t stop",
            typed: "Wait... don't stop",
            selectionLocation: 30,
            previousAnchor: nil
        ) == "Wait… don’t stop")
        // 4. Span containing an internal space on a word boundary.
        #expect(LiveEdit.matchBeforeCaretForRebind(
            beforeCaret: "Note: a b",
            typed: "a b",
            selectionLocation: 9,
            previousAnchor: nil
        ) == "a b")
        // 5. Span starting with Murmur's leading space right after a previous word.
        #expect(LiveEdit.matchBeforeCaretForRebind(
            beforeCaret: "hello world",
            typed: " world",
            selectionLocation: 11,
            previousAnchor: nil
        ) == " world")
    }

    @Test func matchBeforeCaretRejectsMovedCaretOrUnrelatedText() {
        let typed = "Let's schedule the deploy for Friday afternoon"

        // User clicked into the middle of the dictated text.
        #expect(LiveEdit.matchBeforeCaret(
            beforeCaret: "Let's schedule the de",
            typed: typed,
            ownedByAnchor: "Let's schedule the de"
        ) == nil)

        // User clicked into a different paragraph.
        #expect(LiveEdit.matchBeforeCaret(
            beforeCaret: "Dear Alice, thanks for reviewing the document",
            typed: typed,
            ownedByAnchor: nil
        ) == nil)

        // Different sentence that happens to share the trailing word.
        #expect(LiveEdit.matchBeforeCaret(
            beforeCaret: "We finished the migration on Friday afternoon",
            typed: typed,
            ownedByAnchor: nil
        ) == nil)
    }
}
