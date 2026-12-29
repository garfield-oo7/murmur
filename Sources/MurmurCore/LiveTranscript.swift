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
        /// `soonAfter` counts the words of later spans that start within `window` seconds of `t`.
        func text(after t: Double, window: Double) -> (text: String, heardBefore: Int, straddling: Int, soonAfter: Int) {
            let spans = words.isEmpty
                ? [RecognizedWord(text: text, confidence: 0, start: range.start.seconds, end: range.end.seconds)]
                : words
            var kept = (text: "", heardBefore: 0, straddling: 0, soonAfter: 0)
            for span in spans where !(span.end <= t) {
                kept.text += span.text
                let count = span.text.split(whereSeparator: \.isWhitespace).count
                // Not finite when a time is missing: the span then counts as after `t`, and not soon.
                let share = (t - span.start) / (span.end - span.start)
                if span.end > span.start, share > 0, share.isFinite {
                    kept.heardBefore += Int((Double(count) * share).rounded())
                    kept.straddling += count
                } else {
                    let step = (span.end - span.start) / Double(count)
                    kept.soonAfter += (0..<count).count { span.start + Double($0) * step < t + window }
                }
            }
            return kept
        }
    }

    public init() {}

    public private(set) var finals: [Segment] = []
    public private(set) var pending: Segment?

    // An unknown end blocks skipping its prefix, but later finals can still expire individually.
    private var finalEnds: [(segment: Double, prefix: Double)] = []
    private var needsSort = false

    private mutating func indexFinals() {
        for segment in finals.dropFirst(finalEnds.count) {
            var end = -Double.infinity
            if segment.words.isEmpty {
                let rangeEnd = segment.range.end
                end = rangeEnd.isNumeric ? rangeEnd.seconds : .infinity
                if !end.isFinite { end = .infinity }
            } else {
                for word in segment.words {
                    guard word.end.isFinite else {
                        end = .infinity
                        break
                    }
                    end = max(end, word.end)
                }
            }
            finalEnds.append((end, max(finalEnds.last?.prefix ?? -.infinity, end)))
        }
    }

    private func expiredFinalCount(at t: Double) -> Int {
        var low = 0, high = finalEnds.count
        while low < high {
            let mid = (low + high) / 2
            let end = finalEnds[mid].prefix
            if end.isFinite, end <= t { low = mid + 1 }
            else { high = mid }
        }
        return low
    }

    public mutating func add(_ segment: Segment) {
        if segment.isFinal {
            let canAppend = finals.last.map {
                !needsSort && $0.range.start < segment.range.start && $0.range.end <= segment.range.start
            } ?? true
            if canAppend {
                finals.append(segment)
            } else {
                // Replaces a guess promoted below for the same audio.
                finals.removeAll { $0.range.start >= segment.range.start && $0.range.start < segment.range.end }
                finals.append(segment)
                finals.sort { $0.range.start < $1.range.start }
                finalEnds.removeAll(keepingCapacity: true)
                needsSort = false
            }
            indexFinals()
            if let pending, pending.range.start < segment.range.end { self.pending = nil }
        } else {
            // A late guess for audio that has already settled.
            if let end = finals.last?.range.end, segment.range.start < end { return }
            // Guesses start where settled text ends, so a guess that starts after the
            // previous one ended means that one was settled without being marked so.
            if var pending, segment.range.start >= pending.range.end {
                pending.isFinal = true
                if let last = finals.last, pending.range.start < last.range.start { needsSort = true }
                finals.append(pending)
                indexFinals()
            }
            pending = segment
        }
    }

    public var settled: String { finals.map(\.text).joined() }
    public var unsettled: String { pending?.text ?? "" }
    /// Seconds of audio covered by `settled`.
    public var settledThrough: Double {
        finals.filter(\.range.end.isNumeric).map(\.range.end.seconds).max() ?? 0
    }

    /// What was heard after `t` seconds, settled or not, to show after `confirmed`: what another
    /// recognizer settled for the audio up to `t`. A guess often reports one time span for all
    /// its words, so the words it heard before `t` are found by matching them against the end
    /// of `confirmed`; the time estimate decides only when nothing matches. Words that start
    /// after `t` may repeat `confirmed` only when they start within `repeatWindow` of it, three at most.
    public func text(after t: Double, following confirmed: String) -> String {
        var text = "", heardBefore = 0, straddling = 0, soonAfter = 0
        func append(_ segment: Segment) {
            if segment.words.isEmpty, segment.range.end.isNumeric, segment.range.end.seconds <= t { return }
            let part = segment.text(after: t, window: Self.repeatWindow)
            let piece = part.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !piece.isEmpty else { return }
            heardBefore += part.heardBefore
            straddling += part.straddling
            soonAfter += part.soonAfter
            text = LiveCaption.join(text, piece)
        }
        for i in expiredFinalCount(at: t)..<finals.count {
            let end = finalEnds[i].segment
            if end.isFinite, end <= t { continue }
            append(finals[i])
        }
        if let pending { append(pending) }
        guard !text.isEmpty else { return "" }

        let maxOverlap = straddling + min(soonAfter, 3)
        let words = Self.leadingKeys(of: text, limit: maxOverlap)
        let limit = min(maxOverlap, words.count)
        let settled = Self.trailingNonEmptyKeys(of: confirmed, limit: max(1, 2 * limit + 2))
        guard !settled.isEmpty else { return Self.dropping(heardBefore, wordsOf: text) }
        var rest = Self.dropping(Self.overlap(of: words, with: settled, estimate: heardBefore,
                                              atMost: limit), wordsOf: text)[...]
        // Punctuation that ended the settled text.
        while true {
            rest = rest.drop(while: \.isWhitespace)
            let word = rest.prefix { !$0.isWhitespace }
            guard !word.isEmpty, Self.key(word).isEmpty else { break }
            rest = rest.dropFirst(word.count)
        }
        return rest.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func leadingKeys(of text: String, limit: Int) -> [String] {
        guard limit > 0 else { return [] }
        var keys: [String] = []
        keys.reserveCapacity(limit)
        var i = text.startIndex
        while i < text.endIndex, keys.count < limit {
            while i < text.endIndex, text[i].isWhitespace { i = text.index(after: i) }
            guard i < text.endIndex else { break }
            let start = i
            while i < text.endIndex, !text[i].isWhitespace { i = text.index(after: i) }
            keys.append(Self.key(text[start..<i]))
        }
        return keys
    }

    private static func trailingNonEmptyKeys(of text: String, limit: Int) -> [String] {
        guard limit > 0, !text.isEmpty else { return [] }
        var keys: [String] = []
        keys.reserveCapacity(limit)
        var i = text.endIndex
        while i > text.startIndex, keys.count < limit {
            while i > text.startIndex, text[text.index(before: i)].isWhitespace {
                i = text.index(before: i)
            }
            guard i > text.startIndex else { break }
            let end = i
            while i > text.startIndex, !text[text.index(before: i)].isWhitespace {
                i = text.index(before: i)
            }
            let k = Self.key(text[i..<end])
            if !k.isEmpty { keys.append(k) }
        }
        keys.reverse()
        return keys
    }

    /// How far apart in time the preview and the primary recognizers may put the same word, in
    /// seconds: a guess's words that start later than this after the settled time are new speech
    /// even when they repeat the settled text ("No." then "No thanks"). In four replayed
    /// dictations (2026-12-13) the first guessed word after the settled time started within
    /// 0.3 s of it or at least 0.5 s later, never in between.
    static let repeatWindow = 0.5

    private static func dropping(_ count: Int, wordsOf text: String) -> String {
        var rest = Substring(text)
        for _ in 0..<count { rest = rest.drop(while: \.isWhitespace).drop { !$0.isWhitespace } }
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

    /// Everything heard so far as words to vote on.
    public var votes: [PassVote.Word] {
        PassVote.words(runs: (finals + (pending.map { [$0] } ?? [])).flatMap { segment in
            segment.words.isEmpty ? [(segment.text, 0.5)] : segment.words.map { ($0.text, $0.confidence) }
        })
    }

    /// Everything heard so far. When the key is released this is the dictation: any
    /// guess the recognizer never settled is kept rather than dropped.
    public var text: String {
        (settled + unsettled).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
