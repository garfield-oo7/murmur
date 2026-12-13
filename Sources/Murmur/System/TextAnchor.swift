import AppKit
import ApplicationServices
import Carbon.HIToolbox
import MurmurCore
import Synchronization

/// Where the text being dictated into is on screen, in AppKit screen coordinates.
nonisolated enum TextAnchor: Equatable, Sendable {
    /// The selection or the character before the caret, inside its text field.
    case caret(CGRect, field: CGRect)
    /// A text field whose caret position can't be read.
    case field(CGRect)
    /// A password field, or secure input is on: show no words anywhere.
    case secure
    /// No text field found, or not looked for (`secureOnly`).
    case noField
    /// Not read yet, or the app didn't answer in time.
    case unknown

    /// Reads the focused element of the app with `pid` through the Accessibility API. Each
    /// call waits at most 0.25 s, so run it off the main actor. With `secureOnly`, it only
    /// tells a password field from anything else.
    ///
    /// Electron apps (T3 Code, Slack) build their accessibility tree only for assistive
    /// apps. Unless `secureOnly`, an app that reports no focused element is asked to build it
    /// (until it says yes, once per process), and the next read finds the field.
    static func resolve(pid: pid_t, primaryScreenHeight: CGFloat, secureOnly: Bool) -> TextAnchor {
        if IsSecureEventInputEnabled() { return .secure }
        return (try? read(pid: pid, primaryScreenHeight: primaryScreenHeight, secureOnly: secureOnly)) ?? .unknown
    }

    private static func read(pid: pid_t, primaryScreenHeight: CGFloat, secureOnly: Bool) throws -> TextAnchor {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        let focused = Result { try attribute(kAXFocusedUIElementAttribute, of: app) }
        guard case .success(let focused?) = focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else {
            if !secureOnly, !accessibilityRequested.withLock({ $0.contains(pid) }),
               AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success {
                accessibilityRequested.withLock { _ = $0.insert(pid) }
            }
            _ = try focused.get()
            return .noField
        }
        let element = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.25)
        if try attribute(kAXSubroleAttribute, of: element) as? String == kAXSecureTextFieldSubrole { return .secure }
        if secureOnly { return .noField }

        guard let origin = try value(attribute(kAXPositionAttribute, of: element), .cgPoint, CGPoint.zero),
              let size = try value(attribute(kAXSizeAttribute, of: element), .cgSize, CGSize.zero),
              size.width > 0, size.height > 0 else { return .noField }
        let field = CGRect(origin: origin, size: size)
        func appKit(_ rect: CGRect) -> CGRect {
            CaretPanelLayout.appKitRect(fromAccessibility: rect, primaryScreenHeight: primaryScreenHeight)
        }

        if var range = try value(attribute(kAXSelectedTextRangeAttribute, of: element), .cfRange, CFRange()) {
            // At an empty caret, the character before it: Chromium returns no height for an
            // empty range.
            if range.length == 0, range.location > 0 { range = CFRange(location: range.location - 1, length: 1) }
            var bounds: CFTypeRef?
            if let rangeValue = AXValueCreate(.cfRange, &range),
               try succeeded(AXUIElementCopyParameterizedAttributeValue(
                   element, kAXBoundsForRangeParameterizedAttribute as CFString, rangeValue, &bounds)),
               let caret = value(bounds, .cgRect, CGRect.zero), caret.height > 0,
               field.insetBy(dx: -2, dy: -2).contains(caret) {
                return .caret(appKit(caret), field: appKit(field))
            }
        }
        return try isTextInput(element) ? .field(appKit(field)) : .noField
    }

    private static let accessibilityRequested = Mutex<Set<pid_t>>([])

    private static func isTextInput(_ element: AXUIElement) throws -> Bool {
        guard let role = try attribute(kAXRoleAttribute, of: element) as? String else { return false }
        if [kAXTextAreaRole, kAXTextFieldRole, kAXComboBoxRole].contains(role) { return true }
        // An editable web page (contenteditable body or designMode).
        var settable: DarwinBoolean = false
        return try role == "AXWebArea"
            && succeeded(AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable))
            && settable.boolValue
    }

    /// The app didn't answer within the timeout: whether there is a field is unknown.
    private struct NoAnswer: Error {}

    /// Whether the call succeeded. Throws if the app didn't answer, so a busy app isn't taken
    /// for one without a text field.
    private static func succeeded(_ result: AXError) throws -> Bool {
        if result == .cannotComplete { throw NoAnswer() }
        return result == .success
    }

    private static func attribute(_ name: String, of element: AXUIElement) throws -> CFTypeRef? {
        var value: CFTypeRef?
        return try succeeded(AXUIElementCopyAttributeValue(element, name as CFString, &value)) ? value : nil
    }

    private static func value<T: BitwiseCopyable>(_ ref: CFTypeRef?, _ type: AXValueType, _ initial: T) -> T? {
        guard let ref, CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        var result = initial
        return AXValueGetValue(ref as! AXValue, type, &result) ? result : nil
    }
}
