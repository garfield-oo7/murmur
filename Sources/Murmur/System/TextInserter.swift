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
        case destinationChanged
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
            case .destinationChanged: "The destination changed. Copy the finished text from Murmur’s menu."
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

    /// Keep the original destination through recognition, permission checks and clipboard retries.
    struct Destination {
        let pid: pid_t?
        var field: Field?
        let evidence = Evidence()

        func accepts(_ target: Target) -> Bool {
            guard let pid, target.pid == pid else { return false }
            return field == nil || field == target.field
        }

        func checked(_ text: String) async throws -> Target {
            guard pid == NSWorkspace.shared.frontmostApplication?.processIdentifier else { throw Failure.destinationChanged }
            let target = try await checkedField(for: text, evidence: evidence)
            guard accepts(target) else { throw Failure.destinationChanged }
            return target
        }
    }

    static let methodKey = "insertionMethod"
    static var method: Method {
        MurmurPreferences.shared.string(forKey: methodKey).flatMap(Method.init) ?? .paste
    }

    private static let log = Logger(subsystem: "io.github.garfield-oo7.Murmur", category: "insert")
    /// Short timeout applied to every AX read so slow apps can't stall typing or release.
    nonisolated static let axTimeout: Float = 0.2

    /// `hotkey`: the dictation shortcut's modifiers, which may still be down at release.
    /// `releasedAt`: when the shortcut was released, for the log.
    static func insert(_ text: String, holding hotkey: CGEventFlags, releasedAt: ContinuousClock.Instant,
                       destination: Destination) async throws {
        guard AXIsProcessTrusted() else { throw Failure.notTrusted }
        // Secure Event Input (password fields, Terminal's Secure Keyboard Entry) drops
        // synthesized key events, so paste and typing would silently do nothing.
        guard !IsSecureEventInputEnabled() else { throw Failure.secureInput }

        let waitStart = ContinuousClock.now
        await waitForModifierRelease(holding: hotkey)
        try Task.checkCancellation()
        let modifierWait = ContinuousClock.now - waitStart
        let app = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"

        var inserted = text
        switch method {
        case .paste:
            inserted = try await paste(text, destination: destination)
        case .type:
            inserted = try await type(text, destination: destination)
        case .accessibility:
            let target = try await destination.checked(text)
            inserted = target.text
            do {
                try await setSelectedText(target.text, in: target.field)
            } catch Failure.accessibilityRejected(let error) {
                log.notice("AX insert failed in \(app, privacy: .public) (AX error \(error.rawValue, privacy: .public)); pasting instead")
                // Focus may have moved meanwhile: the paste works out the space for its own field.
                inserted = try await paste(text, destination: destination)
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

    /// The focused element of the app with `pid`. Waits at most `axTimeout`, and tries once more
    /// after a timeout. The limit is set on the app's element, never the system-wide one,
    /// which would set it for every app.
    nonisolated static func focused(pid: pid_t) -> WriteSafety.Focus<Field> {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, axTimeout)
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

    /// Whether `field` is a password field. Waits at most `axTimeout`.
    nonisolated static func subrole(of field: Field) -> WriteSafety.Subrole {
        AXUIElementSetMessagingTimeout(field.element, axTimeout)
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

    /// Off-critical-path clipboard restore (~800 ms after ⌘V so loaded Electron apps never
    /// miss it). A subsequent paste cancels this task immediately and inherits the user's
    /// original snapshot if nothing else was copied in between, avoiding any blocking wait.
    private static var pendingRestore: (task: Task<Void, Never>, saved: Snapshot, changeCount: Int)?

    /// Checks the field, then pastes through the clipboard and schedules an off-critical-path
    /// restore of the user's clipboard. Returns the text pasted.
    private static func paste(_ text: String, destination: Destination) async throws -> String {
        let pasteboard = NSPasteboard.general
        var handoff: (saved: Snapshot, changeCount: Int)?
        if let pending = pendingRestore {
            pending.task.cancel()
            pendingRestore = nil
            if pasteboard.changeCount == pending.changeCount {
                handoff = (pending.saved, pending.changeCount)
            }
        }
        var didWrite = false
        defer {
            // If this paste aborts before writing, don't leave the previous paste's text stranded.
            if !didWrite, let handoff, pasteboard.changeCount == handoff.changeCount {
                scheduleRestore(handoff.saved, to: pasteboard, expectedChange: handoff.changeCount)
            }
        }
        var carried = handoff?.saved
        var retried = false
        while true {
            let change = pasteboard.changeCount
            let saved = carried ?? snapshot(pasteboard)
            carried = nil
            let target = try await destination.checked(text)
            try Task.checkCancellation()
            switch WriteSafety.clipboardStep(changed: pasteboard.changeCount != change, retried: retried) {
            case .write:
                try write(target.text, to: pasteboard, restoring: saved)
                didWrite = true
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
        // (loaded Electron apps). Restore off the critical path unless cancelled or overwritten.
        scheduleRestore(saved, to: pasteboard, expectedChange: ourChange)
    }

    private static func scheduleRestore(_ saved: Snapshot, to pasteboard: NSPasteboard, expectedChange: Int) {
        let task = Task {
            do {
                try await Task.sleep(for: .milliseconds(800))
            } catch {
                return
            }
            if pasteboard.changeCount == expectedChange {
                restore(saved, to: pasteboard)
            }
            if pendingRestore?.changeCount == expectedChange {
                pendingRestore = nil
            }
        }
        pendingRestore = (task, saved, expectedChange)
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
    private static func type(_ text: String, destination: Destination) async throws -> String {
        let target = try await destination.checked(LiveEdit.typeable(text))
        let pid = target.pid
        let source = makePrivateSource()
        var typed = 0
        for (index, chunk) in LiveEdit.chunks(of: target.text).enumerated() {
            if index > 0 {
                let now = await Task.detached { recheck(target.field, pid: pid) }.value
                guard !IsSecureEventInputEnabled(), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                      WriteSafety.mayKeepTyping(into: target.field, now: now) else {
                    log.notice("""
                        stopped typing after \(typed) chars, \(describe(now), privacy: .public), \
                        same element: \(now.element == target.field, privacy: .public)
                        """)
                    throw Failure.stoppedTyping(after: typed)
                }
            } else {
                guard !IsSecureEventInputEnabled() else { throw Failure.secureInput }
            }
            try Task.checkCancellation()
            postText(Array(chunk.utf16), source: source)
            typed += chunk.count
            try? await Task.sleep(for: .milliseconds(5))
        }
        return target.text
    }

    // MARK: Accessibility

    /// Sets the selected text of the field just checked, off the main actor. A field that
    /// didn't answer may or may not have taken the text, so that is never retried as a paste.
    private static func setSelectedText(_ text: String, in field: Field?) async throws {
        try Task.checkCancellation()
        guard let field else { throw Failure.accessibilityRejected(.noValue) }
        guard !IsSecureEventInputEnabled() else { throw Failure.secureInput }
        let result = await Task.detached { () -> AXError in
            // The check left a short limit on this element; a write gets the default (~6 s).
            AXUIElementSetMessagingTimeout(field.element, 0)
            return AXUIElementSetAttributeValue(field.element, kAXSelectedTextAttribute as CFString, text as CFTypeRef)
        }.value
        switch result {
        case .success: return
        case .cannotComplete: throw Failure.accessibilityNoAnswer
        default: throw Failure.accessibilityRejected(result)
        }
    }

    /// Adds a space when the caret sits right after a word, so consecutive dictations
    /// don't run together. Best effort: only when the app exposes its text via AX.
    nonisolated private static func withLeadingSpaceIfNeeded(_ text: String, in field: Field?) -> String {
        guard let first = text.unicodeScalars.first,
              !CharacterSet.punctuationCharacters.contains(first),
              let element = field?.element else { return text }

        AXUIElementSetMessagingTimeout(element, axTimeout)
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

    /// A verified match of Murmur's typed span right before the caret.
    nonisolated struct CaretMatch: Equatable, Sendable {
        /// The exact substring in the field immediately preceding the caret.
        let text: String
        /// Updated UTF-16 offset where Murmur's span begins.
        let anchor: Int
    }

    /// The current caret UTF-16 offset when nothing is selected, or nil if unreadable.
    nonisolated static func caretLocation(in field: Field?) -> Int? {
        guard let element = field?.element else { return nil }
        AXUIElementSetMessagingTimeout(element, axTimeout)
        var rangeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeValue) == .success,
              let rangeValue, CFGetTypeID(rangeValue) == AXValueGetTypeID() else { return nil }
        var selection = CFRange()
        guard AXValueGetValue(rangeValue as! AXValue, .cfRange, &selection), selection.length == 0 else { return nil }
        return selection.location
    }

    /// The selection in UTF-16 offsets into the field, nil when unreadable.
    nonisolated static func selection(in field: Field) -> Range<Int>? {
        AXUIElementSetMessagingTimeout(field.element, axTimeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(field.element, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range), range.location >= 0, range.length >= 0 else { return nil }
        return range.location..<range.location + range.length
    }

    /// Asks for a selection; false only when the field surely won't carry it out. One that doesn't
    /// answer in time may still do so later.
    nonisolated static func select(_ range: Range<Int>, in field: Field) -> Bool {
        guard range.lowerBound >= 0 else { return false }
        AXUIElementSetMessagingTimeout(field.element, axTimeout)
        var wanted = CFRange(location: range.lowerBound, length: range.count)
        guard let value = AXValueCreate(.cfRange, &wanted) else { return false }
        switch AXUIElementSetAttributeValue(field.element, kAXSelectedTextRangeAttribute as CFString, value) {
        case .attributeUnsupported, .notImplemented, .illegalArgument, .invalidUIElement, .apiDisabled: return false
        default: return true
        }
    }

    /// The text in a range. A negative location crashes the whole app in Electron 44, so none is sent.
    nonisolated static func text(in range: Range<Int>, of field: Field) -> String? {
        guard range.lowerBound >= 0 else { return nil }
        AXUIElementSetMessagingTimeout(field.element, axTimeout)
        var wanted = CFRange(location: range.lowerBound, length: range.count)
        guard let argument = AXValueCreate(.cfRange, &wanted) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(field.element, kAXStringForRangeParameterizedAttribute as CFString,
                                                         argument, &value) == .success else { return nil }
        return value as? String
    }

    /// Checks whether the text right before the caret in `field` corresponds to `typed`.
    /// Returns:
    /// - outer `nil` when the field doesn't expose its selection/text via AX;
    /// - `.some(nil)` when the field answered and the text does not match (or text is selected);
    /// - `.some(.some(match))` with the exact substring currently in the field and its anchor.
    nonisolated static func matchedTextBeforeCaret(
        _ typed: String,
        anchor: Int?,
        in field: Field?
    ) -> CaretMatch?? {
        guard let element = field?.element else { return nil }
        AXUIElementSetMessagingTimeout(element, axTimeout)
        var rangeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeValue) == .success,
              let rangeValue, CFGetTypeID(rangeValue) == AXValueGetTypeID() else { return nil }
        var selection = CFRange()
        guard AXValueGetValue(rangeValue as! AXValue, .cfRange, &selection) else { return nil }
        guard selection.length == 0 else { return .some(nil) }
        if typed.isEmpty { return .some(.some(CaretMatch(text: "", anchor: selection.location))) }
        let minPossibleUTF16 = Self.minimumFoldedUTF16Length(of: typed)
        guard selection.location >= minPossibleUTF16 else { return .some(nil) }

        let windowStart = max(0, selection.location - (typed.utf16.count + 32))
        let readStart: Int
        if let anchor, anchor >= 0, anchor <= selection.location,
           selection.location - anchor <= typed.utf16.count + 64 {
            readStart = min(windowStart, anchor)
        } else {
            readStart = windowStart
        }
        var range = CFRange(location: readStart, length: selection.location - readStart)
        guard let argument = AXValueCreate(.cfRange, &range) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, kAXStringForRangeParameterizedAttribute as CFString,
                                                         argument, &value) == .success,
              let beforeCaret = value as? String else { return nil }

        var ownedByAnchor: String?
        if let anchor, anchor >= readStart, anchor <= selection.location {
            let offset = anchor - readStart
            if let utf16Idx = beforeCaret.utf16.index(beforeCaret.utf16.startIndex, offsetBy: offset,
                                                      limitedBy: beforeCaret.utf16.endIndex),
               let charIdx = String.Index(utf16Idx, within: beforeCaret) {
                ownedByAnchor = String(beforeCaret[charIdx...])
            }
        }

        guard let matched = LiveEdit.matchBeforeCaret(beforeCaret: beforeCaret, typed: typed,
                                                      ownedByAnchor: ownedByAnchor) else {
            return .some(nil)
        }
        return .some(.some(CaretMatch(text: matched, anchor: max(0, selection.location - matched.utf16.count))))
    }

    /// Lower bound on the UTF-16 length that `typed` could occupy in a field after smart
    /// punctuation compression (`...` -> `…`, `--` -> `—`), leading-space trim, and at most one
    /// dropped interior apostrophe/quote. A caret located before this offset cannot possibly
    /// follow `typed`, even if the subsequent AX substring read fails.
    nonisolated private static func minimumFoldedUTF16Length(of typed: String) -> Int {
        var shrink = 1 // at most one dropped interior apostrophe/quote
        if typed.hasPrefix(" ") { shrink += 1 }
        var i = typed.startIndex
        while i < typed.endIndex {
            if typed[i...].hasPrefix("...") {
                shrink += 2
                i = typed.index(i, offsetBy: 3)
            } else if typed[i...].hasPrefix("--") {
                shrink += 1
                i = typed.index(i, offsetBy: 2)
            } else {
                i = typed.index(after: i)
            }
        }
        return max(1, typed.utf16.count - shrink)
    }

    /// Whether the text right before the caret in `field` is `typed`, with nothing selected.
    /// Nil when the field doesn't say. Waits at most `axTimeout` per read.
    nonisolated static func caretFollows(_ typed: String, in field: Field?) -> Bool? {
        matchedTextBeforeCaret(typed, anchor: nil, in: field).map { $0 != nil }
    }

    /// Self-test only: the focused element's full text, read off the main actor with a short timeout.
    static func focusedTextForTesting(pid: pid_t?) async -> String? {
        guard let pid else { return nil }
        return await Task.detached { () -> String? in
            guard case .element(let field) = focused(pid: pid) else { return nil }
            AXUIElementSetMessagingTimeout(field.element, axTimeout)
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(field.element, kAXValueAttribute as CFString, &value) == .success else {
                return nil
            }
            return value as? String
        }.value
    }

    // MARK: Keyboard helpers

    /// Modifiers still down when the transcript is ready could turn ⌘V into another
    /// shortcut. Wait briefly for them to be released (50 ms when only the hotkey's own
    /// modifiers are held, 500 ms for others): ⌘V comes from a private source with explicit flags.
    private static func waitForModifierRelease(holding hotkey: CGEventFlags) async {
        let modifiers: CGEventFlags = [.maskAlternate, .maskControl, .maskShift, .maskCommand]
        let start = ContinuousClock.now
        while !Task.isCancelled {
            let held = CGEventSource.flagsState(.combinedSessionState).intersection(modifiers)
            let limit: Duration = hotkey.isSuperset(of: held) ? .milliseconds(50) : .milliseconds(500)
            guard !held.isEmpty, ContinuousClock.now - start < limit else { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Private event source with zero local-event suppression so synthetic typing/deletes
    /// neither inherit physically held modifiers nor suppress physical key-up delivery.
    static func makePrivateSource() -> CGEventSource? {
        let source = CGEventSource(stateID: .privateState)
        source?.localEventsSuppressionInterval = 0
        return source
    }

    /// Types `units` as one key event with no modifiers. Posted to `.cgSessionEventTap` from a
    /// private source with `.maskNonCoalesced` so physically held keys (⌥) never leak in.
    static func postText(_ units: [UInt16], source: CGEventSource?) {
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
            event?.flags = .maskNonCoalesced
            event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            event?.post(tap: .cgSessionEventTap)
        }
    }

    /// Posts a key press + release with explicit flags and `.maskNonCoalesced` via
    /// `.cgSessionEventTap` so physically held modifiers (e.g. ⌥ during live typing) cannot
    /// turn ⌫ into ⌥⌫ word-delete or ⌘V into ⌥⌘V, and rapid backspaces do not coalesce.
    static func postKey(_ keyCode: CGKeyCode, flags: CGEventFlags, source: CGEventSource? = nil) {
        let source = source ?? makePrivateSource()
        let explicitFlags = flags.union(.maskNonCoalesced)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: down)
            event?.flags = explicitFlags
            event?.post(tap: .cgSessionEventTap)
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
