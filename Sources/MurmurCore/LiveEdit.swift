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

    /// Finds the exact substring at the end of `beforeCaret` that corresponds to `typed`,
    /// or nil if the caret is not right after what Murmur typed.
    ///
    /// Tolerates smart-punctuation length changes (`...` → `…`, `--` → `—`), non-breaking
    /// spaces, a trimmed leading space at a safe boundary, and minor localized drift (such as
    /// a dropped apostrophe or backspace) while still rejecting moved carets or unrelated text.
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
               let suffix = exactFoldedSuffix(of: beforeCaret, matchingFolded: folded(trimmed)) {
                let prefixCount = beforeCaret.count - suffix.count
                if prefixCount == 0 {
                    return suffix
                }
                let prev = beforeCaret[beforeCaret.index(beforeCaret.startIndex, offsetBy: prefixCount - 1)]
                if isSafeLeadingBoundary(prev) {
                    return suffix
                }
            }
        }

        let targetChars = Array(foldedTyped)
        if let owned = ownedByAnchor, !owned.isEmpty {
            let ownedChars = Array(folded(owned))
            if fuzzyMatches(candidate: ownedChars, target: targetChars, maxTolerance: 10, divisor: 10) {
                return owned
            }
        }

        guard targetChars.count >= 8, !beforeCaret.isEmpty else { return nil }
        return fuzzySuffixMatch(of: beforeCaret, targetChars: targetChars)
    }

    private static func isSafeLeadingBoundary(_ c: Character) -> Bool {
        c.unicodeScalars.allSatisfy {
            CharacterSet.whitespacesAndNewlines.contains($0) || "([{\"'“‘/".unicodeScalars.contains($0)
        }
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

    private static func fuzzyMatches(
        candidate: [Character],
        target: [Character],
        maxTolerance: Int,
        divisor: Int
    ) -> Bool {
        let maxLen = max(candidate.count, target.count)
        guard maxLen >= 4 else { return false }
        if maxLen < 8 {
            guard abs(candidate.count - target.count) <= 1 else { return false }
            let prefix = zip(candidate, target).prefix { $0 == $1 }.count
            let suffix = zip(candidate.reversed(), target.reversed()).prefix { $0 == $1 }.count
            guard prefix >= 2, suffix >= 1, prefix + suffix >= maxLen - 1 else { return false }
            return bandedLevenshtein(candidate, target, limit: 1) != nil
        }
        let tol = min(maxTolerance, max(2, maxLen / divisor))
        guard abs(candidate.count - target.count) <= tol else { return false }
        let tailLen = min(6, min(candidate.count, target.count) / 2)
        guard tailLen >= 2,
              bandedLevenshtein(Array(candidate.suffix(tailLen)), Array(target.suffix(tailLen)), limit: 1) != nil else {
            return false
        }
        return bandedLevenshtein(candidate, target, limit: tol) != nil
    }

    private static func fuzzySuffixMatch(of beforeCaret: String, targetChars: [Character]) -> String? {
        let tol = min(8, max(2, targetChars.count / 12))
        let beforeChars = Array(beforeCaret)
        let foldedBefore = beforeChars.map(foldedChar)
        let flatBefore = Array(foldedBefore.joined())
        let tailLen = min(8, max(4, targetChars.count / 3))
        guard flatBefore.count >= tailLen,
              bandedLevenshtein(Array(flatBefore.suffix(tailLen)), Array(targetChars.suffix(tailLen)), limit: 1) != nil else {
            return nil
        }

        // Map each original character index in `beforeChars` to its starting offset in `flatBefore`.
        var offsets = [Int]()
        offsets.reserveCapacity(beforeChars.count + 1)
        var pos = 0
        for piece in foldedBefore {
            offsets.append(pos)
            pos += piece.count
        }
        offsets.append(pos)

        let totalFolded = flatBefore.count
        let minFoldedLen = max(1, targetChars.count - tol)
        let maxFoldedLen = targetChars.count + tol
        let prefixLen = min(4, targetChars.count)
        let targetPrefix = Array(targetChars.prefix(prefixLen))

        var bestStart: Int?
        var bestDist = tol + 1
        for i in 0..<beforeChars.count {
            let foldedLen = totalFolded - offsets[i]
            guard foldedLen >= minFoldedLen, foldedLen <= maxFoldedLen else { continue }
            if i > 0 {
                // Never start mid-word (e.g. glued to the end of an earlier word like "helloDon't").
                let prev = beforeChars[i - 1]
                let curr = beforeChars[i]
                if prev.isLetter || prev.isNumber, curr.isLetter || curr.isNumber {
                    continue
                }
                if targetChars.first == " ", !curr.isWhitespace, !isSafeLeadingBoundary(prev) {
                    continue
                }
            }
            let slice = Array(flatBefore[offsets[i]...])
            // Require either start-of-field or a matching prefix so we don't bite into earlier words.
            if i > 0, bandedLevenshtein(Array(slice.prefix(prefixLen)), targetPrefix, limit: 1) == nil {
                continue
            }
            if let dist = bandedLevenshtein(slice, targetChars, limit: min(tol, bestDist - 1)) {
                bestDist = dist
                bestStart = i
                if dist == 0 { break }
            }
        }
        guard let bestStart else { return nil }
        return String(beforeChars[bestStart...])
    }

    /// Edit distance between `a` and `b` if it is `<= limit`, otherwise nil.
    private static func bandedLevenshtein(_ a: [Character], _ b: [Character], limit: Int) -> Int? {
        let m = a.count
        let n = b.count
        if abs(m - n) > limit { return nil }
        if m == 0 { return n }
        if n == 0 { return m }

        let inf = limit + 1
        var prev = Array(repeating: inf, count: n + 1)
        var curr = Array(repeating: inf, count: n + 1)
        for j in 0...min(n, limit) { prev[j] = j }

        for i in 1...m {
            let low = max(1, i - limit)
            let high = min(n, i + limit)
            curr[0] = i <= limit ? i : inf
            if low > 1 { curr[low - 1] = inf }
            var rowMin = curr[0]
            for j in low...high {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                let del = prev[j] + 1
                let ins = curr[j - 1] + 1
                let sub = prev[j - 1] + cost
                let val = min(del, min(ins, sub))
                curr[j] = val
                if val < rowMin { rowMin = val }
            }
            if high < n { curr[high + 1] = inf }
            if rowMin > limit { return nil }
            swap(&prev, &curr)
        }
        return prev[n] <= limit ? prev[n] : nil
    }
}
