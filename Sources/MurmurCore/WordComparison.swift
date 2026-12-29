import Foundation

/// Compares a reference supplied by the speaker with a single transcription.
public struct WordComparison: Sendable, Equatable {
    public let referenceWords: Int
    public let edits: Int
    public var accuracy: Double { 1 - Double(edits) / Double(referenceWords) }

    public init?(expected: String, actual: String) {
        let reference = Self.words(expected)
        guard !reference.isEmpty else { return nil }
        referenceWords = reference.count
        var a = reference[...]
        var b = Self.words(actual)[...]
        while let first = a.first, first == b.first { a.removeFirst(); b.removeFirst() }
        while let last = a.last, last == b.last { a.removeLast(); b.removeLast() }
        if a.count < b.count { swap(&a, &b) }
        guard !b.isEmpty else { edits = a.count; return }
        var row = Array(0...b.count)
        for (i, word) in a.enumerated() {
            if Task.isCancelled { return nil }
            var diagonal = row[0]
            row[0] = i + 1
            for (j, candidate) in b.enumerated() {
                let previous = row[j + 1]
                row[j + 1] = min(previous + 1, row[j] + 1, diagonal + (word == candidate ? 0 : 1))
                diagonal = previous
            }
        }
        edits = row[b.count]
    }

    private static func words(_ text: String) -> [Substring] {
        text.lowercased().filter { $0 != "'" && $0 != "’" }.split { !$0.isLetter && !$0.isNumber }
    }
}
