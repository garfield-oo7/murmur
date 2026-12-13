/// The caption shown while dictating: `confirmed`, the text the dictation will type for the
/// audio the primary recognizers have settled, followed by `tail`, the live guesses after it.
public enum LiveCaption {
    /// Vocabulary fixes run once over the whole caption, as they do over the final text. The
    /// settled part is the longest prefix, ending at a space, that the fixed caption shares
    /// with the fixed `confirmed` text; a fix spanning the boundary shows as pending.
    public static func split(confirmed: String, tail: String, vocabulary: Vocabulary) -> (settled: String, pending: String) {
        let parts = [confirmed, seamless(tail, after: confirmed)]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let caption = vocabulary.canonicalize(parts.joined(separator: " "))
        let fixedConfirmed = vocabulary.canonicalize(confirmed)
        var cut = zip(caption.indices, fixedConfirmed.indices).first { caption[$0] != fixedConfirmed[$1] }?.0
            ?? caption.index(caption.startIndex, offsetBy: min(caption.count, fixedConfirmed.count))
        while cut > caption.startIndex, cut < caption.endIndex, !caption[cut].isWhitespace {
            cut = caption.index(before: cut)
        }
        return (String(caption[..<cut]), caption[cut...].trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Guesses are cut from the settled text by time, which can be a word off: drop leading
    /// punctuation and up to three leading words that repeat the end of the settled text.
    private static func seamless(_ tail: String, after confirmed: String) -> String {
        func key(_ word: Substring) -> String { word.lowercased().filter { $0.isLetter || $0.isNumber } }
        var words = tail.split(whereSeparator: \.isWhitespace)
        while let first = words.first, key(first).isEmpty { words.removeFirst() }
        let settled = confirmed.split(whereSeparator: \.isWhitespace).map(key)
        let longest = min(3, words.count, settled.count)
        if longest > 0, let repeated = (1...longest).reversed().first(where: { Array(settled.suffix($0)) == words.prefix($0).map(key) }) {
            words.removeFirst(repeated)
        }
        return words.joined(separator: " ")
    }
}
