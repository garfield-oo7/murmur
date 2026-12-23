import Foundation

/// A focused text box as accessibility and the keyboard see it. Offsets are UTF-16 units into the
/// whole box. Keys reach the app later than accessibility calls do, so nothing here may assume a key
/// has landed until the box says so.
@MainActor public protocol EditableField: AnyObject {
    /// Asks for this selection. False when the app refuses outright.
    func select(_ range: Range<Int>) async -> Bool
    /// The selection now, nil when unreadable.
    func selection() async -> Range<Int>?
    /// The text in a range, nil when unreadable.
    func text(in range: Range<Int>) async -> String?
    /// Whether it is still right to press keys: nil, or why not.
    func refusal() async -> String?
    /// Presses keys that type `chunk` over the selection.
    func type(_ chunk: String) async
}

/// Turns the live words into the final text by replacing only the words that changed: selects each
/// run through accessibility and types over it, last first. Deleting back to the first change
/// instead retypes nearly everything when a long dictation has one early fix.
@MainActor public enum PieceEditor {
    public enum Outcome: Equatable {
        case done
        /// Nothing is half done: the box holds `text` with the caret after it, or was never touched.
        /// The caller can still make the edit by deleting back.
        case unsupported(text: String)
        /// As `unsupported`, but only because of where the caret is: the app itself is fine.
        case notHere(text: String)
        /// Stopped, with the box holding about `text`.
        case stopped(String, text: String)
    }

    /// `typed` is in the box at `anchor` with the caret right after it, as just read back.
    public static func edit(_ field: some EditableField, typed: String, at anchor: Int, to target: String,
                            patience: Duration = .milliseconds(250)) async -> Outcome {
        let pieces = LiveEdit.pieces(from: typed, to: target)
        guard !pieces.isEmpty else { return .done }
        let end = anchor + typed.utf16.count
        // T3's accessibility text has nothing between paragraphs, so the end of one and the start of the
        // next are the same place, and a selection ending there takes the break with it. The next
        // paragraph's first letter touching the caret gives it away.
        if let next = await field.text(in: end..<end + 1)?.first, next.isNewline || !next.isWhitespace { return .notHere(text: typed) }

        var text = typed
        for piece in pieces {
            let start = anchor + piece.offset
            let old = start..<start + piece.deleted.utf16.count
            let caret = anchor + text.utf16.count
            if old != caret..<caret {
                guard await select(field, old, patience, { await shows(field, old, piece.deleted) }) else {
                    // The caret belongs at the end for deleting back to work: put it there if it moved.
                    if await field.selection() == caret..<caret { return .unsupported(text: text) }
                    guard await select(field, caret..<caret, patience, { await field.selection() == caret..<caret }) else {
                        return .stopped("the caret couldn't be put back", text: text)
                    }
                    return .unsupported(text: text)
                }
            }
            if let reason = await field.refusal() { return .stopped(reason, text: text) }
            for chunk in LiveEdit.chunks(of: piece.typing) { await field.type(chunk) }
            let units = Array(text.utf16)
            text = String(decoding: units[..<piece.offset], as: UTF16.self) + piece.typing
                + String(decoding: units[(piece.offset + piece.deleted.utf16.count)...], as: UTF16.self)
            // The next selection would overtake keys still on their way.
            let typedRange = start..<start + piece.typing.utf16.count
            guard await until(patience * 2, {
                guard await field.selection() == typedRange.upperBound..<typedRange.upperBound,
                      let now = await field.text(in: typedRange) else { return false }
                return LiveEdit.matches(fieldText: now, typed: piece.typing)
            }) else { return .stopped("the typed words didn't show up", text: text) }
        }
        let caret = anchor + text.utf16.count
        if await field.selection() != caret..<caret {
            _ = await select(field, caret..<caret, patience) { await field.selection() == caret..<caret }
        }
        return .done
    }

    /// Asks for a selection until it shows. A request that arrives while the page is updating is dropped
    /// without a word, so it is repeated.
    private static func select(_ field: some EditableField, _ range: Range<Int>, _ patience: Duration, _ shows: () async -> Bool) async -> Bool {
        var left = patience
        repeat {
            guard await field.select(range) else { return false }
            let turn = min(left, .milliseconds(40))
            if await until(turn, shows) { return true }
            left -= turn
        } while left > .zero
        return false
    }

    private static func shows(_ field: some EditableField, _ range: Range<Int>, _ text: String) async -> Bool {
        guard await field.selection() == range else { return false }
        return range.isEmpty ? true : await field.text(in: range) == text
    }

    /// One look costs at most this much patience. A busy Mac can freeze Murmur for longer than the whole
    /// wait, and giving up after a single look would leave the edit half done.
    private static let costliestLook = Duration.milliseconds(50)

    private static func until(_ patience: Duration, _ holds: () async -> Bool) async -> Bool {
        var left = patience
        while true {
            let began = ContinuousClock.now
            if await holds() { return true }
            guard left > .zero else { return false }
            try? await Task.sleep(for: .milliseconds(1))
            left -= min(ContinuousClock.now - began, costliestLook)
        }
    }
}
