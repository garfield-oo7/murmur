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
    /// No text field found.
    case none

    /// Reads the focused element of the app with `pid` through the Accessibility API. Each
    /// call waits at most 0.25 s, so run it off the main actor.
    ///
    /// Electron apps (T3 Code, Slack) build their accessibility tree only for assistive
    /// apps. With `enablingAccessibility`, an app that reports no focused element is asked
    /// to build it (once per process), and the next read finds the field.
    static func resolve(pid: pid_t, primaryScreenHeight: CGFloat, enablingAccessibility: Bool) -> TextAnchor {
        if IsSecureEventInputEnabled() { return .secure }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        guard let focused = attribute(kAXFocusedUIElementAttribute, of: app),
              CFGetTypeID(focused) == AXUIElementGetTypeID() else {
            if enablingAccessibility, accessibilityRequested.withLock({ $0.insert(pid).inserted }) {
                AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            }
            return .none
        }
        let element = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.25)
        if attribute(kAXSubroleAttribute, of: element) as? String == kAXSecureTextFieldSubrole { return .secure }

        guard let origin = value(attribute(kAXPositionAttribute, of: element), .cgPoint, CGPoint.zero),
              let size = value(attribute(kAXSizeAttribute, of: element), .cgSize, CGSize.zero),
              size.width > 0, size.height > 0 else { return .none }
        let field = CGRect(origin: origin, size: size)
        func appKit(_ rect: CGRect) -> CGRect {
            CaretPanelLayout.appKitRect(fromAccessibility: rect, primaryScreenHeight: primaryScreenHeight)
        }

        if var range = value(attribute(kAXSelectedTextRangeAttribute, of: element), .cfRange, CFRange()) {
            // At an empty caret, the character before it: Chromium returns no height for an
            // empty range.
            if range.length == 0, range.location > 0 { range = CFRange(location: range.location - 1, length: 1) }
            var bounds: CFTypeRef?
            if let rangeValue = AXValueCreate(.cfRange, &range),
               AXUIElementCopyParameterizedAttributeValue(element, kAXBoundsForRangeParameterizedAttribute as CFString,
                                                          rangeValue, &bounds) == .success,
               let caret = value(bounds, .cgRect, CGRect.zero), caret.height > 0,
               field.insetBy(dx: -2, dy: -2).contains(caret) {
                return .caret(appKit(caret), field: appKit(field))
            }
        }
        return isTextInput(element) ? .field(appKit(field)) : .none
    }

    private static let accessibilityRequested = Mutex<Set<pid_t>>([])

    private static func isTextInput(_ element: AXUIElement) -> Bool {
        guard let role = attribute(kAXRoleAttribute, of: element) as? String else { return false }
        if [kAXTextAreaRole, kAXTextFieldRole, kAXComboBoxRole].contains(role) { return true }
        // An editable web page (contenteditable body or designMode).
        var settable: DarwinBoolean = false
        return role == "AXWebArea"
            && AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success
            && settable.boolValue
    }

    private static func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func value<T: BitwiseCopyable>(_ ref: CFTypeRef?, _ type: AXValueType, _ initial: T) -> T? {
        guard let ref, CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        var result = initial
        return AXValueGetValue(ref as! AXValue, type, &result) ? result : nil
    }
}
