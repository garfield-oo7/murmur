import Foundation

/// The words typed into the focused field while you dictate, and the edit that turns what
/// is there into the newest words. Counts are in `Character`s: one ⌫ deletes one.
public enum LiveEdit {
    /// Delete `deleting` characters before the caret, then type `typing`.
    public struct Edit: Equatable, Sendable {
        public let deleting: Int
        public let typing: String

        public init(deleting: Int, typing: String) {
            self.deleting = deleting
            self.typing = typing
        }

        public var isEmpty: Bool { deleting == 0 && typing.isEmpty }
    }

    /// The settled words, then the guesses after them. A guess that starts a sentence gets
    /// its capital now, so when it settles the edit only adds its punctuation.
    public static func text(settled: String, pending: String) -> String {
        let settled = settled.trimmingCharacters(in: .whitespacesAndNewlines)
        var pending = pending.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = pending.first, settled.last.map({ ".?!".contains($0) }) ?? true {
            pending = first.uppercased() + pending.dropFirst()
        }
        return typeable(LiveCaption.join(settled, pending))
    }

    /// `text` with each line break turned into a space: a typed line break could send a message.
    public static func typeable(_ text: String) -> String {
        String(text.map { $0.isNewline ? " " : $0 })
    }

    /// Whether `fieldText`, read back from the field, is what Murmur typed there. Case,
    /// curly quotes, non-breaking spaces, and smart ellipses/dashes don't count: apps change
    /// them as the words are typed.
    public static func matches(fieldText: String, typed: String) -> Bool {
        folded(fieldText) == folded(typed)
    }

    /// The edit from `typed`, what is in the field, to `target`: keep what they share at the
    /// start, delete the rest of `typed` and type the rest of `target`.
    public static func edit(from typed: String, to target: String) -> Edit {
        let kept = zip(typed, target).prefix { $0 == $1 }.count
        return Edit(deleting: typed.count - kept, typing: String(target.dropFirst(kept)))
    }

    /// Like `edit(from:to:)`, but treats app-substituted smart punctuation (curly quotes,
    /// non-breaking spaces, smart ellipses/em-dashes) in `fieldText` as already matching
    /// `target`, avoiding unnecessary backspaces when only punctuation or trailing text changed.
    /// Case differences are still corrected.
    public static func reconcileEdit(from fieldText: String, to target: String) -> Edit {
        var fi = fieldText.startIndex
        var ti = target.startIndex
        while fi < fieldText.endIndex, ti < target.endIndex {
            let fc = fieldText[fi]
            let tc = target[ti]
            if sameTypedCharacter(fc, tc) {
                fi = fieldText.index(after: fi)
                ti = target.index(after: ti)
            } else if fc == "…", target[ti...].hasPrefix("...") {
                fi = fieldText.index(after: fi)
                ti = target.index(ti, offsetBy: 3)
            } else if fc == "—", target[ti...].hasPrefix("--") {
                fi = fieldText.index(after: fi)
                ti = target.index(ti, offsetBy: 2)
            } else {
                break
            }
        }
        return Edit(deleting: fieldText[fi...].count, typing: String(target[ti...]))
    }

    /// `text` as key events: up to `limit` UTF-16 units each (some apps truncate longer ones), never
    /// splitting a character, and never two in a row that start with a space. With "Add full stop
    /// with double-space" on, macOS looks only at the first character of each event: two such events
    /// within about 0.4 s are a double space to it, so it swallows the second whole and writes ". "
    /// over the letter before. An edit often starts with a space, so one never ends on such an event.
    public static func chunks(of text: String, limit: Int = 20) -> [String] {
        var chunks: [[Character]] = [], chunk: [Character] = [], units = 0
        for character in text {
            if !chunk.isEmpty, units + character.utf16.count > limit {
                var carried: [Character] = []
                if character.isWhitespace, chunk.count > 1, chunk.last?.isWhitespace == false { carried = [chunk.removeLast()] }
                chunks.append(chunk)
                chunk = carried
                units = carried.reduce(0) { $0 + $1.utf16.count }
            }
            chunk.append(character)
            units += character.utf16.count
        }
        if !chunk.isEmpty { chunks.append(chunk) }
        if let last = chunks.last, last[0].isWhitespace, last.count > 1, let end = last.lastIndex(where: { !$0.isWhitespace }) {
            chunks[chunks.count - 1] = Array(last[..<end])
            chunks.append(Array(last[end...]))
        }
        return chunks.map { String($0) }
    }

    /// One changed run of words: at `offset` UTF-16 units into the text in the field, `deleted`
    /// becomes `typing`. `typing` is never empty: a pure deletion retypes a letter beside it,
    /// because removing a selection takes ⌫, which is Murmur's own hotkey while the key is held.
    public struct Piece: Equatable, Sendable {
        public let offset: Int
        public let deleted: String
        public let typing: String
    }

    /// Runs of changed words closer than this many characters are replaced as one.
    static let pieceGap = 12

    /// Only what changed between the text in the field and `target`, last piece first, so doing one
    /// leaves the offsets of the rest valid. Differences an app makes by itself (curly quotes) stay.
    public static func pieces(from fieldText: String, to target: String) -> [Piece] {
        let old = words(fieldText), new = words(target)
        func same(_ a: [Character], _ b: [Character]) -> Bool { a.count == b.count && zip(a, b).allSatisfy(sameTypedCharacter) }
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in new.difference(from: old, by: same) {
            switch change {
            case .remove(let i, _, _): removed.insert(i)
            case .insert(let i, _, _): inserted.insert(i)
            }
        }
        // Runs as character ranges of both texts, joined when little lies between them.
        var runs: [(old: Range<Int>, new: Range<Int>)] = []
        var (i, j, at, to) = (0, 0, 0, 0)
        while i < old.count || j < new.count {
            let (startAt, startTo) = (at, to)
            while i < old.count, removed.contains(i) { at += old[i].count; i += 1 }
            while j < new.count, inserted.contains(j) { to += new[j].count; j += 1 }
            if at > startAt || to > startTo {
                if let last = runs.last, startAt - last.old.upperBound < pieceGap {
                    runs[runs.count - 1] = (last.old.lowerBound..<at, last.new.lowerBound..<to)
                } else {
                    runs.append((startAt..<at, startTo..<to))
                }
            } else {
                at += old[i].count; to += new[j].count
                i += 1; j += 1
            }
        }
        let field = Array(fieldText), wanted = Array(target)
        return runs.reversed().map { run in
            var (from, upTo, first, end) = (run.old.lowerBound, run.old.upperBound, run.new.lowerBound, run.new.upperBound)
            while from < upTo, first < end, sameTypedCharacter(field[from], wanted[first]) { from += 1; first += 1 }
            while from < upTo, first < end, sameTypedCharacter(field[upTo - 1], wanted[end - 1]) { upTo -= 1; end -= 1 }
            if first == end, from < upTo {
                // Nothing to type: take in the nearest kept character that isn't a space.
                if let left = field[..<from].lastIndex(where: { !$0.isWhitespace }) { first -= from - left; from = left }
                else if let right = field[upTo...].firstIndex(where: { !$0.isWhitespace }) { end += right + 1 - upTo; upTo = right + 1 }
            }
            // Pieces are typed milliseconds apart, and two events that start with a space make a full stop.
            while first < end, first > 0, from > 0, wanted[first].isWhitespace { from -= 1; first -= 1 }
            return Piece(offset: String(field[..<from]).utf16.count, deleted: String(field[from..<upTo]), typing: String(wanted[first..<end]))
        }.filter { !$0.deleted.isEmpty || !$0.typing.isEmpty }
    }

    /// Words, each with the spaces before it; spaces at the very end stand alone.
    private static func words(_ text: String) -> [[Character]] {
        var out: [[Character]] = []
        for c in text {
            if let last = out.last?.last, c.isWhitespace == last.isWhitespace || last.isWhitespace { out[out.count - 1].append(c) }
            else { out.append([c]) }
        }
        return out
    }

    /// Finds the exact substring at the end of `beforeCaret` that corresponds to `typed`,
    /// or nil if the caret is not right after what Murmur typed.
    ///
    /// Tolerates smart-punctuation length changes (`...` → `…`, `--` → `—`), non-breaking
    /// spaces, a trimmed leading space at a safe boundary, and at most one missing or extra
    /// interior apostrophe/quote character at exact folded alignment. Never allows letter or
    /// digit edits and never swallows characters outside the matched span.
    public static func matchBeforeCaret(
        beforeCaret: String,
        typed: String,
        ownedByAnchor: String? = nil
    ) -> String? {
        guard !typed.isEmpty else { return "" }

        let foldedTyped = folded(typed)
        if let owned = ownedByAnchor, folded(owned) == foldedTyped {
            return owned
        }
        if let exact = exactFoldedSuffix(of: beforeCaret, matchingFolded: foldedTyped) {
            return exact
        }
        if typed.hasPrefix(" ") {
            let trimmed = String(typed.dropFirst())
            if !trimmed.isEmpty,
               let suffix = exactFoldedSuffix(of: beforeCaret, matchingFolded: folded(trimmed)),
               isValidTrimmedPrefix(in: beforeCaret, suffix: suffix) {
                return suffix
            }
        }

        if let recovered = singlePunctuationFoldedSuffix(of: beforeCaret, matchingFolded: foldedTyped) {
            return recovered
        }
        if typed.hasPrefix(" ") {
            let trimmed = String(typed.dropFirst())
            if !trimmed.isEmpty,
               let recovered = singlePunctuationFoldedSuffix(of: beforeCaret, matchingFolded: folded(trimmed)),
               isValidTrimmedPrefix(in: beforeCaret, suffix: recovered) {
                return recovered
            }
        }
        return nil
    }

    /// Strict matcher for rebinding live typing to a different `AXUIElement` in the same app
    /// (e.g. Electron/Chromium DOM re-render). Refuses punctuation drift, mid-word suffixes
    /// (such as `"a"` inside `"data"`), and short ambiguous matches without exact anchor continuity.
    public static func matchBeforeCaretForRebind(
        beforeCaret: String,
        typed: String,
        selectionLocation: Int,
        previousAnchor: Int?
    ) -> String? {
        guard !typed.isEmpty, selectionLocation >= 0 else { return nil }

        let foldedTyped = folded(typed)
        let candidate: String?
        if let exact = exactFoldedSuffix(of: beforeCaret, matchingFolded: foldedTyped) {
            candidate = exact
        } else if typed.hasPrefix(" ") {
            let trimmed = String(typed.dropFirst())
            if !trimmed.isEmpty,
               let suffix = exactFoldedSuffix(of: beforeCaret, matchingFolded: folded(trimmed)),
               isValidTrimmedPrefix(in: beforeCaret, suffix: suffix, selectionLocation: selectionLocation) {
                candidate = suffix
            } else {
                candidate = nil
            }
        } else {
            candidate = nil
        }

        guard let matched = candidate, !matched.isEmpty else { return nil }
        let matchedUTF16 = matched.utf16.count
        guard selectionLocation >= matchedUTF16 else { return nil }
        let matchedAnchor = selectionLocation - matchedUTF16

        let prefixCount = beforeCaret.count - matched.count
        if prefixCount == 0 {
            guard matchedAnchor == 0 else { return nil }
        } else {
            let prev = beforeCaret[beforeCaret.index(beforeCaret.startIndex, offsetBy: prefixCount - 1)]
            let startsWithWhitespace = matched.first?.isWhitespace == true
            if !startsWithWhitespace, prev.isLetter || prev.isNumber {
                return nil
            }
        }

        guard WriteSafety.hasRebindContinuity(
            typed: typed,
            matchedAnchor: matchedAnchor,
            previousAnchor: previousAnchor
        ) else {
            return nil
        }

        return matched
    }

    /// How what is in the field differs from `typed`, for the log: places and kinds of characters, never
    /// the text. Compares back from the caret.
    public static func mismatch(typed: String, beforeCaret: String) -> String {
        func kind(_ c: Character?) -> String {
            guard let c else { return "nothing" }
            if c.isNewline { return "line break" }
            if c.isWhitespace { return "space" }
            if c == "." { return "full stop" }
            return c.isLetter ? "letter" : c.isNumber ? "digit" : c.isPunctuation ? "punctuation" : "other"
        }
        let (want, have) = (Array(typed), Array(beforeCaret))
        let same = zip(want.reversed(), have.reversed()).prefix { sameTypedCharacter($0, $1) }.count
        var line = "typed \(want.count), \(same) match back from the caret, then typed \(kind(want.dropLast(same).last)) but found \(kind(have.dropLast(same).last))"
        // Words cut from the middle line up again further left; a caret elsewhere never does.
        let rest = Array(want.dropLast(same)), left = Array(have.dropLast(same).suffix(12))
        if left.count == 12, let end = (12...max(12, rest.count)).last(where: { $0 <= rest.count && zip(rest[($0 - 12)..<$0], left).allSatisfy { sameTypedCharacter($0, $1) } }) {
            line += ", \(rest.count - end) missing there"
        }
        return line
    }

    private static func isValidTrimmedPrefix(
        in beforeCaret: String,
        suffix: String,
        selectionLocation: Int? = nil
    ) -> Bool {
        let prefixCount = beforeCaret.count - suffix.count
        if prefixCount == 0 {
            if let selectionLocation {
                return selectionLocation == suffix.utf16.count
            }
            return true
        }
        let prev = beforeCaret[beforeCaret.index(beforeCaret.startIndex, offsetBy: prefixCount - 1)]
        return isSafeLeadingBoundary(prev)
    }

    private static func isSafeLeadingBoundary(_ c: Character) -> Bool {
        c.unicodeScalars.allSatisfy {
            CharacterSet.whitespacesAndNewlines.contains($0) || "([{\"'“‘/".unicodeScalars.contains($0)
        }
    }

    private static func isToleratedInteriorPunctuation(_ c: Character) -> Bool {
        c == "'" || c == "\""
    }

    private static func sameTypedCharacter(_ a: Character, _ b: Character) -> Bool {
        if a == b { return true }
        return normalizeOneToOne(a) == normalizeOneToOne(b)
    }

    private static func normalizeOneToOne(_ c: Character) -> Character {
        switch c {
        case "‘", "’", "\u{02BC}", "\u{2032}": "'"
        case "“", "”": "\""
        case "\u{00A0}", "\u{202F}": " "
        default: c
        }
    }

    private static func foldedChar(_ c: Character) -> String {
        switch c {
        case "‘", "’", "\u{02BC}", "\u{2032}": "'"
        case "“", "”": "\""
        case "\u{00A0}", "\u{202F}": " "
        case "…": "..."
        case "—": "--"
        default: c.lowercased()
        }
    }

    private static func folded(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        for c in text { result += foldedChar(c) }
        return result
    }

    /// Scans backwards from the end of `beforeCaret` until the folded character count reaches
    /// `foldedTarget.count`, handling 1-to-many expansions like `…` → `...`.
    private static func exactFoldedSuffix(of beforeCaret: String, matchingFolded foldedTarget: String) -> String? {
        let targetCount = foldedTarget.count
        var accCount = 0
        var index = beforeCaret.endIndex
        while index > beforeCaret.startIndex, accCount < targetCount {
            index = beforeCaret.index(before: index)
            accCount += foldedChar(beforeCaret[index]).count
        }
        guard accCount == targetCount else { return nil }
        let candidate = String(beforeCaret[index...])
        return folded(candidate) == foldedTarget ? candidate : nil
    }

    /// Matches a suffix of `beforeCaret` that equals `foldedTarget` up to a single missing or
    /// extra strictly-interior apostrophe/quote character. All other characters must match
    /// identically after folding, and the match never begins mid-word.
    private static func singlePunctuationFoldedSuffix(
        of beforeCaret: String,
        matchingFolded foldedTarget: String
    ) -> String? {
        let targetChars = Array(foldedTarget)
        guard targetChars.count >= 3, !beforeCaret.isEmpty else { return nil }

        let beforeChars = Array(beforeCaret)
        let foldedBefore = beforeChars.map(foldedChar)
        let flatBefore = Array(foldedBefore.joined())

        var offsets = [Int]()
        offsets.reserveCapacity(beforeChars.count + 1)
        var pos = 0
        for piece in foldedBefore {
            offsets.append(pos)
            pos += piece.count
        }
        offsets.append(pos)

        let totalFolded = flatBefore.count
        for i in 0..<beforeChars.count {
            let foldedLen = totalFolded - offsets[i]
            guard abs(foldedLen - targetChars.count) == 1 else { continue }
            if i > 0 {
                let prev = beforeChars[i - 1]
                let curr = beforeChars[i]
                if prev.isLetter || prev.isNumber, curr.isLetter || curr.isNumber {
                    continue
                }
            }
            let slice = Array(flatBefore[offsets[i]...])
            if matchesWithSingleInteriorPunctuation(slice, targetChars) {
                return String(beforeChars[i...])
            }
        }
        return nil
    }

    private static func matchesWithSingleInteriorPunctuation(_ a: [Character], _ b: [Character]) -> Bool {
        let (shorter, longer) = a.count < b.count ? (a, b) : (b, a)
        guard longer.count == shorter.count + 1, shorter.count >= 2 else { return false }
        let prefix = zip(shorter, longer).prefix { $0 == $1 }.count
        let suffix = zip(shorter.reversed(), longer.reversed()).prefix { $0 == $1 }.count
        let lo = max(1, shorter.count - suffix)
        let hi = min(longer.count - 2, prefix)
        guard lo <= hi else { return false }
        return (lo...hi).contains { isToleratedInteriorPunctuation(longer[$0]) }
    }
}
