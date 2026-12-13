import Foundation

/// One word as a recognizer heard it: its text (with any punctuation the recognizer
/// attached), how sure the recognizer was (0...1), and where it sits in the audio, in seconds.
public struct RecognizedWord: Sendable, Equatable {
    public var text: String
    public var confidence: Double
    public var start: Double
    public var end: Double

    public init(text: String, confidence: Double, start: Double, end: Double) {
        self.text = text
        self.confidence = confidence
        self.start = start
        self.end = end
    }
}

public struct Recognition: Sendable {
    public let text: String
    public let containsHindi: Bool

    public init(_ text: String, containsHindi: Bool = false) {
        self.text = text
        self.containsHindi = containsHindi
    }
}

public enum WordFusion {
    private struct Stretch {
        var english: [RecognizedWord] = []
        var hinglish: [RecognizedWord] = []

        // Score both readings over the same number of words. Otherwise the recognizer
        // that splits a word into two gets extra credit just for the split.
        func scores(penalty: Double) -> (english: Double, hinglish: Double) {
            func mean(_ words: [RecognizedWord]) -> Double {
                words.reduce(0) { $0 + $1.confidence } / Double(words.count)
            }
            // With only one reading, compare saying the word with omitting it.
            // Confidence 0.5 is neutral. Above 0.9 can pay for two switches.
            if english.isEmpty {
                let confidence = mean(hinglish)
                return (1 - confidence, confidence)
            }
            if hinglish.isEmpty {
                let confidence = mean(english)
                return (confidence, 1 - confidence)
            }
            let weight = Double(english.count + hinglish.count) / 2
            return (weight * mean(english), weight * (mean(hinglish) - penalty))
        }
    }

    // The recognizers sometimes put the same word on opposite sides of a boundary.
    private static func repeats(_ previous: [RecognizedWord], _ next: [RecognizedWord]) -> Bool {
        guard let last = previous.last, let first = next.first else { return false }
        return last.text.trimmingCharacters(in: .whitespaces)
            .caseInsensitiveCompare(first.text.trimmingCharacters(in: .whitespaces)) == .orderedSame
    }

    /// Best path through overlapping stretches of speech. The penalty calibrates mul-IN
    /// against en-US. Switching costs 0.4 so a small local advantage cannot split a phrase.
    public static func fuse(_ english: [RecognizedWord], _ hinglish: [RecognizedWord], penalty: Double = 0.08) -> Recognition {
        if english.isEmpty || hinglish.isEmpty {
            let text = (english + hinglish).map { $0.text.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }.joined(separator: " ")
            return Recognition(text, containsHindi: !text.isEmpty && english.isEmpty)
        }

        let all = (english.map { ($0, false) } + hinglish.map { ($0, true) }).sorted { $0.0.start < $1.0.start }
        var stretches: [Stretch] = []
        var end = -Double.infinity
        for (word, isHinglish) in all {
            // Ignore overlaps of up to 20 ms caused by small boundary differences.
            if stretches.isEmpty || word.start >= end - 0.02 {
                stretches.append(Stretch())
                end = word.end
            } else {
                end = max(end, word.end)
            }
            let index = stretches.count - 1
            if isHinglish { stretches[index].hinglish.append(word) }
            else { stretches[index].english.append(word) }
        }

        let switchCost = 0.4
        var englishScore = 0.0
        var hinglishScore = 0.0
        var previous = Stretch()
        var switches: [(toEnglish: Bool, toHinglish: Bool)] = []
        for stretch in stretches {
            let toEnglish = hinglishScore - switchCost > englishScore && !repeats(previous.hinglish, stretch.english)
            let toHinglish = englishScore - switchCost > hinglishScore && !repeats(previous.english, stretch.hinglish)
            switches.append((toEnglish, toHinglish))
            let scores = stretch.scores(penalty: penalty)
            let nextEnglish = (toEnglish ? hinglishScore - switchCost : englishScore) + scores.english
            hinglishScore = (toHinglish ? englishScore - switchCost : hinglishScore) + scores.hinglish
            englishScore = nextEnglish
            previous = stretch
        }

        var useHinglish = hinglishScore > englishScore
        var chosen: [String] = []
        var hinglishCount = 0
        for i in stretches.indices.reversed() {
            let words = useHinglish ? stretches[i].hinglish : stretches[i].english
            for word in words.reversed() {
                let text = word.text.trimmingCharacters(in: .whitespaces)
                guard !text.isEmpty else { continue }
                chosen.append(text)
                if useHinglish { hinglishCount += 1 }
            }
            if useHinglish ? switches[i].toHinglish : switches[i].toEnglish { useHinglish.toggle() }
        }
        // On the evaluation clips mul-IN won at most 20% of English words and
        // at least 30% of words in the synthetic Hindi and mixed sentences.
        return Recognition(chosen.reversed().joined(separator: " "),
                           containsHindi: !chosen.isEmpty && hinglishCount * 4 >= chosen.count)
    }
}

/// `.mixed`: the words each recognizer has settled so far. The live caption and the final text
/// both come from `recognition(through:)`, so the caption settles on what will be typed. Fusing
/// more words can still change settled text near the end, so the caption may rewrite it.
public struct FusedTranscript: Sendable {
    public struct Track: Sendable {
        public private(set) var words: [RecognizedWord] = []
        /// Seconds of audio this recognizer has settled: infinite once it has finished.
        public private(set) var through = 0.0

        public mutating func add(_ words: [RecognizedWord], through: Double) {
            self.words += words
            self.through = max(self.through, through)
        }

        public mutating func finish() { through = .infinity }
    }

    public var english = Track()
    public var hinglish = Track()

    public init() {}

    /// Seconds of audio both recognizers have settled.
    public var settledThrough: Double { min(english.through, hinglish.through) }

    /// The fused text for the words centered at or before `t` seconds; all of them by default.
    /// No words for a `t` that isn't a number.
    public func recognition(through t: Double = .infinity) -> Recognition {
        if t == .infinity { return WordFusion.fuse(english.words, hinglish.words) }
        func heard(_ word: RecognizedWord) -> Bool { (word.start + word.end) / 2 <= t }
        return WordFusion.fuse(english.words.filter(heard), hinglish.words.filter(heard))
    }
}
