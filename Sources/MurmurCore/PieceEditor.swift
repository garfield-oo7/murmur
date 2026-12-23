import Foundation

/// A focused text box as accessibility and the keyboard see it. Offsets are UTF-16 units into the
/// whole box. Keys reach the app later than accessibility calls do, so nothing here may assume a key
/// has landed until the box says so.
@MainActor public protocol EditableField: AnyObject {
    /// Asks for this selection. False only when the app surely won't carry it out, even later.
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
///
/// A busy app can accept a selection and show it a second later. So once one has been asked for,
/// nothing here or in the caller may press ⌫: it would land wherever that selection put the caret,
/// in words the user wrote. The edit waits for the box, and stops if it never answers.
@MainActor public enum PieceEditor {
    public enum Outcome: Equatable {
        case done
        /// The box was never touched: the caller can still make the edit by deleting back.
        case untouched
        /// Stopped, with the box holding about `text`. No key may follow.
        case stopped(String, text: String)
    }

    /// `typed` is in the box at `anchor` with the caret right after it, as just read back. `patience`
    /// is for all the waiting together; an app that isn't busy uses a few hundredths of it.
    public static func edit(_ field: some EditableField, typed: String, at anchor: Int, to target: String,
                            patience: Duration = .seconds(3)) async -> Outcome {
        let pieces = LiveEdit.pieces(from: typed, to: target)
        guard !pieces.isEmpty else { return .done }
        guard await endsAt(anchor + typed.utf16.count, field) else { return .untouched }

        var text = typed, left = patience
        for piece in pieces {
            let start = anchor + piece.offset
            let old = start..<start + piece.deleted.utf16.count
            let caret = anchor + text.utf16.count
            if old != caret..<caret {
                switch await select(field, old, &left, { await shows(field, old, piece.deleted) }) {
                case .shown: break
                case .refused where text == typed: return .untouched
                case .refused, .neverShown:
                    // Requests are carried out in order, so this one outlasts the late one.
                    _ = await field.select(caret..<caret)
                    return .stopped("the app didn't select the words to change", text: text)
                }
            }
            if let reason = await field.refusal() { return .stopped(reason, text: text) }
            for chunk in LiveEdit.chunks(of: piece.typing) { await field.type(chunk) }
            let units = Array(text.utf16)
            text = String(decoding: units[..<piece.offset], as: UTF16.self) + piece.typing
                + String(decoding: units[(piece.offset + piece.deleted.utf16.count)...], as: UTF16.self)
            // The next selection would overtake keys still on their way.
            let typedRange = start..<start + piece.typing.utf16.count
            guard await until(.seconds(60), &left, {
                guard await field.selection() == typedRange.upperBound..<typedRange.upperBound,
                      let now = await field.text(in: typedRange) else { return false }
                return LiveEdit.matches(fieldText: now, typed: piece.typing)
            }) else { return .stopped("the typed words didn't show up", text: text) }
        }
        let caret = anchor + text.utf16.count
        if await field.selection() != caret..<caret {
            guard await select(field, caret..<caret, &left, { await field.selection() == caret..<caret }) == .shown else {
                return .stopped("the caret couldn't be put back", text: text)
            }
        }
        return .done
    }

    /// Whether nothing follows `end`. T3's accessibility text has nothing between paragraphs, so the
    /// end of one and the start of the next are the same place, and typing over a selection that ends
    /// there joins them. An app too busy to answer looks the same as the end, so it must answer about
    /// the last letter too.
    private static func endsAt(_ end: Int, _ field: some EditableField) async -> Bool {
        for _ in 0..<2 {
            if let next = await field.text(in: end..<end + 1), !next.isEmpty { return false }
            guard end > 0, let last = await field.text(in: end - 1..<end), !last.isEmpty else { return false }
        }
        return true
    }

    private enum Selected { case shown, refused, neverShown }

    /// Asks for a selection until it shows. A request that arrives while the page is updating is dropped
    /// without a word, so it is repeated, less and less often: a busy page carries them all out at once.
    private static func select(_ field: some EditableField, _ range: Range<Int>, _ left: inout Duration, _ shows: () async -> Bool) async -> Selected {
        var turn = Duration.milliseconds(40), asked = 0
        repeat {
            guard await field.select(range) else { return asked == 0 ? .refused : .neverShown }
            asked += 1
            if await until(turn, &left, shows) {
                guard asked > 1 else { return .shown }
                // Let the repeats run out before any key.
                try? await Task.sleep(for: .milliseconds(30))
                if await shows() { return .shown }
            }
            turn *= 2
        } while left > .zero
        return .neverShown
    }

    private static func shows(_ field: some EditableField, _ range: Range<Int>, _ text: String) async -> Bool {
        guard await field.selection() == range else { return false }
        return range.isEmpty ? true : await field.text(in: range) == text
    }

    /// One look costs at most this much patience. A busy Mac can freeze Murmur itself for a while, which
    /// says nothing about the app.
    private static let costliestLook = Duration.milliseconds(500)

    /// Waits up to `turn` of what is `left`.
    private static func until(_ turn: Duration, _ left: inout Duration, _ holds: () async -> Bool) async -> Bool {
        var turn = min(turn, left)
        while true {
            let began = ContinuousClock.now
            if await holds() { return true }
            guard turn > .zero else { return false }
            try? await Task.sleep(for: .milliseconds(1))
            let cost = min(ContinuousClock.now - began, costliestLook)
            turn -= cost
            left -= cost
        }
    }
}
