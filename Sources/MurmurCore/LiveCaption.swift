/// The caption shown while dictating: `confirmed`, the text the dictation will type for the
/// audio the primary recognizers have settled, followed by `tail`, the live guesses after it.
public struct LiveCaption: Sendable {
    private let vocabulary: Vocabulary
    /// `confirmed` with vocabulary fixes, cached: it changes only when more audio settles.
    private var fixedConfirmed = (raw: "", fixed: "")

    public init(vocabulary: Vocabulary) {
        self.vocabulary = vocabulary
    }

    /// Vocabulary fixes run once over the whole caption, as they do over the final text. The
    /// settled part is the longest prefix, ending at a space, that the fixed caption shares
    /// with the fixed `confirmed` text; a fix spanning the boundary shows as pending.
    public mutating func split(confirmed: String, tail: String) -> (settled: String, pending: String) {
        let confirmed = confirmed.trimmingCharacters(in: .whitespacesAndNewlines)
        if confirmed != fixedConfirmed.raw { fixedConfirmed = (confirmed, vocabulary.canonicalize(confirmed)) }
        let fixed = fixedConfirmed.fixed
        let caption = vocabulary.canonicalize(Self.join(confirmed, tail.trimmingCharacters(in: .whitespacesAndNewlines)))
        var cut = zip(caption.indices, fixed.indices).first { caption[$0] != fixed[$1] }?.0
            ?? caption.index(caption.startIndex, offsetBy: min(caption.count, fixed.count))
        while cut > caption.startIndex, cut < caption.endIndex, !caption[cut].isWhitespace {
            cut = caption.index(before: cut)
        }
        return (String(caption[..<cut]), caption[cut...].trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// `text` then `next`, with a space between unless `next` starts with closing punctuation.
    static func join(_ text: String, _ next: String) -> String {
        guard let first = next.first, !text.isEmpty else { return text + next }
        return ".,;:!?)]}…”’".contains(first) ? text + next : text + " " + next
    }
}
