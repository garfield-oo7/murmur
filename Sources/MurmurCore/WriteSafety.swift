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
    /// focused element at all, as today) writes. A read that didn't answer writes only into
    /// the very field a completed read during the hold found not secure.
    public static func decide<Element>(_ reads: Reads<Element>, verdict: Verdict<Element>?) -> Decision {
        switch reads {
        case .noElement(let error):
            return answered(error) ? .write : .refuse(.unconfirmedField)
        case .element(_, .secure):
            return .refuse(.passwordField)
        case .element(_, .notSecure):
            return .write
        case .element(let element, .failed(let error)):
            if answered(error) { return .write }
            guard let verdict, verdict.element == element else { return .refuse(.unconfirmedField) }
            return verdict.secure ? .refuse(.passwordField) : .write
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

    /// Whether a failed read still answered: the app says the attribute has no value or
    /// isn't supported. Any other failure, a timeout above all, leaves the question open.
    static func answered(_ error: AXError) -> Bool {
        switch error {
        case .success, .noValue, .attributeUnsupported: true
        case .cannotComplete, .failure, .illegalArgument, .invalidUIElement, .invalidUIElementObserver,
             .actionUnsupported, .notificationUnsupported, .notImplemented, .notificationAlreadyRegistered,
             .notificationNotRegistered, .apiDisabled, .parameterizedAttributeUnsupported, .notEnoughPrecision: false
        @unknown default: false
        }
    }
}

extension WriteSafety.Reads: Sendable where Element: Sendable {}
extension WriteSafety.Verdict: Sendable where Element: Sendable {}
