import Foundation

/// Checks on a text field's value around its caret. Offsets count UTF-16 units, like the
/// Accessibility API's ranges; an offset outside the value fails every check.
public enum TextTail {
    /// The selection is a caret with nothing after it but spaces and line breaks (an empty
    /// composer that holds a lone line break counts).
    public static func isAtEnd(value: String, selection: CFRange) -> Bool {
        guard selection.length == 0, let (_, after) = split(value, at: selection.location) else { return false }
        return isBlank(value: after)
    }

    /// The value is only spaces and line breaks, or empty.
    public static func isBlank(value: String) -> Bool {
        value.allSatisfy(\.isWhitespace)
    }

    /// The caret starts a line: the value is blank, or the character before the caret is a
    /// line break. Only then can a whole line's box stand for the caret.
    public static func isAtLineStart(value: String, location: Int) -> Bool {
        guard let (before, _) = split(value, at: location) else { return false }
        return isBlank(value: value) || before.isEmpty || before.utf16.last.map { $0 == 0x0A || $0 == 0x0D } == true
    }

    /// The paste will put a space before the words: the caret follows a character that is
    /// neither a space nor an opening bracket, quote or slash. Same rule as `TextInserter`.
    public static func needsLeadingSpace(value: String, location: Int) -> Bool {
        guard let (before, _) = split(value, at: location), let last = before.unicodeScalars.last else { return false }
        return !CharacterSet.whitespacesAndNewlines.contains(last) && !"([{\"'“‘/".unicodeScalars.contains(last)
    }

    /// The value before and after a UTF-16 offset. A split inside a surrogate pair leaves a
    /// replacement character, which is not blank.
    private static func split(_ value: String, at location: Int) -> (before: String, after: String)? {
        let units = Array(value.utf16)
        guard (0...units.count).contains(location) else { return nil }
        return (String(decoding: units[..<location], as: UTF16.self), String(decoding: units[location...], as: UTF16.self))
    }
}
