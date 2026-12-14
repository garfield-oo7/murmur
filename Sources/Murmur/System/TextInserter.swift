import AppKit
import ApplicationServices
import Carbon.HIToolbox
import MurmurCore
import os

/// Puts dictated text at the text cursor of the frontmost app.
///
/// Default: swap the clipboard, synthesize ⌘V, restore the clipboard. That works almost
/// everywhere (native, Electron, browsers, terminals). Alternatives for apps where
/// pasting misbehaves: typing the characters, or setting the focused element's selected
/// text through the Accessibility API. All three need the Accessibility permission.
enum TextInserter {
    enum Method: String, CaseIterable, Identifiable {
        case paste, type, accessibility
        var id: String { rawValue }
        var title: String {
            switch self {
            case .paste: "Paste (recommended)"
            case .type: "Type characters"
            case .accessibility: "Accessibility API"
            }
        }
    }

    enum Failure: Error, LocalizedError {
        case notTrusted
        case secureInput
        case passwordField
        case unconfirmedField
        case clipboardChanged
        case stoppedTyping(after: Int)
        case accessibilityRejected(AXError)
        case accessibilityNoAnswer

        var errorDescription: String? {
            switch self {
            case .notTrusted: "Murmur needs Accessibility access to type into other apps."
            case .secureInput: "A password field or secure terminal is blocking typed input. The text is in Murmur's menu."
            case .passwordField: "The focused field is a password field. The text is in Murmur's menu."
            case .unconfirmedField: "Murmur couldn't confirm the field: the app didn't answer. The text is in Murmur's menu."
            case .clipboardChanged: "The clipboard kept changing, so Murmur left it as it was. The text is in Murmur's menu."
            case .stoppedTyping(let count): "Typing stopped after \(count) characters because the field changed. The whole text is in Murmur's menu."
            case .accessibilityRejected(let e): "The app didn't accept the text (AX error \(e.rawValue))."
            case .accessibilityNoAnswer: "The app didn't answer, so the text may not have gone in. It is in Murmur's menu."
            }
        }
    }

    /// The focused element, and the app it belongs to.
    nonisolated struct Field: Equatable, @unchecked Sendable { // AXUIElement can be used from any thread.
        let pid: pid_t
        let element: AXUIElement

        static func == (a: Field, b: Field) -> Bool { a.pid == b.pid && CFEqual(a.element, b.element) }
    }

    typealias Evidence = WriteSafety.Evidence<Field>

    static let methodKey = "insertionMethod"
    static var method: Method {
        UserDefaults.standard.string(forKey: methodKey).flatMap(Method.init) ?? .paste
    }

    private static let log = Logger(subsystem: "io.github.garfield-oo7.Murmur", category: "insert")

    /// `hotkey`: the dictation shortcut's modifiers, which may still be down at release.
    /// `releasedAt`: when the shortcut was released, for the log. `evidence`: this dictation's
    /// answers on which fields are password fields, which the checks add their own reads to.
    static func insert(_ text: String, holding hotkey: CGEventFlags, releasedAt: ContinuousClock.Instant,
                       evidence: Evidence) async throws {
        guard AXIsProcessTrusted() else { throw Failure.notTrusted }
        // Secure Event Input (password fields, Terminal's Secure Keyboard Entry) drops
        // synthesized key events, so paste and typing would silently do nothing.
        guard !IsSecureEventInputEnabled() else { throw Failure.secureInput }

        let waitStart = ContinuousClock.now
        await waitForModifierRelease(holding: hotkey)
        let modifierWait = ContinuousClock.now - waitStart
        let app = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"

        var inserted = text
        switch method {
        case .paste:
            inserted = try await paste(text, evidence: evidence)
        case .type:
            inserted = try await type(text, evidence: evidence)
        case .accessibility:
            let target = try await checkedField(for: text, evidence: evidence)
            inserted = target.text
            do {
                try setSelectedText(target.text, in: target.field)
            } catch Failure.accessibilityRejected(let error) {
                log.notice("AX insert failed in \(app, privacy: .public) (AX error \(error.rawValue, privacy: .public)); pasting instead")
                // Focus may have moved meanwhile: the paste works out the space for its own field.
                inserted = try await paste(text, evidence: evidence)
            }
        }
        log.notice("""
            inserted \(inserted.count) chars into \(app, privacy: .public) via \(method.rawValue, privacy: .public), \
            modifier wait \(ms(modifierWait), privacy: .public), key-up→sent \(ms(ContinuousClock.now - releasedAt), privacy: .public)
            """)
    }

    // MARK: Checks before writing

    /// The app and field to write into, and the text with its leading space.
    struct Target {
        let pid: pid_t?
        let field: Field?
        let text: String
    }

    /// Reads the focused field off the main actor and refuses a password field, or a field
    /// the app doesn't answer for that no read during the hold vouched for. Then adds the
    /// leading space and checks the same field still has focus.
    static func checkedField(for text: String, evidence: Evidence) async throws -> Target {
        let check = await WriteSafety.check(
            frontmost: { NSWorkspace.shared.frontmostApplication?.processIdentifier },
            focused: { pid in await Task.detached { pid.map(focused) ?? .noElement(.noValue) }.value },
            subrole: { field in await Task.detached { subrole(of: field) }.value },
            spaced: { field in await Task.detached { withLeadingSpaceIfNeeded(text, in: field) }.value },
            evidence: evidence,
            moved: { from, to in
                log.notice("""
                    focus moved during the checks: app pid \(describe(from.app), privacy: .public) → \(describe(to.app), privacy: .public), \
                    \(describe(from.focus), privacy: .public) → \(describe(to.focus), privacy: .public), \
                    same element: \(from.focus.element == to.focus.element, privacy: .public)
                    """)
            })
        switch check {
        case .write(let pid, let field, let text):
            return Target(pid: pid, field: field, text: text)
        case .refuse(let refusal, let reads):
            log.notice("not writing: \(String(describing: refusal), privacy: .public), \(describe(reads), privacy: .public)")
            throw refusal == .passwordField ? Failure.passwordField : Failure.unconfirmedField
        }
    }

    /// The reads for the log, without the element.
    nonisolated static func describe(_ reads: WriteSafety.Reads<Field>) -> String {
        switch reads {
        case .noElement(let error): "no focused element (AX error \(error.rawValue))"
        case .element(let field, .failed(let error)): "pid \(field.pid): subrole AX error \(error.rawValue)"
        case .element(let field, let subrole): "pid \(field.pid): \(subrole)"
        }
    }

    nonisolated private static func describe(_ pid: pid_t?) -> String {
        pid.map(String.init) ?? "none"
    }

    /// The focus read for the log, without the element.
    nonisolated private static func describe(_ focus: WriteSafety.Focus<Field>) -> String {
        switch focus {
        case .noElement(let error): "no focused element (AX error \(error.rawValue))"
        case .element(let field): "element of pid \(field.pid)"
        }
    }

    /// The focused element of the app with `pid`. Waits at most 0.25 s, and tries once more
    /// after a timeout. The limit is set on the app's element, never the system-wide one,
    /// which would set it for every app.
    nonisolated private static func focused(pid: pid_t) -> WriteSafety.Focus<Field> {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var focused: CFTypeRef?
        var result = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused)
        if result == .cannotComplete {
            result = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused)
        }
        guard result == .success, let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else {
            return .noElement(result)
        }
        let element = focused as! AXUIElement
        // The element's own pid, as the hold's reads have it: an app may serve it from a helper process.
        var owner = pid
        AXUIElementGetPid(element, &owner)
        return .element(Field(pid: owner, element: element))
    }

    /// Whether `field` is a password field. Waits at most 0.25 s.
    nonisolated private static func subrole(of field: Field) -> WriteSafety.Subrole {
        AXUIElementSetMessagingTimeout(field.element, 0.25)
        var subrole: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(field.element, kAXSubroleAttribute as CFString, &subrole)
        return WriteSafety.Subrole(result, subrole: subrole as? String)
    }

    /// Before a later chunk: `field`'s subrole, then who has focus in the app with `pid`, so the
    /// last read is of who has focus. The subrole counts only if `field` still has focus.
    nonisolated static func recheck(_ field: Field?, pid: pid_t?) -> WriteSafety.Reads<Field> {
        let subrole = field.map(subrole(of:))
        switch pid.map(focused) ?? .noElement(.noValue) {
        case .noElement(let error): return .noElement(error)
        case .element(let element): return .element(element, subrole ?? .failed(.noValue))
        }
    }

    // MARK: Paste

    /// Puts back what was on the clipboard before the last paste. It finishes about 400 ms
    /// after ⌘V; the next paste waits for it, so it never saves our text as the user's.
    private static var pendingRestore: Task<Void, Never>?

    /// Returns once the clipboard holds again what was there before the last paste.
    static func clipboardRestored() async {
        await pendingRestore?.value
    }

    /// Checks the field, then pastes through the clipboard and puts the user's clipboard
    /// back. Returns the text pasted.
    private static func paste(_ text: String, evidence: Evidence) async throws -> String {
        await clipboardRestored()
        let pasteboard = NSPasteboard.general
        var retried = false
        while true {
            let change = pasteboard.changeCount
            let saved = snapshot(pasteboard)
            let target = try await checkedField(for: text, evidence: evidence)
            switch WriteSafety.clipboardStep(changed: pasteboard.changeCount != change, retried: retried) {
            case .write:
                try write(target.text, to: pasteboard, restoring: saved)
                return target.text
            case .snapshotAgain:
                log.notice("clipboard changed while checking the field; saving it again")
                retried = true
            case .leaveIt:
                throw Failure.clipboardChanged
            }
        }
    }

    /// The last checks and the write, with no suspension point, so nothing changes between
    /// them: Secure Event Input, then the clipboard swap and ⌘V.
    private static func write(_ text: String, to pasteboard: NSPasteboard, restoring saved: Snapshot) throws {
        guard !IsSecureEventInputEnabled() else { throw Failure.secureInput }
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        // nspasteboard.org conventions: clipboard managers skip transient items.
        item.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        item.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType"))
        pasteboard.writeObjects([item])
        let ourChange = pasteboard.changeCount

        postKey(keyCode(for: "v") ?? CGKeyCode(kVK_ANSI_V), flags: .maskCommand)

        // Apps read the pasteboard when they handle ⌘V, sometimes a little later
        // (Electron). Restore afterwards, unless something else has been copied since.
        pendingRestore = Task {
            try? await Task.sleep(for: .milliseconds(400))
            if pasteboard.changeCount == ourChange {
                restore(saved, to: pasteboard)
            }
        }
    }

    private typealias Snapshot = [[(NSPasteboard.PasteboardType, Data)]]

    private static func snapshot(_ pasteboard: NSPasteboard) -> Snapshot {
        (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }
    }

    private static func restore(_ snapshot: Snapshot, to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        guard !snapshot.isEmpty else { return }
        pasteboard.writeObjects(snapshot.map { entries in
            let item = NSPasteboardItem()
            for (type, data) in entries { item.setData(data, forType: type) }
            return item
        })
    }

    // MARK: Typing

    /// Checks the field, then types the text in chunks, checking before each later chunk
    /// that the field checked still has focus and secure input is off. Returns the text typed.
    private static func type(_ text: String, evidence: Evidence) async throws -> String {
        let target = try await checkedField(for: text, evidence: evidence)
        let pid = target.pid
        let source = CGEventSource(stateID: .privateState)
        let units = Array(target.text.utf16)
        // Some apps truncate long unicode strings per event; ~20 UTF-16 units is safe.
        var start = 0
        while start < units.count {
            if start > 0 {
                let now = await Task.detached { recheck(target.field, pid: pid) }.value
                guard !IsSecureEventInputEnabled(), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                      WriteSafety.mayKeepTyping(into: target.field, now: now) else {
                    let typed = String(decoding: units[..<start], as: UTF16.self).count
                    log.notice("""
                        stopped typing after \(typed) chars, \(describe(now), privacy: .public), \
                        same element: \(now.element == target.field, privacy: .public)
                        """)
                    throw Failure.stoppedTyping(after: typed)
                }
            } else {
                guard !IsSecureEventInputEnabled() else { throw Failure.secureInput }
            }
            var end = min(start + 20, units.count)
            // Don't split a surrogate pair.
            if end < units.count, UTF16.isTrailSurrogate(units[end]) { end -= 1 }
            postText(Array(units[start..<end]), source: source)
            start = end
            try? await Task.sleep(for: .milliseconds(5))
        }
        return target.text
    }

    // MARK: Accessibility

    private static func focusedElement() -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    /// Sets the selected text of the field just checked. A field that didn't answer may or
    /// may not have taken the text, so that is never retried as a paste.
    private static func setSelectedText(_ text: String, in field: Field?) throws {
        guard let field else { throw Failure.accessibilityRejected(.noValue) }
        guard !IsSecureEventInputEnabled() else { throw Failure.secureInput }
        // The check left a 0.25 s limit on this element; a set gets the default (~6 s).
        AXUIElementSetMessagingTimeout(field.element, 0)
        switch AXUIElementSetAttributeValue(field.element, kAXSelectedTextAttribute as CFString, text as CFTypeRef) {
        case .success: return
        case .cannotComplete: throw Failure.accessibilityNoAnswer
        case let result: throw Failure.accessibilityRejected(result)
        }
    }

    /// Adds a space when the caret sits right after a word, so consecutive dictations
    /// don't run together. Best effort: only when the app exposes its text via AX.
    nonisolated private static func withLeadingSpaceIfNeeded(_ text: String, in field: Field?) -> String {
        guard let first = text.unicodeScalars.first,
              !CharacterSet.punctuationCharacters.contains(first),
              let element = field?.element else { return text }

        var rangeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeValue) == .success,
              let rangeValue, CFGetTypeID(rangeValue) == AXValueGetTypeID() else { return text }
        var selection = CFRange()
        guard AXValueGetValue(rangeValue as! AXValue, .cfRange, &selection), selection.location > 0 else { return text }

        var previous = CFRange(location: selection.location - 1, length: 1)
        guard let previousValue = AXValueCreate(.cfRange, &previous) else { return text }
        var charValue: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, kAXStringForRangeParameterizedAttribute as CFString,
                                                         previousValue, &charValue) == .success,
              let before = (charValue as? String)?.unicodeScalars.first else { return text }
        let needsSpace = !CharacterSet.whitespacesAndNewlines.contains(before) && !"([{\"'“‘/".unicodeScalars.contains(before)
        return needsSpace ? " " + text : text
    }

    /// Whether the text right before the caret in `field` is `typed`, with nothing selected.
    /// Nil when the field doesn't say. Waits at most 0.25 s per read.
    nonisolated static func caretFollows(_ typed: String, in field: Field?) -> Bool? {
        guard let element = field?.element else { return nil }
        AXUIElementSetMessagingTimeout(element, 0.25)
        var rangeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeValue) == .success,
              let rangeValue, CFGetTypeID(rangeValue) == AXValueGetTypeID() else { return nil }
        var selection = CFRange()
        guard AXValueGetValue(rangeValue as! AXValue, .cfRange, &selection) else { return nil }
        let length = typed.utf16.count
        guard selection.length == 0, selection.location >= length else { return false }
        var range = CFRange(location: selection.location - length, length: length)
        guard let argument = AXValueCreate(.cfRange, &range) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, kAXStringForRangeParameterizedAttribute as CFString,
                                                         argument, &value) == .success,
              let before = value as? String else { return nil }
        return LiveEdit.matches(fieldText: before, typed: typed)
    }

    /// Self-test only: the focused element's full text, to check what landed.
    static func focusedTextForTesting() -> String? {
        guard let element = focusedElement() else { return nil }
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value)
        return value as? String
    }

    // MARK: Keyboard helpers

    /// Modifiers still down when the transcript is ready could turn ⌘V into another
    /// shortcut. Wait up to 1 s for them to be released, but only 150 ms when just the
    /// hotkey's own are held: people keep Option down to chain dictations, and ⌘V comes
    /// from a private source with explicit flags.
    private static func waitForModifierRelease(holding hotkey: CGEventFlags) async {
        let modifiers: CGEventFlags = [.maskAlternate, .maskControl, .maskShift, .maskCommand]
        let start = ContinuousClock.now
        while true {
            let held = CGEventSource.flagsState(.combinedSessionState).intersection(modifiers)
            let limit: Duration = hotkey.isSuperset(of: held) ? .milliseconds(150) : .seconds(1)
            guard !held.isEmpty, ContinuousClock.now - start < limit else { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Types `units` as one key event with no modifiers. A private source keeps physically held
    /// keys (⌥ of the shortcut) out of it.
    static func postText(_ units: [UInt16], source: CGEventSource?) {
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
            event?.flags = []
            event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            event?.post(tap: .cghidEventTap)
        }
    }

    static func postKey(_ keyCode: CGKeyCode, flags: CGEventFlags) {
        // A private source keeps physically held keys out of the synthesized event.
        let source = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: down)
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
        }
    }

    /// Virtual key code that produces `character` in the current keyboard layout, so ⌘V
    /// still means paste on Dvorak, AZERTY and friends.
    private static func keyCode(for character: Character) -> CGKeyCode? {
        let target = String(character)
        for code in 0..<128 where Shortcut.keyName(UInt32(code)).lowercased() == target {
            return CGKeyCode(code)
        }
        return nil
    }
}
