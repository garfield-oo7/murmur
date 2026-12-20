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

    @Test func matchBeforeCaretHealsContractionAndBackspaceDriftAndReconcilesCleanly() {
        // Short anchored contraction where one apostrophe dropped.
        let shortMatched = LiveEdit.matchBeforeCaret(
            beforeCaret: "Prefix: dont",
            typed: "don't",
            ownedByAnchor: "dont"
        )
        #expect(shortMatched == "dont")

        // Long dictation with two separate localized contraction/backspace glitches.
        let prefix = "Existing message. "
        let fieldSpan = "So I'mm going to check the pull request and make sure we dont break any of the safety tests"
        let typed = "So I'm going to check the pull request and make sure we don't break any of the safety tests"
        let finalTarget = "So I'm going to check the pull request and make sure we don't break any of the safety tests."

        let anchored = LiveEdit.matchBeforeCaret(
            beforeCaret: prefix + fieldSpan,
            typed: typed,
            ownedByAnchor: fieldSpan
        )
        #expect(anchored == fieldSpan)

        // Same recovery without an anchor (e.g. after Electron AX element rebind).
        let unanchored = LiveEdit.matchBeforeCaret(
            beforeCaret: prefix + fieldSpan,
            typed: typed,
            ownedByAnchor: nil
        )
        #expect(unanchored == fieldSpan)

        let edit = LiveEdit.reconcileEdit(from: unanchored!, to: finalTarget)
        #expect(applying(edit, to: prefix + fieldSpan) == prefix + finalTarget)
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
