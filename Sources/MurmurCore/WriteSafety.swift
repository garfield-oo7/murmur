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
        var element: Element? {
            if case .element(let element, _) = self { element } else { nil }
        }

        /// The subrole read's answer, if it completed.
        var verdict: Verdict<Element>? {
            switch self {
            case .element(let element, .secure): Verdict(element: element, secure: true)
            case .element(let element, .notSecure): Verdict(element: element, secure: false)
            default: nil
            }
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

        public init(element: Element, secure: Bool) {
            self.element = element
            self.secure = secure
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

    /// A completed "not a password field" (a subrole that isn't secure, or none, or no
    /// focused element at all, as today) writes. When the subrole read fails, a completed read
    /// during the hold about the same field decides; without one, only a timeout refuses.
    public static func decide<Element>(_ reads: Reads<Element>, verdict: Verdict<Element>?) -> Decision {
        switch reads {
        case .noElement(let error):
            return answered(error) ? .write : .refuse(.unconfirmedField)
        case .element(_, .secure):
            return .refuse(.passwordField)
        case .element(_, .notSecure):
            return .write
        case .element(let element, .failed(let error)):
            if let verdict, verdict.element == element { return verdict.secure ? .refuse(.passwordField) : .write }
            return answered(error) ? .write : .refuse(.unconfirmedField)
        }
    }

    /// What the checks right before writing settled on.
    public enum Check<App, Element: Equatable> {
        /// Write `text` (with its leading space) into `element` of `app`, the last ones read.
        case write(app: App?, element: Element?, text: String)
        /// Don't write; `reads` are the reads that decided it.
        case refuse(Refusal, reads: Reads<Element>)
    }

    /// The checks right before writing. Reads the front app's focused element and decides on
    /// it; for one that may be written to, works out the leading space (`spaced`), then reads
    /// the focus again so the last read before the write is of who has focus. If the app or the
    /// element changed meanwhile, the space is dropped and the checks start over for the new
    /// one; a second change refuses. Each decision takes `verdict` as it is once its read is back.
    public nonisolated(nonsending) static func check<App: Equatable, Element: Equatable>(
        frontmost: () -> App?,
        focus: nonisolated(nonsending) (App?) async -> Reads<Element>,
        spaced: nonisolated(nonsending) (Element?) async -> String,
        verdict: () -> Verdict<Element>?
    ) async -> Check<App, Element> {
        var last: Reads<Element> = .noElement(.noValue)
        for _ in 0..<2 {
            let app = frontmost()
            let reads = await focus(app)
            let held = verdict()
            if case .refuse(let refusal) = decide(reads, verdict: held) { return .refuse(refusal, reads: reads) }
            let text = await spaced(reads.element)
            last = await focus(app)
            guard frontmost() == app, last.element == reads.element else { continue }
            // The newest answer: the hold's if it came during these reads, else the first read's if it completed.
            let now = verdict()
            switch decide(last, verdict: now != held ? now : reads.verdict ?? now) {
            case .write: return .write(app: app, element: reads.element, text: text)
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
