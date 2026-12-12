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

/// Picks, stretch by stretch, between two recognizers that heard the same audio, so one
/// sentence can switch between English and Hinglish.
///
/// Words from both that overlap in time form one stretch ("deck" from one and "Dekh" from
/// the other cover the same sound). The recognizer whose words in a stretch have the higher
/// mean confidence wins it. Where only one recognizer heard anything, its words are kept.
/// Recognizers are not calibrated against each other, so `penalty` is taken off the second
/// one's mean before comparing (the Hinglish model reports higher confidence on English).
public enum WordFusion {
    public static func fuse(_ first: [RecognizedWord], _ second: [RecognizedWord], penalty: Double) -> String {
        let all = (first.map { ($0, true) } + second.map { ($0, false) }).sorted { $0.0.start < $1.0.start }
        var chosen: [RecognizedWord] = []
        var stretch: [(RecognizedWord, Bool)] = []
        var stretchEnd = -Double.infinity

        func close() {
            let a = stretch.filter(\.1).map(\.0)
            let b = stretch.filter { !$0.1 }.map(\.0)
            if a.isEmpty { chosen += b } else if b.isEmpty { chosen += a } else {
                chosen += mean(a) >= mean(b) - penalty ? a : b
            }
            stretch.removeAll()
        }

        // A word that starts within 20 ms of the stretch's end still overlaps it: the two
        // recognizers place word boundaries a little differently.
        for item in all {
            if !stretch.isEmpty, item.0.start >= stretchEnd - 0.02 { close(); stretchEnd = -.infinity }
            stretch.append(item)
            stretchEnd = max(stretchEnd, item.0.end)
        }
        close()
        return chosen.map { $0.text.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    private static func mean(_ words: [RecognizedWord]) -> Double {
        words.map(\.confidence).reduce(0, +) / Double(words.count)
    }
}
