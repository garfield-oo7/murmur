import AppKit
import ApplicationServices
import Carbon.HIToolbox
import MurmurCore
import os

/// Types the words into the focused field while you dictate and fixes them in place as the
/// recognizer revises them, then turns them into the final text at release. One per
/// dictation. Every write goes through one queue, so no two overlap.
final class LiveTyper {
    static let enabledKey = "typeWordsAsYouSpeak"
    static let defaultEnabled = false
    static var isEnabled: Bool { enabled(in: MurmurPreferences.shared) }
    static func enabled(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: enabledKey) as? Bool ?? defaultEnabled
    }

    /// Keep previous choices. With no saved preference, insert the final words once on release.
    static func migrate(in defaults: UserDefaults = MurmurPreferences.shared) {
        guard defaults.object(forKey: enabledKey) == nil else { return }
        if let placement = defaults.string(forKey: "liveTextPlacement") {
            defaults.set(placement != "off", forKey: enabledKey)
        } else if let show = defaults.object(forKey: "showLiveText") as? Bool {
            defaults.set(show, forKey: enabledKey)
        }
    }

    /// The field the first write went into, and exactly what Murmur has put there.
    private struct Placed {
        /// The frontmost app at the first write.
        let pid: pid_t?
        let takesSelections: Bool
        var field: TextInserter.Field
        /// A space before the words, decided at the first write.
        let space: String
        var typed: String
        /// UTF-16 caret offset where Murmur's typed span begins, when the app exposes it.
        var anchor: Int?
    }

    /// How the release ended.
    enum Ending: Equatable {
        /// Nothing is typed in the field: insert the text the usual way.
        case nothingTyped
        /// The field holds the final text.
        case written
        /// The field was left as it was, for this reason.
        case leftAsIs(String)
    }

    private let evidence: TextInserter.Evidence
    private let suspendCancelKeys: (Bool) -> Void
    private var placed: Placed?
    /// Live words may still be written. Off after a failed check, at release and at Esc.
    private var live = true
    /// The user is waiting for something else: don't wait for the app to show the typed text.
    private var hurried = false
    /// Hard stop after teardown timeout or cancellation: never post another keystroke.
    private var aborted = false
    /// Preserved if a live edit aborted mid-dictation (even if deletes emptied `placed.typed`).
    private var abortReason: String?
    /// The newest words not yet written; later ones replace them.
    private var wanted: String?
    private var queue: Task<Void, Never>?
    private let source = TextInserter.makePrivateSource()
    private static let log = Logger(subsystem: "io.github.garfield-oo7.Murmur", category: "live")

    /// `suspendCancelKeys`: temporarily disables the restart key around Murmur’s own ⌫.
    init(evidence: TextInserter.Evidence, suspendCancelKeys: @escaping (Bool) -> Void) {
        self.evidence = evidence
        self.suspendCancelKeys = suspendCancelKeys
    }

    func show(settled: String, pending: String) {
        guard live else { return }
        let queued = wanted != nil
        wanted = LiveEdit.text(settled: settled, pending: pending)
        guard !queued else { return }
        enqueue {
            guard let text = self.wanted else { return }
            self.wanted = nil
            await self.write(text)
        }
    }

    /// Key released: turns what was typed into `text`, if the same field still has focus with
    /// the caret right after it.
    func finish(with text: String) async -> Ending {
        stopLive()
        return await enqueue { await self.reconcile(to: LiveEdit.typeable(text)) }.value
    }

    /// Esc or ⌫: deletes what was typed, if the same field still has focus with the caret right after it.
    func erase() async {
        stopLive()
        await enqueue {
            guard let placed = self.placed, !placed.typed.isEmpty else { return }
            self.hurried = true
            if let reason = await self.refusalAfterRetries() {
                Self.log.notice("not erasing: \(reason, privacy: .public)")
                return
            }
            guard let current = self.placed, !current.typed.isEmpty else { return }
            _ = await self.apply(LiveEdit.Edit(deleting: current.typed.count, typing: ""))
        }.value
    }

    // MARK: Writing

    /// The key was pressed again, or Esc: decide on the final text at the next look.
    func hurry() { hurried = true }

    /// Hard-stops any in-flight or queued deletes/typing so a timed-out teardown can never
    /// post keystrokes after a new session starts.
    func abort() {
        aborted = true
        stopLive()
    }

    private func stopLive() {
        live = false
        wanted = nil
    }

    @discardableResult
    private func enqueue<T: Sendable>(_ work: @escaping () async -> T) -> Task<T, Never> {
        let previous = queue
        let task = Task { await previous?.value; return await work() }
        queue = Task { _ = await task.value }
        return task
    }

    private func write(_ text: String) async {
        guard live else { return }
        guard placed != nil else {
            guard !text.isEmpty else { return }
            let target: TextInserter.Target
            do {
                target = try await TextInserter.checkedField(for: text, evidence: evidence)
            } catch {
                live = false
                Self.log.notice("not typing live: \(error.localizedDescription, privacy: .public)")
                return
            }
            // Released or cancelled during the check: that path takes over.
            guard live else { return }
            // An app that names no field yet (an Electron app still building its accessibility
            // tree) gets nothing: the next words check again, and the release inserts as usual.
            guard let field = target.field else { return }
            // Read the initial anchor BEFORE final focus/subrole revalidation so focus cannot
            // move or become secure between the anchor read and the first write.
            let (anchor, now) = await Task.detached { () -> (Int?, WriteSafety.Reads<TextInserter.Field>) in
                let anchor = TextInserter.caretLocation(in: field)
                let now = TextInserter.recheck(field, pid: target.pid)
                return (anchor, now)
            }.value
            if case .element(let el, let subrole) = now {
                evidence.record(subrole, about: el)
            }
            guard live else { return }
            if IsSecureEventInputEnabled() {
                live = false
                Self.log.notice("not typing live: secure input is on")
                return
            }
            if NSWorkspace.shared.frontmostApplication?.processIdentifier != target.pid {
                live = false
                Self.log.notice("not typing live: another app is in front")
                return
            }
            switch now {
            case .noElement(.cannotComplete), .noElement(.invalidUIElement):
                return
            case .element(let element, .failed(.cannotComplete)) where element == field:
                return
            case .element(let element, .failed(.invalidUIElement)) where element == field:
                return
            default:
                break
            }
            guard WriteSafety.mayKeepTyping(into: field, now: now) else {
                live = false
                Self.log.notice("not typing live: focus moved (\(TextInserter.describe(now), privacy: .public))")
                return
            }
            self.placed = Placed(pid: target.pid, takesSelections: target.pid.map(Self.takesSelections) == true,
                                 field: field, space: String(target.text.dropLast(text.count)),
                                 typed: "", anchor: anchor)
            if let reason = await apply(LiveEdit.edit(from: "", to: target.text)) {
                live = false
                abortReason = abortReason ?? reason
                Self.log.notice("stopped typing live: \(reason, privacy: .public)")
            }
            return
        }
        var text = text
        while true {
            guard let current = placed else { return }
            let target = text.isEmpty ? "" : current.space + text
            let planned = LiveEdit.reconcileEdit(from: current.typed, to: target)
            guard !planned.isEmpty else { return }
            // An append after the user moved the caret in the same field lands in the wrong sentence.
            let checkCaret = planned.deleting > 0 || current.takesSelections
            switch await refusal(current, checkingCaret: checkCaret) {
            case nil:
                guard live, let updated = placed else { return }
                let updatedTarget = text.isEmpty ? "" : updated.space + text
                let edit = LiveEdit.reconcileEdit(from: updated.typed, to: updatedTarget)
                guard !edit.isEmpty else { return }
                if let reason = await apply(edit) {
                    live = false
                    abortReason = abortReason ?? reason
                    Self.log.notice("stopped typing live: \(reason, privacy: .public)")
                }
                return
            case .refused(let reason), .mismatch(let reason):
                live = false
                abortReason = abortReason ?? reason
                Self.log.notice("stopped typing live: \(reason, privacy: .public)")
                return
            case .noAnswer:
                // A slow app (T3 times out a read or regenerates DOM now and then): keep typing once it answers.
                try? await Task.sleep(for: Self.retryDelay)
                guard live else { return }
                if let newer = wanted {
                    wanted = nil
                    text = newer
                }
            }
        }
    }

    private func reconcile(to text: String) async -> Ending {
        if let placed, !placed.typed.isEmpty {
            if let reason = await refusalAfterRetries() {
                Self.log.notice("left the live words as they are: \(reason, privacy: .public)")
                return .leftAsIs(reason)
            }
            guard let current = self.placed, !current.typed.isEmpty else {
                if let reason = abortReason { return .leftAsIs(reason) }
                return .nothingTyped
            }
            let target = text.isEmpty ? "" : current.space + text
            if let reason = await replaceChangedWords(with: target) {
                abortReason = abortReason ?? reason
                return .leftAsIs(reason)
            }
            guard let current = self.placed else { return .written }
            if let reason = await apply(LiveEdit.reconcileEdit(from: current.typed, to: target), last: true) {
                abortReason = abortReason ?? reason
                return .leftAsIs(reason)
            }
            return .written
        }
        if let reason = abortReason {
            Self.log.notice("left the live words as they are: \(reason, privacy: .public)")
            return .leftAsIs(reason)
        }
        return .nothingTyped
    }

    /// `defaults write io.github.garfield-oo7.Murmur replacesOnlyChangedWords -bool NO` goes back to
    /// deleting to the first change.
    private static var replacesOnlyChangedWords: Bool {
        MurmurPreferences.shared.object(forKey: "replacesOnlyChangedWords") as? Bool ?? true
    }
    /// Where replacing only the changed words was tested. Elsewhere it can go wrong unseen: Terminal
    /// shows a selection but types at the prompt's caret.
    private static func takesSelections(_ pid: pid_t) -> Bool {
        NSRunningApplication(processIdentifier: pid)?.bundleIdentifier?.hasPrefix("com.t3tools.") == true
    }

    /// Replaces only the words that changed, where the field allows it. `placed.typed` ends as what is
    /// in the field: `target`, or, where nothing was touched, the live words, for `apply` to finish.
    /// Returns why it had to stop, nil otherwise.
    private func replaceChangedWords(with target: String) async -> String? {
        guard Self.replacesOnlyChangedWords, !target.isEmpty, let placed, placed.takesSelections else { return nil }
        // Adding words at the end needs no selection.
        guard LiveEdit.reconcileEdit(from: placed.typed, to: target).deleting > 0 else { return nil }
        let box = Box(typer: self)
        let (field, typed, anchor) = (placed.field, placed.typed, placed.anchor)
        let read = await Task.detached { () -> TextInserter.CaretMatch?? in
            TextInserter.matchedTextBeforeCaret(typed, anchor: anchor, in: field)
        }.value
        guard case .some(.some(let match)) = read else { return nil }
        let started = ContinuousClock.now
        let outcome = await PieceEditor.edit(box, typed: match.text, at: match.anchor, to: target)
        switch outcome {
        case .done:
            self.placed?.typed = target
            self.placed?.anchor = match.anchor
            Self.log.notice("replaced only the changed words in \(ms(ContinuousClock.now - started), privacy: .public)")
            return nil
        case .untouched:
            if let reason = await box.refusal() { return reason }
            guard await box.selection() == (match.anchor + match.text.utf16.count)..<(match.anchor + match.text.utf16.count) else {
                return "the caret moved"
            }
            self.placed?.typed = match.text
            self.placed?.anchor = match.anchor
            return nil
        case .stopped(let reason, let text):
            self.placed?.typed = text
            return reason
        }
    }

    /// The field being dictated into, for `PieceEditor`.
    private final class Box: EditableField {
        private let typer: LiveTyper
        // A real click can precede the Accessibility update by a frame.
        private let clicks = CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
        private var clicked: Bool {
            clicks != CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
        }
        init(typer: LiveTyper) { self.typer = typer }

        private func read<T: Sendable>(_ body: @escaping @Sendable (TextInserter.Field) -> T?) async -> T? {
            guard let field = typer.placed?.field else { return nil }
            return await Task.detached { body(field) }.value
        }
        func select(_ range: Range<Int>) async -> Bool {
            // In T3, selecting takes the focus. Never while a password is being typed somewhere.
            guard !clicked, !typer.aborted, !IsSecureEventInputEnabled(),
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == typer.placed?.pid else { return false }
            return await read { TextInserter.select(range, in: $0) } ?? false
        }
        func selection() async -> Range<Int>? { await read { TextInserter.selection(in: $0) } }
        func text(in range: Range<Int>) async -> String? { await read { TextInserter.text(in: range, of: $0) } }
        func refusal() async -> String? {
            guard !clicked else { return "the mouse was clicked" }
            guard var field = typer.placed?.field, let pid = typer.placed?.pid else { return "no active field" }
            let same = field
            if let reason = await typer.midEditRecheck(expectedField: &field, expectedPID: pid, afterDeletes: false) { return reason }
            // The offsets belong to the old element.
            return field == same ? nil : "the field was replaced while editing"
        }
        func type(_ chunk: String) async -> Bool {
            guard !clicked, !typer.aborted, !IsSecureEventInputEnabled(), let pid = typer.placed?.pid,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
            TextInserter.postText(Array(chunk.utf16), source: typer.source)
            try? await Task.sleep(for: .milliseconds(5))
            return true
        }
    }

    private enum Refusal {
        /// The app didn't answer the focus read in time; it may on the next try.
        case noAnswer
        case refused(String)
        /// The text before the caret isn't what Murmur typed, or the app doesn't show it yet.
        case mismatch(String)
    }

    private static let retryDelay: Duration = .milliseconds(250)

    /// `refusal` with the caret checked, asking again a few times while the app doesn't answer.
    private func refusalAfterRetries() async -> String? {
        let began = ContinuousClock.now
        var unanswered = 0, mismatched = false
        while unanswered < 4 {
            guard let placed else { return "no active field" }
            switch await refusal(placed, checkingCaret: true) {
            case nil:
                if mismatched { Self.log.notice("the typed text was there after all, after \(ms(ContinuousClock.now - began), privacy: .public)") }
                return nil
            case .refused(let reason): return reason
            case .mismatch(let reason):
                // Of 7 mismatches while speaking, 2 were gone by the release: the app's text just lagged.
                mismatched = true
                guard ContinuousClock.now - began < Self.mismatchLimit, !aborted, !hurried else { return reason }
                try? await Task.sleep(for: .milliseconds(100))
            case .noAnswer:
                unanswered += 1
                try? await Task.sleep(for: Self.retryDelay)
            }
        }
        return "the app didn't answer which field has focus"
    }
    /// The last look for what Murmur typed starts by now; one takes 0.1 s, more in a slow app.
    private static let mismatchLimit: Duration = .milliseconds(800)

    /// Why the field may not be written now, nil if it may: the field of the first write must
    /// still have focus in the frontmost app (or have regenerated inside the same app with
    /// Murmur's typed text still right before the caret), with secure input off, and with
    /// `checkingCaret`, where the field says, the caret right after what Murmur typed.
    private func refusal(_ placed: Placed, checkingCaret: Bool) async -> Refusal? {
        let (field, pid, typed, anchor) = (placed.field, placed.pid, placed.typed, placed.anchor)
        var (now, match) = await Task.detached { () -> (WriteSafety.Reads<TextInserter.Field>, TextInserter.CaretMatch??) in
            let now = TextInserter.recheck(field, pid: pid)
            let match: TextInserter.CaretMatch?? = if checkingCaret, now.element == field {
                TextInserter.matchedTextBeforeCaret(typed, anchor: anchor, in: field)
            } else {
                nil
            }
            return (now, match)
        }.value
        if case .some(nil) = match {
            // An app's accessibility text may lag the last keys typed: read once more.
            // Preserve the observed mismatch if the retry fails to read (`nil`).
            try? await Task.sleep(for: .milliseconds(120))
            let retry = await Task.detached {
                TextInserter.matchedTextBeforeCaret(typed, anchor: anchor, in: field)
            }.value
            if let retry {
                match = .some(retry)
            }
        }
        if IsSecureEventInputEnabled() { return .refused("secure input is on") }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != pid { return .refused("another app is in front") }
        switch now {
        case .noElement(.cannotComplete), .noElement(.invalidUIElement):
            return .noAnswer
        case .element(let element, .failed(.cannotComplete)) where element == field:
            return .noAnswer
        case .element(let element, .failed(.invalidUIElement)) where element == field:
            return .noAnswer
        default:
            break
        }
        if !WriteSafety.mayKeepTyping(into: field, now: now) {
            if case .element(let candidate, _) = now, candidate != field, candidate.pid == field.pid, !typed.isEmpty {
                return await tryRebind(from: field, to: candidate, pid: pid, typed: typed, previousAnchor: anchor, originalNow: now)
            }
            return .refused("focus moved (\(TextInserter.describe(now)), same element: \(now.element == field))")
        }
        switch match {
        case .some(.some(let matched)):
            self.placed?.typed = matched.text
            self.placed?.anchor = matched.anchor
        case .some(nil):
            // The shape of the mismatch, never the words: these failures left nothing to explain them.
            let found = await Task.detached { () -> (String, Bool)? in
                guard let at = TextInserter.selection(in: field) else { return nil }
                let start = max(0, at.lowerBound - typed.utf16.count - 8)
                return TextInserter.text(in: start..<at.lowerBound, of: field).map { ($0, at.isEmpty) }
            }.value
            let shape = found.map { LiveEdit.mismatch(typed: typed, beforeCaret: $0.0) + ($0.1 ? "" : ", text selected") } ?? "unreadable"
            Self.log.notice("typed text not found before the caret: \(shape, privacy: .public)")
            return .mismatch("the text before the caret is not what Murmur typed")
        case nil:
            break
        }
        return nil
    }

    /// Handles Electron/Chromium regenerating its composer AX element in the same process:
    /// reads the new element's own subrole, verifies Murmur's typed text is still right before
    /// its caret with strict word-boundary and continuity checks, and checks focus last.
    /// Re-binds `placed.field` only when `WriteSafety.mayRebind` approves (preserving every
    /// password-field guarantee).
    private func tryRebind(
        from previous: TextInserter.Field,
        to candidate: TextInserter.Field,
        pid: pid_t?,
        typed: String,
        previousAnchor: Int?,
        originalNow: WriteSafety.Reads<TextInserter.Field>
    ) async -> Refusal? {
        var (candidateSubrole, match) = await Task.detached { () -> (WriteSafety.Subrole, TextInserter.CaretMatch??) in
            let subrole = TextInserter.subrole(of: candidate)
            let match = Self.rebindMatchBeforeCaret(typed, previousAnchor: previousAnchor, in: candidate)
            return (subrole, match)
        }.value
        if case .some(nil) = match {
            try? await Task.sleep(for: .milliseconds(120))
            match = await Task.detached {
                Self.rebindMatchBeforeCaret(typed, previousAnchor: previousAnchor, in: candidate)
            }.value
        }
        let confirmed = await Task.detached {
            pid.map(TextInserter.focused(pid:)) ?? .noElement(.noValue)
        }.value

        evidence.record(candidateSubrole, about: candidate)
        if IsSecureEventInputEnabled() { return .refused("secure input is on") }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != pid { return .refused("another app is in front") }
        if candidateSubrole == .failed(.cannotComplete) || candidateSubrole == .failed(.invalidUIElement) {
            return .noAnswer
        }
        if case .noElement(let error) = confirmed, error == .cannotComplete || error == .invalidUIElement {
            return .noAnswer
        }
        if case .some(.some(let matched)) = match,
           confirmed == .element(candidate),
           WriteSafety.mayRebind(
               from: previous,
               to: candidate,
               sameApp: candidate.pid == previous.pid,
               subrole: candidateSubrole,
               evidence: evidence,
               textBeforeCaretMatches: true
           ) {
            self.placed?.field = candidate
            self.placed?.typed = matched.text
            self.placed?.anchor = matched.anchor
            Self.log.notice("rebound live field in pid \(candidate.pid, privacy: .public) after AX element change")
            return nil
        }
        return .refused("focus moved (\(TextInserter.describe(originalNow)), same element: \(originalNow.element == previous))")
    }

    /// Strict caret read for same-PID AX element rebinding: requires an exact folded match
    /// starting on a word boundary with sufficient length or exact anchor continuity.
    nonisolated private static func rebindMatchBeforeCaret(
        _ typed: String,
        previousAnchor: Int?,
        in field: TextInserter.Field
    ) -> TextInserter.CaretMatch?? {
        let element = field.element
        AXUIElementSetMessagingTimeout(element, TextInserter.axTimeout)
        var rangeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeValue) == .success,
              let rangeValue, CFGetTypeID(rangeValue) == AXValueGetTypeID() else { return nil }
        var selection = CFRange()
        guard AXValueGetValue(rangeValue as! AXValue, .cfRange, &selection) else { return nil }
        guard selection.length == 0 else { return .some(nil) }
        guard !typed.isEmpty, selection.location > 0 else { return .some(nil) }

        let readStart = max(0, selection.location - (typed.utf16.count + 32))
        var range = CFRange(location: readStart, length: selection.location - readStart)
        guard let argument = AXValueCreate(.cfRange, &range) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, kAXStringForRangeParameterizedAttribute as CFString,
                                                         argument, &value) == .success,
              let beforeCaret = value as? String else { return nil }

        guard let matched = LiveEdit.matchBeforeCaretForRebind(
            beforeCaret: beforeCaret,
            typed: typed,
            selectionLocation: selection.location,
            previousAnchor: previousAnchor
        ) else {
            return .some(nil)
        }
        return .some(.some(TextInserter.CaretMatch(text: matched, anchor: max(0, selection.location - matched.utf16.count))))
    }

    /// Posts the edit, keeping `placed.typed` exact after every step. Revalidates secure input
    /// and frontmost app on every step, tolerates transient AX timeouts and same-app non-secure
    /// element re-renders so deletes don't leave text cut short, and never posts after `abort()`.
    /// `last`: nothing reads the field after this edit.
    private func apply(_ edit: LiveEdit.Edit, last: Bool = false) async -> String? {
        guard !aborted, let initialPlaced = placed, !edit.isEmpty else {
            return aborted ? "cancelled" : nil
        }
        let expectedPID = initialPlaced.pid
        var expectedField = initialPlaced.field
        var suspended = false
        var postedDelete = false
        defer {
            if suspended { suspendCancelKeys(false) }
        }
        var failure: String?
        if edit.deleting > 0 {
            if aborted { return "cancelled" }
            if IsSecureEventInputEnabled() { return "secure input came on" }
            if NSWorkspace.shared.frontmostApplication?.processIdentifier != expectedPID {
                return "another app is in front"
            }
            // ⌫ is a hotkey while the shortcut is held: off, or it would start over instead of deleting.
            suspendCancelKeys(true)
            suspended = true
            for i in 0..<edit.deleting {
                if aborted {
                    failure = "cancelled"
                    break
                }
                if IsSecureEventInputEnabled() {
                    failure = "secure input came on"
                    break
                }
                if NSWorkspace.shared.frontmostApplication?.processIdentifier != expectedPID {
                    failure = "another app is in front"
                    break
                }
                if i > 0, i % 10 == 0 {
                    if let reason = await midEditRecheck(expectedField: &expectedField, expectedPID: expectedPID, afterDeletes: false) {
                        failure = reason
                        break
                    }
                }
                TextInserter.postKey(CGKeyCode(kVK_Delete), flags: [], source: source)
                postedDelete = true
                if placed?.typed.isEmpty == false { placed?.typed.removeLast() }
                if i + 1 < edit.deleting {
                    try? await Task.sleep(for: .milliseconds(2))
                }
            }
            if failure == nil, !edit.typing.isEmpty {
                try? await Task.sleep(for: .milliseconds(10))
                if let reason = await midEditRecheck(expectedField: &expectedField, expectedPID: expectedPID, afterDeletes: true) {
                    failure = reason
                }
            }
        }
        if failure == nil {
            for (index, chunk) in LiveEdit.chunks(of: edit.typing).enumerated() {
                if aborted {
                    failure = "cancelled"
                    break
                }
                if IsSecureEventInputEnabled() {
                    failure = "secure input came on"
                    break
                }
                if NSWorkspace.shared.frontmostApplication?.processIdentifier != expectedPID {
                    failure = "another app is in front"
                    break
                }
                if index > 0, index % 10 == 0 {
                    if let reason = await midEditRecheck(expectedField: &expectedField, expectedPID: expectedPID, afterDeletes: postedDelete) {
                        failure = reason
                        break
                    }
                }
                TextInserter.postText(Array(chunk.utf16), source: source)
                placed?.typed += chunk
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        if suspended && postedDelete && !aborted {
            // The window server may route the last ⌫ after posting returns.
            if last {
                // The cancel keys stay off as long, but nobody waits for it.
                suspended = false
                Task { [suspendCancelKeys] in
                    try? await Task.sleep(for: .milliseconds(80))
                    suspendCancelKeys(false)
                }
            } else {
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
        return failure
    }

    /// Mid-edit focus check that tolerates transient AX timeouts and same-app non-secure
    /// element re-renders (which Electron triggers during deletes) while still stopping
    /// immediately on app switches, secure input, or password fields.
    private func midEditRecheck(
        expectedField: inout TextInserter.Field,
        expectedPID: pid_t?,
        afterDeletes: Bool
    ) async -> String? {
        if aborted { return "cancelled" }
        if IsSecureEventInputEnabled() { return "secure input came on" }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != expectedPID {
            return "another app is in front"
        }
        let field = expectedField
        let now = await Task.detached { TextInserter.recheck(field, pid: expectedPID) }.value
        if case .element(let el, let subrole) = now {
            evidence.record(subrole, about: el)
        }
        if aborted { return "cancelled" }
        if IsSecureEventInputEnabled() { return "secure input came on" }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != expectedPID {
            return "another app is in front"
        }
        switch now {
        case .noElement(.cannotComplete), .noElement(.invalidUIElement):
            return nil
        case .element(_, .failed(.cannotComplete)), .element(_, .failed(.invalidUIElement)):
            return nil
        default:
            break
        }
        if WriteSafety.mayKeepTyping(into: expectedField, now: now) {
            return nil
        }
        if case .element(let candidate, _) = now, candidate != expectedField, candidate.pid == expectedField.pid {
            let candidateSubrole = await Task.detached { TextInserter.subrole(of: candidate) }.value
            evidence.record(candidateSubrole, about: candidate)
            if aborted { return "cancelled" }
            if IsSecureEventInputEnabled() { return "secure input came on" }
            if NSWorkspace.shared.frontmostApplication?.processIdentifier != expectedPID {
                return "another app is in front"
            }
            if candidateSubrole == .secure || evidence.anySecure {
                return "password field took focus"
            }
            if afterDeletes || candidateSubrole == .notSecure || candidateSubrole == .failed(.noValue)
                || candidateSubrole == .failed(.cannotComplete) || candidateSubrole == .failed(.invalidUIElement) {
                expectedField = candidate
                placed?.field = candidate
                return nil
            }
        }
        return "focus moved while editing (\(TextInserter.describe(now)))"
    }
}
