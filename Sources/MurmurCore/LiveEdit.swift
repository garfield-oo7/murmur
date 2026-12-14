import Foundation

/// The words typed into the focused field while you dictate, and the edit that turns what
/// is there into the newest words. Counts are in `Character`s: one ⌫ deletes one.
public enum LiveEdit {
    /// Delete `deleting` characters before the caret, then type `typing`.
    public struct Edit: Equatable, Sendable {
        public let deleting: Int
        public let typing: String

        public init(deleting: Int, typing: String) {
            self.deleting = deleting
            self.typing = typing
        }

        public var isEmpty: Bool { deleting == 0 && typing.isEmpty }
    }

    /// The settled words, then the guesses after them. A guess that starts a sentence gets
    /// its capital now, so when it settles the edit only adds its punctuation.
    public static func text(settled: String, pending: String) -> String {
        let settled = settled.trimmingCharacters(in: .whitespacesAndNewlines)
        var pending = pending.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = pending.first, settled.last.map({ ".?!".contains($0) }) ?? true {
            pending = first.uppercased() + pending.dropFirst()
        }
        return typeable(LiveCaption.join(settled, pending))
    }

    /// `text` with each line break turned into a space: a typed line break could send a message.
    public static func typeable(_ text: String) -> String {
        String(text.map { $0.isNewline ? " " : $0 })
    }

    /// Whether `fieldText`, read back from the field, is what Murmur typed there. Case and
    /// curly quotes don't count: apps change them as the words are typed.
    public static func matches(fieldText: String, typed: String) -> Bool {
        func folded(_ text: String) -> String {
            String(text.lowercased().map { "‘’".contains($0) ? "'" : "“”".contains($0) ? "\"" : $0 })
        }
        return folded(fieldText) == folded(typed)
    }

    /// The edit from `typed`, what is in the field, to `target`: keep what they share at the
    /// start, delete the rest of `typed` and type the rest of `target`.
    public static func edit(from typed: String, to target: String) -> Edit {
        let kept = zip(typed, target).prefix { $0 == $1 }.count
        return Edit(deleting: typed.count - kept, typing: String(target.dropFirst(kept)))
    }
}
