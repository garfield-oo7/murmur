import AppKit
import ApplicationServices
import Carbon.HIToolbox
import MurmurCore
import os
import Synchronization

/// Which element has focus in an app and whether it is a password field, read while you
/// dictate so the check before writing knows what earlier reads found.
nonisolated enum FocusedField {
    struct Read: @unchecked Sendable { // AXUIElement can be used from any thread.
        let element: AXUIElement
        let subrole: WriteSafety.Subrole
        /// Where the element is, in accessibility coordinates; nil if it isn't a text box.
        let textBox: CGRect?
    }

    private static let axTimeout: Float = 0.2

    /// Reads the focused element of the app with `pid` and its subrole. Each read waits at
    /// most 0.2 s, so run it off the main actor. Nil with secure input on or no focused element.
    ///
    /// Electron apps (T3 Code, Slack) build their accessibility tree only for assistive
    /// apps, and Firefox reports only its window. With `asksForTree`, an Electron app that
    /// reports no focused element is asked to build it (once per process, unless the request
    /// timed out), Firefox is asked for its full tree, and the next read finds the field.
    static func read(pid: pid_t, asksForTree: Bool, includeTextBox: Bool = false) -> Read? {
        if IsSecureEventInputEnabled() {
            note("secure input on (pid \(pid))")
            return nil
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, axTimeout)
        if asksForTree { enhanceFirefox(app, pid: pid) }
        var focused: CFTypeRef?
        let focusedResult = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused)
        guard focusedResult == .success, let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else {
            if asksForTree, !accessibilityRequested.withLock({ $0.contains(pid) }),
               AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue) != .cannotComplete {
                accessibilityRequested.withLock { _ = $0.insert(pid) }
            }
            note("no focused element in pid \(pid) (AX error \(focusedResult.rawValue))")
            return nil
        }
        let element = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(element, axTimeout)
        var value: CFTypeRef?
        let subrole = WriteSafety.Subrole(AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &value),
                                          subrole: value as? String)
        if subrole == .secure {
            // Whether password fields turn Secure Event Input on, which is checked first.
            note("pid \(pid): password field, secure input \(IsSecureEventInputEnabled() ? "on" : "off")")
        } else {
            note("pid \(pid): \(subrole)")
        }
        return Read(element: element, subrole: subrole,
                    textBox: includeTextBox && subrole != .secure ? textBox(of: element) : nil)
    }

    private static let textRoles: Set<String> = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole]

    private static func textBox(of element: AXUIElement) -> CGRect? {
        let names = [kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute] as CFArray
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, names, [], &values) == .success,
              let values = values as? [CFTypeRef], values.count == 3,
              let role = values[0] as? String, textRoles.contains(role),
              CFGetTypeID(values[1]) == AXValueGetTypeID(), CFGetTypeID(values[2]) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(values[1] as! AXValue, .cgPoint, &origin),
              AXValueGetValue(values[2] as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    /// Firefox reports only its window as focused until an assistive app asks for its full
    /// tree, once per process.
    private static func enhanceFirefox(_ app: AXUIElement, pid: pid_t) {
        guard !enhanceChecked.withLock({ $0.contains(pid) }) else { return }
        guard NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "org.mozilla.firefox" else {
            enhanceChecked.withLock { _ = $0.insert(pid) }
            return
        }
        // Known side effect: some apps animate window moves differently while this is on.
        let result = AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        log.notice("focus: asked Firefox (pid \(pid)) for its accessibility tree: AX error \(result.rawValue)")
        if result != .cannotComplete { enhanceChecked.withLock { _ = $0.insert(pid) } }
    }

    /// Processes already checked for `enhanceFirefox`.
    private static let enhanceChecked = Mutex<Set<pid_t>>([])

    private static let accessibilityRequested = Mutex<Set<pid_t>>([])

    /// Logs what the reads find when it changes.
    private static func note(_ message: String) {
        let changed = lastNote.withLock { last in
            defer { last = message }
            return last != message
        }
        if changed { log.notice("focus: \(message, privacy: .public)") }
    }

    private static let lastNote = Mutex("")
    private static let log = Logger(subsystem: "io.github.garfield-oo7.Murmur", category: "anchor")
}
