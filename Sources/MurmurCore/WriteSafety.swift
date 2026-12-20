import ApplicationServices

/// Whether the dictated text may be written into the focused field, decided from the
/// Accessibility reads made right before writing and every answer this dictation got.
public enum WriteSafety {
    /// What the reads right before writing found.
    public enum Reads<Element: Equatable>: Equatable {
        /// The focused-element read failed with this error, after its one retry. `.success`:
        /// it answered with something that isn't an element.
        case noElement(AXError)
        /// The app named the focused element, and its subrole read found this.
        case element(Element, Subrole)

        /// The focused element, nil when the app named none.
        public var element: Element? {
            if case .element(let element, _) = self { element } else { nil }
        }
    }

    /// Who has focus in an app.
    public enum Focus<Element: Equatable>: Equatable {
        case element(Element)
        /// The focused-element read failed with this error, after its one retry. `.success`:
        /// it answered with something that isn't an element.
        case noElement(AXError)

        public var element: Element? {
            if case .element(let element) = self { element } else { nil }
        }
    }

    public enum Subrole: Equatable, Sendable {
        case secure
        case notSecure
        case failed(AXError)

        /// A subrole read's result and the subrole it found. Only a read that succeeded answers;
        /// a field with no subrole (`.noValue`, `.attributeUnsupported`) says nothing either way.
        public init(_ result: AXError, subrole: String?) {
            guard result == .success else { self = .failed(result); return }
            self = subrole == kAXSecureTextFieldSubrole ? .secure : .notSecure
        }
    }

    /// The newest answer about each field this dictation read, from the hold and the checks
    /// before writing alike, on whether it is a password field.
    public final class Evidence<Element: Equatable> {
        /// One per field: its newest answer.
        private var answers: [(element: Element, secure: Bool)] = []

        public init() {}

        /// A subrole read about `element`. Only a completed one replaces what was known.
        public func record(_ subrole: Subrole, about element: Element) {
            let secure: Bool
            switch subrole {
            case .secure: secure = true
            case .notSecure: secure = false
            case .failed: return
            }
            answers.removeAll { $0.element == element }
            answers.append((element, secure))
        }

        /// The newest answer about `element`, nil without one.
        func secure(_ element: Element) -> Bool? {
            answers.first { $0.element == element }?.secure
        }

        /// Whether any field's newest answer says it is a password field.
        public var anySecure: Bool { answers.contains { $0.secure } }
    }

    public enum Decision: Equatable, Sendable {
        case write
        case refuse(Refusal)
    }

    public enum Refusal: Equatable, Sendable {
        case passwordField
        /// The app didn't answer, and no read during the hold vouches for the field.
        case unconfirmedField
    }

    /// With no focused element, any answer but a timeout writes (as today). A completed secure
    /// read refuses. Otherwise the newest answer about the field decides (the read's own once
    /// recorded); without one, a failed subrole read writes unless it timed out.
    public static func decide<Element>(_ reads: Reads<Element>, evidence: Evidence<Element>) -> Decision {
        switch reads {
        case .noElement(let error):
            return answered(error) ? .write : .refuse(.unconfirmedField)
        case .element(_, .secure):
            return .refuse(.passwordField)
        case .element(let element, let subrole):
            if let secure = evidence.secure(element) { return secure ? .refuse(.passwordField) : .write }
            guard case .failed(let error) = subrole, !answered(error) else { return .write }
            return .refuse(.unconfirmedField)
        }
    }

    /// What the checks right before writing settled on.
    public enum Check<App, Element: Equatable> {
        /// Write `text` (with its leading space) into `element` of `app`, the last ones read.
        case write(app: App?, element: Element?, text: String)
        /// Don't write; `reads` are the reads that decided it.
        case refuse(Refusal, reads: Reads<Element>)
    }

    /// The checks right before writing. Reads who has focus in the front app and whether that
    /// field is a password field, and decides; for a field that may be written to, works out the
    /// leading space (`spaced`), reads the field's subrole again, and last reads who has focus,
    /// which must still be that field in that app. If not (`moved`), the space is dropped and the
    /// checks start over; a second change refuses. These reads go into `evidence`, which the
    /// hold's reads keep adding to meanwhile: the newest answer about the field decides. A
    /// secure read of the field refuses at once, so no older "not secure" can outrank it.
    public nonisolated(nonsending) static func check<App: Equatable, Element: Equatable>(
        frontmost: () -> App?,
        focused: nonisolated(nonsending) (App?) async -> Focus<Element>,
        subrole: nonisolated(nonsending) (Element) async -> Subrole,
        spaced: nonisolated(nonsending) (Element?) async -> String,
        evidence: Evidence<Element>,
        moved: (_ from: (app: App?, focus: Focus<Element>), _ to: (app: App?, focus: Focus<Element>)) -> Void
    ) async -> Check<App, Element> {
        nonisolated(nonsending) func read(_ focus: Focus<Element>) async -> Reads<Element> {
            switch focus {
            case .noElement(let error):
                return .noElement(error)
            case .element(let element):
                let answer = await subrole(element)
                evidence.record(answer, about: element)
                return .element(element, answer)
            }
        }

        var last: Reads<Element> = .noElement(.noValue)
        for _ in 0..<2 {
            let app = frontmost()
            let focus = await focused(app)
            let first = await read(focus)
            if case .refuse(let refusal) = decide(first, evidence: evidence) { return .refuse(refusal, reads: first) }
            let text = await spaced(focus.element)
            last = await read(focus)
            let now = await focused(app)
            let front = frontmost()
            // A field that just answered "password field" is refused even if focus then moved or
            // stopped answering: only a field that may be written to is worth a retry.
            if case .refuse(.passwordField) = decide(last, evidence: evidence) { return .refuse(.passwordField, reads: last) }
            guard front == app, now.element == focus.element else {
                moved((app, focus), (front, now))
                continue
            }
            if case .noElement(let error) = now { last = .noElement(error) }
            switch decide(last, evidence: evidence) {
            case .write:
                // With no field to name, a field last known as a password field may still have focus.
                if focus.element == nil, evidence.anySecure { return .refuse(.passwordField, reads: last) }
                return .write(app: app, element: focus.element, text: text)
            case .refuse(let refusal): return .refuse(refusal, reads: last)
            }
        }
        return .refuse(.unconfirmedField, reads: last)
    }

    /// Whether typing may go on with the next chunk: the field checked before the first
    /// chunk (nil: the app said no element had focus) still has focus and isn't a password
    /// field. The caller also stops when the frontmost app changes.
    public static func mayKeepTyping<Element>(into checked: Element?, now: Reads<Element>) -> Bool {
        switch (checked, now) {
        case (let checked?, .element(let element, let subrole)):
            guard element == checked else { return false }
            if case .failed(let error) = subrole { return answered(error) }
            return subrole == .notSecure
        case (nil, .noElement(let error)):
            return answered(error)
        case (_?, .noElement), (nil, .element):
            return false
        }
    }

    /// Whether live typing may re-bind from `previous` to a regenerated `replacement` element
    /// in the same app (e.g. Electron/Chromium rebuilding its composer AX node while text
    /// grows), instead of abandoning the dictation.
    ///
    /// Preserves all password-field guarantees:
    /// - Must stay in the same app (`sameApp`) with a distinct replacement element.
    /// - `textBeforeCaretMatches` must be true (proving the new element holds Murmur's typed
    ///   text right before the caret, distinguishing DOM re-renders from real focus jumps).
    /// - No field seen in this dictation may currently be known as a password field.
    /// - `replacement`'s own subrole must not be `.secure` and must not have timed out.
    public static func mayRebind<Element: Equatable>(
        from previous: Element,
        to replacement: Element,
        sameApp: Bool,
        subrole: Subrole,
        evidence: Evidence<Element>,
        textBeforeCaretMatches: Bool
    ) -> Bool {
        guard sameApp, replacement != previous, textBeforeCaretMatches else { return false }
        guard !evidence.anySecure else { return false }
        if case .secure = subrole { return false }
        if case .failed(let error) = subrole, !answered(error) { return false }
        if evidence.secure(replacement) == true { return false }
        return true
    }

    /// Whether a same-PID rebind has enough continuity to avoid matching unrelated short text
    /// in another field of the same app. Requires either a distinctive typed span (`>= 4`
    /// non-whitespace-trimmed characters or an internal space) or an exact UTF-16 anchor match
    /// (including `previousAnchor == 0` when the field begins with the matched span).
    public static func hasRebindContinuity(
        typed: String,
        matchedAnchor: Int,
        previousAnchor: Int?
    ) -> Bool {
        let core = typed.trimmingCharacters(in: .whitespaces)
        guard !core.isEmpty else { return false }
        if core.count >= 4 || core.contains(" ") { return true }
        guard let previousAnchor, previousAnchor == matchedAnchor else { return false }
        return true
    }

    public enum ClipboardStep: Equatable, Sendable {
        case write
        /// Something was copied since the snapshot: take a new one and check again.
        case snapshotAgain
        /// It changed again: leave the clipboard as the user has it.
        case leaveIt
    }

    /// Right before pasting, whether the clipboard changed since it was saved, and whether
    /// this is the second try.
    public static func clipboardStep(changed: Bool, retried: Bool) -> ClipboardStep {
        !changed ? .write : retried ? .leaveIt : .snapshotAgain
    }

    /// Whether a failed read still answered. Only a timeout leaves the question open: apps
    /// without Accessibility support fail every read with other errors and are pasted into
    /// today, so those keep writing (a real password field turns Secure Event Input on, which
    /// is checked right before the paste).
    static func answered(_ error: AXError) -> Bool {
        error != .cannotComplete
    }
}

extension WriteSafety.Reads: Sendable where Element: Sendable {}
extension WriteSafety.Focus: Sendable where Element: Sendable {}
