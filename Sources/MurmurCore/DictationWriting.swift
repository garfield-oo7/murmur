import Foundation

/// Local presentation choices. The destination is identified only by its app ID.
public enum DictationWriting {
    public enum Destination: String, CaseIterable, Sendable {
        case mail, work, personal, other

        public static func forApp(_ bundleID: String?) -> Self? {
            switch bundleID?.lowercased() {
            case "com.apple.mail", "com.microsoft.outlook", "com.readdle.smartemail-macos", "com.superhuman.electron": .mail
            case "com.tinyspeck.slackmacgap", "com.microsoft.teams2", "com.microsoft.teams", "com.hnc.discord": .work
            case "com.apple.ichat", "net.whatsapp.whatsapp", "org.whispersystems.signal-desktop", "ru.keepcoder.telegram": .personal
            case "com.apple.terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.warp-stable",
                 "com.apple.dt.xcode", "com.microsoft.vscode", "com.todesktop.230313mzl4w4u92": nil
            case let id? where id.hasPrefix("com.t3tools.") || id.hasPrefix("com.jetbrains."): nil
            default: .other
            }
        }
    }

    public enum Style: String, CaseIterable, Sendable {
        case natural, compact, structured
    }

    private static let filler = try! NSRegularExpression(pattern: #"(?<!\S)(?:[Uu]m+|[Uu]h+),?[ \t]+(?=\p{L})"#)
    private static let repeated = try! NSRegularExpression(
        pattern: #"(?i)(?<!\S)(I|we|you|the|a|and|to|my|our|please),?[ \t]+\1(?=[ \t])"#
    )
    private static let list = try! NSRegularExpression(
        pattern: #"(?i)^first, +(.+?)[.;] +second, +(.+?)[.;] +third, +(.+)$"#
    )

    public static func format(_ text: String, style: Style, removeFillers: Bool, allowLineBreaks: Bool) -> String {
        guard !text.isEmpty else { return text }
        var result = text
        if removeFillers, text.range(of: #"[\x60"“”]|://|(?:^|\s)[~/]|(?i:\b(?:literally|spell|spelling|filler|quote|called|word)\b)"#,
                                      options: .regularExpression) == nil {
            result = filler.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
            if result != text, text.first?.isUppercase == true, result.first?.isLowercase == true,
               let first = result.first {
                result = first.uppercased() + result.dropFirst()
            }
            result = repeated.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result),
                                                       withTemplate: "$1")
        }
        switch style {
        case .natural: break
        case .compact:
            if result.range(of: #"(?:^|\s)\p{L}{2,}\.$"#, options: .regularExpression) != nil {
                result.removeLast()
            }
        case .structured where allowLineBreaks:
            if let match = list.firstMatch(in: result, range: NSRange(result.startIndex..., in: result)) {
                let items = (1...3).compactMap { Range(match.range(at: $0), in: result).map { String(result[$0]) } }
                if items.count == 3 {
                    return items.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
                }
            }
            result = result.replacingOccurrences(of: #"^(Hi|Hello|Dear|Hey) ([\p{L}'’-]+), +(?=\p{Lu})"#,
                                                   with: "$1 $2,\n\n", options: .regularExpression)
        case .structured: break
        }
        return result
    }
}
