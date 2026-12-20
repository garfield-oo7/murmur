/// The caption shown while dictating: `confirmed`, the text the dictation will type for the
/// audio the primary recognizers have settled, followed by `tail`, the live guesses after it.
public struct LiveCaption: Sendable {
    private let vocabulary: Vocabulary
    /// Keep a trailing window of `confirmed` live across the confirmed/tail boundary so volatile
    /// preview ticks don't re-canonicalize a long transcript from word 0.
    private static let minWindowWords = 25
    private static let maxWindowWords = 45

    private var cachedConfirmed = ""
    private var rawPrefix = ""
    private var rawSeparator = ""
    private var rawSuffix = ""
    private var suffixAtSentenceStart = true
    private var splitAtHardBoundary = true
    private var fixedPrefix = ""
    private var fixedSuffix = ""

    public init(vocabulary: Vocabulary) {
        self.vocabulary = vocabulary
    }

    /// Vocabulary fixes run once over the whole caption, as they do over the final text. The
    /// settled part is the longest prefix, ending at a space, that the fixed caption shares
    /// with the fixed `confirmed` text; a fix spanning the boundary shows as pending.
    public mutating func split(confirmed: String, tail: String) -> (settled: String, pending: String) {
        let confirmed = confirmed.trimmingCharacters(in: .whitespacesAndNewlines)
        let tail = tail.trimmingCharacters(in: .whitespacesAndNewlines)
        if confirmed != cachedConfirmed {
            updateConfirmed(confirmed)
        }
        if tail.isEmpty {
            if rawPrefix.isEmpty { return (fixedSuffix, "") }
            if splitAtHardBoundary { return (fixedPrefix + rawSeparator + fixedSuffix, "") }
            return (vocabulary.canonicalize(confirmed), "")
        }
        let fixed = fixedSuffix
        let caption = vocabulary.canonicalize(Self.join(rawSuffix, tail), sentenceStart: suffixAtSentenceStart)
        var cut = zip(caption.indices, fixed.indices).first { caption[$0] != fixed[$1] }?.0
            ?? caption.index(caption.startIndex, offsetBy: min(caption.count, fixed.count))
        while cut > caption.startIndex, cut < caption.endIndex, !caption[cut].isWhitespace {
            cut = caption.index(before: cut)
        }
        let settledSuffix = String(caption[..<cut])
        let pending = caption[cut...].trimmingCharacters(in: .whitespacesAndNewlines)
        let settled: String
        if fixedPrefix.isEmpty {
            settled = settledSuffix
        } else if settledSuffix.isEmpty {
            settled = fixedPrefix
        } else {
            settled = fixedPrefix + rawSeparator + settledSuffix
        }
        return (settled, pending)
    }

    private mutating func updateConfirmed(_ confirmed: String) {
        cachedConfirmed = confirmed
        // Fast path: confirmed only grew past an already-frozen prefix.
        if !rawPrefix.isEmpty, confirmed.hasPrefix(rawPrefix),
           confirmed[rawPrefix.endIndex...].hasPrefix(rawSeparator) {
            let suffixStart = confirmed.index(rawPrefix.endIndex, offsetBy: rawSeparator.count)
            let newSuffix = String(confirmed[suffixStart...])
            if Self.wordCount(newSuffix) <= Self.maxWindowWords {
                rawSuffix = newSuffix
                fixedSuffix = vocabulary.canonicalize(rawSuffix, sentenceStart: suffixAtSentenceStart)
                return
            }
            if let seam = Self.findSeam(in: newSuffix, minTrailingWords: Self.minWindowWords) {
                let chunk = String(newSuffix[..<seam.sepStart])
                let sep = String(newSuffix[seam.sepStart..<seam.sepEnd])
                let rest = String(newSuffix[seam.sepEnd...])
                let fixedChunk = vocabulary.canonicalize(chunk, sentenceStart: suffixAtSentenceStart)
                rawPrefix += rawSeparator + chunk
                fixedPrefix += rawSeparator + fixedChunk
                rawSeparator = sep
                rawSuffix = rest
                suffixAtSentenceStart = seam.endsSentence
                splitAtHardBoundary = splitAtHardBoundary && seam.isHardBoundary
                fixedSuffix = vocabulary.canonicalize(rawSuffix, sentenceStart: suffixAtSentenceStart)
                return
            }
        }

        if Self.wordCount(confirmed) <= Self.maxWindowWords {
            rawPrefix = ""
            rawSeparator = ""
            rawSuffix = confirmed
            suffixAtSentenceStart = true
            splitAtHardBoundary = true
            fixedPrefix = ""
            fixedSuffix = vocabulary.canonicalize(confirmed)
            return
        }

        if let seam = Self.findSeam(in: confirmed, minTrailingWords: Self.minWindowWords) {
            rawPrefix = String(confirmed[..<seam.sepStart])
            rawSeparator = String(confirmed[seam.sepStart..<seam.sepEnd])
            rawSuffix = String(confirmed[seam.sepEnd...])
            suffixAtSentenceStart = seam.endsSentence
            splitAtHardBoundary = seam.isHardBoundary
            fixedPrefix = vocabulary.canonicalize(rawPrefix)
            fixedSuffix = vocabulary.canonicalize(rawSuffix, sentenceStart: suffixAtSentenceStart)
        } else {
            rawPrefix = ""
            rawSeparator = ""
            rawSuffix = confirmed
            suffixAtSentenceStart = true
            splitAtHardBoundary = true
            fixedPrefix = ""
            fixedSuffix = vocabulary.canonicalize(confirmed)
        }
    }

    private struct Seam {
        let sepStart: String.Index
        let sepEnd: String.Index
        let isHardBoundary: Bool
        let endsSentence: Bool
    }

    private static func wordCount(_ s: String) -> Int {
        var count = 0
        var inWord = false
        for ch in s {
            if ch.isWhitespace {
                inWord = false
            } else if !inWord {
                count += 1
                inWord = true
            }
        }
        return count
    }

    /// Finds the latest safe whitespace seam in `text` leaving at least `minTrailingWords` words
    /// after it. Prefers a hard sentence/clause boundary (`.!?;:\n`, skipping abbreviations like
    /// `Op. 5.5`), falling back to a plain word boundary at `minTrailingWords` from the end.
    private static func findSeam(in text: String, minTrailingWords: Int) -> Seam? {
        var words: [(start: String.Index, end: String.Index)] = []
        var i = text.startIndex
        while i < text.endIndex {
            while i < text.endIndex, text[i].isWhitespace { i = text.index(after: i) }
            guard i < text.endIndex else { break }
            let start = i
            while i < text.endIndex, !text[i].isWhitespace { i = text.index(after: i) }
            words.append((start, i))
        }
        guard words.count > minTrailingWords else { return nil }
        let lastAllowed = words.count - minTrailingWords - 1
        // Prefer the latest hard boundary (sentence stop, semicolon, colon, or newline).
        for idx in stride(from: lastAllowed, through: 0, by: -1) {
            let prev = words[idx]
            let next = words[idx + 1]
            let sep = text[prev.end..<next.start]
            if sep.contains(where: \.isNewline) {
                return Seam(sepStart: prev.end, sepEnd: next.start, isHardBoundary: true, endsSentence: true)
            }
            guard let lastChar = text[prev.start..<prev.end].last else { continue }
            if "!?".contains(lastChar) {
                return Seam(sepStart: prev.end, sepEnd: next.start, isHardBoundary: true, endsSentence: true)
            }
            if ";:".contains(lastChar) {
                return Seam(sepStart: prev.end, sepEnd: next.start, isHardBoundary: true, endsSentence: false)
            }
            if lastChar == "." {
                // Avoid splitting abbreviations like "Op. 5.5".
                let wordBody = text[prev.start..<text.index(before: prev.end)]
                let nextFirst = text[next.start]
                if wordBody.count >= 3 && !nextFirst.isNumber {
                    return Seam(sepStart: prev.end, sepEnd: next.start, isHardBoundary: true, endsSentence: true)
                }
            }
        }
        let fallbackPrev = words[lastAllowed]
        let fallbackNext = words[lastAllowed + 1]
        return Seam(sepStart: fallbackPrev.end, sepEnd: fallbackNext.start, isHardBoundary: false, endsSentence: false)
    }

    /// `text` then `next`, with a space between unless `next` starts with closing punctuation.
    static func join(_ text: String, _ next: String) -> String {
        guard let first = next.first, !text.isEmpty else { return text + next }
        return ".,;:!?)]}…”’".contains(first) ? text + next : text + " " + next
    }
}
