import ApplicationServices

/// Whether the dictated text may be written into the focused field, decided from the
/// Accessibility reads made right before writing and the last answer from the hold.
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

        /// The subrole read's answer, if it completed.
        var answer: Answer<Element>? {
            switch self {
            case .element(let element, .secure): (element, true)
            case .element(let element, .notSecure): (element, false)
            default: nil
            }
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
    }

    /// The last subrole read that completed during the hold, about `element`.
    public struct Verdict<Element: Equatable>: Equatable {
        public var element: Element
        public var secure: Bool
        /// Counts up with each completed read, so a repeated answer still shows as a new one.
        public var stamp: Int

        public init(element: Element, secure: Bool, stamp: Int) {
            self.element = element
            self.secure = secure
            self.stamp = stamp
        }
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

    /// A completed answer on whether `element` is a password field.
    public typealias Answer<Element> = (element: Element, secure: Bool)

    /// With no focused element, any answer but a timeout writes (as today). A completed secure
    /// read refuses. Otherwise the newest of `answers` about the field decides (the read's own
    /// included); without one, a failed subrole read writes unless it timed out.
    public static func decide<Element>(_ reads: Reads<Element>, answers: [Answer<Element>]) -> Decision {
        switch reads {
        case .noElement(let error):
            return answered(error) ? .write : .refuse(.unconfirmedField)
        case .element(_, .secure):
            return .refuse(.passwordField)
        case .element(let element, let subrole):
            if let newest = answers.last(where: { $0.element == element }) ?? reads.answer {
                return newest.secure ? .refuse(.passwordField) : .write
            }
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
    /// checks start over; a second change refuses. Every completed answer, from these reads or
    /// the hold (`verdict`, new when its stamp is), counts in the order it came in: the newest
    /// one about the field decides. The hold's read may have asked before these did, so its
    /// "not secure" counts only for a field these reads have no answer about.
    public nonisolated(nonsending) static func check<App: Equatable, Element: Equatable>(
        frontmost: () -> App?,
        focused: nonisolated(nonsending) (App?) async -> Focus<Element>,
        subrole: nonisolated(nonsending) (Element) async -> Subrole,
        spaced: nonisolated(nonsending) (Element?) async -> String,
        verdict: () -> Verdict<Element>?,
        moved: (_ from: (app: App?, focus: Focus<Element>), _ to: (app: App?, focus: Focus<Element>)) -> Void
    ) async -> Check<App, Element> {
        var answers: [Answer<Element>] = []
        var readFields: [Element] = []
        var stamp: Int?
        func takeHold() {
            guard let held = verdict(), held.stamp != stamp else { return }
            stamp = held.stamp
            if held.secure || !readFields.contains(held.element) { answers.append((held.element, held.secure)) }
        }
        /// The focused field's subrole; a hold answer that came while it was out counts as older.
        nonisolated(nonsending) func read(_ focus: Focus<Element>) async -> Reads<Element> {
            switch focus {
            case .noElement(let error):
                return .noElement(error)
            case .element(let element):
                let reads = Reads.element(element, await subrole(element))
                takeHold()
                if let answer = reads.answer {
                    answers.append(answer)
                    readFields.append(element)
                }
                return reads
            }
        }

        takeHold()
        var last: Reads<Element> = .noElement(.noValue)
        for _ in 0..<2 {
            let app = frontmost()
            let focus = await focused(app)
            let first = await read(focus)
            if case .refuse(let refusal) = decide(first, answers: answers) { return .refuse(refusal, reads: first) }
            let text = await spaced(focus.element)
            last = await read(focus)
            let now = await focused(app)
            takeHold()
            let front = frontmost()
            // A field that just answered "password field" is refused even if focus then moved or
            // stopped answering: only a field that may be written to is worth a retry.
            if case .refuse(.passwordField) = decide(last, answers: answers) { return .refuse(.passwordField, reads: last) }
            guard front == app, now.element == focus.element else {
                moved((app, focus), (front, now))
                continue
            }
            if case .noElement(let error) = now { last = .noElement(error) }
            switch decide(last, answers: answers) {
            case .write:
                // With no field to name, a field last known as a password field may still have focus.
                if focus.element == nil, newestIsSecure(for: answers) { return .refuse(.passwordField, reads: last) }
                return .write(app: app, element: focus.element, text: text)
            case .refuse(let refusal): return .refuse(refusal, reads: last)
            }
        }
        return .refuse(.unconfirmedField, reads: last)
    }

    /// Whether any field's newest answer says it is a password field.
    private static func newestIsSecure<Element: Equatable>(for answers: [Answer<Element>]) -> Bool {
        answers.indices.contains { index in
            answers[index].secure && !answers[(index + 1)...].contains { $0.element == answers[index].element }
        }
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
extension WriteSafety.Verdict: Sendable where Element: Sendable {}
extension WriteSafety.Focus: Sendable where Element: Sendable {}
