import Foundation

/// Apple's transcriber writes "the 1st one"; people type "the first one". Dates keep their digits.
/// On the tuning recordings (2026-12-24) this fixed words in 5 clips and broke none.
public enum Ordinals {
    private static let words = ["1st": "first", "2nd": "second", "3rd": "third", "4th": "fourth", "5th": "fifth",
                                "6th": "sixth", "7th": "seventh", "8th": "eighth", "9th": "ninth", "10th": "tenth"]
    private static let month = "(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*"

    public static func spelledOut(_ text: String, sentenceStart: Bool = true) -> String {
        guard text.contains(where: \.isNumber) else { return text }
        let ordinal = /\b(?:1st|2nd|3rd|[4-9]th|10th)\b/.ignoresCase()
        let monthAfter = try! Regex("^\\s*(?:of )?\(month)\\b").ignoresCase()
        let monthOrNumberBefore = try! Regex("(?:\\b\(month)[.,]?|\\d)\\s+$").ignoresCase()
        return text.replacing(ordinal) { match in
            let before = text[..<match.range.lowerBound], after = text[match.range.upperBound...]
            if after.firstMatch(of: monthAfter) != nil || before.suffix(20).firstMatch(of: monthOrNumberBefore) != nil { return String(match.output) }
            let word = words[match.output.lowercased()]!
            let opens = before.last { !$0.isWhitespace }.map { ".!?".contains($0) } ?? sentenceStart
            return opens ? word.capitalized : word
        }
    }
}
