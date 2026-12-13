import AppKit
import ApplicationServices
import Carbon.HIToolbox
import MurmurCore
import os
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
    /// Not read yet, or the read couldn't tell which element has focus, whether it is a
    /// password field, or (for an element that isn't one) where it is.
    case unknown

    /// The case name without coordinates, for the log.
    var kind: String {
        switch self {
        case .caret: "caret"
        case .field: "field"
        case .secure: "secure"
        case .noField: "noField"
        case .unknown: "unknown"
        }
    }

    /// One read: the anchor, and the focused element if the app named it.
    struct Read: @unchecked Sendable { // AXUIElement can be used from any thread.
        let anchor: TextAnchor
        let element: AXUIElement?
    }

    /// Reads the focused element of the app with `pid` through the Accessibility API. Each
    /// call waits at most 0.25 s, so run it off the main actor. With `secureOnly`, it only
    /// tells a password field from anything else.
    ///
    /// A read that fails without saying there is no focused element or no subrole ends in
    /// `.unknown` with no element, since it may be a password field. A timeout on the subrole,
    /// or on the position, size or role of an element that isn't a password field, ends in
    /// `.unknown` with the element, so a field already checked keeps its anchor. A failed
    /// caret read falls back to the field.
    ///
    /// Electron apps (T3 Code, Slack) build their accessibility tree only for assistive
    /// apps. Unless `secureOnly`, an app that reports no focused element is asked to build it
    /// (once per process, unless the request timed out), and the next read finds the field.
    static func resolve(pid: pid_t, primaryScreenHeight: CGFloat, secureOnly: Bool) -> Read {
        if IsSecureEventInputEnabled() { return Read(anchor: .secure, element: nil) }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var focused: CFTypeRef?
        let focusedResult = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused)
        guard focusedResult == .success, let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else {
            if !secureOnly, !accessibilityRequested.withLock({ $0.contains(pid) }),
               AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue) != .cannotComplete {
                accessibilityRequested.withLock { _ = $0.insert(pid) }
            }
            let noFocus = [.success, .noValue, .attributeUnsupported].contains(focusedResult)
            note("no focused element in pid \(pid) (AX error \(focusedResult.rawValue))")
            return Read(anchor: noFocus ? .noField : .unknown, element: nil)
        }
        let element = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.25)
        var subrole: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole) {
        case .success where subrole as? String == kAXSecureTextFieldSubrole: return Read(anchor: .secure, element: element)
        case .success, .noValue, .attributeUnsupported: break
        case .cannotComplete: return Read(anchor: .unknown, element: element)
        default: return Read(anchor: .unknown, element: nil)
        }
        if secureOnly { return Read(anchor: .noField, element: element) }
        let anchor = (try? geometry(of: element, primaryScreenHeight: primaryScreenHeight)) ?? .unknown
        var role: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
        note("pid \(pid): \(role as? String ?? "?") → \(anchor.kind)")
        return Read(anchor: anchor, element: element)
    }

    private static func geometry(of element: AXUIElement, primaryScreenHeight: CGFloat) throws -> TextAnchor {
        guard let origin = value(try attribute(kAXPositionAttribute, of: element), .cgPoint, CGPoint.zero),
              let size = value(try attribute(kAXSizeAttribute, of: element), .cgSize, CGSize.zero),
              size.width > 0, size.height > 0 else { return .noField }
        let field = CGRect(origin: origin, size: size)
        func appKit(_ rect: CGRect) -> CGRect {
            CaretPanelLayout.appKitRect(fromAccessibility: rect, primaryScreenHeight: primaryScreenHeight)
        }

        if var range = value(try? attribute(kAXSelectedTextRangeAttribute, of: element), .cfRange, CFRange()) {
            // At an empty caret, the character before it: Chromium returns no height for an
            // empty range.
            if range.length == 0, range.location > 0 { range = CFRange(location: range.location - 1, length: 1) }
            var bounds: CFTypeRef?
            if let rangeValue = AXValueCreate(.cfRange, &range),
               AXUIElementCopyParameterizedAttributeValue(
                   element, kAXBoundsForRangeParameterizedAttribute as CFString, rangeValue, &bounds) == .success,
               let caret = value(bounds, .cgRect, CGRect.zero), caret.height > 0,
               field.insetBy(dx: -2, dy: -2).contains(caret) {
                return .caret(appKit(caret), field: appKit(field))
            }
        }
        return try isTextInput(element) ? .field(appKit(field)) : .noField
    }

    private static let accessibilityRequested = Mutex<Set<pid_t>>([])

    /// Logs what the reads find when it changes, to see why live text lands where it does.
    private static func note(_ message: String) {
        let changed = lastNote.withLock { last in
            defer { last = message }
            return last != message
        }
        if changed { log.notice("anchor: \(message, privacy: .public)") }
    }

    private static let lastNote = Mutex("")
    private static let log = Logger(subsystem: "io.github.garfield-oo7.Murmur", category: "anchor")

    private static func isTextInput(_ element: AXUIElement) throws -> Bool {
        guard let role = try attribute(kAXRoleAttribute, of: element) as? String else { return false }
        if [kAXTextAreaRole, kAXTextFieldRole, kAXComboBoxRole].contains(role) { return true }
        // An editable web page (contenteditable body or designMode).
        var settable: DarwinBoolean = false
        return role == "AXWebArea"
            && AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success
            && settable.boolValue
    }

    private struct NoAnswer: Error {}

    /// The attribute's value, or nil if the read failed. Throws `NoAnswer` if the app didn't
    /// answer in time.
    private static func attribute(_ name: String, of element: AXUIElement) throws -> CFTypeRef? {
        var value: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, name as CFString, &value) {
        case .success: return value
        case .cannotComplete: throw NoAnswer()
        default: return nil
        }
    }

    private static func value<T: BitwiseCopyable>(_ ref: CFTypeRef?, _ type: AXValueType, _ initial: T) -> T? {
        guard let ref, CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        var result = initial
        return AXValueGetValue(ref as! AXValue, type, &result) ? result : nil
    }
}
