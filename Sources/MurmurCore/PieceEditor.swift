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
    /// Presses keys that type `chunk` over the selection. False, with nothing pressed, when they would go elsewhere.
    func type(_ chunk: String) async -> Bool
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
    /// is for the whole edit; an app that isn't busy uses a hundredth of it.
    public static func edit(_ field: some EditableField, typed: String, at anchor: Int, to target: String,
                            patience: Duration = .seconds(5)) async -> Outcome {
        let pieces = LiveEdit.pieces(from: typed, to: target)
        guard !pieces.isEmpty else { return .done }
        let end = anchor + typed.utf16.count
        guard await endsAt(end, field) else { return .untouched }

        var text = typed, left = patience
        var expected = end..<end
        for piece in pieces {
            let start = anchor + piece.offset
            let old = start..<start + piece.deleted.utf16.count
            let caret = anchor + text.utf16.count
            if old != expected {
                switch await select(field, old, from: expected, caret: caret, &left, { await shows(field, old, piece.deleted) }) {
                case .shown: break
                case .interrupted(let reason): return .stopped(reason, text: text)
                case .refused where text == typed: return .untouched
                case .refused, .neverShown:
                    // Outlast a queued selection without taking the caret back from a click.
                    if await field.refusal() == nil, let now = await field.selection(), now == old || now == expected {
                        _ = await field.select(caret..<caret)
                    }
                    return .stopped("the app didn't select the words to change", text: text)
                }
            }
            expected = old
            var offset = start
            for (n, chunk) in LiveEdit.chunks(of: piece.typing).enumerated() {
                if let reason = await spend(&left, { await field.refusal() }) { return .stopped(reason, text: text) }
                guard await field.selection() == expected else { return .stopped("the caret moved", text: text) }
                guard await field.type(chunk) else {
                    if n == 0, await field.refusal() == nil, await field.selection() == old {
                        _ = await field.select(caret..<caret)
                    }
                    return .stopped("another app came in front", text: text)
                }
                let range = offset..<offset + chunk.utf16.count
                offset = range.upperBound
                let next = offset..<offset
                // A queued key can leave the old selection visible. A third location belongs to the user.
                var moved = false
                let landed = await until(.seconds(60), &left) {
                    guard let current = await field.selection() else { return false }
                    if current != expected && current != next { moved = true; return true }
                    guard current == next, let now = await field.text(in: range) else { return false }
                    return LiveEdit.matches(fieldText: now, typed: chunk)
                }
                guard !moved else { return .stopped("the caret moved", text: text) }
                guard landed else { return .stopped("the typed words didn't show up", text: text) }
                expected = next
            }
            let units = Array(text.utf16)
            text = String(decoding: units[..<piece.offset], as: UTF16.self) + piece.typing
                + String(decoding: units[(piece.offset + piece.deleted.utf16.count)...], as: UTF16.self)
        }
        let caret = anchor + text.utf16.count
        if expected != caret..<caret {
            guard await ask(field, caret..<caret, from: expected, &left, { await field.selection() == caret..<caret }).shown else {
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
            // One unit is half an emoji, which some apps give as nothing.
            for length in 1...2 {
                if let next = await field.text(in: end..<end + length), !next.isEmpty { return false }
            }
            guard end > 0, let last = await field.text(in: end - 1..<end), !last.isEmpty else { return false }
        }
        return true
    }

    private enum Selected { case shown, refused, neverShown, interrupted(String) }

    /// Selects `range` so that nothing asked for earlier can still move the selection.
    ///
    /// A request that arrives while the page is updating is dropped without a word, so it is repeated. A
    /// page that was only frozen then carries out every copy, and one could land after the first key.
    /// Requests are carried out in order, so after a repeat the caret is asked for, and once that shows
    /// the range again: done when both showed at the first asking.
    private static func select(_ field: some EditableField, _ range: Range<Int>, from original: Range<Int>, caret: Int, _ left: inout Duration,
                               _ shows: () async -> Bool) async -> Selected {
        var clean = true, askedBefore = false, from = original
        while true {
            let asked = await ask(field, range, from: from, &left, shows)
            if let reason = asked.interruption { return .interrupted(reason) }
            guard asked.shown else { return asked.refused && !askedBefore ? .refused : .neverShown }
            if asked.times == 1, clean { return .shown }
            askedBefore = true
            let back = await ask(field, caret..<caret, from: range, &left) { await field.selection() == caret..<caret }
            if let reason = back.interruption { return .interrupted(reason) }
            from = caret..<caret
            guard back.shown else { return .neverShown }
            clean = back.times == 1
        }
    }

    /// Asks for one selection, less and less often, until it shows. `refused`: turned down at once.
    /// The first wait outlasts ordinary freezes, so that few requests are repeated: with 40 ms, a page
    /// freezing for 60 ms again and again never gave a clean answer.
    private static func ask(_ field: some EditableField, _ range: Range<Int>, from: Range<Int>, _ left: inout Duration,
                            _ shows: () async -> Bool) async -> (shown: Bool, times: Int, refused: Bool, interruption: String?) {
        var turn = Duration.milliseconds(300), times = 0
        repeat {
            if let reason = await field.refusal() { return (false, times, false, reason) }
            guard let current = await field.selection(), current == from || (times > 0 && current == range) else {
                return (false, times, false, "the caret moved")
            }
            guard await spend(&left, { await field.select(range) }) else { return (false, times, times == 0, nil) }
            times += 1
            if await until(turn, &left, shows) { return (true, times, false, nil) }
            turn *= 2
        } while left > .zero
        return (false, times, false, nil)
    }

    private static func shows(_ field: some EditableField, _ range: Range<Int>, _ text: String) async -> Bool {
        guard await field.selection() == range else { return false }
        return range.isEmpty ? true : await field.text(in: range) == text
    }

    /// One call costs at most this much patience. A busy Mac can freeze Murmur itself for a while, which
    /// says nothing about the app.
    private static let costliestCall = Duration.milliseconds(500)

    private static func spend<T>(_ left: inout Duration, _ call: () async -> T) async -> T {
        let began = ContinuousClock.now
        let answer = await call()
        left -= min(ContinuousClock.now - began, costliestCall)
        return answer
    }

    /// Waits up to `turn` of what is `left`.
    private static func until(_ turn: Duration, _ left: inout Duration, _ holds: () async -> Bool) async -> Bool {
        var turn = min(turn, left)
        while true {
            let began = ContinuousClock.now
            if await holds() { return true }
            guard turn > .zero else { return false }
            try? await Task.sleep(for: .milliseconds(1))
            let cost = min(ContinuousClock.now - began, costliestCall)
            turn -= cost
            left -= cost
        }
    }
}
