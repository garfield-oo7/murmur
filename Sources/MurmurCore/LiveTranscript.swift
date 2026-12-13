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

        /// The words of this segment heard after `t` seconds. Within a timed span that
        /// straddles `t`, words are assumed evenly spaced, so a word counts as after `t` when
        /// most of it is.
        func text(after t: Double) -> String {
            let spans = words.isEmpty
                ? [RecognizedWord(text: text, confidence: 0, start: range.start.seconds, end: range.end.seconds)]
                : words
            return spans.map { span in
                if span.end <= t { return "" }
                if span.start >= t { return span.text }
                let parts = span.text.split(separator: " ")
                let heard = Int((Double(parts.count) * (t - span.start) / (span.end - span.start)).rounded())
                return parts.dropFirst(heard).joined(separator: " ")
            }.joined()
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
    public var settledThrough: Double { finals.last?.range.end.seconds ?? 0 }

    /// What was heard after `t` seconds, settled or not.
    public func text(after t: Double) -> String {
        (finals + [pending].compactMap { $0 })
            .map { $0.text(after: t).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Everything heard so far. When the key is released this is the dictation: any
    /// guess the recognizer never settled is kept rather than dropped.
    public var text: String {
        (settled + unsettled).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
