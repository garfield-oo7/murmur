import CoreMedia

/// Text of one dictation as the recognizer reports it: settled segments plus the
/// latest guess for the audio after them. Each guess replaces the previous one; a
/// settled segment replaces the guesses it covers.
public struct LiveTranscript: Sendable {
    public struct Segment: Sendable {
        public var range: CMTimeRange
        public var text: String
        public var isFinal: Bool
        /// Where each word sits in the audio, when the recognizer reports it. A guess may
        /// report one span for several words.
        public var words: [RecognizedWord]

        public init(range: CMTimeRange, text: String, isFinal: Bool, words: [RecognizedWord] = []) {
            self.range = range
            self.text = text
            self.isFinal = isFinal
            self.words = words
        }

        /// This segment's text from its first word that ends after `t` seconds, as the recognizer
        /// wrote it. A span that straddles `t` is kept whole: `heardBefore` estimates how many of
        /// its words come before `t`, assuming them evenly spaced, and `straddling` counts them.
        func text(after t: Double) -> (text: String, heardBefore: Int, straddling: Int) {
            let spans = words.isEmpty
                ? [RecognizedWord(text: text, confidence: 0, start: range.start.seconds, end: range.end.seconds)]
                : words
            var kept = (text: "", heardBefore: 0, straddling: 0)
            for span in spans where !(span.end <= t) {
                kept.text += span.text
                // Not finite when a time is missing: the span then counts as after `t`.
                let share = (t - span.start) / (span.end - span.start)
                guard span.end > span.start, share > 0, share.isFinite else { continue }
                let count = span.text.split(whereSeparator: \.isWhitespace).count
                kept.heardBefore += Int((Double(count) * share).rounded())
                kept.straddling += count
            }
            return kept
        }
    }

    public init() {}

    public private(set) var finals: [Segment] = []
    public private(set) var pending: Segment?

    public mutating func add(_ segment: Segment) {
        if segment.isFinal {
            // Replaces a guess promoted below for the same audio.
            finals.removeAll { $0.range.start >= segment.range.start && $0.range.start < segment.range.end }
            finals.append(segment)
            finals.sort { $0.range.start < $1.range.start }
            if let pending, pending.range.start < segment.range.end { self.pending = nil }
        } else {
            // A late guess for audio that has already settled.
            if let end = finals.last?.range.end, segment.range.start < end { return }
            // Guesses start where settled text ends, so a guess that starts after the
            // previous one ended means that one was settled without being marked so.
            if var pending, segment.range.start >= pending.range.end {
                pending.isFinal = true
                finals.append(pending)
            }
            pending = segment
        }
    }

    public var settled: String { finals.map(\.text).joined() }
    public var unsettled: String { pending?.text ?? "" }
    /// Seconds of audio covered by `settled`.
    public var settledThrough: Double {
        finals.last { $0.range.end.isNumeric }?.range.end.seconds ?? 0
    }

    /// What was heard after `t` seconds, settled or not, to show after `confirmed`: what another
    /// recognizer settled for the audio up to `t`. A guess often reports one time span for all
    /// its words, so the words it heard before `t` are found by matching them against the end
    /// of `confirmed`; the time estimate decides only when nothing matches.
    public func text(after t: Double, following confirmed: String) -> String {
        var text = "", heardBefore = 0, straddling = 0
        for segment in finals + [pending].compactMap({ $0 }) {
            let part = segment.text(after: t)
            let piece = part.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !piece.isEmpty else { continue }
            heardBefore += part.heardBefore
            straddling += part.straddling
            text = LiveCaption.join(text, piece)
        }
        let words = text.split(whereSeparator: \.isWhitespace).map(Self.key)
        let settled = confirmed.split(whereSeparator: \.isWhitespace).map(Self.key).filter { !$0.isEmpty }
        let cut = settled.isEmpty ? heardBefore : Self.overlap(of: words, with: settled, estimate: heardBefore,
                                                                 atMost: straddling + 1)
        var rest = Substring(text)
        for _ in 0..<cut { rest = rest.drop(while: \.isWhitespace).drop { !$0.isWhitespace } }
        // Punctuation that ended the settled text.
        while let word = rest.split(whereSeparator: \.isWhitespace).first, Self.key(word).isEmpty {
            rest = rest.drop(while: \.isWhitespace).dropFirst(word.count)
        }
        return rest.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func key(_ word: Substring) -> String { word.lowercased().filter { $0.isLetter || $0.isNumber } }

    /// How many leading `words` repeat the end of `settled`: the prefix, of at most `limit` words,
    /// whose best alignment with a suffix of `settled` scores highest. A word that matches scores
    /// +2, one heard differently -1 and one missing on either side -2, so two recognizers that
    /// disagree on a word or two still line up; each word away from `estimate` costs 1, so a few
    /// common words can't outweigh the time. With no prefix above zero, `estimate`; between equal
    /// totals, the better alignment.
    private static func overlap(of words: [String], with settled: [String], estimate: Int, atMost limit: Int) -> Int {
        let limit = min(limit, words.count)
        let settled = Array(settled.suffix(2 * limit + 2))
        // score[j]: best alignment of the words so far with settled words ending before j.
        var score = Array(repeating: 0, count: settled.count + 1)
        var best = (cut: min(estimate, limit), total: 0, score: 0)
        for (i, word) in words.prefix(limit).enumerated() {
            if !word.isEmpty {
                var next = [score[0] - 2]
                for j in settled.indices {
                    next.append(max(score[j] + (settled[j] == word ? 2 : -1), score[j + 1] - 2, next[j] - 2))
                }
                score = next
            }
            let cut = i + 1
            let total = score[settled.count] - abs(cut - estimate)
            if (total, score[settled.count]) > (best.total, best.score) { best = (cut, total, score[settled.count]) }
        }
        return best.cut
    }

    /// Everything heard so far. When the key is released this is the dictation: any
    /// guess the recognizer never settled is kept rather than dropped.
    public var text: String {
        (settled + unsettled).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
