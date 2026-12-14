import AppKit
import Carbon.HIToolbox
import MurmurCore
import os

/// Types the words into the focused field while you dictate and fixes them in place as the
/// recognizer revises them, then turns them into the final text at release. One per
/// dictation. Every write goes through one queue, so no two overlap.
final class LiveTyper {
    static let enabledKey = "typeWordsAsYouSpeak"
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    /// Whoever turned the old live text off ("Show words as you speak", or before that a
    /// toggle) keeps it off.
    static func migrate() {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: enabledKey) == nil else { return }
        let placement = defaults.string(forKey: "liveTextPlacement")
        if placement == "off" || placement == nil && defaults.object(forKey: "showLiveText") as? Bool == false {
            defaults.set(false, forKey: enabledKey)
        }
    }

    /// The field the first write went into, and exactly what Murmur has put there.
    private struct Placed {
        /// The frontmost app at the first write.
        let pid: pid_t?
        let field: TextInserter.Field
        /// A space before the words, decided at the first write.
        let space: String
        var typed: String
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
    /// The newest words not yet written; later ones replace them.
    private var wanted: String?
    private var queue: Task<Void, Never>?
    private let source = CGEventSource(stateID: .privateState)
    private static let log = Logger(subsystem: "io.github.garfield-oo7.Murmur", category: "live")

    /// `suspendCancelKeys`: turns the ⌫ and Esc hotkeys off (true) and back on around Murmur's own ⌫.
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
            if let reason = await self.refusalAfterRetries(placed) {
                Self.log.notice("not erasing: \(reason, privacy: .public)")
                return
            }
            await self.apply(LiveEdit.Edit(deleting: placed.typed.count, typing: ""))
        }.value
    }

    // MARK: Writing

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
        guard let placed else {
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
            self.placed = Placed(pid: target.pid, field: field, space: String(target.text.dropLast(text.count)),
                                 typed: "")
            await apply(LiveEdit.edit(from: "", to: target.text))
            return
        }
        var text = text
        while true {
            let edit = LiveEdit.edit(from: placed.typed, to: text.isEmpty ? "" : placed.space + text)
            guard !edit.isEmpty else { return }
            switch await refusal(placed, checkingCaret: false) {
            case nil:
                guard live else { return }
                await apply(edit)
                return
            case .refused(let reason):
                live = false
                Self.log.notice("stopped typing live: \(reason, privacy: .public)")
                return
            case .noAnswer:
                // A slow app (T3 times out a read now and then): keep typing once it answers.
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
        guard let placed, !placed.typed.isEmpty else { return .nothingTyped }
        if let reason = await refusalAfterRetries(placed) {
            Self.log.notice("left the live words as they are: \(reason, privacy: .public)")
            return .leftAsIs(reason)
        }
        let target = text.isEmpty ? "" : placed.space + text
        await apply(LiveEdit.edit(from: placed.typed, to: target))
        return self.placed?.typed == target ? .written : .leftAsIs("secure input came on")
    }

    private enum Refusal {
        /// The app didn't answer the focus read in time; it may on the next try.
        case noAnswer
        case refused(String)
    }

    private static let retryDelay: Duration = .milliseconds(250)

    /// `refusal` with the caret checked, asking again a few times while the app doesn't answer.
    private func refusalAfterRetries(_ placed: Placed) async -> String? {
        for _ in 0..<4 {
            switch await refusal(placed, checkingCaret: true) {
            case nil: return nil
            case .refused(let reason): return reason
            case .noAnswer: try? await Task.sleep(for: Self.retryDelay)
            }
        }
        return "the app didn't answer which field has focus"
    }

    /// Why the field may not be written now, nil if it may: the field of the first write must
    /// still have focus in the frontmost app, with secure input off, and with `checkingCaret`,
    /// where the field says, the caret right after what Murmur typed.
    private func refusal(_ placed: Placed, checkingCaret: Bool) async -> Refusal? {
        let (field, pid, typed) = (placed.field, placed.pid, placed.typed)
        var (now, follows) = await Task.detached {
            (TextInserter.recheck(field, pid: pid), checkingCaret ? TextInserter.caretFollows(typed, in: field) : nil)
        }.value
        if follows == false {
            // An app's accessibility text may lag the last keys typed: read once more.
            try? await Task.sleep(for: .milliseconds(120))
            follows = await Task.detached { TextInserter.caretFollows(typed, in: field) }.value
        }
        if IsSecureEventInputEnabled() { return .refused("secure input is on") }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != pid { return .refused("another app is in front") }
        switch now {
        case .noElement(.cannotComplete): return .noAnswer
        case .element(let element, .failed(.cannotComplete)) where element == field: return .noAnswer
        default: break
        }
        if !WriteSafety.mayKeepTyping(into: field, now: now) {
            return .refused("focus moved (\(TextInserter.describe(now)), same element: \(now.element == field))")
        }
        if follows == false { return .refused("the text before the caret is not what Murmur typed") }
        return nil
    }

    /// Posts the edit, keeping `placed.typed` exact after every step. Stops before a chunk
    /// when secure input has come on.
    private func apply(_ edit: LiveEdit.Edit) async {
        guard placed != nil, !edit.isEmpty else { return }
        if edit.deleting > 0 {
            guard !IsSecureEventInputEnabled() else { return }
            // ⌫ is a hotkey while the shortcut is held: off, or it would start over instead of deleting.
            suspendCancelKeys(true)
            for _ in 0..<edit.deleting { TextInserter.postKey(CGKeyCode(kVK_Delete), flags: []) }
            placed?.typed.removeLast(edit.deleting)
        }
        for chunk in Self.chunks(of: edit.typing) {
            guard !IsSecureEventInputEnabled() else { break }
            TextInserter.postText(Array(chunk.utf16), source: source)
            placed?.typed += chunk
            try? await Task.sleep(for: .milliseconds(5))
        }
        if edit.deleting > 0 {
            // The window server may route the last ⌫ after posting returns.
            try? await Task.sleep(for: .milliseconds(80))
            suspendCancelKeys(false)
        }
    }

    /// Up to 20 UTF-16 units each (some apps truncate longer strings per event), never
    /// splitting a character.
    private static func chunks(of text: String) -> [String] {
        var chunks: [String] = []
        var chunk = ""
        for character in text {
            if !chunk.isEmpty, chunk.utf16.count + character.utf16.count > 20 {
                chunks.append(chunk)
                chunk = ""
            }
            chunk.append(character)
        }
        if !chunk.isEmpty { chunks.append(chunk) }
        return chunks
    }
}
